/**
 * 主题页 ·「阅读器」页签 · 阅读皮肤面板（2026-11-06 v2 按元素模型）。
 *
 * 用户拍板的设计（对话原话归纳）：
 * · 主题页页签切「设置主题 / 阅读器」（像书架「全部/最近/分组」，同款 GlassSegment）；
 * · 阅读器皮肤 = **按元素**定义：正文区域 / 信息窗区域 / 顶部留白 / 底部留白，
 *   每个元素独立选「预制元素」（来自皮肤包库）或「自定义导入」（本机图片）或「无」；
 * · 元素只是穿在自己区域上的层，**整体背景永远跟随阅读器真实背景**（不冲突，真机已证）；
 * · 「预设方案」= 一键四元素整套换装（方便测试），与按元素选择并存，元素选择覆盖方案。
 * 弹窗/按钮全部按 `docs/标准-弹窗与按钮统一规范.md`（@CustomDialog + DialogHost + 材质四件套
 * + Haptics.tap）。持久化：SkinStore 按元素选择表（`readerSkinElemSel`，PersistentStorage）；
 * 总开关与设置页暗门组同一键（`SET_READER_SKIN_ON`）。阅读页进场读一次（不热切）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Haptics } from '../../../common/utils/Haptics';
import MySetConstants from '../../../common/constants/MySetConstants';
import { SkinAssetType, SkinElementKey, SkinPack, SkinSlot, skinElemCropRatio } from '../../../common/theme/SkinCore';
import { SkinElemSel, SkinElemSize, SkinStore } from '../../../common/theme/SkinStore';
import ImmersiveMaterialUtil, { MaterialColumnModifier } from '../../../common/utils/ImmersiveMaterialUtil';
import UiMotion from '../../../common/utils/UiMotion';
import { PreferencesUtil } from '@pura/harmony-utils';
import { pickerAvatar } from '../../../common/utils/photoViewPicker';
import { DialogHost } from '../../../common/dialog/DialogHost';
import { NightMode } from '../../../common/utils/NightMode';
import { CropEditorDialog } from './CropEditorDialog';
import MarkToolButton from '../../../componets/common/MarkToolButton';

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

      Text('它只换阅读页的"外观层"：正文区边框、信息窗底板（传统=包裹 / 跃显=趴伏贴纸）、上下留白带。'
        + '每个元素可以单独选预制款式或导入本机图片，也可以选「无」＝那块透出阅读页真实背景。')
        .fontSize(14)
        .lineHeight(22)

      Text('· 整页背景永远跟随阅读器现有的背景设置，元素不会与它冲突；\n'
        + '· 改完进阅读页生效（阅读中途不热切）；\n'
        + '· 总开关也在 我的-设置-听书引擎（进阶） 里，两边是同一个开关。')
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

/** 元素组定义（面板按组渲染；keys[0] 是该组的"选择存储键"，信息窗一组写两个键） */
interface SkinGroupDef {
  title: string;
  keys: string[];
}

/**
 * 上下微调步进器（2026-11-08 用户拍板）：−/+ 点按（步进 1vp）+ 直接输入。
 * ⚠️ 独立子组件持有自己的输入文本状态 —— 父面板 ForEach 的 key **不含**偏移值
 * （否则每敲一个字符整卡重建、输入框丢焦点，2026-11-05 弹窗同类的教训）。
 * 提交收敛 ±50vp；0 = 元素原位，正 = 下移（渲染层 skinOffY 消费）。
 */
@Component
struct OffsetStepper {
  /** 初始值（vp） */
  @Prop value: number = 0
  /** 提交回调（必填形参 + 默认空实现，规避 ArkTS「可选函数形参误判」坑） */
  onCommit: (v: number) => void = (_v: number): void => {}
  @State private text: string = '0'

  aboutToAppear(): void {
    this.text = String(this.value);
  }

  private clampV(n: number): number {
    return Math.max(-50, Math.min(50, Math.round(n)));
  }

