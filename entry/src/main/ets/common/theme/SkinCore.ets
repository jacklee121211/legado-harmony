/**
 * 主题皮肤系统 · 元素注册表核心（2026-11-06，P1.2）。
 *
 * 规范：`docs/主题皮肤系统-设计规范与交接-2026-11-06.md`（§3 元素注册表 / §4 皮肤包格式 / §5 层序）。
 * 本文件只定义「有哪些元素 / 皮肤槽位长什么样」；
 * ⚠️ 区域几何**一律由消费侧调用既有函数**（`ReaderCalibMath` 的 inset/宽度函数与
 * `ReaderPage3` 的信息条私有函数）——本文件禁止出现 88/62/0.861/12/8/18/20 任何一个对齐常量
 * （AGENTS §5.8 单一通路：常量历史上反复微调，抄了必错位）。
 *
 * 消费方：`SkinStore`（解析/回落）、`ReaderPage3.SkinLayers()`（渲染）、`Index` / `ListenDock`（图标，P3）。
 */

/** 皮肤素材通道（规范 §4.2 三型 + symbol-ttf，P3 启用） */
export class SkinAssetType {
  /** 纯色/渐变：零素材，color（渐变再加 colorEnd） */
  static readonly CODE: string = 'code';
  /** 位图：PNG/JPG，九宫格或整体拉伸；不可染色（Index.ets PNG fillColor 实测不生效） */
  static readonly IMAGE: string = 'image';
  /** 矢量：**按原图渲染，不做主题染色**（2026-11-13 起与位图同路径渲染；需要随主题变色用 `code`） */
  static readonly SVG: string = 'svg';
  /** 自定义 symbol 字体：整包注册（symbolRegister），P3 + 真机验证后启用 */
  static readonly SYMBOL_TTF: string = 'symbol-ttf';
}

/**
 * 元素 key（规范 §3.1 注册表 v1）。
 * ⚠️ 新增/改名元素：先改规范文档再改这里（口径变更先文档后代码）。
 */
