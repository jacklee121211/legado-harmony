/**
 * 全屏媒体播放器（v2，2026-11-26 重做）。
 *
 * ── 为什么从 `ReaderMediaPanel.ets` 拆出来
 * v1 的 `ReaderMediaViewer` 和面板挤在同一个文件里，播放器部分只有 90 行：
 * 顶部直接压状态栏、音频没有进度条、视频只用了 `controls(true)` 的裸组件。
 * 用户四条反馈（2026-11-26 原话）：
 *   ①「gif播放组件的关闭在右上角，好难碰到，最少顶部一行不要直接压到状态栏那一行，往下一点」
 *   ②「然后支持点击关闭，关闭后返回到之前那个资源列表」
 *   ③「音频需要支持进度条」
 *   ④「视频这个播放器组件太low了，弄个好一点的…最好有横竖屏切换、倍速之类的」
 * ⇒ 单开一个文件做完整播放器，面板只管列表。
 *
 * ── 播放能力依据（全部 SDK 原文，见 `@ohos.multimedia.media.d.ts` / `component/video.d.ts`）
 * · 音频进度：`AVPlayer.duration` / `currentTime`（只读，单位 ms）
 *   —— `@ohos.multimedia.media.d.ts:3011`(currentTime) / `:3025`(duration)
 *   —— 进度回调：`on('timeUpdate', Callback<number>)`（`:3451`，回调值是当前毫秒）
 *   —— 跳转：`seek(timeMs, mode?)`（AVPlayer 版 `:2350`，**同步 void**，非 Promise）
 *   —— 倍速：`setPlaybackRate(rate: number)`（`:3134`，**同步 void**，范围 [0.125, 8.0]）
 *     ⚠️ 不要用 `setSpeed(number)` —— 那是**已废弃的 VideoPlayer** 接口（`:6722/6735`，
 *       `@deprecated since 9`）；AVPlayer 的 `setSpeed` 只接受 `PlaybackSpeed` 枚举（`:3114`）。
 *       要传任意小数倍速必须用 `setPlaybackRate`。
 * · 视频进度：`onPrepared(PreparedInfo{duration:秒})` / `onUpdate(PlaybackInfo{time:秒})`
 *   —— `component/video.d.ts:226-238`(PreparedInfo) / `:254-269`(PlaybackInfo)
 * · 视频倍速：`VideoOptions.currentProgressRate`（`video.d.ts:380`）
 *   ⚠️ **构造参数**，不是响应式属性 ⇒ 改倍速必须重建 Video 节点（见 `applyRate()`）
 *   取值限制（`video.d.ts:362-366` 原文）：number 仅支持 0.75/1.0/1.25/1.75/2.0，
 *   API 22+ 增加 0.5/1.5/3/0.25/0.125；本机 API 26 ⇒ 用 0.5/0.75/1/1.25/1.5/2
 * · 横竖屏切换：`WindowAbility.setOrientationDirect()`（整页旋转，**不是** `Video` 组件全屏）
 *   原「全屏」按钮已废弃（2026-11-26 用户要求）—— `requestFullscreen()` 是系统接管视频层，
 *   会盖掉自定义控制条且退出后状态易错位，用户感知就是"点了没变化"。
 *   —— `video.d.ts:540/550`（同步版）、`:641/651`（Promise 版）
 *
 * ── 一键回退
 * 宿主 `ReaderPage3.showMediaViewer` 恒 false 即完全回到改造前（面板 + 无播放器）。
 */
import { MediaKind } from '../../../common/media/MediaIndex';
import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Haptics } from '../../../common/utils/Haptics';
import { mediaKindName } from './ReaderMediaPanel';

const TAG: string = 'MediaViewer';

/**
 * 倍速档位（音频/视频共用一套，避免两套口径）。
 *
 * ⚠️ 视频侧受 `VideoOptions.currentProgressRate` 取值限制（`video.d.ts:362-366`）：
 *   number 只认 0.75/1.0/1.25/1.75/2.0，API 22+ 才加 0.5/1.5/3/0.25/0.125。
 *   本机 API 26 ⇒ 下面这组全在允许范围内。**不要**加 0.25/3 之外的自定义值。
 */
const RATE_LIST: number[] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/** 毫秒 → `m:ss` / `h:mm:ss` */
function fmtTime(ms: number): string {
  if (ms <= 0) {
    return '0:00';
  }
  const total: number = Math.floor(ms / 1000);
  const h: number = Math.floor(total / 3600);
  const m: number = Math.floor((total % 3600) / 60);
  const s: number = total % 60;
  const ss: string = s < 10 ? '0' + s : '' + s;
  if (h > 0) {
    const mm: string = m < 10 ? '0' + m : '' + m;
    return h + ':' + mm + ':' + ss;
  }
  return m + ':' + ss;
}

/** 秒 → `m:ss`（Video 组件的 duration/time 单位是秒） */
function fmtSec(sec: number): string {
  return fmtTime(sec * 1000);
}

/**
 * 全屏媒体播放器：动图 / 音频 / 视频三合一。
 *
 * 生命周期：
 * · 音频：`aboutToAppear` 开 fd + createAVPlayer；`aboutToDisappear` release + 关 fd
 * · 视频：`Video` 自管解码，本组件只管控制条
 * · 动图：纯 `Image`，无额外资源
 */
