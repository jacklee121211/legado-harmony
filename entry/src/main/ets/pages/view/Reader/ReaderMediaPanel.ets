/**
 * 媒体全览面板 + 播放器（v1 UI 层）。
 *
 * ── 定位（为什么是"外挂"而不是"内嵌"）
 * ReaderKit 的渲染引擎只画文字和图片：`<audio>/<video>` 在解析阶段就被丢弃、动图只画首帧，
 * 且它**没有任何元素坐标 / 链接点击回调**（`ReaderComponentController` 只有 `pageShow` 与
 * `resourceRequest`，SDK 原文见 `MediaIndex` 头注释）。所以"在原文位置放可点播放器"做不到；
 * v1 走的是**页外旁挂**：工具栏入口 → 本面板（按章全览）→ 全屏播放器。
 *
 * ── 播放能力的依据（均已取证）
 * · 动图：ArkUI `Image` 吃沙箱 URI，官方原文「Image组件播放GIF动图时，帧时长取自GIF文件中
 *   各帧的 delay time 字段」（documentId `…/ArkTS组件/图片与视频/Image/Image`）；
 * · 音频：`media.createAVPlayer()` + `AVPlayer.fdSrc`（`@ohos.multimedia.media.d.ts:86/5029`）；
 * · 视频：`Video(VideoOptions{ src, controller })`，`src` 支持沙箱 URI 且格式限 mp4/mkv/TS
 *   （`component/video.d.ts:324-356`）；
 * · 字节来源：`BookParserHandler.getResourceContent(spineIndex, filePath)`（`bookParser.d.ts:102`），
 *   已由 `MediaCache` 落成沙箱文件。
 */
import { MediaKind, MediaItem, ChapterMedia } from '../../../common/media/MediaIndex';
import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'MediaPanel';

/** 媒体类型 → 中文名（面板与播放器共用一处口径） */
export function mediaKindName(kind: number): string {
  if (kind === MediaKind.GIF) {
    return '动图';
  }
  if (kind === MediaKind.AUDIO) {
    return '音频';
  }
  return '视频';
}

/** 媒体类型 → sys.symbol 图标（符号名已核对 `sysResource.js` 真源） */
function mediaKindSymbol(kind: number): Resource {
  if (kind === MediaKind.GIF) {
    return $r('sys.symbol.movie');
  }
  if (kind === MediaKind.AUDIO) {
    return $r('sys.symbol.speaker_wave_2');
  }
  return $r('sys.symbol.play_circle');
}

/**
 * 媒体全览面板：按章分组列出本书所有动图/音频/视频。
 *
 * 交互：点任意条目 ⇒ 回调 `onPlay(item)`（由宿主取字节并打开播放器）。
 * 回退：宿主不渲染本组件即完全消失（`ReaderPage3.showMediaPanel`）。
 */
@Component
export struct ReaderMediaPanel {
  /** 按章分组的媒体索引（来自 `MediaIndex.build`） */
  @Prop chapters: ChapterMedia[] = [];
  /** 当前所在章（高亮用；-1 = 未知） */
  @Prop currentSpine: number = -1;
  onClose: () => void = () => {
  };
  onPlay: (item: MediaItem) => void = () => {
  };