export class SkinElementKey {
  /** 顶部留白带（矩形：0..scrollTopInsetVp，全宽） */
  static readonly BAND_TOP: string = 'reader.band.top';
  /** 底部留白带（矩形：屏高−scrollBottomInsetVp..屏高，全宽） */
  static readonly BAND_BOTTOM: string = 'reader.band.bottom';
  /** 阅读区框（正文矩形外扩 insetExtraVp 的边框/四角装饰层） */
  static readonly TEXT_FRAME: string = 'reader.text.frame';
  /** 阅读区芯（正文后填充；RK 档实际由 themeColor 承担，见规范 §5.2 方案 A） */
  static readonly TEXT_FILL: string = 'reader.text.fill';
  /** 信息条底板·上态（infoWinPos==0 时挂；渲染矩形四边外扩 insetExtraVp，规范 §3.1） */
  static readonly INFOBAR_BG_TOP: string = 'reader.infobar.bg.top';
  /** 信息条底板·下态（infoWinPos==1 时挂；同上外扩） */
  static readonly INFOBAR_BG_BOTTOM: string = 'reader.infobar.bg.bottom';
  /**
   * 信息条跃显贴纸（2026-11-07 用户拍板，规范 §3.1）：不包裹信息窗，素材底缘（或顶缘）
   * 锚定在底板/行带外缘 —— 顶部形态 = 素材显示在信息窗上方，像"趴着的小恐龙"。
   * 单键不分上下：素材不翻转，位置由 `setReaderSkinLeanPos` 锚点决定；与传统可同时开启（无缝拼接）。
   */
  static readonly INFOBAR_LEAN: string = 'reader.infobar.lean';
  /**
   * 信息窗·边框（2026-11-10 用户拍板，规范 §3.1）：线框式装饰层，**code 通道专用**
   * （无素材选择）——虚线/实线、线粗（1~10vp）、线色（#AARRGGBB 含不透明度）、
   * 圆角（0~50vp）整份存 `readerSkinElemBorder` 表（SkinStore）；增宽/增高/上下微调/
   * 图层复用既有三表（key 独立）。与传统底板（包裹素材）、跃显（趴伏图标）相互独立，
   * 可同开可单开；渲染矩形与传统底板同基准（正文区宽 + 左右外扩）。
   */
  static readonly INFOBAR_BORDER: string = 'reader.infobar.border';
  /**
   * 正文·边框（2026-11-15 用户拍板）：与「信息窗·边框」**完全同款**的配置型线框，
   * 框住**正文显示区**（渲染矩形与 `reader.text.frame` 素材框同基准：正文区宽 +
   * insetExtra 16 外扩，两者可同开对齐）。线型/线粗/线色/圆角整份存
   * `readerSkinElemBorder` 表（key 独立）；增宽/增高/竖向位置/图层复用三表。
   * ⚠️ 配置型元素（无素材）——**主题包不可配置**（不在安装器 knownKeys，
   * manifest 写此 key 走"未知元素"整包拒绝）；不受信息窗主开关门禁（属正文区域）。
   */
  static readonly TEXT_BORDER: string = 'reader.text.border';
  // ── 以下图标类 key：P3 启用（symbol-ttf / svg 通道） ──────────────────────
  /** 主页页签图标：shelf / theme / settings / mine */
  static readonly DOCK_ICON_SHELF: string = 'dock.icon.shelf';
  static readonly DOCK_ICON_THEME: string = 'dock.icon.theme';
  static readonly DOCK_ICON_SETTINGS: string = 'dock.icon.settings';
  static readonly DOCK_ICON_MINE: string = 'dock.icon.mine';
  /** 听书 minibar 图标：上一章/播放/暂停/下一章/关闭 */
  static readonly MINIBAR_ICON_PREV: string = 'dock.minibar.icon.prev';
  static readonly MINIBAR_ICON_PLAY: string = 'dock.minibar.icon.play';
  static readonly MINIBAR_ICON_PAUSE: string = 'dock.minibar.icon.pause';
  static readonly MINIBAR_ICON_NEXT: string = 'dock.minibar.icon.next';
  static readonly MINIBAR_ICON_CLOSE: string = 'dock.minibar.icon.close';
  /** 信息窗内容图标（日/月/电量族/书签/防窥眼）：P3 按同前缀扩展 */
  static readonly INFOBAR_ICON_MOON: string = 'reader.infobar.icon.moon';
  static readonly INFOBAR_ICON_SUN: string = 'reader.infobar.icon.sun';
  static readonly INFOBAR_ICON_BOOKMARK: string = 'reader.infobar.icon.bookmark';
  static readonly INFOBAR_ICON_BOOKMARK_FILL: string = 'reader.infobar.icon.bookmark.fill';
  static readonly INFOBAR_ICON_EYE: string = 'reader.infobar.icon.eye';
  static readonly INFOBAR_ICON_EYE_SLASH: string = 'reader.infobar.icon.eye.slash';
}

/** 九宫格边宽（vp）。对应 `Image.resizable({ slice: EdgeWidths })`，SDK `image.d.ts` 明示单位 vp。 */
export interface SkinSlice {
  top: number;
  right: number;
  bottom: number;
  left: number;
}

/**
 * 单个元素的皮肤槽位（manifest `elements` 数组的一项）。
 * 逐元素缺省回落：解析器对没配到的 key 返回 null ⇒ 渲染层跳过 = 用默认外观。
 */