@Component
export struct ReaderMediaViewer {
  @Prop kind: number = 0;
  @Prop label: string = '';
  /** 沙箱 URI（`Image` / `Video` 用） */
  @Prop uri: string = '';
  /** 沙箱绝对路径（AVPlayer 的 fdSrc 用） */
  @Prop filePath: string = '';
  /**
   * 顶部安全区高度（vp）—— 宿主传 `readerTopInset()`。
   *
   * 用户原话：「顶部一行不要直接压到状态栏那一行，往下一点」。
   * ⚠️ 必须由宿主传，**不要**在本组件里自己读 `AppStorage['stateHeight']`：
   *   阅读页有一套「沉浸态冻结 avoidArea」的逻辑（`PdfViewerPage.ets:568-581` 有完整说明），
   *   组件内自己读会拿到 0 或过期值 ⇒ 又压回状态栏。
   */
  @Prop topInset: number = 0;
  /**
   * 关闭：回到媒体列表（用户要求「关闭后返回到之前那个资源列表」）
   */
  onClose: () => void = () => {
  };
  /**
   * 同页素材切换（2026-11-26 用户要求）。
   *
   * 用户原话：「我点击底部固定图标，发现本页有三个素材，我点击第二个，
   *   然后左滑会切换第三个，右滑会切换第一个」。
   * ⚠️ 语义是**循环**（首 ↔ 尾相连），不是到边界就停 —— 用户举的例子正是
   *   「第二个右滑到第一个」，说明要求环比。
   *
   * @param delta -1 = 右滑（上一个）/ +1 = 左滑（下一个）
   */
  onSwitch: (delta: number) => void = (delta: number) => {
  };
  /** 当前素材在同页清单里的位置（从 1 开始），用于底部指示 */
  @Prop indexInChapter: number = 0;
  /** 同页素材总数（<=1 时不做切换手势） */
  @Prop totalInChapter: number = 0;

  @State status: string = '';
  @State playing: boolean = false;
  /** 音频进度（ms） */
  @State posMs: number = 0;
  @State durMs: number = 0;
  /** 拖动进度条期间冻结自动刷新，否则手指还在拖、timeUpdate 把 thumb 拽回去 */
  @State seeking: boolean = false;
  @State seekValue: number = 0;
  /** 当前倍速（音频/视频共用） */
  @State rate: number = 1.0;
  /**
   * 视频节点重建计数器。
   *
   * `VideoOptions.currentProgressRate` 是**构造参数**（`video.d.ts:380`），改它不会生效，
   * 必须让 `Video` 节点整个重建。
   *
   * ⚠️⚠️ 2026-11-26 真机实测：**`.id()` 不会触发重建**！
   *   旧实现用 `.id('mediaVideo' + this.videoGen)`，点 2x 后日志里
   *   `AceVideo: Video[1920] source is null or the source has not changed`
   *   —— 节点号一直是 1920，视频根本没重建 ⇒ **倍速实际没生效**。
   *   （`.id()` 只是组件标识，用于 `inspector`/`animateTo` 定位，不参与重建判定。）
   *
   * 正解：用 `ForEach` 单元素数组 + **key 里含 `videoGen`**，key 一变 ArkUI 就销毁重建。
   */
  @State videoGen: number = 0;
  /** 视频进度（秒） */
  @State vPosSec: number = 0;
  @State vDurSec: number = 0;
  @State vSeeking: boolean = false;
  @State vSeekValue: number = 0;
  /**
   * seek 落位抑制窗（毫秒时间戳）—— 见 `onUpdate` 里的说明。
   *
   * `setCurrentTime` 是异步的：松手瞬间解码器还在旧位置，`onUpdate` 会回报旧时间。
   * 若不忽略这段时间的回调，进度条会「弹回旧值 → 再跳到新值」，用户看到就是拖动不生效。
   * 取 900ms 的依据：实测 `Accurate` 单次落位 0.32~1.40s（`media-live2.log`
   * 的 `AVCODEC_JANK_FAULT DURATION`），900ms 覆盖大多数场景又不会长时间失联
   * （真要更长，下一次拖动/播放会自然刷新）。
   */
  private vSeekSettleUntil: number = 0;
  private static readonly V_SEEK_SETTLE_MS: number = 900;
  /**
   * 控制层是否可见（用户原话：「播放后静止不动两秒，隐藏UI，点击后显示UI」）。
   *
   * 视频/动图共用：这两种是"看画面"的内容，控制条会一直压着画面；
   * 音频没有画面可看，控制条必须常驻（否则没地方点播放/拖动进度）⇒ 音频不隐藏。
   */
  @State uiVisible: boolean = true;
  /**
   * 视频是否正在播放（用户反馈「视频播放器没有暂停/开始的按钮」）。
   * `Video` 的 `onStart`/`onPause` 更新它，按钮点击也改它。
   */
  @State vPlaying: boolean = false;
  /**
   * 视频是否横屏显示（2026-11-26 用户要求：**只转视频，不动书籍/软件方向**）。
   *
   * 用户原话：「无论视频播放组件是横屏还是竖屏，返回书籍，书籍都不能被改，
   *   整个软件都不能被改」。
   * ⚠️ 所以**不能**调 `WindowAbility.setOrientationDirect()` —— 那是改整窗方向，
   *   退出后全局残留（上一版正是这个问题）。这里只把**视频画面**旋转 90°，
   *   窗口方向全程不变；控制层留在未旋转的坐标系里，所以它也跟着"看起来转了"。
   */
  @State vLandscape: boolean = false;
  /**
   * 视频区域实测尺寸（vp）——**只读一次、不回写**，专供横屏旋转做尺寸交换。
   *
   * ⚠️ 2026-11-27 血泪：上一版把它绑成 Video 的 width/height，又用 Stack 的
   *   `onAreaChange` 回写 ⇒ 形成「量尺寸 → 改尺寸 → 再量」的反馈循环，真机日志
   *   `bounds change … y=965 ↔ 1066` 每 2 秒抖一次，画面只剩 19% 高。
   *   现在这个值**不参与 Video 的布局**，只在横屏时用于算"交换后的宽高"，
   *   而且写入条件是"值变了才写"，避免无意义的状态更新。
   */
  @State videoBoxW: number = 0;
  @State videoBoxH: number = 0;
  /** 自动隐藏定时器句柄（-1 = 没有在跑） */
  private hideUiTimer: number = -1;
  /** 自动隐藏前的静默时长（用户指定「两秒」） */
  private static readonly UI_HIDE_MS: number = 2000;

  private player: media.AVPlayer | null = null;
  private audioFile: fs.File | null = null;
  /**
   * 视频控制器。
   *
   * ⚠️ **不能是 `readonly`/常量**：视频因倍速重建时，旧 `Video` 已销毁，
   *   沿用它的 controller 会指向已释放的播放器 ⇒ 全屏/跳转全部失效。
   *   ⇒ `applyRate()` 里**连同 VideoController 一起换新**，与 `videoGen` 同步。
   */
  private videoController: VideoController = new VideoController();

