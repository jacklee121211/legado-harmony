/**
 * 实时位置预览层（2026-11-15 用户拍板；首版挂在面板 Scroll 内两个结构性缺陷，
 * 同日重构为**独立组件 + AppStorage 总线**）：
 *
 * ① **全屏挂载**：由主题页根（MyThemeConfig）overlay 挂载 —— 覆盖含页签头部的
 *    整个页面，与真实阅读器的全屏视野一致（首版挂在面板 Scroll 内只盖内容区）。
 * ② **拖动必刷新**：@StorageLink 是框架可追踪的状态变量 —— 面板拖滑条写总线键，
 *    本组件 build 重跑、矩形重算（首版状态藏在面板 @Builder 里，方法间接读
 *    @State 框架追踪不到 ⇒ 元素不动，与 MyThemeConfig modeSel 教训同款）。
 *
 * ── 总线键（面板写 / 本组件读）──────────────────────────────────────────────
 *   SKIN_LP_VISIBLE / SKIN_LP_KEY / SKIN_LP_X / SKIN_LP_Y
 *   面板 livePreviewDrag()：Begin/During 写 key/x/y + visible=true；End 后由面板
 *   的 700ms 定时器把 visible 写 false。**拖动中不落盘**（抬手才写表）。
 *
 * ── 几何真源（与阅读页同源才能"真实落点"）──────────────────────────────────
 *   ReaderCalibMath 导出函数（scrollTopInsetVp/scrollBottomInsetVp/densityVp）
 *   + HL_DEF_WIDTH_RATIO + AppStorage 窗口尺寸(px) + topRect/bottomRect 高度。
 *   元素槽位走 SkinStore.selToSlot 同一条通路（颜色/图片与阅读页一致）。
 */
import { SkinAssetType, SkinElementKey, SkinSlot } from '../../../common/theme/SkinCore';
import MySetConstants from '../../../common/constants/MySetConstants';
import { SkinStore } from '../../../common/theme/SkinStore';
import { NightMode } from '../../../common/utils/NightMode';
import { densityVp, scrollTopInsetVp, scrollBottomInsetVp } from '../../../common/reader/ReaderCalibMath';
import { HL_DEF_WIDTH_RATIO } from '../../../common/reader/ReaderConst';

/** 总线键（面板写 / 本组件读；2026-11-15） */
export const SKIN_LP_VISIBLE: string = 'skinLpVisible';
export const SKIN_LP_KEY: string = 'skinLpKey';
export const SKIN_LP_X: string = 'skinLpX';
export const SKIN_LP_Y: string = 'skinLpY';

@Component
export struct SkinLivePreviewLayer {
  @StorageLink(SKIN_LP_VISIBLE) lpVisible: boolean = false
  @StorageLink(SKIN_LP_KEY) lpKey: string = ''
  @StorageLink(SKIN_LP_X) lpX: number = 0
  @StorageLink(SKIN_LP_Y) lpY: number = 0
  @StorageLink('windowWidth') winPx: number = 0
  @StorageLink('windowHeight') winHPx: number = 0
  @StorageLink('topRectHeight') topRectHeight: number = 0
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0
  /** 信息窗本体位置（0=顶部 / 1=底部；面板设置页同键，模拟层照它画行带） */
  @StorageProp(MySetConstants.SET_INFO_WIN_POS) infoWinPos: number = 0

  // ── 几何（vp）─────────────────────────────────────────────────────────────
  private lpW(): number {
    return this.winPx > 0 ? this.winPx / densityVp() : 0;
  }

  private lpH(): number {
    return this.winHPx > 0 ? this.winHPx / densityVp() : 0;
  }

  private lpTextLeft(): number {
    return this.lpW() * (1 - HL_DEF_WIDTH_RATIO) / 2;
  }

  private lpTextW(): number {
    return this.lpW() * HL_DEF_WIDTH_RATIO;
  }

  /** 信息窗行带 y（vp；按信息窗本体位置设置上/下态） */
  private lpInfoBandY(): number {
    return this.infoWinPos === 0
      ? this.topRectHeight + 12
      : this.lpH() - this.bottomRectHeight - 8 - 18;
  }

  /** 元素的实时竖向位置：被拖动元素用滑条实时值，其余用落盘值 */
  private elemY(key: string): number {
    return (this.lpKey === key) ? this.lpY
      : Math.max(-50, Math.min(50, Math.round(SkinStore.elemOffsetY(key))));
  }

  /** 跃显的横向位置百分比（被拖动时用实时值） */
  private leanXPct(): number {
    return (this.lpKey === SkinElementKey.INFOBAR_LEAN)
      ? this.lpX : SkinStore.elemPosX(SkinElementKey.INFOBAR_LEAN);
  }

  private lpSlot(key: string): SkinSlot | null {
    return SkinStore.selToSlot(SkinStore.elemSel(key), NightMode.isDarkSurface());
  }