export interface SkinSlot {
  /** SkinElementKey 之一 */
  key: string;
  /** SkinAssetType 之一 */
  type: string;
  /** CODE 通道：纯色值（#RRGGBB/#AARRGGBB） */
  color?: string;
  /** CODE 通道渐变第二色；给了 = color→colorEnd 线性渐变，不给 = 纯色 */
  colorEnd?: string;
  /** IMAGE/SVG/SYMBOL_TTF 通道：rawfile 相对路径或 file:// 沙箱路径 */
  asset?: string;
  /** IMAGE 通道九宫格（vp）；缺省 = 整体拉伸（objectFill） */
  slice?: SkinSlice;
  /**
   * 仅 TEXT_FRAME：四周向外冗余（vp）。默认 16 —— 依据规范 §2.6 实测：
   * 12.2 横屏 RK 横滑正文比模型矩形每侧宽 15.1vp，16 = 偏差 + 余量，圆角不压墨迹。
   * 2026-11-07 起**对 INFOBAR_BG_TOP / INFOBAR_BG_BOTTOM 同样合法**（规范 §3.1）：
   * 信息条底板渲染矩形四边外扩，左右与阅读区框素材对齐（全局统一体），
   * 上下给花边包裹空间；语义不同（框=盖偏差，信息条=包裹），默认值同源。
   */
  insetExtraVp?: number;
  /** SYMBOL_TTF 通道：unicode 码位（如 '0x100016'，写进 string.json 后经 $r 引用） */
  glyph?: string;
  /**
   * 渲染期 objectFit 覆盖（2026-11-13 在线主题库）：`'fill'` = 整体拉伸 / `'cover'` = 等比裁切。
   * 缺省 = 空串 ⇒ 渲染层回落既有判据（`file://` ⇒ Cover / rawfile ⇒ Fill，见 `ReaderPage3.skinImgFit`）。
   * 为什么需要：**下载包/接续传包的素材在沙箱里（file://），但它们是按规范画布设计、要整体拉伸的**，
   * 不能沿用"自定义导入 ⇒ Cover"，否则留白带纹样会被裁掉边缘。
   */
  fit?: string;
  /**
   * 渲染期解析好的素材路径（2026-11-06 v2）：SkinStore.selToSlot 按选择来源计算——
   * 预制 = `skins/<包id>/<素材>`（配 $rawfile）；自定义 = file:// 沙箱路径（直接作 Image src）。
   * 下载包（`source = local`）= `file://<sandbox>/skins/<id>/<素材>`（同样是沙箱路径）。
   * 渲染层**只认这个字段**，不再自行拼包路径。
   */
  resolvedPath?: string;
}

/**
 * 皮肤包 manifest（规范 §4.1，formatVersion 现为 1）。
 * elements 用数组（ArkTS 友好，量级 ≤ 20，查找用 for 循环）。
 */
export interface SkinPack {
  formatVersion: number;
  id: string;
  name: string;
  author?: string;
  /** 预览主色（主题页皮肤卡片的色块底色，2026-11-06 UI 增补；缺省 = 中性灰） */
  previewColor?: string;
  /** 是否在选择 UI 中可见（2026-11-06：内置兜底包标 false，不出现在预设列表） */
  visible?: boolean;
  /** 亮色档元素表 */
  elements: SkinSlot[];
  /** 深色档可选；解析顺序 dark[key] → elements[key] → 无皮肤（规范 §4.1 回落链） */
  dark?: SkinSlot[];
  // ── 在线主题库（2026-11-13 新增，P1 起用）──────────────────────────────────
  /** 包**内容**版本（下载包必填；rawfile 内置包缺省 = 0）。更新检测 = 与目录里的 version 比 */
  version?: number;
  /** 最低 App `versionCode`（低于则整包隐藏/拒绝装载；缺省 0 = 不限） */
  minAppVersion?: number;
  /** 包体 zip 的 sha256（下载包必填；下载校验 + 接续传包校验用） */
  sha256?: string;
  /** 包体 zip 字节数（列表显示 + 上限判断；缺省 0 = 未知） */
  size?: number;
  /**
   * 来源：`'rawfile'`（内置，从 rawfile 加载）| `'local'`（在线主题库下载到沙箱）。
   * 缺省/空 = rawfile。`selToSlot()` 按它决定 resolvedPath 是 rawfile 相对路径还是 file:// 绝对路径。
   */
  source?: string;
}

/** 包来源：内置 rawfile */
export const SKIN_SOURCE_RAWFILE: string = 'rawfile';
/** 包来源：下载到沙箱（在线主题库） */
export const SKIN_SOURCE_LOCAL: string = 'local';
/** 单个皮肤包（zip）体积上限：**50MB**（2026-11-13 用户拍板；实测单个 9.35MB 资产可过河，留足余量） */
export const SKIN_PACK_MAX_BYTES: number = 50 * 1024 * 1024;
/** 解压后总大小上限（防 zip 炸弹）= 150MB */
export const SKIN_PACK_MAX_UNZIPPED_BYTES: number = 150 * 1024 * 1024;
/** 单包素材文件数上限 */
export const SKIN_PACK_MAX_FILES: number = 60;

