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
import { NightMode, ShelfColors } from '../../../common/utils/NightMode';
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

  /** 元素的实时竖向位置：被拖动元素用滑条实时值，其余用落盘值。
   *  ⚠️ 调用点必须**内联三元**（build 语句直接读 this.lpKey/lpY）——方法间接读
   *  框架追踪不到（modeSel 教训），拖动中会不刷新（2026-11-16 真机实证）。 */
  private elemY(key: string): number {
    return Math.max(-50, Math.min(50, Math.round(SkinStore.elemOffsetY(key))));
  }

  /** 跃显的横向位置百分比（落盘值） */
  private leanXPctStored(): number {
    return SkinStore.elemPosX(SkinElementKey.INFOBAR_LEAN);
  }

  /** 单元素矩形（**子组件**实现——带参 @Builder 是按值快照，拖动中不刷新，用户真机实测） */
  @Builder
  lpRect(key: string, x: number, y: number, w: number, h: number, isBorder: boolean) {
    LiveRect({
      k: key, x: x, y: y, w: w, h: h, isBorder: isBorder,
      dragKey: this.lpKey
    })
  }

  build() {
    if (this.lpVisible) {
      Stack() {
        // ── 模拟阅读页（**不透明实底**，2026-11-16 用户口径：预览层不透明，选中的元素才半透明）──
        Stack() {
          // 页底（跟随深浅色的阅读页底色）
          Column()
            .width('100%').height('100%')
            .backgroundColor(ShelfColors.pageBg())
          // 模拟正文行（示意正文块的真实位置；浅灰横条，不参与元素语义）
          Column({ space: 14 }) {
            ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], (_: number) => {
              Row()
                .width('100%')
                .height(16)
                .borderRadius(4)
                .backgroundColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.14)' : 'rgba(0,0,0,0.12)')
            }, (_: number) => String(_))
          }
          .position({ x: this.lpTextLeft() + 8, y: scrollTopInsetVp() + 20 })
          .width(this.lpTextW() - 16)
          // 元素矩形（坐标**内联三元**：直接读 this.lpKey/lpY/lpX —— 依赖收集成立，
          // 拖动中逐帧刷新；方法间接读会被框架忽略，2026-11-16 真机实证）
          this.lpRect(SkinElementKey.BAND_TOP, 0,
            (this.lpKey === SkinElementKey.BAND_TOP) ? this.lpY : this.elemY(SkinElementKey.BAND_TOP),
            this.lpW(), scrollTopInsetVp(), false)
          this.lpRect(SkinElementKey.BAND_BOTTOM, 0,
            this.lpH() - scrollBottomInsetVp()
              + ((this.lpKey === SkinElementKey.BAND_BOTTOM) ? this.lpY
                : this.elemY(SkinElementKey.BAND_BOTTOM)),
            this.lpW(), scrollBottomInsetVp(), false)
          // 阅读区框素材 + 正文·边框（同基准，线框/素材可对齐叠开）
          this.lpRect(SkinElementKey.TEXT_FRAME,
            this.lpTextLeft() - 16,
            scrollTopInsetVp() - 16
              + ((this.lpKey === SkinElementKey.TEXT_FRAME) ? this.lpY
                : this.elemY(SkinElementKey.TEXT_FRAME)),
            this.lpTextW() + 32,
            Math.max(2, (this.lpH() - scrollBottomInsetVp()) - (scrollTopInsetVp() - 16))
              + ((this.lpKey === SkinElementKey.TEXT_FRAME) ? this.lpY
                : this.elemY(SkinElementKey.TEXT_FRAME)), false)
          this.lpRect(SkinElementKey.TEXT_BORDER,
            this.lpTextLeft() - 16,
            scrollTopInsetVp() - 16
              + ((this.lpKey === SkinElementKey.TEXT_BORDER) ? this.lpY
                : this.elemY(SkinElementKey.TEXT_BORDER)),
            this.lpTextW() + 32,
            Math.max(2, (this.lpH() - scrollBottomInsetVp()) - (scrollTopInsetVp() - 16))
              + ((this.lpKey === SkinElementKey.TEXT_BORDER) ? this.lpY
                : this.elemY(SkinElementKey.TEXT_BORDER)), true)
          // 信息窗传统底板（按信息窗本体位置上/下态）+ 边框
          this.lpRect(SkinElementKey.INFOBAR_BG_TOP, this.lpTextLeft() - 16,
            this.lpInfoBandY()
              + ((this.lpKey === SkinElementKey.INFOBAR_BG_TOP) ? this.lpY
                : this.elemY(SkinElementKey.INFOBAR_BG_TOP)),
            this.lpTextW() + 32, 18, false)
          this.lpRect(SkinElementKey.INFOBAR_BORDER, this.lpTextLeft() - 16,
            this.lpInfoBandY()
              + ((this.lpKey === SkinElementKey.INFOBAR_BORDER) ? this.lpY
                : this.elemY(SkinElementKey.INFOBAR_BORDER)),
            this.lpTextW() + 32, 18, true)
          // 跃显（方形 48vp；横位内联三元实时；趴伏位置按面板设置）
          this.lpRect(SkinElementKey.INFOBAR_LEAN,
            this.lpTextLeft() - 16 + (this.lpTextW() + 32 - 48)
              * ((this.lpKey === SkinElementKey.INFOBAR_LEAN) ? this.lpX
                : this.leanXPctStored()) / 100,
            this.lpInfoBandY() - 48,
            48, 48, false)
        }
        .width('100%')
        .height('100%')
        // 提示条（层底）
        Column() {
          Text('松手立即返回 · 元素位置以进阅读页为准')
            .fontSize(11)
            .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.6)' : 'rgba(0,0,0,0.45)')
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