  aboutToAppear(): void {
    if (this.kind === MediaKind.AUDIO) {
      this.openAudio();
    }
    // 视频/动图：进来先让用户看到控制条，2 秒后自动收（见 `scheduleHideUi`）
    this.scheduleHideUi();
  }

  aboutToDisappear(): void {
    this.cancelHideUi();
    this.closeAudio();
  }

  // ════════════════════════════════════════════════════════════════════════
  // 控制层自动隐藏（用户要求：「播放后静止不动两秒，隐藏UI，点击后显示UI」）
  // ════════════════════════════════════════════════════════════════════════

  /** 是否有资格自动隐藏：只有"看画面"的内容才收控制条 */
  private uiAutoHideEligible(): boolean {
    return this.kind === MediaKind.VIDEO || this.kind === MediaKind.GIF;
  }

  private cancelHideUi(): void {
    if (this.hideUiTimer !== -1) {
      clearTimeout(this.hideUiTimer);
      this.hideUiTimer = -1;
    }
  }

  /** 重新计时：任何"用户在操作"的动作都应调用它（暂停态不收，见下） */
  private scheduleHideUi(): void {
    this.cancelHideUi();
    if (!this.uiAutoHideEligible()) {
      return;
    }
    this.hideUiTimer = setTimeout((): void => {
      this.hideUiTimer = -1;
      // ⚠️ **暂停时不隐藏**：暂停了用户就是要操作，控制条一收就没法点播放了。
      //    （视频 `playing` 只在音频分支维护；视频侧没有可靠的暂停回调，
      //     所以视频一律按时收，用户点一下画面即可再唤出 —— 符合主流播放器行为。）
      if (this.kind === MediaKind.AUDIO) {
        return;
      }
      this.uiVisible = false;
    }, ReaderMediaViewer.UI_HIDE_MS);
  }