/**
 * 目录/zip 里"文件名"的安全校验（2026-11-13，单一通路：安装器与目录都调它）。
 * 只允许 `[A-Za-z0-9][A-Za-z0-9._-]*`，且不含 `/`、`\`、`..` —— 防路径穿越。
 * @returns 安全则原样返回；不安全返回 ''
 */
export function skinSafeFileName(name: string): string {
  if (name.length === 0 || name.length > 128) {
    return '';
  }
  if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0 || name.indexOf('..') >= 0) {
    return '';
  }
  if (!new RegExp('^[A-Za-z0-9][A-Za-z0-9._-]*$').test(name)) {
    return '';
  }
  return name;
}

/** 当前 manifest 协议版本（解析时校验，不匹配即整包拒绝并回落默认） */
export const SKIN_FORMAT_VERSION: number = 1;

/**
 * 接续是否走**资产通道**传"相册导入的自定义素材"（2026-11-13 新增，接续缺口 A）。
 *
 * ⚠️ 默认值：**true（2026-11-13 真机双端实测通过：手机 SGT-AL10 API26 → 平板 MRO-W00 API24）**。
 * 实测日志（`docs/日志.md` 01:54:42）：源端 `buildSkinAssets: staged 1/1` → 对端
 * `stageSkinAssets: 1/1 ready` → `align: APPLIED verify=ok … cust=1 degraded=0`，
 * 平板阅读页出现与手机**同一张相册图**，信息窗位置/子项一致。
 * · 关闭时的语义：源端不采集、不对端声明槽位 ⇒ 与旧版本**逐字节一致**；
 * · 开启后的形状变化：DDO 多出 `skinAsset0..5` 六个**单资产根属性**
 *   （`commonType.Asset`，SDK `@ohos.data.commonType.d.ts:91-147`）。
 *   ⚠️ **不要改成 `commonType.Assets` 数组属性** —— 真机两轮实测：数组写法下资产*对象*
 *   能过河（name/path/size 都有）但**文件本体不过河**（`fs.accessSync` 恒 false）；
 *   单资产根属性写法一次通过。官方同口径：「如需同步多个资产，可将每个资产作为分布式
 *   数据对象的一个根属性实现」。
 * · 回退：改回 `false` 重新打包即可（单行开关，书文件通道零改动）。
 */
export const SKIN_ASSET_TRANSFER_ENABLED: boolean = true;

/** TEXT_FRAME 的默认四周冗余（vp）——数值依据见 SkinSlot.insetExtraVp 注释 */
export const SKIN_FRAME_INSET_EXTRA_VP_DEFAULT: number = 16;

/**
 * 信息条底板的默认左右外扩（vp，2026-11-08 修订）：与阅读区框同值（16）——
 * 左右与框素材严格对齐（用户拍板"模仿绝对显示区域，全局统一体"），规范 §2.3/§3.1。
 * ⚠️ **只作用左右**：2026-11-07 曾四边外扩，用户实测否决（「高度过于夸张，
 * 并且没有规避绝对显示区域」——纵向外扩会让底板越过框顶缘 72vp）⇒ 纵向恒不外扩。
 * manifest 可按包/按素材覆盖（SkinSlot.insetExtraVp）。
 */
export const SKIN_INFOBAR_INSET_EXTRA_VP_DEFAULT: number = 16;

/**
 * 跃显方形图标边长（vp，2026-11-10 用户拍板改版）：5:1 整条形态作废（旧形态下图标必须
 * 画在画布两端才能出现在信息条左/右，素材库缩略图也只能看到条的中段）——
 * 渲染为**正方形**（边长本值固定），图标大小靠裁剪器框选松紧控制（框得紧 = 内容大）；
 * 横向位置由 `readerSkinElemPosX`（0~100%）滑条控制，纵向锚点不变（规范 §2.3）。
 */
export const SKIN_LEAN_ICON_SIDE_VP: number = 48;

/**
 * VIP 预览（2026-11-16）：跃显素材副本的沙箱目录名 + 文件名。
 *
 * 为什么要有副本：预览包的跃显素材必须放在 rawfile（随包出），而「内容归一」渲染
 * （`SkinMedia.skinContentPixelMap`，只吃 file://）是跃显唯一的正确口径 —— rawfile 相对
 * 路径会走 `skinImgFit` 的方形 Cover 旧口径（横图被裁）。⇒ 预览开场把 rawfile 素材**同步**
 * 复制到沙箱，让预览与用户自定义导入共用**同一条**归一通路（单一通路）。
 * 两个常量由 `SkinPreviewBook`（写入方）与 `SkinStore`（读取方）共用，禁止各写一份字面量。
 */