/**
 * 预览层单元素矩形（**独立子组件**，2026-11-15 真机反馈"按住滑动位置是死的"后重构）：
 * 带参 @Builder 是**按值快照**（参数只在分支重建时求值 ⇒ 拖动中坐标死住）；
 * 子组件的 @Prop 每次父 build 重跑都会重新取值 ⇒ 拖动中逐帧刷新。
 * 皮肤槽位（颜色/图片）拖动期间不变，父组件每帧重传、子组件照常渲染。
 */
@Component
struct LiveRect {
  @Prop k: string = ''
  @Prop x: number = 0
  @Prop y: number = 0
  @Prop w: number = 0
  @Prop h: number = 0
  @Prop isBorder: boolean = false
  /** 当前被拖动的元素 key（父组件每次重传 ⇒ 高亮描边实时切换） */
  @Prop dragKey: string = ''
  /** 被拖动元素半透明（2026-11-16 用户口径：层不透明，**选中的**元素半透明） */
  private dragging(): boolean {
    return this.dragKey === this.k;
  }

  private slot(): SkinSlot | null {
    return SkinStore.selToSlot(SkinStore.elemSel(this.k), NightMode.isDarkSurface());
  }

  private hasImg(): boolean {
    const slot: SkinSlot | null = this.slot();
    if (slot === null || slot.type === SkinAssetType.CODE) {
      return false;
    }
    return (slot.resolvedPath ?? '').length > 0;
  }

  private fillColor(): string {
    const slot: SkinSlot | null = this.slot();
    if (slot === null || slot.type !== SkinAssetType.CODE) {
      return 'transparent';
    }
    return slot.color ?? 'transparent';
  }

  private img(): string | Resource {
    const slot: SkinSlot | null = this.slot();
    if (slot === null) {
      return '';
    }
    const p: string = slot.resolvedPath ?? '';
    return p.startsWith('file://') ? p : $rawfile(p);
  }

  build() {
    if (this.isBorder) {
      Column()
        .width(this.w).height(this.h)
        .border({
          width: 2,
          color: this.dragging() ? '#007DFF' : 'rgba(127,127,127,0.8)',
          style: BorderStyle.Dashed
        })
        .borderRadius(6)
        .position({ x: this.x, y: this.y })
        .opacity(this.dragging() ? 0.6 : 1)
    } else {
      Column() {
        if (this.hasImg()) {
          Image(this.img())
            .width('100%').height('100%')
            .objectFit(ImageFit.Contain)
            .draggable(false)
        }
      }
      .width(this.w).height(this.h)
      .backgroundColor(this.fillColor())
      .border({
        width: this.dragging() ? 2 : 1,
        color: this.dragging() ? '#007DFF' : 'rgba(127,127,127,0.35)',
        style: this.dragging() ? BorderStyle.Solid : BorderStyle.Dashed
      })
      .borderRadius(6)
      .position({ x: this.x, y: this.y })
      .opacity(this.dragging() ? 0.6 : 1)
    }
  }
}