  @Builder
  chapterHeader(cm: ChapterMedia) {
    Row({ space: 8 }) {
      Text(cm.title)
        .fontSize(15)
        .fontWeight(600)
        .fontColor(this.currentSpine === cm.spineIndex ? '#2E7D32' : '#222222')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('第 ' + (cm.spineIndex + 1) + ' 章')
        .fontSize(12)
        .fontColor('#999999')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 6 })
  }

  @Builder
  itemRow(it: MediaItem) {
    Row({ space: 12 }) {
      SymbolGlyph(mediaKindSymbol(it.kind))
        .fontSize(22)
        .fontColor(['#2E7D32'])
      Column({ space: 2 }) {
        Text(it.label)
          .fontSize(15)
          .fontColor('#222222')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(mediaKindName(it.kind) + (it.mediaType.length > 0 ? ' · ' + it.mediaType : ''))
          .fontSize(11)
          .fontColor('#999999')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('播放')
        .fontSize(13)
        .fontColor('#FFFFFF')
        .backgroundColor('#2E7D32')
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
        .borderRadius(14)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .onClick(() => {
      hilog.info(0x0000, TAG, 'play tapped: spine=%{public}d kind=%{public}d href=%{public}s',
        it.spineIndex, it.kind, it.href);
      this.onPlay(it);
    })
  }

  build() {
    Column() {
      // 标题栏
      Row() {
        Text('本书媒体')
          .fontSize(17)
          .fontWeight(600)
          .fontColor('#222222')
          .layoutWeight(1)
        Text('关闭')
          .fontSize(14)
          .fontColor('#666666')
          .padding({ left: 12, right: 4, top: 6, bottom: 6 })
          .onClick(() => {
            this.onClose();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 14, bottom: 6 })

      if (this.chapters.length === 0) {
        Text('这本书里没有动图、音频或视频')
          .fontSize(14)
          .fontColor('#888888')
          .padding(24)
      } else {
        List({ space: 0 }) {
          ForEach(this.chapters, (cm: ChapterMedia) => {
            ListItem() {
              Column() {
                this.chapterHeader(cm)
                ForEach(cm.items, (it: MediaItem) => {
                  this.itemRow(it)
                }, (it: MediaItem) => 'i' + it.spineIndex + '_' + it.kind + '_' + it.href)
              }
              .alignItems(HorizontalAlign.Start)
            }
          }, (cm: ChapterMedia) => 'c' + cm.spineIndex)
        }
        .layoutWeight(1)
        .width('100%')
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .constraintSize({ maxHeight: '70%' })
    .backgroundColor('#FFFFFF')
    .borderRadius({ topLeft: 16, topRight: 16 })
  }
}

/**
 * 全屏媒体播放器：按 `kind` 三选一（动图 = Image / 音频 = AVPlayer / 视频 = Video）。
 *
 * 资源生命周期：
 * · 音频：`aboutToAppear` 开文件 + createAVPlayer + `fdSrc`；`aboutToDisappear` release + 关 fd；
 * · 视频：`Video` 组件自管解码，`autoPlay(true)` + `onPrepared` 兜底 `controller.start()`；
 * · 动图：纯 `Image`，无额外资源。
 */
@Component
export struct ReaderMediaViewer {
  @Prop kind: number = 0;
  @Prop label: string = '';
  /** 沙箱 URI（`Image`/`Video` 用） */
  @Prop uri: string = '';
  /** 沙箱绝对路径（AVPlayer 的 fdSrc 用） */
  @Prop filePath: string = '';
  onClose: () => void = () => {
  };

  @State status: string = '';
  @State playing: boolean = false;
  private player: media.AVPlayer | null = null;
  private audioFile: fs.File | null = null;
  private videoController: VideoController = new VideoController();

  aboutToAppear(): void {
    if (this.kind === MediaKind.AUDIO) {
      this.openAudio();
    }
  }

  aboutToDisappear(): void {
    this.closeAudio();
  }

  /** 音频打开：fdSrc（本地文件最稳的一条路，官方字段见文件头） */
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
        p.on('stateChange', (state: media.AVPlayerState) => {
          hilog.info(0x0000, TAG, 'avplayer state=%{public}s', state);
          if (state === 'initialized') {
            p.prepare().catch((e: Error) => {
              this.status = '准备失败：' + (e.message ?? '');
            });
          } else if (state === 'prepared') {
            p.play().then(() => {
              this.playing = true;
              this.status = '正在播放';
            }).catch((e: Error) => {
              this.status = '播放失败：' + (e.message ?? '');
            });
          } else if (state === 'completed') {
            this.playing = false;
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
    if (this.playing) {
      p.pause().then(() => {
        this.playing = false;
        this.status = '已暂停';
      }).catch((e: Error) => {
        this.status = '暂停失败：' + (e.message ?? '');
      });
    } else {
      p.play().then(() => {
        this.playing = true;
        this.status = '正在播放';
      }).catch((e: Error) => {
        this.status = '播放失败：' + (e.message ?? '');
      });
    }
  }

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
      Text('关闭')
        .fontSize(14)
        .fontColor('#DDDDDD')
        .padding({ left: 12, right: 4, top: 6, bottom: 6 })
        .onClick(() => {
          this.onClose();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 12, bottom: 8 })
  }

  build() {
    Column() {
      this.header()

      if (this.kind === MediaKind.GIF) {
        // 动图：Image 直接播（沙箱 URI）。官方：「动图的播放依赖于 Image 节点的可见性变化」
        Image(this.uri)
          .objectFit(ImageFit.Contain)
          .layoutWeight(1)
          .width('100%')
          .onError(() => {
            this.status = '动图加载失败';
          })
        Text(this.status.length > 0 ? this.status : '动图播放中（首帧 → 循环）')
          .fontSize(12)
          .fontColor('#BBBBBB')
          .padding(10)
      } else if (this.kind === MediaKind.AUDIO) {
        Column({ space: 14 }) {
          Blank()
          SymbolGlyph($r('sys.symbol.speaker_wave_2'))
            .fontSize(64)
            .fontColor(['#2E7D32'])
          Text(this.label)
            .fontSize(15)
            .fontColor('#EEEEEE')
          Text(this.status.length > 0 ? this.status : '准备中…')
            .fontSize(12)
            .fontColor('#AAAAAA')
          Text(this.playing ? '暂停' : '播放')
            .fontSize(15)
            .fontColor('#FFFFFF')
            .backgroundColor('#2E7D32')
            .padding({ left: 26, right: 26, top: 9, bottom: 9 })
            .borderRadius(20)
            .onClick(() => {
              this.togglePlay();
            })
          Blank()
        }
        .layoutWeight(1)
        .width('100%')
      } else {
        // 视频：Video 组件（src 为沙箱 URI；格式限 mp4/mkv/TS）
        Video({ src: this.uri, controller: this.videoController })
          .autoPlay(true)
          .controls(true)
          .objectFit(ImageFit.Contain)
          .layoutWeight(1)
          .width('100%')
          .onPrepared(() => {
            this.status = '已就绪';
            try {
              this.videoController.start();
            } catch (e) {
              // autoPlay 已兜底
            }
          })
          .onStart(() => {
            this.status = '正在播放';
          })
          .onPause(() => {
            this.status = '已暂停';
          })
          .onError(() => {
            this.status = '视频播放失败（格式或解码不支持）';
          })
        Text(this.status.length > 0 ? this.status : '准备中…')
          .fontSize(12)
          .fontColor('#BBBBBB')
          .padding(10)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#111111')
  }
}
