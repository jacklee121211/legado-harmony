/**
 * 主题页 ·「阅读器」页签 · 阅读皮肤面板（2026-11-06 v2 按元素模型）。
 *
 * 用户拍板的设计（对话原话归纳）：
 * · 主题页页签切「设置主题 / 阅读器」（像书架「全部/最近/分组」，同款 GlassSegment）；
 * · 阅读器皮肤 = **按元素**定义：正文区域 / 信息窗区域 / 顶部留白 / 底部留白，
 *   每个元素独立选「预制元素」（来自皮肤包库）或「自定义导入」（本机图片）或「无」；
 * · 元素只是穿在自己区域上的层，**整体背景永远跟随阅读器真实背景**（不冲突，真机已证）；
 * · 「外观状态」两态（2026-11-12 用户拍板）：默认外观 / 自定义外观——任何参数修改自动切
 *   自定义外观；「默认外观」= 全部重置。预设方案卡片行已下线（预设包待规范化后重加）。
 * 弹窗/按钮全部按 `docs/标准-弹窗与按钮统一规范.md`（@CustomDialog + DialogHost + 材质四件套
 * + Haptics.tap）。持久化：SkinStore 按元素选择表（`readerSkinElemSel`，PersistentStorage）；
 * 总开关 `SET_READER_SKIN_ON` 自动管理（2026-11-08 正式化：选择任意元素即开、
 * 「默认外观」即关；原手动开关与默认外观功能重叠已移除，面板为唯一入口）。
 * 阅读页进场读一次（不热切）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { Haptics } from '../../../common/utils/Haptics';
import MySetConstants from '../../../common/constants/MySetConstants';
import { SkinAssetType, SkinElementKey, SkinPack, SkinSlot, skinElemCropRatio,
  SKIN_BORDER_STYLE_SOLID, SKIN_BORDER_STYLE_DASHED, SKIN_SOURCE_LOCAL,
  SKIN_BORDER_WIDTH_MIN_VP, SKIN_BORDER_WIDTH_MAX_VP,
  SKIN_BORDER_RADIUS_MIN_VP, SKIN_BORDER_RADIUS_MAX_VP } from '../../../common/theme/SkinCore';
import { SkinElemBorder, SkinElemSel, SkinElemSize, SkinStore, SKIN_BORDER_DEFAULT } from '../../../common/theme/SkinStore';
import { skinContentPixelMap } from '../../../common/theme/SkinMedia';
import { ReaderBgPalette } from '../Reader/ReaderBgPalette';
import ImmersiveMaterialUtil, { MaterialColumnModifier } from '../../../common/utils/ImmersiveMaterialUtil';
import UiMotion from '../../../common/utils/UiMotion';
import { PreferencesUtil } from '@pura/harmony-utils';
import { pickerAvatar } from '../../../common/utils/photoViewPicker';
import { DialogHost } from '../../../common/dialog/DialogHost';
import { NightMode } from '../../../common/utils/NightMode';
import { CropEditorDialog } from './CropEditorDialog';
// 在线主题库弹窗（2026-11-13）：目录/下载/更新/删除/应用 + 从文件导入
import { SkinStoreDialog } from './SkinStoreDialog';
import { ElementSkinDialog } from './ElementSkinDialog';
import MarkToolButton from '../../../componets/common/MarkToolButton';
import { openSkinPreviewBook } from '../../../common/theme/SkinPreviewBook';
import { densityVp, scrollTopInsetVp, scrollBottomInsetVp } from '../../../common/reader/ReaderCalibMath';
import { HL_DEF_WIDTH_RATIO } from '../../../common/reader/ReaderConst';

/** 「阅读皮肤说明」弹窗（@CustomDialog；材质四件套由打开方 DialogHost 统一套） */
@CustomDialog
struct SkinInfoDialog {
  controller?: CustomDialogController
  onClose: () => void = (): void => {}

  build() {
    Column({ space: 14 }) {
      Text('阅读皮肤是什么？')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)

      Text('它只换阅读页的"外观层"：正文区边框、信息窗（传统=包裹 / 边框=线框 / 跃显=趴伏小图标）、上下留白带。'
        + '每个元素可以单独选预制款式或导入本机图片，也可以选「无」＝那块透出阅读页真实背景。')
        .fontSize(14)
        .lineHeight(22)

      Text('· 整页背景永远跟随阅读器现有的背景设置，元素不会与它冲突；\n'
        + '· 改完进阅读页生效（阅读中途不热切）；\n'
        + '· 选「默认外观」= 一键完全恢复原版外观；\n'
        + '· 想看真实效果，点「预览效果」用示例书打开真实阅读页。')
        .fontSize(13)
        .lineHeight(21)
        .alignSelf(ItemAlign.Start)

      Button('知道了')
        .fontSize(14)
        .width('100%')
        .height(40)
        .onClick(() => {
          Haptics.tap();
          this.controller?.close();
          this.onClose();
        })
    }
    .padding(20)
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

/**
 * 素材操作弹窗（2026-11-08，用户拍板）：点按素材缩略图 → 应用 / 删除 / 取消 三项。
 * 取代「点按应用 + 长按删除」——长按在真机上总失灵（手势与横向 Scroll 抢判定）。
 * 结构基准：书籍长按弹窗 `BookInfoDialogs.ets`（头部预览 + MarkToolButton 网格 + 底部取消键，
 * `MaterialColumnModifier` 材质兜底）；按钮三件套由 MarkToolButton 内部实现。
 * 关闭路径：按钮自关 `controller?.close()` + 回调（面板侧 DialogHost.closeCurrent 记账），
 * 遮罩/返回走 options.cancel —— 与 SkinInfoDialog 同款（真机已验证）。
 */
@CustomDialog
struct SkinLibActionDialog {
  controller?: CustomDialogController
  /** 预览图（素材 file:// 路径） */
  imagePath: string = ''
  /** 素材序号（1 起，展示用） */
  index: number = 1
  onApply: () => void = (): void => {}
  onDelete: () => void = (): void => {}
  onDismiss: () => void = (): void => {}
  /** 内容层背板（规范 §2.3）：options 给了 systemMaterial ⇒ 不画背景，材质失败回落白底 */
  private surface: MaterialColumnModifier = new MaterialColumnModifier(Color.White, true)

