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
 * · 视频全屏：`VideoController.requestFullscreen(true)` / `exitFullscreen()`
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
  /** 关闭：回到媒体列表（用户要求「关闭后返回到之前那个资源列表」） */
  onClose: () => void = () => {
  };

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
  /** 视频是否已全屏（控制条文案切换） */
  @State vFullscreen: boolean = false;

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
  }

  aboutToDisappear(): void {
    this.closeAudio();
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
        // 播放/暂停
        Row() {
          SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
            .fontSize(28)
            .fontColor(['#FFFFFF'])
        }
        .width(56)
        .height(56)
        .justifyContent(FlexAlign.Center)
        .borderRadius(28)
        .backgroundColor('#2E7D32')
        .onClick(() => {
          this.togglePlay();
        })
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

  /** 快进/快退按钮（避免两个 Row 重复写样式） */
  @Builder
  skipBtn(deltaMs: number, icon: Resource) {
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
              try {
                // `setCurrentTime(value)` 单位是**秒**（`video.d.ts:528`）
                this.videoController.setCurrentTime(v);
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

        // 全屏：`requestFullscreen(true)` / `exitFullscreen()`（`video.d.ts:540/550`）
        Row() {
          SymbolGlyph(this.vFullscreen ? $r('sys.symbol.arrow_down_right_and_arrow_up_left')
            : $r('sys.symbol.arrow_up_left_and_arrow_down_right'))
            .fontSize(18)
            .fontColor(['#DDDDDD'])
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          Haptics.tap();
          try {
            if (this.vFullscreen) {
              this.videoController.exitFullscreen();
              this.vFullscreen = false;
            } else {
              this.videoController.requestFullscreen(true);
              this.vFullscreen = true;
            }
          } catch (e) {
            hilog.warn(0x0000, TAG, 'fullscreen toggle failed');
          }
        })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  build() {
    Column() {
      // ★ 顶部让位状态栏（用户要求「往下一点，别压状态栏」）
      //   `topInset` 由宿主传 `readerTopInset()`（见其 @Prop 注释：为什么不在这里自己读）。
      //   ⚠️ 2026-11-26 真机修：这个 @Prop 原来**只声明没用**（build 里一个 `this.topInset`
      //     都没有），标题行照样压在状态栏上 —— 写注释不等于写了代码。
      this.header()

      if (this.kind === MediaKind.GIF) {
        // 动图：Image 直接播。官方：「动图的播放依赖于 Image 节点的可见性变化」
        Image(this.uri)
          .objectFit(ImageFit.Contain)
          .layoutWeight(1)
          .width('100%')
          .onError(() => {
            this.status = '动图加载失败';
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
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)

        this.audioControls()
      } else {
        // 视频：`currentProgressRate` 是构造参数 ⇒ 倍速变化必须**重建节点**。
        // ⚠️ 用 `ForEach` + key 含 `videoGen` 才能真重建；`.id()` 不行（实测节点号不变）。
        //   key 一变 ⇒ ArkUI 销毁旧 Video、建新 Video ⇒ 新构造参数（新倍速）才生效。
        ForEach([this.videoGen], (gen: number) => {
          Video({
            src: this.uri,
            controller: this.videoController,
            currentProgressRate: this.rate
          })
            .autoPlay(true)
            .controls(false) // 关掉系统控制条，用我们自己的（用户嫌系统组件 low）
            .objectFit(ImageFit.Contain)
            .layoutWeight(1)
            .width('100%')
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
              if (!this.vSeeking) {
                this.vPosSec = info.time;
              }
            })
            .onStart(() => {
              this.status = '';
            })
            .onError(() => {
              this.status = '视频播放失败（格式或解码不支持）';
            })
            // 只是给每次重建一个可辨识的标识（重建靠 ForEach key，不靠 .id()）
            .id('mediaVideo' + gen)
        }, (gen: number) => 'mediaVideo' + gen)

        if (this.status.length > 0) {
          Text(this.status)
            .fontSize(12)
            .fontColor('#FF8A80')
            .padding(8)
        }
        this.videoControls()
      }
    }
    .width('100%')
    .height('100%')
    // 顶部：让开状态栏（沉浸态下 `topInset` 是冻结的实测值 ≈38.81vp，见宿主 `readerTopInset`）
    // 底部：让开导航条/手势条，避免控制条被压住
    .padding({ top: this.topInset, bottom: 12 })
    .backgroundColor('#111111')
  }
}