  private lpHasImg(key: string): boolean {
    const slot: SkinSlot | null = this.lpSlot(key);
    if (slot === null || slot.type === SkinAssetType.CODE) {
      return false;
    }
    return (slot.resolvedPath ?? '').length > 0;
  }

  private lpColor(key: string): string {
    const slot: SkinSlot | null = this.lpSlot(key);
    if (slot === null || slot.type !== SkinAssetType.CODE) {
      return 'transparent';
    }
    return slot.color ?? 'transparent';
  }

  private lpImg(key: string): string | Resource {
    const slot: SkinSlot | null = this.lpSlot(key);
    if (slot === null) {
      return '';
    }
    const p: string = slot.resolvedPath ?? '';
    return p.startsWith('file://') ? p : $rawfile(p);
  }

  /** 单元素矩形（**绝对定位**到模拟页坐标；被拖动元素加高亮描边） */
  @Builder
  lpRect(key: string, x: number, y: number, w: number, h: number, isBorder: boolean) {
    if (isBorder) {
      Column()
        .width(w).height(h)
        .border({
          width: 2,
          color: this.lpKey === key ? '#007DFF' : 'rgba(127,127,127,0.8)',
          style: BorderStyle.Dashed
        })
        .borderRadius(6)
        .position({ x: x, y: y })
        .opacity(0.8)
    } else {
      Column() {
        if (this.lpHasImg(key)) {
          Image(this.lpImg(key))
            .width('100%').height('100%')
            .objectFit(ImageFit.Contain)
            .draggable(false)
        }
      }
      .width(w).height(h)
      .backgroundColor(this.lpColor(key))
      .border({
        width: this.lpKey === key ? 2 : 1,
        color: this.lpKey === key ? '#007DFF' : 'rgba(127,127,127,0.5)',
        style: this.lpKey === key ? BorderStyle.Solid : BorderStyle.Dashed
      })
      .borderRadius(6)
      .position({ x: x, y: y })
      .opacity(0.75)
    }
  }

  build() {
    if (this.lpVisible) {
      Stack() {
        // 半透明遮罩（压暗页面内容，模拟层浮起）
        Column()
          .width('100%').height('100%')
          .backgroundColor(NightMode.isDarkSurface() ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.35)')
        // 模拟阅读页画布（全尺寸）
        Stack() {
          // 上下留白带
          this.lpRect(SkinElementKey.BAND_TOP, 0, this.elemY(SkinElementKey.BAND_TOP),
            this.lpW(), scrollTopInsetVp(), false)
          this.lpRect(SkinElementKey.BAND_BOTTOM, 0,
            this.lpH() - scrollBottomInsetVp() + this.elemY(SkinElementKey.BAND_BOTTOM),
            this.lpW(), scrollBottomInsetVp(), false)
          // 阅读区框素材 + 正文·边框（同基准，线框/素材可对齐叠开）
          this.lpRect(SkinElementKey.TEXT_FRAME,
            this.lpTextLeft() - 16, scrollTopInsetVp() - 16 + this.elemY(SkinElementKey.TEXT_FRAME),
            this.lpTextW() + 32,
            Math.max(2, (this.lpH() - scrollBottomInsetVp()) - (scrollTopInsetVp() - 16))
              + this.elemY(SkinElementKey.TEXT_FRAME), false)
          this.lpRect(SkinElementKey.TEXT_BORDER,
            this.lpTextLeft() - 16, scrollTopInsetVp() - 16 + this.elemY(SkinElementKey.TEXT_BORDER),
            this.lpTextW() + 32,
            Math.max(2, (this.lpH() - scrollBottomInsetVp()) - (scrollTopInsetVp() - 16))
              + this.elemY(SkinElementKey.TEXT_BORDER), true)
          // 信息窗传统底板（按信息窗本体位置上/下态）+ 边框
          this.lpRect(SkinElementKey.INFOBAR_BG_TOP, this.lpTextLeft() - 16,
            this.lpInfoBandY() + this.elemY(SkinElementKey.INFOBAR_BG_TOP),
            this.lpTextW() + 32, 18, false)
          this.lpRect(SkinElementKey.INFOBAR_BORDER, this.lpTextLeft() - 16,
            this.lpInfoBandY() + this.elemY(SkinElementKey.INFOBAR_BORDER),
            this.lpTextW() + 32, 18, true)
          // 跃显（方形 48vp；横位实时；趴伏位置按面板设置）
          this.lpRect(SkinElementKey.INFOBAR_LEAN,
            this.lpTextLeft() - 16 + (this.lpTextW() + 32 - 48) * this.leanXPct() / 100,
            this.lpInfoBandY() - 48,
            48, 48, false)
        }
        .width('100%')
        .height('100%')
        // 提示条（层底）
        Column() {
          Text('松手后消失 · 元素位置以进阅读页为准')
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.85)')
        }
        .width('100%')
        .padding({ bottom: 24 })
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.End)
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
    }
  }
}