  private step(delta: number): void {
    const cur: number = parseInt(this.text, 10);
    const v: number = this.clampV((isNaN(cur) ? 0 : cur) + delta);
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
  /** 总开关（与设置页暗门组同一 Preferences 键） */
  @State skinOn: boolean = false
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
   * 留白带「等比平铺」开关（2026-11-06 A/B，与设置页暗门组同一 Preferences 键）。
   * 关（默认）= 素材整图拉进带区（现状）；开 = 按原比例横向平铺（不变形、一屏单元更少）。
   * 放在这里是为了**试用时不用去解锁暗门组**；两处读写同一个键，改一边即同步。
   */
  @State skinTile: boolean = false
  /** 按元素选择表（原始 JSON；@StorageProp 驱动重渲染，选中态读 SkinStore.elemSel） */
  @StorageProp('readerSkinElemSel') selsRaw: string = '[]'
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
  /** 手势条高度：滚动内容底部让位悬浮 dock（2026-11-06 用户反馈「底部留白卡到 dock 点不到」） */
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0

  aboutToAppear(): void {
    this.skinOn = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_ON, false) as boolean;
    this.skinTile = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_TILE, false) as boolean;
    // infoWinOn 不在这里读：它是 @StorageProp 订阅（总线范式，见字段注释）
    this.skinLeanPos = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_LEAN_POS, 0) as number;
  }

  /** 元素组定义（信息窗拆「传统=包裹」与「跃显=趴伏」两行，2026-11-07；传统一组写 top+bottom 两键） */
  private groups(): SkinGroupDef[] {
    return [
      { title: '正文区域', keys: [SkinElementKey.TEXT_FRAME] },
      { title: '信息窗·传统（包裹）', keys: [SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BG_BOTTOM] },
      { title: '信息窗·跃显（趴伏）', keys: [SkinElementKey.INFOBAR_LEAN] },
      { title: '顶部留白', keys: [SkinElementKey.BAND_TOP] },
      { title: '底部留白', keys: [SkinElementKey.BAND_BOTTOM] }
    ];
  }

  /** 是否信息窗家族组（传统 + 跃显；设置关信息窗时一并禁用） */
  private isInfoDef(def: SkinGroupDef): boolean {
    return def.keys[0] === SkinElementKey.INFOBAR_BG_TOP || def.keys[0] === SkinElementKey.INFOBAR_LEAN;
  }

  /** 是否跃显组（唯一单键的信息窗组，带趴伏位置切换） */
  private isLeanDef(def: SkinGroupDef): boolean {
    return def.keys[0] === SkinElementKey.INFOBAR_LEAN;
  }

  /** 跃显位置切换（Preferences 落盘；渲染层阅读页进场读一次） */
  private setLeanPos(pos: number): void {
    this.skinLeanPos = pos;
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_LEAN_POS, pos);
    this.getUIContext().getPromptAction().showToast(
      { message: pos === 0 ? '跃显已放到信息窗上方' : '跃显已放到信息窗下方' });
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

  /** 预制元素 chip 的选中判定：来源包一致即选中 */
  private chipSelected(keys: string[], packId: string): boolean {
    const sel: SkinElemSel | null = this.groupSel(keys);
    return sel !== null && sel.sourcePack === packId;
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
   * 任意选择动作前确保总开关打开（用户拍板的开关语义：关=完全恢复原版，开=出现皮肤；
   * 选择了元素却没开开关 = 无效操作，自动代开）。
   */
  private ensureOn(): void {
    if (!this.skinOn) {
      this.skinOn = true;
      PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_ON, true);
    }
  }

  /** 对一组键写同一个选择（预制） */
  private applyPresetToGroup(def: SkinGroupDef, pack: SkinPack): void {
    this.ensureOn();
    const slot: SkinSlot | null = SkinStore.resolve(pack, def.keys[0], NightMode.isDarkSurface());
    for (let i = 0; i < def.keys.length; i++) {
      if (slot === null) {
        SkinStore.setElemSel(def.keys[i], null);
        continue;
      }
      const sel: SkinElemSel = {
        key: def.keys[i], type: slot.type,
        asset: slot.asset, sourcePack: pack.id,
        color: slot.color, colorEnd: slot.colorEnd, slice: slot.slice
      };
      SkinStore.setElemSel(def.keys[i], sel);
    }
    this.getUIContext().getPromptAction().showToast(
      { message: '「' + pack.name + '」已应用到' + def.title + '，进阅读页生效' });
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
        hilog.info(0x0000, 'testTag', '[SkinImport] openSync ok at attempt %{public}d', i + 1);
        return f.fd;
      } catch (e) {
        lastErr = String(e);
        hilog.warn(0x0000, 'testTag', '[SkinImport] openSync attempt %{public}d failed: %{public}s',
          i + 1, lastErr);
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
   * ⚠️ [SkinImport] 探针：问题闭环后统一删除。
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
    hilog.info(0x0000, 'testTag', '[SkinImport] read %{public}d byte(s) from picker fd', total);
    return out.buffer;
  }

  /**
   * 自定义导入（2026-11-08 第二轮重做）：选图 → **openSync(uri) + readSync 读全量字节**
   * （官方指南第 5-6 步）→ 固定比例裁剪器（CropEditorDialog，比例 = skinElemCropRatio）
   * → 裁好落盘进素材库并自动应用。库满 5 张直接拦截。
   * ⚠️ [SkinImport]/[SkinCrop] 探针：问题闭环后统一删除。
   */
  private importCustom(def: SkinGroupDef): void {
    const k: string = def.keys[0];
    if (SkinStore.customLibFull(k)) {
      this.getUIContext().getPromptAction().showToast(
        { message: '素材已满 5 张：长按缩略图删除后才能继续导入' });
      return;
    }
    pickerAvatar().then((uris: string[]) => {
      hilog.info(0x0000, 'testTag', '[SkinImport] picker resolved: %{public}d uri(s), first=%{public}s',
        uris.length, uris.length > 0 ? uris[0] : '(none)');
      if (uris.length === 0) {
        return;
      }
      this.ensureOn();
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const libDir: string = ctx.filesDir + '/skins/custom/lib';
      // ⚠️ 探针（2026-11-08 第三轮）：写盘 ENOENT 实锤父目录未建 ⇒ mkdir 结果必须留痕
      try {
        fs.accessSync(libDir);
        hilog.info(0x0000, 'testTag', '[SkinImport] libDir exists: %{public}s', libDir);
      } catch (e) {
        try {
          fs.mkdirSync(libDir, true);
          hilog.info(0x0000, 'testTag', '[SkinImport] libDir created: %{public}s', libDir);
        } catch (e2) {
          hilog.error(0x0000, 'testTag', '[SkinImport] libDir mkdir FAILED: %{public}s', String(e2));
        }
      }
      this.openPickerUriWithRetry(uris[0]).then((fd: number): void => {
        let buf: ArrayBuffer = new ArrayBuffer(0);
        try {
          buf = this.readAllFromFd(fd);
        } finally {
          fs.closeSync(fd);
        }
        if (buf.byteLength <= 0) {
          hilog.error(0x0000, 'testTag', '[SkinImport] picker fd read 0 bytes');
          this.getUIContext().getPromptAction().showToast({ message: '读取所选图片失败，请重试' });
          return;
        }
        const dest: string = libDir + '/' + k + '_' + Date.now() + '.png';
        const ratio: number = skinElemCropRatio(k);
        hilog.info(0x0000, 'testTag', '[SkinImport] opening crop editor: ratio=%{public}s dest=%{public}s',
          String(ratio), dest);
        this.openCropEditor(def, buf, dest, ratio);
      }).catch((e: Object): void => {
        hilog.error(0x0000, 'testTag', '[SkinImport] open/read failed finally: %{public}s', String(e));
        this.getUIContext().getPromptAction().showToast({ message: '读取所选图片失败，请重试' });
      });
    }).catch((e: Object): void => {
      hilog.error(0x0000, 'testTag', '[SkinImport] picker failed: %{public}s', String(e));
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
    hilog.info(0x0000, 'testTag', '[SkinImport] DialogHost.open returned (no throw)');
  }

  /** 裁剪完成：进素材库（满则拦截）并自动应用为该元素当前素材（info 组双键镜像） */
  private applyImported(def: SkinGroupDef, path: string): void {
    const k: string = def.keys[0];
    const idx: number = SkinStore.addCustomLib(k, path);
    if (idx < 0) {
      this.getUIContext().getPromptAction().showToast(
        { message: '素材已满 5 张：长按缩略图删除后才能继续导入' });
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

  /** 应用素材库缩略图（弹窗回调；MarkToolButton 已带震动，此处不再重复） */
  private applyLibItem(def: SkinGroupDef, index: number): void {
    const k: string = def.keys[0];
    const lib: string[] = SkinStore.customLib(k);
    if (index < 0 || index >= lib.length) {
      return;
    }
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

  /** 该组是否有「增宽/增高」行（用户拍板：只有 信息窗·传统 与 正文区域/框） */
  private hasSizeRow(def: SkinGroupDef): boolean {
    return def.keys[0] === SkinElementKey.TEXT_FRAME
      || def.keys[0] === SkinElementKey.INFOBAR_BG_TOP;
  }

  /** 写增宽（增高读观察态现值不动） */
  private setSizeW(def: SkinGroupDef, dw: number): void {
    SkinStore.setElemSize(def.keys[0], dw, this.sizeDhOf(def.keys[0]));
  }

  /** 写增高（增宽读观察态现值不动） */
  private setSizeH(def: SkinGroupDef, dh: number): void {
    SkinStore.setElemSize(def.keys[0], this.sizeDwOf(def.keys[0]), dh);
  }

  /** 一键整套方案：全部四组来自同一个包；'' = 清空四组（默认外观） */
  private applyWholePack(packId: string): void {
    Haptics.tap();
    this.ensureOn();
    SkinStore.applyPresetPack(packId);
    const tip: string = packId === '' ? '已恢复默认外观' : '整套方案已应用，进阅读页生效';
    this.getUIContext().getPromptAction().showToast({ message: tip });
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

  private textColor(): string {
    return NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.72)' : 'rgba(0, 0, 0, 0.62)';
  }

  private subTextColor(): string {
    return NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.45)' : 'rgba(0, 0, 0, 0.45)';
  }

  /** 预设方案卡（与主题色板瓦片同构） */
  @Builder
  packCard(id: string, name: string, previewColor: string, active: boolean) {
    Column({ space: 8 }) {
      Column() {
        if (active) {
          Text('使用中')
            .fontSize(9)
            .fontColor('#fff')
            .backgroundColor('#ef4444')
            .textAlign(TextAlign.Center)
            .lineHeight(14)
            .width(39)
            .height(14)
            .borderRadius({ topRight: 8, bottomLeft: 8 })
            .position({ right: 0, top: 0 })
        }
      }
      .width('100%')
      .aspectRatio(167 / 77)
      .constraintSize({ minHeight: 77 })
      .borderRadius(8)
      .backgroundColor(previewColor)
      .border({
        width: active ? 2 : 1,
        color: active ? 'rgba(0,0,0,0.45)' : 'rgba(0,0,0,0.15)'
      })
      Text(name)
        .fontSize(14)
        .height(22)
        .lineHeight(22)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width(140)
    .onClick(() => {
      this.applyWholePack(id)
    })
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
        Text('信息窗（传统 / 跃显）')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.subTextColor())
        Blank()
        Text('不可用')
          .fontSize(11)
          .fontColor(this.subTextColor())
      }
      .width('100%')

      Text('已在 我的-设置 中关闭「阅读器信息窗」；打开该开关后才能设置信息窗皮肤（传统 / 跃显）。')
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

  /** 单个元素组：标题 + 当前来源 + chip 行；withLeanPos = 跃显组追加「趴伏位置」切换 */
  @Builder
  groupSection(def: SkinGroupDef, withLeanPos: boolean) {
    Column({ space: 8 }) {
      Row() {
        Text(def.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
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
          ForEach(SkinStore.visiblePacks(), (pack: SkinPack) => {
            if (SkinStore.resolve(pack, def.keys[0], NightMode.isDarkSurface()) !== null) {
              this.selChip(pack.name, this.chipSelected(def.keys, pack.id), (): void => {
                this.applyPresetToGroup(def, pack)
              })
            }
          }, (pack: SkinPack) => pack.id + '_' + this.selsRaw)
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

      // 自定义素材库（2026-11-08）：点按应用，长按删除并自动前移补位；最多 5 张。
      // 2026-11-08 溢出整治：横向可滑（与上方 chips 行同款），5 张缩略图在窄屏不挤爆
      if (SkinStore.customLib(def.keys[0]).length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            Text('素材库')
              .fontSize(12)
              .fontColor(this.subTextColor())
            ForEach(SkinStore.customLib(def.keys[0]), (p: string, i: number) => {
              Stack({ alignContent: Alignment.BottomEnd }) {
                Image(p)
                  .width(40)
                  .height(40)
                  .borderRadius(8)
                  .objectFit(ImageFit.Cover)
                  .border({
                    width: this.isCustomSel(def.keys) && this.groupSel(def.keys)?.customPath === p ? 2 : 1,
                    color: this.isCustomSel(def.keys) && this.groupSel(def.keys)?.customPath === p
                      ? 'rgba(0,0,0,0.55)' : 'rgba(0,0,0,0.15)'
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

      // 上下微调（2026-11-08）：以元素原位为 0，±50vp，正=下移；阅读页进场读一次（不热切）。
      // 2026-11-08 溢出整治：横向可滑（chips 行同款）
      Scroll() {
        Row({ space: 8 }) {
          Text('上下微调')
            .fontSize(12)
            .fontColor(this.subTextColor())
          OffsetStepper({
            value: this.offsetOf(def.keys[0]),
            onCommit: (v: number): void => {
              SkinStore.setElemOffsetY(def.keys[0], v);
            }
          })
          Text('0=原位 · 正=下移（vp）')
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

      // 增宽/增高（2026-11-08 用户拍板）：信息窗·传统 与 正文区域（框）专用，
      // 对称增减（中心不动），±50vp；用户传入图片想高矮胖瘦自己调节。
      // 2026-11-08 溢出整治：横向可滑（chips 行同款），「对称缩放」尾注按用户要求删除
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

      // 图层排布（2026-11-08）：1=最顶 4=最底，默认全 1；信息窗/框与留白真交叉时由它定上下。
      // 2026-11-08 溢出整治：横向可滑（chips 行同款）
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

      // 跃显组专属：趴伏位置（0=信息窗上方 / 1=下方，规范 §2.3 锚点公式）
      if (withLeanPos) {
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
        // ── 总开关行（与设置页暗门组同一键；关 = 全部元素零渲染 = 改动前外观）────────
        Row() {
          Column({ space: 3 }) {
            Text('启用阅读皮肤')
              .fontSize(15)
              .fontColor(this.textColor())
            Text('关闭 = 完全恢复原版外观（所有皮肤元素不渲染）；任意选择会自动打开')
              .fontSize(11)
              .fontColor(this.subTextColor())
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Toggle({ type: ToggleType.Switch, isOn: this.skinOn })
            .selectedColor('rgba(0,0,0,0.55)')
            .onChange((on: boolean) => {
              Haptics.tap();
              this.skinOn = on;
              PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_ON, on);
            })
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')

        // ── 留白带等比平铺（2026-11-06 A/B，与设置页暗门组同一个键）──────────────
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
            })
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(255,255,255,0.55)')

        // ── 预设方案（一键整套）──────────────────────────────────────────────────
        Row() {
          Text('预设方案')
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

        Scroll() {
          Row({ space: 12 }) {
            this.packCard('', '默认外观', NightMode.isDarkSurface() ? '#2A2D31' : '#ECEFF1',
              SkinStore.elemSels().length === 0)
            ForEach(SkinStore.visiblePacks(), (pack: SkinPack) => {
              this.packCard(pack.id, pack.name, pack.previewColor ?? '#ECEFF1',
                this.chipSelected([SkinElementKey.BAND_TOP], pack.id))
            }, (pack: SkinPack) => pack.id + '_' + this.selsRaw)
          }
          .alignItems(VerticalAlign.Top)
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .align(Alignment.Start)

        // ── 四元素独立选择 ──────────────────────────────────────────────────────
        Text('按元素选择（可混搭，也可导入本机图片）')
          .fontSize(13)
          .fontColor(this.subTextColor())
          .width('100%')

        ForEach(this.groups(), (def: SkinGroupDef) => {
          // 2026-11-07：设置里关闭了「阅读器信息窗」⇒ 信息窗家族（传统+跃显）整体禁用：
          // 只在传统行位置出一张禁用说明卡（文案覆盖两行），跃盛行不出现 —— chip 全部摸不到。
          if (this.isInfoDef(def) && !this.infoWinOn) {
            if (!this.isLeanDef(def)) {
              this.infoWinDisabledCard()
            }
          } else {
            this.groupSection(def, this.isLeanDef(def))
          }
        }, (def: SkinGroupDef) =>
          def.title + '_' + this.selsRaw
          + (this.isInfoDef(def) ? '_' + String(this.infoWinOn) : '')
          + (this.isLeanDef(def) ? '_' + String(this.skinLeanPos) : '')
          // 2026-11-08 统一规范：key 全量拼观察串（layerOf/offsetOf/sizeOf 渲染读观察态，
          // SkinStore 静态读只在写入口侧）——任一表写盘 ⇒ key 变 ⇒ 卡片确定性重建
          + '_L' + this.layersRaw
          + '_O' + this.offsetsRaw
          + '_S' + this.sizesRaw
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
  }
}