export const SKIN_PREVIEW_DIR: string = 'skin_preview';
export const SKIN_PREVIEW_LEAN_FILE: string = 'lean.png';

/**
 * 信息窗·边框（2026-11-10）：code 通道线框的线型枚举。
 * 0 = 实线（BorderStyle.Solid）/ 1 = 虚线（BorderStyle.Dashed）；
 * 虚线工程先例：`CalibOverlay.ets`（`border style: BorderStyle.Dashed`）。
 */
export const SKIN_BORDER_STYLE_SOLID: number = 0;
export const SKIN_BORDER_STYLE_DASHED: number = 1;
/** 信息窗·边框：线粗收敛范围（vp） */
export const SKIN_BORDER_WIDTH_MIN_VP: number = 1;
export const SKIN_BORDER_WIDTH_MAX_VP: number = 10;
/** 信息窗·边框：圆角收敛范围（vp） */
export const SKIN_BORDER_RADIUS_MIN_VP: number = 0;
export const SKIN_BORDER_RADIUS_MAX_VP: number = 50;

/**
 * 在线主题库 · 子分类页签表（2026-11-15 改版，与面板元素组一一对应）：
 * · 总弹窗「主题包」页签 = 整套视角（全部包；应用走 `SkinStore.applyPresetPack` 部分包语义）；
 * · 其余页签 = **元素维度**：目录条目 `elems` 含组内任一 key 即成卡，
 *   点击 = 下载整包 + **只应用该组**（`SkinStore.applyPackGroup`，不碰组外元素）；
 * · 信息窗 = 传统包裹两 key 一组一卡（同面板「信息窗·传统」组语义）；
 * · 留白 = 顶/底**分卡独立应用**（素材有方向性：top 重心偏下缘、bottom 偏上缘，且包允许只配其一
 *   —— 用户 2026-11-15 拍板）。
 * 消费方：SkinStoreDialog（总弹窗页签）、ElementSkinDialog（元素皮肤弹窗的数据源同构）。
 */
export interface SkinCatalogGroup {
  /** 组名（页签内分组副标题；多数页签只有一组） */
  title: string;
  /** 组内元素 key（应用时逐 key 写入包内有槽位的，没槽位的跳过） */
  keys: string[];
}

export interface SkinCatalogTab {
  /** 页签名（不含「主题包」页签 —— 那是固定首签） */
  title: string;
  /** 页签内的组（每组独立成卡） */
  groups: SkinCatalogGroup[];
}

export const SKIN_CATALOG_TABS: SkinCatalogTab[] = [
  { title: '正文区域', groups: [{ title: '正文区域', keys: [SkinElementKey.TEXT_FRAME] }] },
  { title: '信息窗',
    groups: [{ title: '信息窗·包裹',
      keys: [SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BG_BOTTOM] }] },
  { title: '跃显', groups: [{ title: '跃显', keys: [SkinElementKey.INFOBAR_LEAN] }] },
  { title: '留白', groups: [
    { title: '顶部留白', keys: [SkinElementKey.BAND_TOP] },
    { title: '底部留白', keys: [SkinElementKey.BAND_BOTTOM] }
  ] }
];

/** 判断目录条目的 elems（元素 key 数组）是否覆盖一个组（含组内任一 key 即算） */
export function catalogElemsCover(elems: string[], keys: string[]): boolean {
  for (let i = 0; i < keys.length; i++) {
    for (let j = 0; j < elems.length; j++) {
      if (elems[j] === keys[i]) {
        return true;
      }
    }
  }
  return false;
}

/**
 * 子分类预览带的显示高度（vp，2026-11-15 用户要求"结合实际情况优化、比例不同、不要溢出"）：
 * 预览图按 **Contain 完整显示**（不裁切不变形），框高按元素真实形状收口 ——
 * 信息窗是 21.4:1 细长条（14vp）、留白 3.33:1（22vp）、正文区域 0.75 竖框（56vp 居中）、
 * 跃显 1:1 方形（64vp）。整包预览（主题包页签）无单一形状 ⇒ 中性 64vp。
 */