  /** 用户点画面：切换控制条显隐；显示时重新计时 */
  private tapToggleUi(): void {
    if (!this.uiAutoHideEligible()) {
      return;
    }
    this.uiVisible = !this.uiVisible;
    if (this.uiVisible) {
      this.scheduleHideUi();
    } else {
      this.cancelHideUi();
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // 音频（AVPlayer）
  // ════════════════════════════════════════════════════════════════════════

  /**
   * 音频打开：`fdSrc`（本地文件最稳的一条路）。
   *
   * ⚠️ 进度依赖两个只读属性 + 一个事件（SDK 原文见文件头）：
   *   `duration` / `currentTime` 只在 prepared 之后才有值；`timeUpdate` 回调给的是**毫秒**。
   */
  private openAudio(): void {
    if (this.filePath.length === 0) {
      this.status = '文件缺失';
      return;
    }
    try {
      this.audioFile = fs.openSync(this.filePath, fs.OpenMode.READ_ONLY);
      const size: number = fs.statSync(this.filePath).size;
      const fd: number = this.audioFile.fd;
      media.createAVPlayer().then((p: media.AVPlayer) => {
        this.player = p;
        p.on('error', (e: Error) => {
          this.status = '播放失败：' + (e.message ?? '');
          hilog.error(0x0000, TAG, 'avplayer error: %{public}s', e.message);
          this.closeAudio();
        });
        // 进度回调（单位 ms，SDK `:3451`）
        p.on('timeUpdate', (t: number) => {
          if (!this.seeking) {
            this.posMs = t;
          }
        });
        p.on('stateChange', (state: media.AVPlayerState) => {
          hilog.info(0x0000, TAG, 'avplayer state=%{public}s', state);
          if (state === 'initialized') {
            p.prepare().catch((e: Error) => {
              this.status = '准备失败：' + (e.message ?? '');
            });
          } else if (state === 'prepared') {
            // duration 只在 prepared 后有效（SDK `:3025`）
            this.durMs = p.duration > 0 ? p.duration : 0;
            // 应用用户已选的倍速（默认 1.0 不调，避免无谓的原生往返）
            if (this.rate !== 1.0) {
              this.applyAudioRate(p, this.rate);
            }
            p.play().then(() => {
              this.playing = true;
              this.status = '';
            }).catch((e: Error) => {
              this.status = '播放失败：' + (e.message ?? '');
            });
          } else if (state === 'completed') {
            this.playing = false;
            this.posMs = this.durMs;
            this.status = '播放完毕';
          } else if (state === 'error') {
            this.playing = false;
          }
        });
        p.fdSrc = { fd: fd, offset: 0, length: size };
      }).catch((e: Error) => {
        this.status = '无法创建播放器：' + (e.message ?? '');
        hilog.error(0x0000, TAG, 'createAVPlayer failed: %{public}s', e.message);
      });
    } catch (e) {
      this.status = '打开文件失败：' + (e instanceof Error ? e.message : String(e));
    }
  }

  private closeAudio(): void {
    const p: media.AVPlayer | null = this.player;
    this.player = null;
    if (p !== null) {
      try {
        // release() 返回 Promise：同步异常由 catch 兜，异步失败也要吃掉，否则会被当成未处理拒绝
        p.release().catch((): void => {
        });
      } catch (e) {
        // 已释放/未就绪：忽略
      }
    }
    const f: fs.File | null = this.audioFile;
    this.audioFile = null;
    if (f !== null) {
      try {
        fs.closeSync(f);
      } catch (e) {
        // 已关闭：忽略
      }
    }
    this.playing = false;
  }

  /**
   * 播放/暂停（音频与视频共用出口）。
   *
   * 两条栈完全不同，必须分开：
   * · 音频 ⇒ `AVPlayer.pause()/play()`（`@ohos.multimedia.media.d.ts`）；
   * · 视频 ⇒ `VideoController.pause()/start()`（`video.d.ts:498/488`）。
   * ⚠️ 视频的 `VideoController` 没有 `play()`，恢复播放是 `start()`（真机 SDK 方法表实测）。
   */
  private togglePlayPause(): void {
    // 用户操作 ⇒ 重置隐藏计时（用户反馈「有操作也会两秒后强行隐藏」）
    this.scheduleHideUi();
    if (this.kind === MediaKind.VIDEO) {
      Haptics.tap();
      try {
        if (this.vPlaying) {
          this.videoController.pause();
        } else {
          this.videoController.start();
        }
      } catch (e) {
        hilog.warn(0x0000, TAG, 'video play/pause failed');
      }
      // 状态由 `onStart`/`onPause` 回调更新（不在这里乐观改，避免与实际不同步）
      return;
    }
    this.togglePlay();
  }

  private togglePlay(): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    Haptics.tap();
    if (this.playing) {
      p.pause().then(() => {
        this.playing = false;
      }).catch((e: Error) => {
        this.status = '暂停失败：' + (e.message ?? '');
      });
    } else {
      p.play().then(() => {
        this.playing = true;
        this.status = '';
      }).catch((e: Error) => {
        this.status = '播放失败：' + (e.message ?? '');
      });
    }
  }

  /** 音频跳转（`seek(timeMs)`，AVPlayer 版 `:2350`，同步 void） */
  private seekAudio(ms: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    const target: number = Math.max(0, Math.min(ms, this.durMs > 0 ? this.durMs : ms));
    this.posMs = target;
    try {
      p.seek(target);
    } catch (e) {
      hilog.warn(0x0000, TAG, 'seek failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /**
   * 音频倍速：`setPlaybackRate(rate)`（`:3134`，同步 void，范围 [0.125, 8.0]）。
   *
   * ⚠️ 三条 API 的关系必须分清（都叫"倍速"，但不是一回事）：
   *   · `setPlaybackRate(rate: number)` ← **本方法用这个**，任意小数，API 20+
   *   · `setSpeed(speed: PlaybackSpeed)` ← 只吃枚举，API 9+
   *   · `setSpeed(speed: number): Promise<number>` ← **已废弃的 VideoPlayer**，不是 AVPlayer
   * 用错了要么编译不过（类型不符），要么调的是别的类的方法。
   */
  private applyAudioRate(p: media.AVPlayer, rate: number): void {
    try {
      p.setPlaybackRate(rate);
    } catch (e) {
      hilog.warn(0x0000, TAG, 'setPlaybackRate(%{public}s) failed: %{public}s', rate.toFixed(2),
        e instanceof Error ? e.message : String(e));
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // 倍速（音频走 setSpeed / 视频走重建）
  // ════════════════════════════════════════════════════════════════════════

  /**
   * 切换倍速。
   *
   * 两条完全不同的路径（这是本文件最容易改错的地方）：
   * · **音频**：`AVPlayer.setPlaybackRate(n)` 直接生效，无需重建；
   * · **视频**：`currentProgressRate` 是构造参数 ⇒ 必须重建 `Video` 节点。
   *   ⚠️ 重建靠 `videoGen++`（`ForEach` 的 key 变化），**不是** `.id()`（见该字段注释）；
   *   同时 `videoController` 也要换新（旧的控制已销毁的播放器）。
   *
   * ⚠️ 重建会丢掉当前播放位置 ⇒ 重建后从 `vPosSec` 续播（`onPrepared` 里 seek 回去）。
   */
  private applyRate(next: number): void {
    if (next === this.rate) {
      return;
    }
    // 用户操作 ⇒ 重置隐藏计时
    this.scheduleHideUi();
    Haptics.tap();
    this.rate = next;
    if (this.kind === MediaKind.AUDIO) {
      const p: media.AVPlayer | null = this.player;
      if (p !== null) {
        this.applyAudioRate(p, next);
      }
      return;
    }
    if (this.kind === MediaKind.VIDEO) {
      // 记下当前位置（`onUpdate` 一直在写 `vPosSec`），重建后 seek 回去
      this.videoController = new VideoController();
      this.videoGen++;
      // ⚠️ hilog **没有 `f` 格式符**（`@ohos.hilog.d.ts:34-37` 只列 `d/i`、`s`、`o/O`）：
      //   写 `%{public}f` 会原样打出 `}f`（真机实测 `rate=}f gen=2 pos=}f`）。
      //   小数一律转成 string 再走 `%{public}s`。
      hilog.info(0x0000, TAG, 'video rebuilt for rate=%{public}s gen=%{public}d pos=%{public}s',
        next.toFixed(2), this.videoGen, this.vPosSec.toFixed(2));
    }
  }

  // ════════════════════════════════════════════════════════════════════════
  // UI
  // ════════════════════════════════════════════════════════════════════════

  /**
   * 顶栏：标题 + 关闭。
   *
   * ⚠️ 用户明确要求「不要直接压到状态栏」⇒ 外层 `Column` 已经用 `topInset` 让位，
   *   这里只负责内容，**不要再加 top 内边距去凑**（会双重让位）。
   */
  @Builder
  header() {
    Row({ space: 8 }) {
      Text(mediaKindName(this.kind) + ' · ' + this.label)
        .fontSize(15)
        .fontWeight(600)
        .fontColor('#FFFFFF')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      // 关闭：用户要求「好碰到」⇒ 加大点击区（44vp 是工程既有最小可点尺寸口径）
      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(18)
          .fontColor(['#FFFFFF'])
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .borderRadius(22)
      .backgroundColor('#33FFFFFF')
      .onClick(() => {
        Haptics.tap();
        this.onClose();
      })
    }
    .width('100%')
    .padding({ left: 16, right: 8, top: 8, bottom: 8 })
  }

  /**
   * 倍速档位条（音频/视频共用）。
   *
   * ⚠️ **这里不设 `width('100%')`**（2026-11-26 真机修）：
   *   视频控制条把「倍速条 + 全屏按钮」放在同一个 `Row` 里，倍速条一旦写死 100%，
   *   全屏按钮就被挤到屏幕外 —— 真机布局 dump 里**根本找不到那个 Row**
   *   （只剩关闭按钮 `Row [2683,18,2782,117]`），点了也没反应。
   *   ⇒ 宽度交给调用方：音频用满宽，视频用 `layoutWeight(1)` 与全屏按钮分。
   */
  @Builder
  rateBar() {
    Row({ space: 6 }) {
      ForEach(RATE_LIST, (r: number) => {
        Text(r === 1.0 ? '1x' : ('' + r).replace('.0', '') + 'x')
          .fontSize(12)
          .fontColor(this.rate === r ? '#FFFFFF' : '#AAAAAA')
          .backgroundColor(this.rate === r ? '#2E7D32' : '#33FFFFFF')
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .borderRadius(12)
          .onClick(() => {
            this.applyRate(r);
          })
      }, (r: number) => 'rate' + r)
    }
    .justifyContent(FlexAlign.Center)
    .padding({ top: 4, bottom: 4 })
  }

  /** 音频控制区：进度条 + 时间 + 播放键 + 倍速 */
  @Builder
  audioControls() {
    Column({ space: 10 }) {
      // 进度条：拖动时用 seekValue，松手才 seek（与工程既有滑条同一口径）
      Row({ space: 10 }) {
        Text(fmtTime(this.seeking ? this.seekValue : this.posMs))
          .fontSize(11)
          .fontColor('#CCCCCC')
          .width(52)
        Slider({
          value: this.seeking ? this.seekValue : this.posMs,
          min: 0,
          max: this.durMs > 0 ? this.durMs : 1,
          step: 1,
          style: SliderStyle.InSet
        })
          .layoutWeight(1)
          .blockColor('#FFFFFF')
          .trackColor('#44FFFFFF')
          .selectedColor('#2E7D32')
          .onChange((v: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.seeking = true;
              this.seekValue = v;
            } else {
              // End / Click：落 seek
              this.seeking = false;
              this.seekAudio(v);
            }
          })
        Text(fmtTime(this.durMs))
          .fontSize(11)
          .fontColor('#CCCCCC')
          .width(52)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      Row({ space: 28 }) {
        // 后退 15s
        this.skipBtn(-15000, $r('sys.symbol.gobackward_15'))
        // 播放/暂停（复用同一个 Builder，避免音频/视频两套样式分叉）
        this.playPauseBtn(56)
        // 前进 15s
        this.skipBtn(15000, $r('sys.symbol.goforward_15'))
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)

      // 音频面板：倍速条独占一行、居中（`rateBar` 本身不带宽度，这里给满宽容器）
      Row() {
        this.rateBar()
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
  }

  /**
   * 当前是否在播放（音频/视频**统一出口**）。
   *
   * ⚠️ 2026-11-26 用户反馈「视频点暂停之后按钮不会变样」——
   *   根因就是这里原来写的是 `this.playing`（**只在音频分支维护**），
   *   视频走 `this.vPlaying` ⇒ 图标永远停在"播放"，看起来像没反应。
   *   ⇒ 任何"读播放状态"的地方都必须走本方法，不要再直接读某一个字段。
   */
  private isPlaying(): boolean {
    return this.kind === MediaKind.VIDEO ? this.vPlaying : this.playing;
  }

  /**
   * 播放/暂停按钮（音频与视频共用）。
   *
   * 用户原话：「视频播放器的暂停和开始好奇怪，点击之后按钮不会变样，
   *   事实是音频播放器有现成的按钮和甚至还有 ±15 秒的按钮，你一并复刻过来」。
   *
   * @param size 直径（vp）。音频与视频都用 56（压在画面上要够大才好点）
   */
  @Builder
  playPauseBtn(size: number, unusedForVideo?: boolean) {
    Row() {
      // ⚠️ 必须走 `isPlaying()`：视频的状态在 `vPlaying`，直接读 `playing` 不会变
      SymbolGlyph(this.isPlaying() ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
        .fontSize(size / 2)
        .fontColor(['#FFFFFF'])
    }
    .width(size)
    .height(size)
    .justifyContent(FlexAlign.Center)
    .borderRadius(size / 2)
    .backgroundColor('#2E7D32')
    .onClick(() => {
      this.togglePlayPause();
    })
  }

  /**
   * 快进/快退按钮（音频/视频共用）。
   *
   * ⚠️ 音频走 `AVPlayer.seek(ms)`，视频走 `VideoController.setCurrentTime(秒)`
   *   —— 单位不同（音频毫秒 / 视频秒），必须按 kind 分流，不能共用一条。
   *
   * @param forVideo 视频侧传 true（仅用于日志可读性，真正的分流看 `this.kind`）
   */
  @Builder
  skipBtn(deltaMs: number, icon: Resource, forVideo?: boolean) {
    Row() {
      SymbolGlyph(icon)
        .fontSize(22)
        .fontColor(['#DDDDDD'])
    }
    .width(44)
    .height(44)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      Haptics.tap();
      // 任何操作都算"用户在动"⇒ 重新计时，别在 2 秒后冷不丁把 UI 收走
      this.scheduleHideUi();
      if (this.kind === MediaKind.VIDEO) {
        // 视频：`setCurrentTime(value, seekMode)` —— **必须传 `Accurate`**。
        //
        // ⚠️ 用户反馈「点击 +-15 不够精准，不像是 mp3 那么精准」，根因在这里：
        //   不传模式的 `setCurrentTime(value)` 默认吸附到**关键帧**（keyframe），
        //   而视频关键帧间隔动辄几秒 ⇒ 每次跳 +15 秒实际只跳到"最近的关键帧"，
        //   误差随关键帧密度浮动，所以感觉不准。
        //   SDK 原文（`video.d.ts:60-68`，@since 8）：
        //     `Accurate` —— "Seek to a specific frame, regardless of whether the frame
        //     is a keyframe."
        //   ⇒ 用 `Accurate` 才能跳到**精确帧**，与音频 `AVPlayer.seek(ms)` 的观感一致。
        //   ⚠️ 代价：实测每次 0.32~1.40s（`media-live2.log` 的 `AVCODEC_JANK_FAULT`）。
        //      用户已拍板接受（「点 ±15 用精准」）——因为 ±15 是低频离散操作，
        //      卡一下换"跳得准"是值得的；**拖动**才需要丝滑，那边用 ClosestKeyframe。
        const raw: number = (this.vSeeking ? this.vSeekValue : this.vPosSec) + deltaMs / 1000;
        const dur: number = this.vDurSec > 0 ? this.vDurSec : 0;
        let next: number = raw < 0 ? 0 : raw;
        if (dur > 0 && next > dur) {
          next = dur;
        }
        try {
          this.videoController.setCurrentTime(next, SeekMode.Accurate);
          // 抑制窗：`Accurate` 落位要 0.3~1.4s，期间 `onUpdate` 会回报旧时间
          // ⇒ 进度条先弹回再跳过去。忽略这段时间的回调，观感才"一次到位"。
          this.vSeekSettleUntil = Date.now() + ReaderMediaViewer.V_SEEK_SETTLE_MS;
          // ⚠️ **不要**在这里乐观写 `vPosSec`：`onUpdate` 才是唯一真源，
          //   抢写会让"点一次跳两下"（先写目标值、再被真实时间覆盖）。
        } catch (e) {
          hilog.warn(0x0000, TAG, 'video skip failed');
        }
        return;
      }
      this.seekAudio(this.posMs + deltaMs);
    })
  }

  /** 视频控制区：进度条 + 时间 + 倍速 + 全屏 */
  @Builder
  videoControls() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Text(fmtSec(this.vSeeking ? this.vSeekValue : this.vPosSec))
          .fontSize(11)
          .fontColor('#CCCCCC')
          .width(48)
        Slider({
          value: this.vSeeking ? this.vSeekValue : this.vPosSec,
          min: 0,
          max: this.vDurSec > 0 ? this.vDurSec : 1,
          step: 0.1,
          style: SliderStyle.InSet
        })
          .layoutWeight(1)
          .blockColor('#FFFFFF')
          .trackColor('#44FFFFFF')
          .selectedColor('#2E7D32')
          .onChange((v: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.vSeeking = true;
              this.vSeekValue = v;
            } else {
              this.vSeeking = false;
              this.vPosSec = v;
              // 松手后进入落位抑制窗（防进度条弹回旧值，见 `vSeekSettleUntil`）
              this.vSeekSettleUntil = Date.now() + ReaderMediaViewer.V_SEEK_SETTLE_MS;
              // 拖动结束也算"用户在操作"⇒ 重置隐藏计时
              this.scheduleHideUi();
              try {
                // ── 拖动用**快速模式**（用户拍板：拖动要丝滑，±15 才要精准）──────
                // `setCurrentTime(value, seekMode)` 单位是**秒**（`video.d.ts:528`）。
                // ⚠️ 这里与 `skipBtn` 的 ±15 **故意不同**：
                //   · 拖动 = 高频、跟手优先 ⇒ `ClosestKeyframe`（吸附最近关键帧，
                //     只需就近定位，几乎瞬到位；`video.d.ts:49-58`「Seek to the nearest keyframe」）；
                //   · ±15  = 低频、精度优先 ⇒ `Accurate`（跳到任意帧，代价 0.3~1.4s）。
                //   实测依据（`media-live2.log`）：Accurate 每次触发
                //   `AVCODEC_JANK_FAULT DURATION:0.32~1.40s`，拖动时用它会一顿一顿。
                this.videoController.setCurrentTime(v, SeekMode.ClosestKeyframe);
              } catch (e) {
                hilog.warn(0x0000, TAG, 'video seek failed');
              }
            }
          })
        Text(fmtSec(this.vDurSec))
          .fontSize(11)
          .fontColor('#CCCCCC')
          .width(48)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      Row({ space: 10 }) {
        // 倍速条与全屏按钮**共享这一行**：倍速条 `layoutWeight(1)` 让出右侧 44vp 给全屏
        // （`rateBar` 自身不写宽度，见其注释 —— 2026-11-26 真机修"全屏按钮被挤出屏幕"）
        Row() {
          this.rateBar()
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)

        // ── 横竖屏切换（2026-11-26 用户要求，**取代原「全屏」按钮**）────────────
        // 用户原话：「视频播放组件的全屏按钮没有意义，点击之后似乎也没什么用，
        //   我建议改成横竖屏切换按钮」。
        // 为什么原来的全屏按钮确实没意义：`VideoController.requestFullscreen()` 是让
        //   **系统**接管视频层全屏（`video.d.ts:540`），它会盖掉我们这套自定义控制条，
        //   而且退出全屏后控制条状态与播放位置容易错位 —— 用户感知就是"点了没变化"。
        // 改为调用**阅读页同一个方向出口** `WindowAbility.setOrientationDirect()`
        //   （与 `ReaderPage3.toggleReaderOrientation()` 同一条链路，单一通路），
        //   整个阅读页（连同播放器）一起转，视觉上就是"视频横过来看"。
        Row() {
          SymbolGlyph($r('sys.symbol.rectangle_portrait_rotate'))
            .fontSize(18)
            .fontColor(['#DDDDDD'])
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          Haptics.tap();
          this.toggleLandscape();
        })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  /**
   * 视频画面横竖屏切换（**只转视频，不动窗口方向**）。
   *
   * 用户原话：「横屏按钮点击之后切换横屏，此时如果退出，整个软件都是横屏，这个不对，
   *   无论视频播放组件是横屏还是竖屏，返回书籍，书籍都不能被改，整个软件都不能被改」。
   * ⚠️ 上一版用的是 `WindowAbility.setOrientationDirect()` —— 那是**改整窗方向**，
   *   退出播放器（甚至退出阅读页）后系统窗口仍是横的，就是这个 bug。
   *   现在只对视频画面做 `rotate({ angle: 90 })`，窗口方向一次都不改 ⇒ 零残留。
   *
   * ⚠️ 旋转后需要**交换宽高**才能铺满：一个 16:9 的容器转 90° 后视觉上变成 9:16，
   *   不换宽高会看到画面被裁掉两边或留大黑边。这里用 `onAreaChange` 拿到的真实尺寸
   *   做交换，而不是写死数值（不同设备/窗口尺寸都对）。
   */
  private toggleLandscape(): void {
    this.vLandscape = !this.vLandscape;
  }

  build() {
    Column() {
      // ★ 顶部让位状态栏（用户要求「往下一点，别压状态栏」）
      //   `topInset` 由宿主传 `readerTopInset()`（见其 @Prop 注释：为什么不在这里自己读）。
      //
      // ⚠️⚠️ 2026-11-27 用户第 3 条反馈：「视频比例会变的原因也在于顶部栏，
      //   它会挤占视频空间，现在 UI 层是覆盖在视频上的半透明层是吧，顶部栏也应该如此」。
      //   ⇒ 除视频外（音频/动图），header 仍是 Column 的**领行节点**（占高度）；
      //     视频分支里 header **不在这里**，而是叠在视频之上（见下方视频 Stack）。
      //     这样视频的可用高度永远等于整块区域，UI 显隐不再改变画面比例。
      if (this.kind !== MediaKind.VIDEO && (this.uiVisible || this.kind === MediaKind.AUDIO)) {
        this.header()
      }

      if (this.kind === MediaKind.GIF) {
        // 动图：Image 直接播。官方：「动图的播放依赖于 Image 节点的可见性变化」
        Image(this.uri)
          .objectFit(ImageFit.Contain)
          .layoutWeight(1)
          .width('100%')
          .onError(() => {
            this.status = '动图加载失败';
          })
          // 点画面 = 切换控制条（自动隐藏后唯一的唤出入口）
          .onClick(() => {
            this.tapToggleUi();
          })
      } else if (this.kind === MediaKind.AUDIO) {
        Column() {
          SymbolGlyph($r('sys.symbol.speaker_wave_2'))
            .fontSize(72)
            .fontColor(['#2E7D32'])
          Text(this.label)
            .fontSize(15)
            .fontColor('#EEEEEE')
            .margin({ top: 12 })
          if (this.status.length > 0) {
            Text(this.status)
              .fontSize(12)
              .fontColor('#FF8A80')
              .margin({ top: 6 })
          }
          // 同页素材位置指示（用户要"感知本页有几个素材、现在是第几个"）
          if (this.totalInChapter > 1) {
            Text(this.indexInChapter + ' / ' + this.totalInChapter)
              .fontSize(12)
              .fontColor('#AAAAAA')
              .margin({ top: 10 })
          }
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)

        this.audioControls()
      } else {
        // ── 视频：画面与 UI **叠加**（用户要求 UI 不影响视频比例）───────────────
        // 用户原话：「UI 隐藏/出现会影响视频的比例，我建议是，UI 叠加在视频上，
        //   做透明，这样就会更自然，然后没操作后两秒隐藏 UI 足够了」。
        //
        // ⚠️⚠️ 2026-11-27 真机日志抓到的**反馈循环**（上一版没做到位）：
        //   `AceVideo: bounds change to RectT (0.00, 1066.00) - [1320.00 x 545.00]`
        //   `AceVideo: bounds change to RectT (0.00, 965.00)  - [1320.00 x 544.00]`
        //   y 在 965↔1066 之间每 ~2 秒跳一次（正好等于 UI 自动隐藏周期），画面只剩
        //   544px 高（屏 2848px 的 19%）—— 用户看到的就是「比例很差、居中一块」。
        //   机理：Stack 尺寸由**最大子节点**决定，而 video 的 width/height 又来自
        //   Stack 的 `onAreaChange` ⇒ 量尺寸→改尺寸→再量尺寸，循环不止。
        //   ⇒ 修法有两条硬要求，缺一不可：
        //     ① Stack **显式** `width/height('100%')`，尺寸只跟父容器，不看子节点；
        //     ② 横竖屏都用 `position` 绝对定位，让 video **脱离布局流**，
        //        它的尺寸再怎么变都不会反过来影响 Stack。
        Stack({ alignContent: Alignment.Center }) {
          // 底层：视频画面（横屏时只旋转它自己）
          // `currentProgressRate` 是构造参数 ⇒ 倍速变化必须重建节点：
          //   用 ForEach + key 含 videoGen 才能真重建；`.id()` 不行（真机实测节点号不变）。
          ForEach([this.videoGen], (gen: number) => {
            Video({
              src: this.uri,
              controller: this.videoController,
              currentProgressRate: this.rate
            })
              .autoPlay(true)
              .controls(false) // 关掉系统控制条，用我们自己的（用户嫌系统组件 low）
              // Contain = 按视频自身比例"一边拉满、另一边不溢出"（用户要的全屏比例）
              .objectFit(ImageFit.Contain)
              // 竖屏：绝对定位铺满父容器（脱离布局流，杜绝反馈循环）
              // 横屏：转 90°，此时**必须按交换后的宽高**给盒子，否则转完只剩中间一小块
              //   （一个 W×H 的盒子转 90° 后视觉是 H×W，仍按 W×H 给就装不下）。
              //   交换尺寸取 `videoBoxW/H`（只读实测、不回写，见字段注释）。
              .position(this.vLandscape
                ? { x: (this.videoBoxW - this.videoBoxH) / 2, y: (this.videoBoxH - this.videoBoxW) / 2 }
                : { x: 0, y: 0 })
              .width(this.vLandscape ? this.videoBoxH : '100%')
              .height(this.vLandscape ? this.videoBoxW : '100%')
              // 横屏：只旋转视频画面本身，**不改窗口方向**（见 `vLandscape` 注释）
              .rotate({ angle: this.vLandscape ? 90 : 0 })
              .onPrepared((info: PreparedInfo) => {
                // duration 单位：秒（`video.d.ts:229`）
                this.vDurSec = info.duration > 0 ? info.duration : 0;
                this.status = '';
                try {
                  this.videoController.start();
                } catch (e) {
                  // autoPlay 已兜底
                }
                // 倍速重建后从原位置续播（见 `applyRate`）
                if (this.vPosSec > 0.5) {
                  try {
                    this.videoController.setCurrentTime(this.vPosSec);
                  } catch (e) {
                    // 忽略：续播失败最多从头开始
                  }
                }
              })
              .onUpdate((info: PlaybackInfo) => {
                // time 单位：秒（`video.d.ts:258`）
                // ⚠️ 拖动中（vSeeking）不跟随：否则 thumb 被回调拽回去。
                // ⚠️ 松手后的**短暂抑制窗**：seek 是异步的，松手瞬间解码器还在旧位置，
                //   此时若立刻按 onUpdate 写 `vPosSec`，进度条会先弹回旧值再跳到新值
                //   —— 观感就是"拖完又回去了"。`vSeekSettleMs` 内忽略回调，
                //   等解码器真正落到目标位置再恢复跟随。
                if (!this.vSeeking && Date.now() >= this.vSeekSettleUntil) {
                  this.vPosSec = info.time;
                }
              })
              .onStart(() => {
                this.status = '';
                this.vPlaying = true;
                // 重新播放 ⇒ 按"刚开播"重新计时收控制条
                this.scheduleHideUi();
              })
              .onPause(() => {
                this.vPlaying = false;
                // 暂停时把控制条留着（暂停就是要操作）
                this.uiVisible = true;
                this.cancelHideUi();
              })
              .onFinish(() => {
                this.vPlaying = false;
                this.uiVisible = true;
                this.cancelHideUi();
              })
              .onError(() => {
                this.status = '视频播放失败（格式或解码不支持）';
                // 出错时控制条必须留着（否则用户看不到错误提示）
                this.uiVisible = true;
                this.cancelHideUi();
              })
              // 点画面 = 切换控制条（自动隐藏后唯一的唤出入口）
              .onClick(() => {
                this.tapToggleUi();
              })
              // 只是给每次重建一个可辨识的标识（重建靠 ForEach key，不靠 .id()）
              .id('mediaVideo' + gen)
          }, (gen: number) => 'mediaVideo' + gen)

          // 上层：控制层（叠加，不占布局；`uiVisible=false` 时整层拿掉）
          if (this.uiVisible) {
            Column() {
              // ★ 顶部栏也叠在这里（用户第 3 条：「顶部栏会挤占视频空间，应该也覆盖」）。
              //   它原来是 Column 的领行节点、占真实高度 ⇒ 隐藏时视频变高、比例跳。
              //   放进叠加层后**不参与布局**，视频尺寸恒定。
              this.header()
              if (this.status.length > 0) {
                Text(this.status)
                  .fontSize(12)
                  .fontColor('#FF8A80')
                  .padding(8)
              }
              Blank()
              // 播放/暂停 + ±15 秒（用户要求「把音频那套复刻过来」）
              // ⚠️ 与音频那边**同一套 Builder**，不要各写一份（单一通路）；
              //   图标由 `playPauseBtn` 内部的 `this.isPlaying()` 决定，视频也能正确切换。
              Row({ space: 28 }) {
                this.skipBtn(-15000, $r('sys.symbol.gobackward_15'), true)
                this.playPauseBtn(56, true)
                this.skipBtn(15000, $r('sys.symbol.goforward_15'), true)
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .margin({ bottom: 8 })

              this.videoControls()
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.SpaceBetween)
            // 半透明底：压在视频画面上必须保证按钮可见（用户要求"做透明"）
            .backgroundColor('#33000000')
            .hitTestBehavior(HitTestMode.Transparent)
            // ★★ 控制层**任何**触摸都算"用户在操作" ⇒ 重置隐藏计时 ★★
            // 用户反馈：「应该是无操作两秒后自动隐藏 UI，现在就算是有操作，
            //   两秒后还是会强行隐藏 UI，这就不舒服」。
            // 上一版只在"播放/暂停、拖进度、点倍速、点±15"这几个具体按钮里重置，
            //   而**按住进度条拖动、在空白处摩擦、点击未命中的区域**都不会重置 ⇒
            //   用户正在操作时控制条照样按时消失。
            //   这里用根节点 `onTouch` 兜住整层：只要手指还在这一层上（Down/Move/Up）
            //   就重新计时，彻底覆盖所有控件，无需逐个补（单一通路）。
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Down || event.type === TouchType.Move) {
                this.scheduleHideUi();
              }
            })
          }
        }
        .width('100%')
        .layoutWeight(1)
        // 只记录**一次**容器尺寸，供横屏做宽高交换；条件写入避免无意义状态更新。
        // ⚠️ 这个值**不参与 Video 的布局**（Video 用百分比 + position），
        //    所以不会像上一版那样形成"测量↔尺寸"反馈循环。
        .onAreaChange((_old: Area, now: Area) => {
          const w: number = now.width as number;
          const h: number = now.height as number;
          if (w > 0 && h > 0 && (Math.abs(w - this.videoBoxW) > 0.5
            || Math.abs(h - this.videoBoxH) > 0.5)) {
            this.videoBoxW = w;
            this.videoBoxH = h;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    // 顶部：让开状态栏（沉浸态下 `topInset` 是冻结的实测值 ≈38.81vp，见宿主 `readerTopInset`）
    // 底部：让开导航条/手势条，避免控制条被压住
    .padding({ top: this.topInset, bottom: 12 })
    .backgroundColor('#111111')
    // ── 左右滑切换同页素材（2026-11-26 用户要求）─────────────────────────────
    // 用户原话：「左右滑动可以在同页素材切换…点击第二个，左滑切第三个、右滑切第一个」。
    // ⚠️ 这个手势能被收到的前提是**一镜到底的右滑返回已被关掉**：
    //   那是 `CardLongTakeDelegate.ExitGestureStyle()` 的 `PanGesture(direction: Right)`，
    //   不关它就会在 `onActionStart` 里直接 `options?.pop()` 把整本书退掉，
    //   本手势根本收不到事件（详见该文件 `mediaViewerOpen` 字段注释）。
    //   两处必须配套：宿主 `openMedia()` 置 `MEDIA_VIEWER_OPEN=true`。
    .gesture(
      PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 40 })
        .onActionEnd((event: GestureEvent) => {
          // 单素材章：不做切换，也不消费手势（避免"划了没反应"的困惑）
          if (this.totalInChapter <= 1) {
            return;
          }
          const dx: number = event.offsetX;
          // 阈值 40vp：低于它视为误触（与 PanGesture distance 同一口径）
          if (Math.abs(dx) < 40) {
            return;
          }
          // 右滑（dx > 0）= 上一个；左滑（dx < 0）= 下一个（与用户举例方向一致）
          const delta: number = dx > 0 ? -1 : 1;
          Haptics.tap();
          hilog.info(0x0000, TAG, 'switch media: delta=%{public}d dx=%{public}s',
            delta, dx.toFixed(1));
          this.onSwitch(delta);
        })
    )
  }
}
