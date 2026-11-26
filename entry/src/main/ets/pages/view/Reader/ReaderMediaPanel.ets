/**
 * 媒体面板（v2，2026-11-26）：只负责"本章媒体列表"。
 *
 * ── 定位（为什么是"外挂"而不是"内嵌"）
 * ReaderKit 的渲染引擎只画文字和图片：`<audio>/<video>` 在解析阶段就被丢弃、动图只画首帧，
 * 且它**没有任何元素坐标 / 链接点击回调**（`ReaderComponentController` 只有 `pageShow` 与
 * `resourceRequest`，SDK 原文见 `MediaIndex` 头注释）。所以"在原文位置放可点播放器"做不到；
 * 走的是**页外旁挂**：常驻图标/工具栏入口 → 本面板（本章列表）→ 全屏播放器。
 *
 * ⚠️ 播放器已拆到 `ReaderMediaViewer.ets`（2026-11-26）：v1 把面板和播放器挤在一个文件里，
 *   播放器只有 90 行、顶部压状态栏、音频无进度条、视频只有裸 `controls(true)`。
 *   用户四条反馈后重做，播放器单开文件。**本文件不要再放播放器代码。**
 */
import { MediaKind, MediaItem, ChapterMedia } from '../../../common/media/MediaIndex';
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
 * 本章媒体面板：列出当前章所有动图/音频/视频。
 *
 * 交互：点任意条目 ⇒ 回调 `onPlay(item)`（由宿主取字节并打开播放器）。
 * 回退：宿主不渲染本组件即完全消失（`ReaderPage3.showMediaPanel`）。
 */
@Component
export struct ReaderMediaPanel {
  /** 媒体索引（v2 只放**当前章**，见 `ReaderPage3.scanChapterMedia`） */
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
        Text('本章媒体')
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
        Text('本章没有动图、音频或视频')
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