export function skinPreviewBandVp(groupTitle: string): number {
  switch (groupTitle) {
    case '信息窗·包裹':
      return 14;
    case '顶部留白':
    case '底部留白':
      return 22;
    case '正文区域':
      return 56;
    case '跃显':
      return 64;
    default:
      return 64;
  }
}

/** 元素 key 的展示短名（组名，如「顶部留白」；查不到 = 原文）——卡片「包含元素」chips 用 */
export function skinElemShortName(key: string): string {
  for (let t = 0; t < SKIN_CATALOG_TABS.length; t++) {
    const groups: SkinCatalogGroup[] = SKIN_CATALOG_TABS[t].groups;
    for (let g = 0; g < groups.length; g++) {
      for (let k = 0; k < groups[g].keys.length; k++) {
        if (groups[g].keys[k] === key) {
          return groups[g].title;
        }
      }
    }
  }
  return key;
}

/**
 * 同层固定优先序（2026-11-08 用户拍板；2026-11-10 增边框；2026-11-15 增正文·边框）：
 * 数组序 = 顶层优先序（越靠前越在上层）。
 * 优先级规则：信息窗与绝对显示区域皮肤最高、上下留白第二 —— 图层号相同时按本序断 tie：
 * 跃显 > 信息窗·边框 > 信息窗·传统 > 正文·边框 > 阅读区框 > 顶部留白 > 底部留白。
 * 边框画在包裹/素材之上：两者同开时线框叠在素材外缘，互相都不被盖住。
 * 图层号（1~4，SkinStore.elemLayer）优先于本序；本序只决断同号并列（ReaderPage3 排序消费）。
 */
export const SKIN_TIE_ORDER: string[] = [
  SkinElementKey.INFOBAR_LEAN, SkinElementKey.INFOBAR_BORDER, SkinElementKey.INFOBAR_BG_TOP,
  SkinElementKey.TEXT_BORDER, SkinElementKey.TEXT_FRAME, SkinElementKey.BAND_TOP,
  SkinElementKey.BAND_BOTTOM
];

/**
 * 各元素的**裁剪器目标比例**（宽 ÷ 高，2026-11-08 用户拍板"固定一个我们需要的比例，
 * 让用户自己框选"）：数值 = §4.3 素材规范画布的宽高比 —— 用户在裁剪器里框出的那一块
 * 就是渲染时的最终形状，不再整图塞入。返回 0 = 该元素不开裁剪器。
 * ⚠️ 单点真源：改比例先改 §4.3 画布规格再改这里（先文档后代码）。
 */
export function skinElemCropRatio(key: string): number {
  if (key === SkinElementKey.BAND_TOP || key === SkinElementKey.BAND_BOTTOM) {
    return 1200 / 360;   // ≈3.33（画布 1200×360）
  }
  if (key === SkinElementKey.TEXT_FRAME) {
    return 1200 / 1600;  // 0.75（画布 1200×1600，竖框）
  }
  if (key === SkinElementKey.INFOBAR_BG_TOP || key === SkinElementKey.INFOBAR_BG_BOTTOM) {
    return 1200 / 56;    // ≈21.43（画布 1200×56，细长条）
  }
  if (key === SkinElementKey.INFOBAR_LEAN) {
    return 1;            // 方形（2026-11-10 改版，画布 480×480，跃显图标）
  }
  return 0;
}

/** 按 key 查槽位（亮色表）；查不到返回 null（= 该元素回落默认外观） */
export function findSlot(pack: SkinPack, key: string): SkinSlot | null {
  const arr: SkinSlot[] = pack.elements;
  if (arr !== null && arr !== undefined) {
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].key === key) {
        return arr[i];
      }
    }
  }
  return null;
}

/** 按 key 查深色档槽位；无 dark 段或查不到返回 null */
export function findDarkSlot(pack: SkinPack, key: string): SkinSlot | null {
  const arr: SkinSlot[] | undefined = pack.dark;
  if (arr === null || arr === undefined) {
    return null;
  }
  for (let i = 0; i < arr.length; i++) {
    if (arr[i].key === key) {
      return arr[i];
    }
  }
  return null;
}