  build() {
    Column() {
      // 头部：缩略图预览 + 标题（结构基准 = 书籍长按弹窗头部行）
      Row({ space: 12 }) {
        Image(this.imagePath)
          .width(56)
          .height(56)
          .borderRadius(8)
          .objectFit(ImageFit.Cover)
          .draggable(false)
          .border({ width: 1, color: 'rgba(0,0,0,0.15)' })
        Column({ space: 4 }) {
          Text('素材 ' + String(this.index))
            .fontSize(16)
            .fontWeight(500)
            .fontColor($r('app.color.color_black_88'))
            .maxLines(1)
          Text('选择要执行的操作')
            .fontSize(12)
            .fontColor($r('app.color.color_black_45'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .padding({ top: 20, left: 20, right: 20, bottom: 8 })

      // 应用 / 删除（两键两列等分，与基准弹窗"列数=按钮数"同款）
      GridRow({ columns: 2, gutter: { x: 0, y: 12 } }) {
        GridCol() {
          MarkToolButton({
            icon: $r('sys.symbol.checkmark'),
            label: '应用',
            onTap: (): void => {
              this.controller?.close()
              this.onApply()
            }
          })
        }
        GridCol() {
          MarkToolButton({
            icon: $r('sys.symbol.trash'),
            label: '删除',
            onTap: (): void => {
              this.controller?.close()
              this.onDelete()
            }
          })
        }
      }
      .padding({ left: 12, right: 12, top: 8 })

      // 取消键（基准同款：整行文字键）
      Column() {
        Text('取消')
          .fontColor(NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.88)' : 'rgba(0, 0, 0, 0.88)')
          .fontSize(16)
          .fontWeight(400)
          .lineHeight(24)
          .textAlign(TextAlign.Center)
      }
      .onClick(() => {
        Haptics.tap();
        this.controller?.close()
        this.onDismiss()
      })
      .alignItems(HorizontalAlign.Center)
      .margin({ top: 24 })
      .padding({ bottom: 16 })

      Flex()
    }
    .borderRadius(20)
    .attributeModifier(this.surface)
    .width('100%')
  }
}

/**
 * 元素规格说明弹窗（2026-11-08 用户拍板）：每组标题旁的说明叹号点进来。
 * 内容 = 该元素的推荐画布/规格 + 可直接复制给生图 AI 的提示词模板（只给方法不给例子）。
 * 内容含 Scroll ⇒ 按 §2.4 options 给固定高 400、根节点 height('100%')。
 */
@CustomDialog
struct SkinElementSpecDialog {
  controller?: CustomDialogController
  title: string = ''
  specText: string = ''
  promptText: string = ''

  build() {
    Column({ space: 12 }) {
      Text(this.title)
        .fontSize(16)
        .fontWeight(500)
        .fontColor($r('app.color.color_black_88'))

      Scroll() {
        Column({ space: 10 }) {
          Text('规格与方法')
            .fontSize(13)
            .fontWeight(500)
            .fontColor($r('app.color.color_black_88'))
          Text(this.specText)
            .fontSize(12)
            .lineHeight(19)
            .fontColor($r('app.color.color_black_65'))
            .copyOption(CopyOptions.InApp)
            .width('100%')

          Text('发给生图 AI 的提示词模板（把方括号替换成你的内容）')
            .fontSize(13)
            .fontWeight(500)
            .fontColor($r('app.color.color_black_88'))
          Text(this.promptText)
            .fontSize(12)
            .lineHeight(19)
            .fontColor($r('app.color.color_black_65'))
            .copyOption(CopyOptions.InApp)
            .backgroundColor('rgba(0,0,0,0.05)')
            .borderRadius(8)
            .padding(10)
            .width('100%')

          Text('提示：长按文字可复制。深色模式不单独出图也行——系统会沿用同一张素材；想要专属深色档，把同构图线稿换成浅暖灰(#E2D6C4)、透明度再压低一档即可。')
            .fontSize(11)
            .lineHeight(17)
            .fontColor($r('app.color.color_black_45'))
            .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .layoutWeight(1)

      Button('知道了')
        .fontSize(14)
        .width('100%')
        .height(40)
        .onClick(() => {
          Haptics.tap();
          // ⚠️ 走宿主唯一出口关（2026-11-08 修「知道了点不动」）：DialogHost 持有当前
          //    controller 记账，closeCurrent 从创建方一侧关——比组件内 self-controller
          //    可靠（§4.4 地雷：部分场景 self-close 无效）。
          DialogHost.closeCurrent();
        })
    }
    .padding(20)
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

// 2026-11-12：内容边界检测实现下沉到 `common/theme/SkinMedia.ets`（skinContentPixelMap）——
// 阅读页跃显渲染与面板缩略图共用同一实现（单一通路），本文件不再有本地副本。

/**
 * 素材库缩略图（2026-11-10 改版）：按「实际内容」显示——异步取内容边界 PixelMap 后
 * 统一方格 Contain 等比显示（内容完整可见、不被元素裁剪形状截断）；解码中显示占位灰块、
 * 失败回落旧口径（原图 Cover）。选中描边沿用旧样式。
 */
@Component
struct SkinLibThumb {
  /** 素材 file:// 路径 */
  @Prop src: string = ''
  /** 是否当前选中（描边加粗变深） */
  @Prop selected: boolean = false
  @State private pm: image.PixelMap | null = null
  @State private failed: boolean = false

  aboutToAppear(): void {
    skinContentPixelMap(this.src, 256).then((p: image.PixelMap): void => {
      this.pm = p;
    }).catch((_e: Object): void => {
      this.failed = true;
    });
  }

  build() {
    if (this.pm !== null) {
      Image(this.pm)
        .width(40)
        .height(40)
        .borderRadius(8)
        .objectFit(ImageFit.Contain)
        .draggable(false)
        .border({
          width: this.selected ? 2 : 1,
          color: this.selected ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.15)'
        })
    } else if (this.failed) {
      // 解码失败兜底：旧口径（原图中心裁剪）
      Image(this.src)
        .width(40)
        .height(40)
        .borderRadius(8)
        .objectFit(ImageFit.Cover)
        .draggable(false)
        .border({
          width: this.selected ? 2 : 1,
          color: this.selected ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.15)'
        })
    } else {
      Column()
        .width(40)
        .height(40)
        .borderRadius(8)
        .backgroundColor('rgba(0,0,0,0.06)')
        .border({ width: 1, color: 'rgba(0,0,0,0.15)' })
    }
  }
}

/**
 * 边框线色取色弹窗（2026-11-10 用户拍板）：@CustomDialog + DialogHost 唯一出口
 * （结构与 SkinElementSpecDialog 同款：options 给 systemMaterial，组件内不再画背板）。
 * 内嵌 `ReaderBgPalette`（无极调色盘）+ R/G/B 三条滑条 + 不透明度滑条（0~100），
 * 「保存」组合成 #AARRGGBB 回调（00 = 全透明 / FF = 不透明）；草稿态本地 @State，取消即丢弃。
 */
@CustomDialog
struct SkinBorderColorDialog {
  controller?: CustomDialogController
  /** 初始色（#AARRGGBB / #RRGGBB） */
  initColor: string = '#80B0AFA8'
  onConfirm: (color: string) => void = (_c: string): void => {}
  @State private dr: number = 176
  @State private dg: number = 175
  @State private db: number = 168
  /** 不透明度（0~100 百分比；存储时换算成 #AA） */
  @State private da: number = 50

  aboutToAppear(): void {
    const c: string = this.initColor;
    if (c.startsWith('#') && (c.length === 7 || c.length === 9)) {
      const body: string = c.substring(c.length - 6);
      const aHex: string = c.length === 9 ? c.substring(1, 3) : 'FF';
      const r: number = parseInt(body.substring(0, 2), 16);
      const g: number = parseInt(body.substring(2, 4), 16);
      const b: number = parseInt(body.substring(4, 6), 16);
      const a: number = parseInt(aHex, 16);
      if (!isNaN(r)) {
        this.dr = r;
      }
      if (!isNaN(g)) {
        this.dg = g;
      }
      if (!isNaN(b)) {
        this.db = b;
      }
      if (!isNaN(a)) {
        this.da = Math.round(a / 255 * 100);
      }
    }
  }

  private hex2(n: number): string {
    const v: number = Math.max(0, Math.min(255, Math.round(n)));
    const s: string = v.toString(16);
    return s.length < 2 ? '0' + s : s;
  }

  private draftHex(): string {
    return '#' + this.hex2(this.da / 100 * 255) + this.hex2(this.dr)
      + this.hex2(this.dg) + this.hex2(this.db);
  }

  @Builder
  private sliderRow(label: string, value: number, maxV: number, onSet: (v: number) => void) {
    Row({ space: 6 }) {
      Text(label)
        .fontSize(12)
        .width(24)
        .fontColor($r('app.color.color_black_65'))
      Slider({ value: value, min: 0, max: maxV, step: 1, style: SliderStyle.InSet })
        .selectedColor('#007DFF')
        .blockSize({ width: 20, height: 20 })
        .width('100%')
        .showTips(false)
        .onChange((v: number, _mode: SliderChangeMode) => {
          Haptics.tick();
          onSet(Math.round(v));
        })
      Text(String(value))
        .fontSize(12)
        .width(30)
        .textAlign(TextAlign.End)
        .fontColor($r('app.color.color_black_65'))
    }
  }

  build() {
    Column({ space: 14 }) {
      Text('边框线色')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.color_black_88'))

      Row({ space: 10 }) {
        Column()
          .width(22)
          .height(22)
          .borderRadius(11)
          .backgroundColor(this.draftHex())
          .borderWidth(1)
          .borderColor('rgba(0,0,0,0.25)')
        Text(this.draftHex())
          .fontSize(13)
          .fontColor($r('app.color.color_black_88'))
        Blank()
        Text('不透明度 0~100')
          .fontSize(11)
          .fontColor($r('app.color.color_black_45'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 14 }) {
        ReaderBgPalette({
          paletteR: this.dr,
          paletteG: this.dg,
          paletteB: this.db,
          onPick: (r: number, g: number, b: number): void => {
            this.dr = r;
            this.dg = g;
            this.db = b;
          },
          onCommit: (): void => {
            // 抬手不落盘 —— 确认权在「保存」（与 ReaderCustomColorBlock 同口径）
          }
        })
        Column({ space: 4 }) {
          this.sliderRow('R', this.dr, 255, (v: number): void => {
            this.dr = v;
          })
          this.sliderRow('G', this.dg, 255, (v: number): void => {
            this.dg = v;
          })
          this.sliderRow('B', this.db, 255, (v: number): void => {
            this.db = v;
          })
        }
        .layoutWeight(1)
        .height(116)
        .justifyContent(FlexAlign.SpaceBetween)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      this.sliderRow('不透明度', this.da, 100, (v: number): void => {
        this.da = v;
      })

      Row({ space: 12 }) {
        Button('取消')
          .fontSize(14)
          .fontColor($r('app.color.color_black_88'))
          .backgroundColor('rgba(0,0,0,0.08)')
          .borderRadius(20)
          .height(40)
          .layoutWeight(1)
          .onClick(() => {
            Haptics.tap();
            DialogHost.closeCurrent();
          })
        Button('保存')
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor('#007DFF')
          .borderRadius(20)
          .height(40)
          .layoutWeight(1)
          .onClick(() => {
            Haptics.tap();
            this.onConfirm(this.draftHex());
          })
      }
      .width('100%')
    }
    .padding(20)
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

/** 元素规格说明数据（规格方法 + 生图提示词模板；只给方法不给例子，防侵权） */
interface SkinSpec {
  title: string;
  spec: string;
  prompt: string;
}

/** 元素组定义（面板按组渲染；keys[0] 是该组的"选择存储键"，信息窗一组写两个键） */
interface SkinGroupDef {
  title: string;
  keys: string[];
  /** 组形态（缺省 = asset 素材选择制）；'border' = 信息窗·边框（配置制：线型/粗细/颜色，无素材行） */
  kind?: string;
}

/**
 * 上下微调步进器（2026-11-08 用户拍板）：−/+ 点按（步进 1vp）+ 直接输入。
 * ⚠️ 独立子组件持有自己的输入文本状态 —— 父面板 ForEach 的 key **不含**偏移值
 * （否则每敲一个字符整卡重建、输入框丢焦点，2026-11-05 弹窗同类的教训）。
 * 提交收敛 ±50vp；0 = 元素原位，正 = 下移（渲染层 skinOffY 消费）。
 * 2026-11-10 扩展：min/max/stepSize/showInput 四个可选参数（默认值 = 原行为，存量调用零影响）——
 * 信息窗·边框的线粗/圆角用「纯步进」（showInput=false）：那两张卡片的 key 含 bordersRaw，
 * 输入框逐字符提交会触发整卡重建丢焦点（同一教训），小值域用 −/+ 点按即可。
 */
@Component
struct OffsetStepper {
  /** 初始值（vp） */
  @Prop value: number = 0
  /** 收敛下限（默认 -50，存量行为不变） */
  @Prop min: number = -50
  /** 收敛上限（默认 50，存量行为不变） */
  @Prop max: number = 50
  /** 单步步长（默认 1，存量行为不变） */
  @Prop stepSize: number = 1
  /** 是否显示直接输入框（默认 true；false = 纯 −/+ 步进 + 数值展示） */
  @Prop showInput: boolean = true
  /** 提交回调（必填形参 + 默认空实现，规避 ArkTS「可选函数形参误判」坑） */
  onCommit: (v: number) => void = (_v: number): void => {}
  @State private text: string = '0'

  aboutToAppear(): void {
    this.text = String(this.value);
  }

  private clampV(n: number): number {
    return Math.max(this.min, Math.min(this.max, Math.round(n)));
  }

  private step(delta: number): void {
    const cur: number = parseInt(this.text, 10);
    const v: number = this.clampV((isNaN(cur) ? 0 : cur) + delta * this.stepSize);
    this.text = String(v);
    this.onCommit(v);
  }

  build() {
    Row({ space: 6 }) {
      Text('−')
        .fontSize(14)
        .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.72)' : 'rgba(0,0,0,0.62)')
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.08)')
        .padding({ left: 10, right: 10, top: 3, bottom: 3 })
        .borderRadius(14)
        .onClick(() => {
          Haptics.tap();
          this.step(-1);
        })
      if (this.showInput) {
        TextInput({ text: this.text })
          .width(58)
          .height(28)
          .fontSize(12)
          .textAlign(TextAlign.Center)
          .padding({ left: 4, right: 4 })
          .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.06)')
          .borderRadius(8)
          .onChange((v: string) => {
            this.text = v;
            const n: number = parseInt(v, 10);
            if (!isNaN(n)) {
              this.onCommit(this.clampV(n));
            }
          })
      } else {
        Text(this.text)
          .fontSize(12)
          .textAlign(TextAlign.Center)
          .width(34)
          .height(28)
          .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.85)' : 'rgba(0,0,0,0.75)')
      }
      Text('+')
        .fontSize(14)
        .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.72)' : 'rgba(0,0,0,0.62)')
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.08)')
        .padding({ left: 9, right: 9, top: 3, bottom: 3 })
        .borderRadius(14)
        .onClick(() => {
          Haptics.tap();
          this.step(1);
        })
    }
  }
}

@Component
export struct ReaderSkinPanel {
  /**
   * 设置页的「阅读器信息窗」主开关（MySetConstants.SET_INFO_WIN，2026-11-07 走统一总线）。
   * 关 = 信息窗整体不存在（内容+传统底板+跃显都不画，ReaderPage3.resolveSkinSlots 已门禁），
   * 此时「信息窗区域」两组不可操作 —— 用户拍板：设置关了，主题里就不能再开信息窗。
   *
   * ⚠️ 订阅的是 **AppStorage 同名键**（全工程统一总线范式，与 OfflineMode/NightMode 同款）：
   * EntryAbility 启动灌值 + 设置页 @StorageLink 双写广播 ⇒ 设置页一关/开，本面板**立即**翻转，
   * 不再需要重进页面。禁止改回 aboutToAppear 私自 getSync（会变回两份口径）。
   */
  @StorageProp(MySetConstants.SET_INFO_WIN) infoWinOn: boolean = true
  /**
   * 跃显贴纸位置（MySetConstants.SET_READER_SKIN_LEAN_POS）：0 = 信息窗上方（默认） / 1 = 下方。
   * 跃显素材不翻转，位置只决定锚点（规范 §2.3）；渲染层阅读页进场读一次。
   */
  @State skinLeanPos: number = 0
  /**
   * 留白带「等比平铺」开关（2026-11-06 A/B；2026-11-08 起本面板唯一入口）。
   * 关（默认）= 素材整图拉进带区；开 = 按原比例横向平铺（不变形、一屏单元更少）。
   */
  @State skinTile: boolean = false
  /** 按元素选择表（原始 JSON；@StorageProp 驱动重渲染，选中态读 SkinStore.elemSel） */
  @StorageProp('readerSkinElemSel') selsRaw: string = '[]'
  /**
   * 在线主题库变更计数（2026-11-13）：下载/删除会改 `SkinStore.packs` 注册表，
   * 但那不是可观察状态 ⇒ 关掉主题库弹窗后自增一次，把 chips 行 ForEach 的 key 顶掉重建。
   */
  @State packsVer: number = 0
  /**
   * 图层排布表（原始 JSON；@StorageProp 驱动重渲染）。
   * ⚠️ 2026-11-08 第二次踩坑后的统一规范：**渲染只许读观察串**（layerOf 等 helper 解析
   * 本字段），禁止在 keygen/itemBuilder 里直读 SkinStore.elemLayer —— 未观察读 =
   * 依赖收集不到 = 写表不刷新（本次"按钮要重启才变"的根因：layersRaw 曾是孤儿变量）。
   */
  @StorageProp('readerSkinElemLayer') layersRaw: string = '{}'
  /**
   * 自定义素材库表（原始 JSON）：增删素材后驱动卡片重渲染（缩略图行即时增删/补位）。
   */
  @StorageProp('readerSkinCustomLib') libsRaw: string = '{}'
  /** 上下微调表（原始 JSON；统一总线，2026-11-08 接入观察） */
  @StorageProp('readerSkinElemOffsetY') offsetsRaw: string = '{}'
  /** 增宽/增高表（原始 JSON；统一总线，2026-11-08 接入观察） */
  @StorageProp('readerSkinElemSize') sizesRaw: string = '{}'
  /** 信息窗·边框配置表（原始 JSON；统一总线，2026-11-10 接入观察） */
  @StorageProp('readerSkinElemBorder') bordersRaw: string = '{}'
  /** 横向位置表（原始 JSON；统一总线，2026-11-10 接入观察，跃显滑条消费） */
  @StorageProp('readerSkinElemPosX') posXRaw: string = '{}'
  /** 大小百分比表（原始 JSON；统一总线，2026-11-12 接入观察，跃显大小滑条消费） */
  @StorageProp('readerSkinElemScale') scaleRaw: string = '{}'
  /** 外观状态旗（原始值 '0'=默认外观 / '1'=自定义外观；统一总线，2026-11-12 接入观察） */
  @StorageProp('readerSkinStateCustom') customRaw: string = '0'

  /** 图层观察态解析（1~4，缺省 1）——渲染唯一读法 */
  private layerOf(key: string): number {
    try {
      const map = JSON.parse(this.layersRaw) as Record<string, number>;
      const v: number | undefined = map[key];
      if (v === undefined || v === null) {
        return 1;
      }
      return Math.max(1, Math.min(4, Math.round(v)));
    } catch (e) {
      return 1;
    }
  }

  /** 上下微调观察态解析（±50vp，缺省 0）——渲染唯一读法 */
  private offsetOf(key: string): number {
    try {
      const map = JSON.parse(this.offsetsRaw) as Record<string, number>;
      const v: number | undefined = map[key];
      if (v === undefined || v === null) {
        return 0;
      }
      return Math.max(-50, Math.min(50, Math.round(v)));
    } catch (e) {
      return 0;
    }
  }

  /** 增宽观察态解析（±50vp，缺省 0） */
  private sizeDwOf(key: string): number {
    try {
      const map = JSON.parse(this.sizesRaw) as Record<string, SkinElemSize>;
      const v: SkinElemSize | undefined = map[key];
      if (v === undefined || v === null || typeof v.dw !== 'number') {
        return 0;
      }
      return Math.max(-50, Math.min(50, Math.round(v.dw)));
    } catch (e) {
      return 0;
    }
  }

  /** 增高观察态解析（±50vp，缺省 0） */
  private sizeDhOf(key: string): number {
    try {
      const map = JSON.parse(this.sizesRaw) as Record<string, SkinElemSize>;
      const v: SkinElemSize | undefined = map[key];
      if (v === undefined || v === null || typeof v.dh !== 'number') {
        return 0;
      }
      return Math.max(-50, Math.min(50, Math.round(v.dh)));
    } catch (e) {
      return 0;
    }
  }
  /** 边框配置观察态解析（缺省 = 默认配置）——渲染唯一读法（SkinStore.elemBorder 同口径收敛） */
  private borderOf(key: string): SkinElemBorder {
    const d: SkinElemBorder = SKIN_BORDER_DEFAULT;
    const out: SkinElemBorder = {
      on: d.on, style: d.style, widthVp: d.widthVp, color: d.color, radiusVp: d.radiusVp
    };
    try {
      const map = JSON.parse(this.bordersRaw) as Record<string, SkinElemBorder>;
      const v: SkinElemBorder | undefined = map[key];
      if (v === undefined || v === null) {
        return out;
      }
      out.on = v.on === true;
      out.style = v.style === SKIN_BORDER_STYLE_DASHED
        ? SKIN_BORDER_STYLE_DASHED : SKIN_BORDER_STYLE_SOLID;
      out.widthVp = typeof v.widthVp === 'number'
        ? Math.max(SKIN_BORDER_WIDTH_MIN_VP, Math.min(SKIN_BORDER_WIDTH_MAX_VP, Math.round(v.widthVp)))
        : out.widthVp;
      out.color = typeof v.color === 'string' && v.color.length > 0 ? v.color : out.color;
      out.radiusVp = typeof v.radiusVp === 'number'
        ? Math.max(SKIN_BORDER_RADIUS_MIN_VP, Math.min(SKIN_BORDER_RADIUS_MAX_VP, Math.round(v.radiusVp)))
        : out.radiusVp;
      return out;
    } catch (e) {
      return out;
    }
  }

  /** 横向位置观察态解析（0~100%，缺省 50 居中）——渲染唯一读法 */
  private posXOf(key: string): number {
    try {
      const map = JSON.parse(this.posXRaw) as Record<string, number>;
      const v: number | undefined = map[key];
      if (v === undefined || v === null) {
        return 50;
      }
      return Math.max(0, Math.min(100, Math.round(v)));
    } catch (e) {
      return 50;
    }
  }

  /** 大小百分比观察态解析（−100~100，缺省 0 = 标准）——渲染唯一读法 */
  private scaleOf(key: string): number {
    try {
      const map = JSON.parse(this.scaleRaw) as Record<string, number>;
      const v: number | undefined = map[key];
      if (v === undefined || v === null) {
        return 0;
      }
      return Math.max(-100, Math.min(100, Math.round(v)));
    } catch (e) {
      return 0;
    }
  }

  /** 状态栏高度（实时位置预览层画信息窗行带用；与主题页同键） */
  @StorageLink('topRectHeight') topRectHeight: number = 0
  /** 手势条高度：滚动内容底部让位悬浮 dock（2026-11-06 用户反馈「底部留白卡到 dock 点不到」） */
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0

  // ── 实时位置预览（2026-11-15 用户拍板）─────────────────────────────────────
  // 开关持久化（默认关 = 零变化）；按住位置滑条时浮现全尺寸半透明模拟阅读层，
  // 被拖动元素实时跟随滑条值 —— 拖动中**不落盘**（抬手才写表，与滑条落盘口径一致）。
  @StorageProp('windowWidth') winPx: number = 0
  @StorageProp('windowHeight') winHPx: number = 0
  @State livePreviewOn: boolean = false
  @State livePreviewVisible: boolean = false
  @State livePreviewKey: string = ''
  @State livePreviewX: number = 0
  @State livePreviewY: number = 0
  private livePreviewHideTimer: number = -1

  aboutToAppear(): void {
    this.skinTile = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_TILE, false) as boolean;
    // infoWinOn 不在这里读：它是 @StorageProp 订阅（总线范式，见字段注释）
    this.skinLeanPos = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_LEAN_POS, 0) as number;
    this.livePreviewOn = PreferencesUtil.getSync(MySetConstants.SET_SKIN_LIVE_PREVIEW, false) as boolean;
  }

  /**
   * 实时位置预览的滑条钩子（竖向位置 / 跃显横向位置共用）：
   * Begin/During ⇒ 显示层 + 更新实时值；End/Click ⇒ 保留 700ms 看落定效果再隐藏。
   */
  private livePreviewDrag(key: string, x: number, y: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
      if (this.livePreviewHideTimer >= 0) {
        clearTimeout(this.livePreviewHideTimer);
      }
      this.livePreviewHideTimer = setTimeout((): void => {
        this.livePreviewVisible = false;
      }, 700);
      return;
    }
    if (this.livePreviewHideTimer >= 0) {
      clearTimeout(this.livePreviewHideTimer);
      this.livePreviewHideTimer = -1;
    }
    this.livePreviewKey = key;
    this.livePreviewX = x;
    this.livePreviewY = y;
    this.livePreviewVisible = true;
  }

  /** 元素组定义（信息窗拆「传统=包裹」「边框=线框」「跃显=趴伏」三行，2026-11-10；传统一组写 top+bottom 两键） */
      private groups(): SkinGroupDef[] {
      return [
        { title: '正文区域', keys: [SkinElementKey.TEXT_FRAME] },
        { title: '正文·边框', keys: [SkinElementKey.TEXT_BORDER], kind: 'border' },
        { title: '信息窗·传统（包裹）', keys: [SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BG_BOTTOM] },
        { title: '信息窗·边框', keys: [SkinElementKey.INFOBAR_BORDER], kind: 'border' },
        { title: '信息窗·跃显（趴伏）', keys: [SkinElementKey.INFOBAR_LEAN] },
        { title: '顶部留白', keys: [SkinElementKey.BAND_TOP] },
        { title: '底部留白', keys: [SkinElementKey.BAND_BOTTOM] }
      ];
    }

  /** 是否信息窗家族组（传统 + 边框 + 跃显；设置关信息窗时一并禁用） */
  private isInfoDef(def: SkinGroupDef): boolean {
    return def.keys[0] === SkinElementKey.INFOBAR_BG_TOP
      || def.keys[0] === SkinElementKey.INFOBAR_BORDER
      || def.keys[0] === SkinElementKey.INFOBAR_LEAN;
  }

  /** 是否跃显组（唯一单键的信息窗组，带趴伏位置切换） */
  private isLeanDef(def: SkinGroupDef): boolean {
    return def.keys[0] === SkinElementKey.INFOBAR_LEAN;
  }

  /** 是否边框组（配置型：无素材 chips/素材库行，走 borderSection 专属渲染） */
  private isBorderDef(def: SkinGroupDef): boolean {
    return def.kind === 'border';
  }

  /** 边框组的"可同开"附注文案（2026-11-15 正文·边框加入：两个配置型边框各自说明） */
  private borderCoexistText(def: SkinGroupDef): string {
    return def.keys[0] === SkinElementKey.TEXT_BORDER
      ? '与阅读区框素材 / 信息窗方案可同开'
      : '与传统底板 / 跃显可同开';
  }

  /** 元素规格（2026-11-08 用户拍板）：画布口径 + 生图提示词模板（只给方法，不给例子） */
  private specOf(def: SkinGroupDef): SkinSpec {
    const k: string = def.keys[0];
    if (k === SkinElementKey.TEXT_FRAME) {
      return {
        title: '正文区域 · 规格说明',
        spec: '用途：套在正文四周的装饰边框（半透明，叠在真实背景上）。\n'
          + '画布：竖版，宽高比 3:4（推荐 1200×1600），透明底 PNG。\n'
          + '构图：只画最外缘一圈边框带，总厚约占画布宽的 3%——最外一条圆角细主线，'
          + '向内一条装饰纹样带，再一条内细线；四角可放角花或角点；画面正中心必须完全透明。\n'
          + '约束：图案占画布 4~6%，禁止实心色块；渲染时四边自动外扩约 16vp（盖住机型差异），'
          + '横竖屏、折叠屏通用，无需按机型出图。',
        prompt: '竖版装饰边框，比例3:4，透明背景，单色[墨色]半透明线稿。'
          + '构图：最外层一圈圆角细主线，向内一条约占画布宽3%的[纹样]装饰带，再一条内细线，'
          + '四角放[角花或角点]。画面正中心完全透明，不要任何内容。禁止实心色块。'
      };
    }
    if (k === SkinElementKey.INFOBAR_BG_TOP || k === SkinElementKey.INFOBAR_BG_BOTTOM) {
      return {
        title: '信息窗 · 传统（包裹） · 规格说明',
        spec: '用途：套住信息窗（时间/电量/页码那一行）的花边底板。\n'
          + '画布：超长细条，宽高比约 1200:56，透明底 PNG。\n'
          + '构图：一条圆角描边外框（圆角约为条高的一半），框内放一条占高约 60% 的纹样带，'
          + '其余透明；禁止实心胶囊色块；图案占画布 18~23%。\n'
          + '约束：渲染时左右自动外扩约 16vp（与阅读区框对齐），高度锁定为行高；'
          + '九宫格自动保护圆角，只需保证构图居中对称。',
        prompt: '超长细条圆角信息框，比例约21:1，透明背景，单色[墨色]半透明线稿。'
          + '构图：一条圆角描边外框（圆角约为条高的一半），框内放一条占高约60%的[纹样]细带，'
          + '其余透明。禁止实心胶囊色块。'
      };
    }
    if (k === SkinElementKey.INFOBAR_BORDER) {
      return {
        title: '信息窗 · 边框 · 规格说明',
        spec: '用途：围绕信息窗一圈的线框装饰（可选实线/虚线），与传统底板（包裹）、跃显（趴伏）'
          + '可同时开启或单独开启。\n'
          + '可调：线型（实线/虚线）、线粗（1~10vp）、圆角（0~50vp，0 = 直角）、'
          + '线色（色盘 + 不透明度 0~100，透明度 40~70 线稿质感最自然，不易压字）。\n'
          + '渲染范围：与信息窗底板同宽（正文区宽左右外扩约 16vp）、高度为信息窗行高，'
          + '支持增宽/增高/上下微调/图层。\n'
          + '本元素是纯配置线框（code 通道），不需要生成图片素材。',
        prompt: '（本元素为纯配置线框，无需生成图片素材——直接在面板调线型/粗细/颜色即可。）'
      };
    }
    if (k === SkinElementKey.INFOBAR_LEAN) {
      return {
        title: '信息窗 · 跃显（趴伏） · 规格说明',
        spec: '用途：不包裹信息窗的趴伏小图标——图标内容底缘贴住信息窗边缘（可选趴在上方或下方），'
          + '横向位置、大小都用滑条随意调。\n'
          + '画布：正方形，比例 1:1（推荐 480×480），透明底 PNG；裁剪器自由比例档也保留'
          + '（内容归一后不影响屏上大小）。\n'
          + '构图：主体完整可辨、居中或贴底缘；无框、无描边、无背景、无影子；简洁扁平线稿风。\n'
          + '大小判定 = 内容归一：透明边自动裁掉，内容最长边统一为约 48vp，'
          + '再用「大小」滑条在 50%~150% 间微调；素材库缩略图同样按实际内容显示。',
        prompt: '正方形小[主体]贴纸，比例1:1，透明背景，扁平简洁线稿风格，[配色]。'
          + '主体完整居中或贴住底缘，像趴在桌沿上打盹。无背景、无框、无影子。'
      };
    }
    if (k === SkinElementKey.BAND_TOP || k === SkinElementKey.BAND_BOTTOM) {
      return {
        title: (k === SkinElementKey.BAND_TOP ? '顶部留白' : '底部留白') + ' · 规格说明',
        spec: '用途：阅读页顶部/底部的装饰纹样带（全宽，叠在真实背景上）。\n'
          + '画布：横版长条，宽高比 10:3（推荐 1200×360），透明底 PNG。\n'
          + '构图：横向连续的小单元纹样，单元宽不超过画布的 1/10，纵向均匀分布；'
          + '顶部带纹样重心偏下缘、底部带偏上缘（贴正文一侧）；图案占画布 3~7%。\n'
          + '约束：渲染时整条拉伸进实际带区（不同机型高度不同），禁止贯穿画布的横线、'
          + '禁止实心色块、禁止大正圆/正方等会被压扁的独立图形；可在面板开启「等比平铺」避免形变。',
        prompt: '横版长条装饰纹样，比例10:3，透明背景，单色[墨色]半透明线稿。'
          + '内容：[纹样]横向连续排列，单个单元宽度不超过画布宽度的十分之一，纵向均匀分布。'
          + '[顶带：纹样重心偏下缘。]/[底带：纹样重心偏上缘。]'
          + '无实心色块、无贯穿画布的横线、无大正圆或正方形。'
      };
    }
    const empty: SkinSpec = { title: '规格说明', spec: '', prompt: '' };
    return empty;
  }

  /** 点开元素规格说明弹窗（每组标题旁的说明叹号） */
  private openElementSpecDialog(def: SkinGroupDef): void {
    const spec: SkinSpec = this.specOf(def);
    DialogHost.open(new CustomDialogController({
      builder: SkinElementSpecDialog({
        title: spec.title,
        specText: spec.spec,
        promptText: spec.prompt
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '80%',
      height: 400,
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /** 跃显位置切换（Preferences 落盘；渲染层阅读页进场读一次） */
  private setLeanPos(pos: number): void {
    this.skinLeanPos = pos;
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_LEAN_POS, pos);
    // 趴伏位置走 Preferences，不走 SkinStore setter ⇒ 旗子在面板补写（两态模型）
    SkinStore.setCustomState(true);
    this.getUIContext().getPromptAction().showToast(
      { message: pos === 0 ? '跃显已放到信息窗上方' : '跃显已放到信息窗下方' });
  }

  // ── 信息窗·边框（2026-11-10 用户拍板）：配置型元素，写入口统一走 SkinStore.setElemBorder ──

  /** 边框启用开关（on = false 不渲染，默认关；与传统底板/跃显相互独立可同开） */
  private setBorderOn(def: SkinGroupDef, on: boolean): void {
    const c: SkinElemBorder = this.borderOf(def.keys[0]);
    SkinStore.setElemBorder(def.keys[0], {
      on: on, style: c.style, widthVp: c.widthVp, color: c.color, radiusVp: c.radiusVp
    });
    // 2026-11-12 自纠：开边框也要自动开皮肤总开关——否则"从未用过皮肤的用户"开了边框
    // 进书零效果（resolveSkinSlots 对 !skinOn 直接 return），与其他选择动作口径一致
    if (on) {
      this.ensureOn();
    }
    this.getUIContext().getPromptAction().showToast(
      { message: on ? '边框已开启，进阅读页生效' : '边框已关闭，进阅读页生效' });
  }

  /** 边框线型（0 = 实线 / 1 = 虚线） */
  private setBorderStyle(def: SkinGroupDef, style: number): void {
    const c: SkinElemBorder = this.borderOf(def.keys[0]);
    SkinStore.setElemBorder(def.keys[0], {
      on: c.on, style: style, widthVp: c.widthVp, color: c.color, radiusVp: c.radiusVp
    });
  }

  /** 边框线粗（vp，1~10；纯步进提交，不加 toast 防连点刷屏） */
  private setBorderWidth(def: SkinGroupDef, widthVp: number): void {
    const c: SkinElemBorder = this.borderOf(def.keys[0]);
    SkinStore.setElemBorder(def.keys[0], {
      on: c.on, style: c.style, widthVp: widthVp, color: c.color, radiusVp: c.radiusVp
    });
  }

  /** 边框圆角（vp，0~50） */
  private setBorderRadius(def: SkinGroupDef, radiusVp: number): void {
    const c: SkinElemBorder = this.borderOf(def.keys[0]);
    SkinStore.setElemBorder(def.keys[0], {
      on: c.on, style: c.style, widthVp: c.widthVp, color: c.color, radiusVp: radiusVp
    });
  }

  /** 边框线色（取色弹窗「保存」回调，#AARRGGBB） */
  private applyBorderColor(def: SkinGroupDef, color: string): void {
    const c: SkinElemBorder = this.borderOf(def.keys[0]);
    SkinStore.setElemBorder(def.keys[0], {
      on: c.on, style: c.style, widthVp: c.widthVp, color: color, radiusVp: c.radiusVp
    });
    this.getUIContext().getPromptAction().showToast({ message: '线色已更新，进阅读页生效' });
  }

  /** 打开边框线色取色弹窗（@CustomDialog + DialogHost 唯一出口；每次新建 controller——弹窗参数不支持动态更新） */
  private openBorderColorDialog(def: SkinGroupDef): void {
    DialogHost.open(new CustomDialogController({
      builder: SkinBorderColorDialog({
        initColor: this.borderOf(def.keys[0]).color,
        onConfirm: (c: string): void => {
          DialogHost.closeCurrent()
          this.applyBorderColor(def, c)
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '88%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /** 图层排布写入口（2026-11-08 用户拍板）：1=最顶 4=最底，默认全 1；
   *  同层并列按固定优先序（跃显 > 信息窗·传统 > 框 > 留白带，SkinCore.SKIN_TIE_ORDER）。
   *  持久化走 SkinStore（readerSkinElemLayer，与选择表同款）；阅读页进场读一次（不热切）。 */
  private setGroupLayer(def: SkinGroupDef, layer: number): void {
    Haptics.tap();
    SkinStore.setElemLayer(def.keys[0], layer);
    this.getUIContext().getPromptAction().showToast(
      { message: def.title + ' → 图层 ' + String(layer) + '，进阅读页生效' });
  }

  /** 组内当前选择（按 keys[0] 读；信息窗 top/bottom 永远镜像，读一个即可） */
  private groupSel(keys: string[]): SkinElemSel | null {
    return SkinStore.elemSel(keys[0]);
  }

  /** 预制元素 chip 的选中判定：来源包一致即选中（2026-11-15 起仅「在线主题库」chip 使用，改为下载包判定） */
  private groupOnlineSelected(keys: string[]): boolean {
    const sel: SkinElemSel | null = this.groupSel(keys);
    if (sel === null || sel.sourcePack === undefined || sel.sourcePack === '') {
      return false;
    }
    const pack: SkinPack | null = SkinStore.activePackById(sel.sourcePack);
    return pack !== null && pack.source === SKIN_SOURCE_LOCAL;
  }

  /** 自定义导入 chip 的选中判定 */
  private isCustomSel(keys: string[]): boolean {
    const sel: SkinElemSel | null = this.groupSel(keys);
    return sel !== null && sel.customPath !== undefined && sel.customPath !== '';
  }

  /** 该组当前来源文案（无 / 包名 / 自定义） */
  private selLabel(keys: string[]): string {
    const sel: SkinElemSel | null = this.groupSel(keys);
    if (sel === null) {
      return '无（透出真实背景）';
    }
    if (sel.customPath !== undefined && sel.customPath !== '') {
      return '自定义图片';
    }
    const packs: SkinPack[] = SkinStore.listPacks();
    for (let i = 0; i < packs.length; i++) {
      if (packs[i].id === sel.sourcePack) {
        return packs[i].name;
      }
    }
    return '已设置';
  }

  /**
   * 任意选择动作前确保总开关打开（2026-11-08 起总开关为**自动管理**：
   * 用户拍板「启用阅读皮肤」开关与「默认外观」功能重叠 ⇒ 开关 UI 移除——
   * 选择了任何元素 = 自动开；「默认外观」= 自动关。键与阅读页门禁逻辑不变。
   */
  private ensureOn(): void {
    // 2026-11-13：写入口收口到 SkinStore.ensureOn（主题库安装/应用也走同一处）
    SkinStore.ensureOn();
  }

  /**
   * 打开元素皮肤在线弹窗（2026-11-15 改版）：每个元素组的「在线主题库」chip 入口。
   * 弹窗内下载/应用走 SkinStore.applyPackGroup 单组通路；关闭后 packsVer++ 顶掉 chips key。
   */
  private openElementSkinDialog(def: SkinGroupDef): void {
    Haptics.tap();
    DialogHost.open(new CustomDialogController({
      builder: ElementSkinDialog({
        groupTitle: def.title,
        groupKeys: def.keys,
        onClose: (): void => {
          DialogHost.closeCurrent()
          // 弹窗内下载/删除会改注册表 ⇒ 顶掉 chips 行 key 强制重建（注册表不是可观察状态）
          this.packsVer++
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '92%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /** 对一组键写「无」（只清本组键，不殃及其它元素） */
  private clearGroup(def: SkinGroupDef): void {
    this.ensureOn();
    for (let i = 0; i < def.keys.length; i++) {
      SkinStore.setElemSel(def.keys[i], null);
    }
    this.getUIContext().getPromptAction().showToast({ message: '已恢复透出真实背景' });
  }

  /**
   * 相册 uri → fd 的**带间隔重试**打开（2026-11-08）。
   * 证据：官方指南《使用Picker选择媒体库资源》第 5 步（fs.openSync(uri, READ_ONLY) 得 fd）；
   * 真机日志第一轮：立即 openSync 曾报 ENOENT（授权时序），重试兜底。
   */
  private async openPickerUriWithRetry(uri: string): Promise<number> {
    const delays: number[] = [0, 400, 1200];
    let lastErr: string = '';
    for (let i = 0; i < delays.length; i++) {
      if (delays[i] > 0) {
        await new Promise<void>((resolve: () => void) => {
          setTimeout(resolve, delays[i]);
        });
      }
      try {
        const f = fs.openSync(uri, fs.OpenMode.READ_ONLY);
        return f.fd;
      } catch (e) {
        lastErr = String(e);
      }
    }
    throw new Error('openSync(uri) failed after retries: ' + lastErr);
  }

  /**
   * fd → ArrayBuffer 全量读（2026-11-08 第二轮根因修复）。
   *
   * 真机日志第二轮：`openSync ok at attempt 1` 之后 `fs.copyFileSync(fd → 沙箱tmp)` 报
   * ENOENT —— **copyFile 消费相册 fd 不是官方通路**。官方《使用Picker选择媒体库资源》
   * 第 5-6 步的消费方式是 `fs.readSync(fd, buffer)`；ImageSource 侧吃 ArrayBuffer 的先例
   * 在工程内 `CoverThumb.ets:243`（`image.createImageSource(buf)`）。
   * ⇒ 相册字节一律 readSync 块读拼接，**临时文件环节整体删除**。
   */
  private readAllFromFd(fd: number): ArrayBuffer {
    const CHUNK: number = 262144;
    const chunks: ArrayBuffer[] = [];
    let total: number = 0;
    for (;;) {
      const ab: ArrayBuffer = new ArrayBuffer(CHUNK);
      const n: number = fs.readSync(fd, ab);
      if (n <= 0) {
        break;
      }
      chunks.push(ab.slice(0, n));
      total += n;
      if (n < CHUNK) {
        break;
      }
    }
    const out: Uint8Array = new Uint8Array(total);
    let off: number = 0;
    for (let i = 0; i < chunks.length; i++) {
      out.set(new Uint8Array(chunks[i]), off);
      off += chunks[i].byteLength;
    }
    return out.buffer;
  }

  /**
   * 自定义导入（2026-11-08 第二轮重做）：选图 → **openSync(uri) + readSync 读全量字节**
   * （官方指南第 5-6 步）→ 固定比例裁剪器（CropEditorDialog，比例 = skinElemCropRatio）
   * → 裁好落盘进素材库并自动应用。库满 5 张直接拦截。
   */
  private importCustom(def: SkinGroupDef): void {
    const k: string = def.keys[0];
    if (SkinStore.customLibFull(k)) {
      this.getUIContext().getPromptAction().showToast(
        { message: '素材已满 5 张：点按缩略图，选择删除后才能继续导入' });
      return;
    }
    pickerAvatar().then((uris: string[]) => {
      if (uris.length === 0) {
        return;
      }
      this.ensureOn();
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const libDir: string = ctx.filesDir + '/skins/custom/lib';
      // 2026-11-08 修：accessSync 返回 boolean 不抛异常（SDK d.ts:131）⇒ 旧守卫永不建目录
      // ⇒ 裁剪器写盘第一次必 ENOENT。改统一 ensureDir（mkdirSync recursion，吞 EEXIST）。
      this.ensureDir(libDir);
      this.openPickerUriWithRetry(uris[0]).then((fd: number): void => {
        let buf: ArrayBuffer = new ArrayBuffer(0);
        try {
          buf = this.readAllFromFd(fd);
        } finally {
          fs.closeSync(fd);
        }
        if (buf.byteLength <= 0) {
          this.getUIContext().getPromptAction().showToast({ message: '读取所选图片失败，请重试' });
          return;
        }
        const dest: string = libDir + '/' + k + '_' + Date.now() + '.png';
        const ratio: number = skinElemCropRatio(k);
        this.openCropEditor(def, buf, dest, ratio);
      }).catch((e: Object): void => {
        this.getUIContext().getPromptAction().showToast({ message: '读取所选图片失败，请重试' });
      });
    }).catch((e: Object): void => {
      this.getUIContext().getPromptAction().showToast({ message: '导入失败，请重试' });
    });
  }

  /** 打开裁剪器（图片字节直接进弹窗，无临时文件） */
  private openCropEditor(def: SkinGroupDef, buf: ArrayBuffer, dest: string, ratio: number): void {
    DialogHost.open(new CustomDialogController({
      builder: CropEditorDialog({
        srcBuf: buf,
        destPath: dest,
        ratio: ratio > 0 ? ratio : 1,
        onDone: (p: string): void => {
          DialogHost.closeCurrent()
          this.applyImported(def, p)
        },
        onEditCancel: (): void => {
          DialogHost.closeCurrent()
        }
      }),
      autoCancel: false,
      alignment: DialogAlignment.Center,
      width: '94%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /** 裁剪完成：进素材库（满则拦截）并自动应用为该元素当前素材（info 组双键镜像） */
  private applyImported(def: SkinGroupDef, path: string): void {
    const k: string = def.keys[0];
    const idx: number = SkinStore.addCustomLib(k, path);
    if (idx < 0) {
      this.getUIContext().getPromptAction().showToast(
        { message: '素材已满 5 张：点按缩略图，选择删除后才能继续导入' });
      return;
    }
    for (let i = 0; i < def.keys.length; i++) {
      const sel: SkinElemSel = {
        key: def.keys[i], type: SkinAssetType.IMAGE, customPath: path
      };
      SkinStore.setElemSel(def.keys[i], sel);
    }
    this.getUIContext().getPromptAction().showToast(
      { message: '素材 ' + String(idx + 1) + ' 已导入并应用，进阅读页生效' });
  }

  /**
   * 预览效果（2026-11-08 正式化；2026-11-15 逻辑下沉 `SkinPreviewBook.openSkinPreviewBook`）：
   * 把示例文本写成沙箱 txt，**复用真实阅读器打开**——皮肤层/留白带避让/翻页方式/信息窗
   * 全为真渲染，零复制零分叉（ReaderEntry.open 一口入）。fixedLayout=false = 用户自己的
   * 皮肤与排布（行为与下沉前逐字节一致）；VIP 弹窗的固定排布预览走 fixedLayout=true。
   */
  private openSkinPreview(): void {
    Haptics.tap();
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const ok: boolean = openSkinPreviewBook(ctx, this.getUIContext(), false);
    if (!ok) {
      this.getUIContext().getPromptAction().showToast({ message: '预览准备失败，请重试' });
    }
  }

  /** 应用素材库缩略图（弹窗回调；MarkToolButton 已带震动，此处不再重复） */
  private applyLibItem(def: SkinGroupDef, index: number): void {
    const k: string = def.keys[0];
    const lib: string[] = SkinStore.customLib(k);
    if (index < 0 || index >= lib.length) {
      return;
    }
    // 2026-11-12 自纠：素材库「应用」也要自动开皮肤总开关（导入流程 importCustom 有
    // ensureOn，但从库重应用这条路漏了 ⇒ 皮肤关时应用素材进书零效果），口径对齐
    this.ensureOn();
    for (let i = 0; i < def.keys.length; i++) {
      const sel: SkinElemSel = {
        key: def.keys[i], type: SkinAssetType.IMAGE, customPath: lib[index]
      };
      SkinStore.setElemSel(def.keys[i], sel);
    }
    this.getUIContext().getPromptAction().showToast(
      { message: '素材 ' + String(index + 1) + ' 已应用，进阅读页生效' });
  }

  /** 删除素材库缩略图（弹窗回调）：删除并自动前移补位（删的是当前选中 ⇒ 连带清选择） */
  private deleteLibItem(def: SkinGroupDef, index: number): void {
    SkinStore.removeCustomLib(def.keys[0], index);
    this.getUIContext().getPromptAction().showToast(
      { message: '素材已删除，后面的已自动前移补位' });
  }

  /**
   * 建目录（2026-11-08 崩溃修复后的统一入口）。
   * ⚠️ 为什么不用 accessSync 判存在：SDK `@ohos.file.fs.d.ts:131`
   * `declare function accessSync(path: string): boolean;` —— **不抛异常、返回 boolean**，
   * 「try accessSync + catch mkdir」守卫在目录不存在时永远不进 catch ⇒ mkdir 从不执行
   * （本轮预览崩溃 + 上轮 crop 写盘 ENOENT 的共同根因）。⇒ 一律直接 mkdirSync(recursion)
   * 并吞掉 EEXIST；真机已证 `mkdirSync(parent, true)` 递归建目录有效（写盘自愈路径）。
   */
  private ensureDir(path: string): void {
    try {
      fs.mkdirSync(path, true);
    } catch (e) {
      // 已存在（EEXIST）视为成功；其它错误也交给后续 open 的自愈/提示，不在回调里炸进程
      console.warn('SkinPanel: mkdir ignored: ' + path + ' (' + String(e) + ')');
    }
  }

  /** 点按缩略图 → 素材操作弹窗（应用/删除/取消，2026-11-08 取代长按方案） */
  private openLibActionDialog(def: SkinGroupDef, index: number): void {
    Haptics.tap();
    const lib: string[] = SkinStore.customLib(def.keys[0]);
    if (index < 0 || index >= lib.length) {
      return;
    }
    DialogHost.open(new CustomDialogController({
      builder: SkinLibActionDialog({
        imagePath: lib[index],
        index: index + 1,
        onApply: (): void => {
          DialogHost.closeCurrent()
          this.applyLibItem(def, index)
        },
        onDelete: (): void => {
          DialogHost.closeCurrent()
          this.deleteLibItem(def, index)
        },
        onDismiss: (): void => {
          DialogHost.closeCurrent()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '80%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /** 该组是否有「增宽/增高」行（2026-11-08 拍板；2026-11-10 扩围：+ 信息窗·边框 + 上下留白带） */
  private hasSizeRow(def: SkinGroupDef): boolean {
    return def.keys[0] === SkinElementKey.TEXT_FRAME
      || def.keys[0] === SkinElementKey.TEXT_BORDER
      || def.keys[0] === SkinElementKey.INFOBAR_BG_TOP
      || def.keys[0] === SkinElementKey.INFOBAR_BORDER
      || def.keys[0] === SkinElementKey.BAND_TOP
      || def.keys[0] === SkinElementKey.BAND_BOTTOM;
  }

  /** 写增宽（增高读观察态现值不动） */
  private setSizeW(def: SkinGroupDef, dw: number): void {
    SkinStore.setElemSize(def.keys[0], dw, this.sizeDhOf(def.keys[0]));
  }

  /** 写增高（增宽读观察态现值不动） */
  private setSizeH(def: SkinGroupDef, dh: number): void {
    SkinStore.setElemSize(def.keys[0], this.sizeDwOf(def.keys[0]), dh);
  }

  /**
   * 默认外观 = **全部重置**（2026-11-12 用户拍板口径）：清 6 元素选择 + 关边框 +
   * 归零图层/微调/增高/横位/大小 + 平铺关 + 趴伏归"上方" + 关皮肤总开关 + 状态旗归 '0'。
   * 顺序注意：applyPresetPack('') 内部 setElemSel 会触发 touchCustom（旗子翻 '1'），
   * 旗子必须在**最后**显式写回 '0'。
   */
  private applyDefaultLook(): void {
    Haptics.tap();
    SkinStore.applyPresetPack('');
    SkinStore.resetAllParams();
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_ON, false);
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_TILE, false);
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_LEAN_POS, 0);
    this.skinTile = false;
    this.skinLeanPos = 0;
    SkinStore.setCustomState(false);
    this.getUIContext().getPromptAction().showToast(
      { message: '已恢复默认外观（全部参数已重置）' });
  }

  private openInfo(): void {
    Haptics.tap();
    DialogHost.open(new CustomDialogController({
      builder: SkinInfoDialog({
        onClose: (): void => {
          DialogHost.closeCurrent()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '88%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /**
   * 在线主题库（2026-11-13）：目录浏览 + 下载/更新/删除/应用。
   * 弹窗内所有安装动作都走 `SkinInstaller` 单一通路；关闭后本面板的 chips 行因
   * `SkinStore.visiblePacks()` 变化自然刷新（selsRaw 变了会重建）。
   */
  private openSkinStore(): void {
    Haptics.tap();
    DialogHost.open(new CustomDialogController({
      builder: SkinStoreDialog({
        onClose: (): void => {
          DialogHost.closeCurrent()
          // 下载/删除会改注册表 ⇒ 顶掉 chips 行 key 强制重建（注册表不是可观察状态）
          this.packsVer++
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '92%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  private textColor(): string {
    return NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.72)' : 'rgba(0, 0, 0, 0.62)';
  }

  private subTextColor(): string {
    return NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.45)' : 'rgba(0, 0, 0, 0.45)';
  }

  /** 元素选择 chip（无 / 预制包名 / 自定义导入） */
  @Builder
  selChip(label: string, selected: boolean, onTap: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(selected ? '#ffffff' : this.textColor())
      .backgroundColor(selected ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.08)')
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .borderRadius(16)
      .border({
        width: selected ? 1.5 : 1,
        color: selected ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.15)'
      })
      .onClick(() => {
        Haptics.tap();
        onTap()
      })
  }

  /** 信息窗组禁用卡（2026-11-07：设置里关闭了「阅读器信息窗」⇒ 传统+跃显都不可选，只留说明。
   *  渲染层硬保证在 ReaderPage3.resolveSkinSlots（infoWinOn=false ⇒ 信息窗槽位全置 null），
   *  这里是 UI 层的第一道门：chip 全部不出现，用户无法再从主题侧"打开"信息窗。 */
  @Builder
  infoWinDisabledCard() {
    Column({ space: 8 }) {
      Row() {
        Text('信息窗（传统 / 边框 / 跃显）')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.subTextColor())
        Blank()
        Text('不可用')
          .fontSize(11)
          .fontColor(this.subTextColor())
      }
      .width('100%')

      Text('已在 我的-设置 中关闭「阅读器信息窗」；打开该开关后才能设置信息窗皮肤（传统 / 边框 / 跃显）。')
        .fontSize(12)
        .fontColor(this.subTextColor())
        .width('100%')
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')
    .opacity(0.75)
  }

  /** 竖向位置行（2026-11-15 改版：原「上下微调」步进器改滑条，样式对齐跃显滑条；组通用） */
  @Builder
  offsetRow(def: SkinGroupDef) {
    // 上下微调（2026-11-08）：以元素原位为 0，±50vp，正=下移；阅读页进场读一次（不热切）。
    Scroll() {
      Row({ space: 8 }) {
        Text('竖向位置')
          .fontSize(12)
          .fontColor(this.subTextColor())
        Slider({ value: this.offsetOf(def.keys[0]), min: -50, max: 50, step: 1,
          style: SliderStyle.OutSet })
          .selectedColor('rgba(0,0,0,0.55)')
          .blockSize({ width: 20, height: 20 })
          .width(150)
          .onChange((value: number, mode: SliderChangeMode) => {
            // 实时位置预览（2026-11-15）：开关开启时拖动实时更新悬浮层；落盘仍是抬手才写
            if (this.livePreviewOn) {
              this.livePreviewDrag(def.keys[0], 0, Math.round(value), mode);
            }
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              Haptics.tick();
              SkinStore.setElemOffsetY(def.keys[0], Math.round(value));
            }
          })
        Text('-50~50vp · 0=原位 · 正=下移，进阅读页生效')
          .fontSize(10)
          .fontColor(this.subTextColor())
      }
      .alignItems(VerticalAlign.Center)
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .width('100%')
    .align(Alignment.Start)
  }

  /** 增宽/增高行（组通用，2026-11-10 从 groupSection 抽出 + 扩围门禁） */
  @Builder
  sizeRow(def: SkinGroupDef) {
    // 增宽/增高（2026-11-08 拍板；2026-11-10 扩围到边框与上下留白带）：对称增减（中心不动），
    // ±50vp；留白带增高在渲染层向正文方向生长。
    if (this.hasSizeRow(def)) {
      Scroll() {
        Row({ space: 8 }) {
          Text('增宽')
            .fontSize(12)
            .fontColor(this.subTextColor())
          OffsetStepper({
            value: this.sizeDwOf(def.keys[0]),
            onCommit: (v: number): void => {
              this.setSizeW(def, v)
            }
          })
          Text('增高')
            .fontSize(12)
            .fontColor(this.subTextColor())
          OffsetStepper({
            value: this.sizeDhOf(def.keys[0]),
            onCommit: (v: number): void => {
              this.setSizeH(def, v)
            }
          })
        }
        .alignItems(VerticalAlign.Center)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .align(Alignment.Start)
    }
  }

  /** 图层行（组通用，2026-11-10 从 groupSection 抽出） */
  @Builder
  layerRow(def: SkinGroupDef) {
    // 图层排布（2026-11-08）：1=最顶 4=最底，默认全 1；真交叉时由它定上下。
    Scroll() {
      Row({ space: 8 }) {
        Text('图层')
          .fontSize(12)
          .fontColor(this.subTextColor())
        ForEach([1, 2, 3, 4], (n: number) => {
          this.selChip(String(n), this.layerOf(def.keys[0]) === n, (): void => {
            this.setGroupLayer(def, n)
          })
        }, (n: number) => String(n) + '_' + String(this.layerOf(def.keys[0])))
        Text('1=最顶，4=最底')
          .fontSize(10)
          .fontColor(this.subTextColor())
      }
      .alignItems(VerticalAlign.Center)
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .width('100%')
    .align(Alignment.Start)
  }

  /**
   * 信息窗·边框组（2026-11-10 用户拍板）：**配置型**组——无素材 chips/素材库行，
   * 行内直接给线框配置（启用/线型/线粗/圆角/线色）+ 复用上下微调/增宽增高/图层三行。
   * ⚠️ 线粗/圆角用「纯步进」（showInput=false）：本卡 ForEach key 含 bordersRaw（驱动
   * 启用/线型/色块刷新），输入框逐字符提交会触发整卡重建丢焦点（统一总线规范教训）。
   */
  @Builder
  borderSection(def: SkinGroupDef) {
    Column({ space: 8 }) {
      Row() {
        Text(def.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
        SymbolGlyph($r('sys.symbol.info_circle'))
          .fontSize(14)
          .fontColor([this.subTextColor()])
          .onClick(() => {
            Haptics.tap();
            this.openElementSpecDialog(def)
          })
        Blank()
        Text(this.borderOf(def.keys[0]).on ? '已开启' : '未开启')
          .fontSize(11)
          .fontColor(this.subTextColor())
      }
      .width('100%')

      // 启用开关（配置型元素：显式开/关，默认关 = 老用户零变化；与传统/跃显可同开）
      Row({ space: 8 }) {
        Text('边框')
          .fontSize(12)
          .fontColor(this.subTextColor())
        this.selChip('关', !this.borderOf(def.keys[0]).on, (): void => {
          this.setBorderOn(def, false)
        })
        this.selChip('开', this.borderOf(def.keys[0]).on, (): void => {
          this.setBorderOn(def, true)
        })
        Text(this.borderCoexistText(def))
          .fontSize(10)
          .fontColor(this.subTextColor())
      }
      .width('100%')

      // 线型（实线 / 虚线）
      Row({ space: 8 }) {
        Text('线型')
          .fontSize(12)
          .fontColor(this.subTextColor())
        this.selChip('实线', this.borderOf(def.keys[0]).style === SKIN_BORDER_STYLE_SOLID, (): void => {
          this.setBorderStyle(def, SKIN_BORDER_STYLE_SOLID)
        })
        this.selChip('虚线', this.borderOf(def.keys[0]).style === SKIN_BORDER_STYLE_DASHED, (): void => {
          this.setBorderStyle(def, SKIN_BORDER_STYLE_DASHED)
        })
      }
      .width('100%')

      // 线粗（1~10vp，步进 1）+ 圆角（0~50vp，步进 2）
      Scroll() {
        Row({ space: 8 }) {
          Text('线粗')
            .fontSize(12)
            .fontColor(this.subTextColor())
          OffsetStepper({
            value: this.borderOf(def.keys[0]).widthVp,
            min: SKIN_BORDER_WIDTH_MIN_VP,
            max: SKIN_BORDER_WIDTH_MAX_VP,
            showInput: false,
            onCommit: (v: number): void => {
              this.setBorderWidth(def, v)
            }
          })
          Text('圆角')
            .fontSize(12)
            .fontColor(this.subTextColor())
          OffsetStepper({
            value: this.borderOf(def.keys[0]).radiusVp,
            min: SKIN_BORDER_RADIUS_MIN_VP,
            max: SKIN_BORDER_RADIUS_MAX_VP,
            stepSize: 2,
            showInput: false,
            onCommit: (v: number): void => {
              this.setBorderRadius(def, v)
            }
          })
          Text('0=直角 · 单位 vp')
            .fontSize(10)
            .fontColor(this.subTextColor())
        }
        .alignItems(VerticalAlign.Center)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .align(Alignment.Start)

      // 线色（#AARRGGBB：色盘 + RGB + 不透明度，取色弹窗产出）
      Row({ space: 8 }) {
        Text('线色')
          .fontSize(12)
          .fontColor(this.subTextColor())
        Column()
          .width(22)
          .height(22)
          .borderRadius(11)
          .backgroundColor(this.borderOf(def.keys[0]).color)
          .border({ width: 1, color: 'rgba(0,0,0,0.25)' })
          .onClick(() => {
            Haptics.tap();
            this.openBorderColorDialog(def)
          })
        Text(this.borderOf(def.keys[0]).color)
          .fontSize(11)
          .fontColor(this.subTextColor())
        Text('点按色块取色')
          .fontSize(10)
          .fontColor(this.subTextColor())
      }
      .width('100%')

      this.offsetRow(def)
      this.sizeRow(def)
      this.layerRow(def)
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')
  }

  /** 单个元素组：标题 + 当前来源 + chip 行；withLeanPos = 跃显组追加「横向位置/趴伏位置」切换 */
  @Builder
  groupSection(def: SkinGroupDef, withLeanPos: boolean) {
    Column({ space: 8 }) {
      Row() {
        Text(def.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
        // 元素规格说明叹号（2026-11-08 用户拍板）：点开画布规格 + 可复制的生图提示词模板
        SymbolGlyph($r('sys.symbol.info_circle'))
          .fontSize(14)
          .fontColor([this.subTextColor()])
          .onClick(() => {
            Haptics.tap();
            this.openElementSpecDialog(def)
          })
        Blank()
        Text(this.selLabel(def.keys))
          .fontSize(11)
          .fontColor(this.subTextColor())
      }
      .width('100%')

      Scroll() {
        Row({ space: 8 }) {
          this.selChip('无', this.groupSel(def.keys) === null, (): void => {
            this.clearGroup(def)
          })
          // 在线主题库入口（2026-11-15 改版）：取代旧"回纹/祥云/波光/菱花"预制包 chips——
          // 内置包已退役（转在线库上架），预制皮肤一律走在线下载；选中态 = 本组正在使用
          // 某个**下载包**的素材（用户口径：应用后此 chip 被框选）
          this.selChip('在线主题库', this.groupOnlineSelected(def.keys), (): void => {
            this.openElementSkinDialog(def)
          })
          this.selChip('自定义导入…', this.isCustomSel(def.keys), (): void => {
            this.importCustom(def)
          })
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .align(Alignment.Start)

      // 自定义素材库（2026-11-08）：点按缩略图弹操作窗（应用/删除/取消），最多 5 张。
      // 2026-11-08 溢出整治：横向可滑（与上方 chips 行同款），5 张缩略图在窄屏不挤爆
      if (SkinStore.customLib(def.keys[0]).length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            Text('素材库')
              .fontSize(12)
              .fontColor(this.subTextColor())
            ForEach(SkinStore.customLib(def.keys[0]), (p: string, i: number) => {
              Stack({ alignContent: Alignment.BottomEnd }) {
                // 2026-11-10 改版：缩略图按「实际内容」显示（内容边界检测，统一方格 Contain）
                SkinLibThumb({
                  src: p,
                  selected: this.isCustomSel(def.keys) && this.groupSel(def.keys)?.customPath === p
                })
                Text(String(i + 1))
                  .fontSize(9)
                  .fontColor('#fff')
                  .backgroundColor('rgba(0,0,0,0.55)')
                  .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                  .borderRadius({ topLeft: 6, bottomRight: 8 })
              }
              .onClick(() => {
                this.openLibActionDialog(def, i)
              })
            }, (p: string, i: number) => String(i) + '_' + p)
            Text('点按管理素材')
              .fontSize(10)
              .fontColor(this.subTextColor())
          }
          .alignItems(VerticalAlign.Center)
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .align(Alignment.Start)
      }

      // 上下微调 / 增宽增高 / 图层（2026-11-10 抽成组通用 builder：边框组复用同一套，避免两处口径分叉）
      this.offsetRow(def)
      this.sizeRow(def)
      this.layerRow(def)

      // 跃显组专属：大小（2026-11-12 内容归一配套：−100~100，0=标准，两端 50%~150%）
      // + 横向位置（2026-11-10 方形改版：0=条左缘 / 100=条右缘，默认 50 居中）+ 趴伏位置
      if (withLeanPos) {
        Row({ space: 8 }) {
          Text('大小')
            .fontSize(12)
            .fontColor(this.subTextColor())
          Slider({ value: this.scaleOf(def.keys[0]), min: -100, max: 100, step: 5, style: SliderStyle.OutSet })
            .selectedColor('rgba(0,0,0,0.55)')
            .blockSize({ width: 20, height: 20 })
            .width(150)
            .onChange((value: number, mode: SliderChangeMode) => {
              // 抬手/点按才落盘——拖动中写盘会触发卡片重建打断拖动（统一总线规范）
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                Haptics.tick();
                SkinStore.setElemScale(def.keys[0], Math.round(value));
              }
            })
          Text('0=标准 · 两端 50%~150%，进阅读页生效')
            .fontSize(10)
            .fontColor(this.subTextColor())
        }
        .width('100%')
        Row({ space: 8 }) {
          Text('横向位置')
            .fontSize(12)
            .fontColor(this.subTextColor())
            Slider({ value: this.posXOf(def.keys[0]), min: 0, max: 100, step: 1, style: SliderStyle.OutSet })
              .selectedColor('rgba(0,0,0,0.55)')
              .blockSize({ width: 20, height: 20 })
              .width(150)
              .onChange((value: number, mode: SliderChangeMode) => {
                // 实时位置预览（2026-11-15）：开关开启时拖动实时更新悬浮层（跃显横位）
                if (this.livePreviewOn) {
                  this.livePreviewDrag(def.keys[0], Math.round(value), 0, mode);
                }
                // 抬手/点按才落盘——拖动中写盘会触发卡片重建打断拖动（统一总线规范）
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  Haptics.tick();
                  SkinStore.setElemPosX(def.keys[0], Math.round(value));
                }
              })
          Text('0=条左缘 · 100=条右缘（%），进阅读页生效')
            .fontSize(10)
            .fontColor(this.subTextColor())
        }
        .width('100%')
        Row({ space: 8 }) {
          Text('趴伏位置')
            .fontSize(12)
            .fontColor(this.subTextColor())
          this.selChip('趴在上方', this.skinLeanPos === 0, (): void => {
            this.setLeanPos(0)
          })
          this.selChip('趴在下方', this.skinLeanPos === 1, (): void => {
            this.setLeanPos(1)
          })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        // ── 留白带等比平铺（A/B 开关，本面板唯一入口）────────────────────────────
        Row() {
          Column({ space: 3 }) {
            Text('留白带等比平铺')
              .fontSize(15)
              .fontColor(this.textColor())
            Text('开 = 纹样按原比例横向平铺（不被压扁，但一屏看到的纹样更少）；关 = 整图拉伸（默认，与之前一致）')
              .fontSize(11)
              .fontColor(this.subTextColor())
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Toggle({ type: ToggleType.Switch, isOn: this.skinTile })
            .selectedColor('rgba(0,0,0,0.55)')
            .onChange((on: boolean) => {
              Haptics.tap();
              this.skinTile = on;
              PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_TILE, on);
              // 平铺开关走 Preferences，不走 SkinStore setter ⇒ 旗子在面板补写（两态模型）
              SkinStore.setCustomState(true);
            })
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')

        // ── 实时位置预览开关（2026-11-15 用户拍板，单独开关 + 默认关）──────────────
        Row() {
          Column({ space: 3 }) {
            Text('实时位置预览')
              .fontSize(15)
              .fontColor(this.textColor())
            Text('开启后，按住「竖向位置 / 横向位置」滑条，会浮现全尺寸半透明模拟阅读层，元素随滑条实时移动到真实落点')
              .fontSize(11)
              .fontColor(this.subTextColor())
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Toggle({ type: ToggleType.Switch, isOn: this.livePreviewOn })
            .selectedColor('rgba(0,0,0,0.55)')
            .onChange((on: boolean) => {
              Haptics.tap();
              this.livePreviewOn = on;
              if (!on) {
                this.livePreviewVisible = false;
              }
              PreferencesUtil.putSync(MySetConstants.SET_SKIN_LIVE_PREVIEW, on);
            })
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')

        // ── 外观状态（2026-11-12 用户拍板：两态模型，取代"预设方案"卡片行）───────────
        // 默认外观 = 全部重置（清选择 + 关边框 + 归零参数表 + 平铺/趴伏归默认 + 关总开关）；
        // 任何参数写动作经 SkinStore.touchCustom（setter 内单点埋）自动切「自定义外观」，
        // 平铺/趴伏两条 Preferences 路径由面板补写旗子；手动点「自定义外观」仅显示切换。
        Row() {
          Text('外观状态')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.textColor())
          Blank()
          SymbolGlyph($r('sys.symbol.info_circle'))
            .fontSize(20)
            .fontColor([this.subTextColor()])
            .onClick(() => {
              this.openInfo()
            })
        }
        .width('100%')

        Column({ space: 6 }) {
          Row({ space: 8 }) {
            this.selChip('默认外观', this.customRaw !== '1', (): void => {
              this.applyDefaultLook()
            })
            this.selChip('自定义外观', this.customRaw === '1', (): void => {
              SkinStore.setCustomState(true);
            })
          }
          // 2026-11-15：说明小字放下一行（同 Row 会把 chips 挤溢出，用户实测反馈）
          Text('任何修改都会切到自定义外观；点「默认外观」= 全部重置')
            .fontSize(10)
            .fontColor(this.subTextColor())
            .width('100%')
        }
        .width('100%')

        // ── 在线主题库（2026-11-13）：浏览/下载/更新/删除主题包 ────────────────────
        // 装好的包会自动出现在下面各元素的 chips 行（同一份 `SkinStore.visiblePacks()`），
        // 所以这里只做"入口"，不再造第二套应用逻辑。
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('在线主题库')
              .fontSize(15)
              .fontColor(this.textColor())
            Text('下载官方主题包；装好后即可在下面按元素选用')
              .fontSize(11)
              .fontColor(this.subTextColor())
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text('›')
            .fontSize(20)
            .fontColor(this.subTextColor())
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')
        .onClick((): void => {
          this.openSkinStore()
        })

        // ── 四元素独立选择 ──────────────────────────────────────────────────────
        // （预览入口 2026-11-12 改为右下角悬浮「预览」面包屑，见 build 尾部 overlay；
        //  原长条按钮删除——单一通路，不留第二个预览入口。）
        Text('按元素选择（可混搭，也可导入本机图片）')
          .fontSize(13)
          .fontColor(this.subTextColor())
          .width('100%')

        ForEach(this.groups(), (def: SkinGroupDef) => {
          // 2026-11-07：设置里关闭了「阅读器信息窗」⇒ 信息窗家族（传统+边框+跃显）整体禁用：
          // 只在传统行位置出一张禁用说明卡（文案覆盖三行），边框/跃盛行不出现 —— chip 全部摸不到。
          if (this.isInfoDef(def) && !this.infoWinOn) {
            if (!this.isLeanDef(def) && !this.isBorderDef(def)) {
              this.infoWinDisabledCard()
            }
          } else if (this.isBorderDef(def)) {
            // 边框组 = 配置型（无素材 chips），走专属 section（2026-11-10）
            this.borderSection(def)
          } else {
            this.groupSection(def, this.isLeanDef(def))
          }
        }, (def: SkinGroupDef) =>
          def.title + '_' + this.selsRaw + '_' + String(this.packsVer)
          + (this.isInfoDef(def) ? '_' + String(this.infoWinOn) : '')
          + (this.isLeanDef(def) ? '_' + String(this.skinLeanPos) : '')
          // 2026-11-08 统一规范：key 拼**会驱动 UI 的**观察串（选择/图层/素材库）——
          // 任一表写盘 ⇒ key 变 ⇒ 卡片确定性重建。
          // 2026-11-10 增 bordersRaw（驱动边框组的启用/线型/色块刷新）；
          // ⚠️ offsetXxx 表不进 key 的同款口径：offsetsRaw/sizesRaw/posXRaw **故意不进 key**
          // （修输入框失焦）：这几张表只被 OffsetStepper/Slider（自持状态）消费，页面上
          // 没有第二处显示；进 key = 每敲一个字整卡重建 ⇒ 输入框丢焦点。与 layersRaw
          // 孤儿变量教训互为两面：需要驱动 UI 的表才进 key；自持组件消费的表禁止进 key。
          + (this.isBorderDef(def) ? '_B' + this.bordersRaw : '')
          + '_L' + this.layersRaw
          + '_Lib' + this.libsRaw)
      }
      .width('100%')
      .padding({
        left: 20,
        right: 20,
        top: 4,
        // 底部 dock 让位（2026-11-06 用户反馈：底部留白那组卡到 dock 点不到）。
        // 与主题页内容区同款（MyThemeConfig 内容区同口径）；Scroll 无 contentEndOffset
        // （工程 readStatisticsDataList 注释：SDK scroll.d.ts 无该声明，List 才有）⇒ 用内容 padding。
        bottom: ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight)
      })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    // ── 面板悬浮层（2026-11-15 扩容）：实时位置预览层（全尺寸半透明，按住位置滑条出现）
    //    + 右下角预览面包屑（2026-11-12）。overlay 是单槽属性 ⇒ 两层合并在一个 Stack 里，
    //    Stack 整体 hitTestBehavior.Transparent（不阻塞面板滚动；FAB 自身可点）。
    .overlay(this.panelOverlay(), {
      align: Alignment.Start
    })
  }

  /** 面板悬浮层：实时预览层 + 预览面包屑（overlay 单槽合并，见 build 尾注释） */
  @Builder
  panelOverlay() {
    Stack() {
      if (this.livePreviewVisible) {
        this.livePreviewLayer()
      }
      this.previewFab()
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.BottomEnd)
    .hitTestBehavior(HitTestMode.Transparent)
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 实时位置预览（2026-11-15 用户拍板）：全尺寸半透明模拟阅读层。
  // 几何全部走**同一批真源**（ReaderCalibMath 导出函数 + HL_DEF_WIDTH_RATIO +
  // AppStorage 窗口尺寸 + topRectHeight/bottomRectHeight）—— 与阅读页同源才能"真实落点"。
  // 拖动中的元素用滑条实时值（不落盘），其余元素用落盘值作参照。
  // ══════════════════════════════════════════════════════════════════════════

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

  /** 信息窗行带 y（vp；按面板当前趴伏位置设置 = 信息窗本体位置设置） */
  private lpInfoBandY(): number {
    return this.skinLeanPos === 0
      ? this.topRectHeight + 12
      : this.lpH() - this.bottomRectHeight - 8 - 18;
  }

  /** 元素的实时竖向位置：拖动中用它（滑条实时值），其余用落盘值 */
  private lpY(key: string): number {
    return (this.livePreviewVisible && this.livePreviewKey === key)
      ? this.livePreviewY : this.offsetOf(key);
  }

  /** 跃显的实时横向位置百分比 */
  private lpX(): number {
    return (this.livePreviewVisible && this.livePreviewKey === SkinElementKey.INFOBAR_LEAN)
      ? this.livePreviewX : this.posXOf(SkinElementKey.INFOBAR_LEAN);
  }

  /** 预览层的元素槽位（与渲染层同一条 selToSlot 通路） */
  private lpSlot(key: string): SkinSlot | null {
    return SkinStore.selToSlot(SkinStore.elemSel(key), NightMode.isDarkSurface());
  }

  /** 预览层素材源（file:// 直用；rawfile 相对路径包 $rawfile —— 与 ReaderPage3.skinSrc 同口径） */
  private lpSrc(slot: SkinSlot): string | Resource {
    const p: string = slot.resolvedPath ?? '';
    return p.startsWith('file://') ? p : $rawfile(p);
  }

  /** 预览层纯读法：该元素是否画图片素材（@Builder 里不做局部语句，判定全在函数侧） */
  private lpHasImg(key: string): boolean {
    const slot: SkinSlot | null = this.lpSlot(key);
    if (slot === null || slot.type === SkinAssetType.CODE) {
      return false;
    }
    return (slot.resolvedPath ?? '').length > 0;
  }

  /** 预览层纯读法：code 通道底色（无槽位/图片素材 = 透明） */
  private lpColor(key: string): string {
    const slot: SkinSlot | null = this.lpSlot(key);
    if (slot === null || slot.type !== SkinAssetType.CODE) {
      return 'transparent';
    }
    return slot.color ?? 'transparent';
  }

  /** 预览层纯读法：图片源（lpHasImg 为 true 才调用） */
  private lpImg(key: string): string | Resource {
    const slot: SkinSlot | null = this.lpSlot(key);
    return slot !== null ? this.lpSrc(slot) : '';
  }

  /** 预览层单元素矩形（key 分派；被拖动元素加高亮描边） */
  @Builder
  lpRect(key: string, x: number, y: number, w: number, h: number, isBorder: boolean) {
    if (isBorder) {
      Column()
        .width(w).height(h)
        .border({
          width: 2,
          color: this.livePreviewKey === key ? '#007DFF' : 'rgba(127,127,127,0.8)',
          style: BorderStyle.Dashed
        })
        .borderRadius(6)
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
        width: this.livePreviewKey === key ? 2 : 1,
        color: this.livePreviewKey === key ? '#007DFF' : 'rgba(127,127,127,0.5)',
        style: this.livePreviewKey === key ? BorderStyle.Solid : BorderStyle.Dashed
      })
      .borderRadius(6)
      .opacity(0.75)
    }
  }

  /** 全尺寸半透明模拟阅读层：页背景 + 各元素真实落点（几何真源与阅读页同源） */
  @Builder
  livePreviewLayer() {
    Stack() {
      // 半透明遮罩（压暗面板内容，模拟层浮起）
      Column()
        .width('100%').height('100%')
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.35)')
      // 模拟阅读页画布（全尺寸）
      Stack() {
        // 上下留白带（当前选择，落盘/实时竖向位置）
        this.lpRect(SkinElementKey.BAND_TOP, 0, this.lpY(SkinElementKey.BAND_TOP),
          this.lpW(), scrollTopInsetVp(), false)
        this.lpRect(SkinElementKey.BAND_BOTTOM, 0,
          this.lpH() - scrollBottomInsetVp() + this.lpY(SkinElementKey.BAND_BOTTOM),
          this.lpW(), scrollBottomInsetVp(), false)
        // 阅读区框素材 + 正文·边框（同基准矩形，线框/素材可对齐叠开）
        this.lpRect(SkinElementKey.TEXT_FRAME,
          this.lpTextLeft() - 16, scrollTopInsetVp() - 16 + this.lpY(SkinElementKey.TEXT_FRAME),
          this.lpTextW() + 32,
          Math.max(2, (this.lpH() - scrollBottomInsetVp()) - (scrollTopInsetVp() - 16))
            + this.lpY(SkinElementKey.TEXT_FRAME), false)
        this.lpRect(SkinElementKey.TEXT_BORDER,
          this.lpTextLeft() - 16, scrollTopInsetVp() - 16 + this.lpY(SkinElementKey.TEXT_BORDER),
          this.lpTextW() + 32,
          Math.max(2, (this.lpH() - scrollBottomInsetVp()) - (scrollTopInsetVp() - 16))
            + this.lpY(SkinElementKey.TEXT_BORDER), true)
        // 信息窗传统底板（按当前信息窗位置上/下态）+ 边框
        this.lpRect(SkinElementKey.INFOBAR_BG_TOP, this.lpTextLeft() - 16,
          this.lpInfoBandY() + this.lpY(SkinElementKey.INFOBAR_BG_TOP),
          this.lpTextW() + 32, 18, false)
        this.lpRect(SkinElementKey.INFOBAR_BORDER, this.lpTextLeft() - 16,
          this.lpInfoBandY() + this.lpY(SkinElementKey.INFOBAR_BORDER),
          this.lpTextW() + 32, 18, true)
        // 跃显（方形 48vp；横位实时；趴伏位置按面板设置）
        this.lpRect(SkinElementKey.INFOBAR_LEAN,
          this.lpTextLeft() - 16 + (this.lpTextW() + 32 - 48) * this.lpX() / 100,
          this.skinLeanPos === 0
            ? this.lpInfoBandY() - 48
            : this.lpInfoBandY() + 18,
          48, 48, false)
      }
      .width('100%').height('100%')
      // 提示条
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

  /**
   * 预览面包屑胶囊（悬浮右下角；示例书打开真实阅读器）。
   * ⚠️⚠️ **`.overlay()` 的 builder 根节点必须给显式宽高**（工程留档两处：
   * `readStatistics.ets:151` / `ShareGuideTip.ets:88`）——不给尺寸会被 overlay
   * 撑到整屏大、且吃掉全部命中测试（2026-11-12 真机反馈「覆盖了大部分屏幕」即此坑）。
   * ⇒ 显式 72×34 + `clip(true)` + `HitTestMode.Transparent`（AgentEntryFab.ets:141-167
   *   同款三件套：裁剪到声明尺寸 + 不阻塞兄弟/祖先命中，点胶囊外仍可滚动面板）。
   */
  @Builder
  previewFab() {
    Row({ space: 5 }) {
      SymbolGlyph($r('sys.symbol.eye'))
        .fontSize(14)
        .fontColor([NightMode.isDarkSurface() ? 'rgba(19,19,19,0.9)' : '#FFFFFF'])
      Text('预览')
        .fontSize(13)
        .fontWeight(500)
        .fontColor(NightMode.isDarkSurface() ? 'rgba(19,19,19,0.9)' : '#FFFFFF')
    }
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .width(72)
    .height(34)
    // 底部让位悬浮 dock + 抬 12vp（原 overlay offset 语义，2026-11-15 随面板悬浮层合并进 Stack）
    .margin({
      right: 16,
      bottom: ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight) + 12
    })
    .borderRadius(17)
    .backgroundColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.92)' : 'rgba(0,0,0,0.8)')
    .shadow({ radius: 10, color: 'rgba(0,0,0,0.25)', offsetY: 3 })
    .clip(true)
    .hitTestBehavior(HitTestMode.Transparent)
    .onClick(() => {
      Haptics.tap();
      this.openSkinPreview()
    })
  }
}
