/**
 * 应用接续 · 皮肤**对齐**（2026-11-09 新增；用户口径：接续必须外观一致）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 一、为什么皮肤要跟接续走，而"自定义素材"不能跟
 * ══════════════════════════════════════════════════════════════════════════
 * 皮肤是**软件级、全局一份**的状态（`SkinStore` 头注释：6 个 PersistentStorage 键，
 * 键名里没有书名）⇒ 用户"换了新皮肤继续读"，到对面若还是旧皮肤，就是观感断裂。
 * 但两类东西**物理上过不了河**，必须先剔除，否则对端必然读空：
 *   · `SkinElemSel.customPath` —— 用户相册导入的素材，存的是**本机沙箱** `file://` 路径
 *     （`ReaderSkinPanel.importCustom()` 落到 `filesDir/skins/custom/lib`）；
 *   · `readerSkinCustomLib` 整张素材库表 —— 同上，全是本机路径。
 * ⇒ 本模块只同步"**能对着包名重建**"的部分：元素选择里的 `sourcePack + asset + color…`
 *   （预制包在两端 HAP 的 rawfile 里都有）、图层、上下微调、增宽增高、三个呈现开关；
 *   2026-11-10 快照 v2 再增：信息窗·边框整套（`bd`，配置型无素材）与跃显横向位置（`leanX`）、
 *   跃显大小（`leanS`，2026-11-12 在 v2 内扩展——v2 从未发版，无兼容包袱）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 二、对端算法（用户 2026-11-09 拍板的口径，"双向校验 + 无冗余"）
 * ══════════════════════════════════════════════════════════════════════════
 *   ① 算**本地签名** → 与源端签名比对：
 *        · 相同 ⇒ **跳过**，一个键都不写（这就是"不要冗余"：同状态不重复落盘）；
 *        · 不同 ⇒ 整表对齐（源端有的写上、源端没有的清掉）后**再算一次签名复核**；
 *   ② 无论相同/不同，接续参数**消费完即丢**：本模块不落任何中间键，
 *      调用方（`Index.continueOpenReader`）跳转成功后 `ContinueBridge.clearPending()`，
 *      把整份 payload（含皮肤字段）一次性清掉。
 *   ③ 复核失败（应用后签名仍不等于源端）只记日志、不回滚 —— 回滚会把用户皮肤清成空白，
 *      比"差一点"更糟。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 三、签名为什么不用 JSON 原文
 * ══════════════════════════════════════════════════════════════════════════
 * 两端的 JSON 可能差**空白/字段序**（不同版本字段增减），直接比字符串会假"不一致" ⇒
 * 先归一化成**显式顺序的规范串**（`canonical()`），再对它取 32 位多项式哈希
 * （double 精度内无溢出，不用 `Math.imul`，避免运行时不支持）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 四、2026-11-13 补齐的四处缺口（用户要求"四条全补"）
 * ══════════════════════════════════════════════════════════════════════════
 *   A. 相册导入素材过不了河 ⇒ 改走**资产通道**（`SkinCore.SKIN_ASSET_TRANSFER_ENABLED`，
 *      **默认关**；源端把正在使用的图拷进 `distributedFilesDir` 作 DDO 的 `skinAssets`，
 *      对端落地到 `filesDir/skins/custom/lib` 后按 `cust[{k,n}]` 写回 `customPath`）。
 *   B. 信息窗门禁不在包里 ⇒ `iw`（`SET_INFO_WIN`）。**三态**：-1 = 未携带（不动对端），
 *      0/1 = 对齐到源端。对端写值走与设置页同一个**总线双写**
 *      （`PreferencesUtil.putSync` + `AppStorage.setOrCreate`，先例 `EntryAbility.ets:508-509`）。
 *   C. 外观状态旗不在包里 ⇒ `st`（`readerSkinStateCustom`）。三态同上；**必须在所有 setter
 *      之后写**（前面每个 setter 都会 `touchCustom()` 把旗子翻成 '1'）。
 *   D. 目标端缺包/缺 key ⇒ **逐元素降级**：重建不出的元素写回"无"（= 默认外观），
 *      key 收进 `SkinAlignResult.degraded` 交给 `Index` 记日志 + 提示，不静默消失。
 *   ⚠️ `iw` / `st` / `cust` **一律不进 `canonical()`**：签名格式与旧版逐字节一致
 *      （跨版本仍能"一致即跳过"），三者单独比对（`iwSame` / `stSame` / `custSame`）。
 *
 * 回退方式：删掉 `Index` 里 `SkinContinuity.align(...)` 那一处调用即完全退回
 * 「皮肤不随接续」（源端仍会带字段，但对端不消费，无副作用）；分项回退见规范 §7.1。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PreferencesUtil } from '@pura/harmony-utils';
import { fileIo as fs } from '@kit.CoreFileKit';
import MySetConstants from '../constants/MySetConstants';
import { ContinueBridge } from '../utils/ContinueBridge';
import { SkinElemBorder, SkinElemSel, SkinElemSize, SkinStore,
  SKIN_BORDER_DEFAULT } from './SkinStore';
import { SkinAssetType, SkinElementKey, SkinSlice, SKIN_ASSET_TRANSFER_ENABLED,
  SKIN_BORDER_STYLE_DASHED } from './SkinCore';

const TAG: string = 'SkinCont';
const DOMAIN: number = 0x0000;

/**
 * 参与接续的元素（与阅读页实际渲染的 6 个**素材型**区域元素对齐；图标族 P3 未启用，不参与）。
 * ⚠️ 信息窗·边框（2026-11-10）是**配置型**元素（无素材选择），不走本表——
 * 它的整套配置（on/线型/线粗/线色/圆角 + 图层/微调/尺寸）走 SkinPortable.bd 单独字段。
 */
const SYNC_KEYS: string[] = [
  SkinElementKey.BAND_TOP,
  SkinElementKey.BAND_BOTTOM,
  SkinElementKey.TEXT_FRAME,
  SkinElementKey.INFOBAR_BG_TOP,
  SkinElementKey.INFOBAR_BG_BOTTOM,
  SkinElementKey.INFOBAR_LEAN
];

/** 单元素的**可迁移**状态（不含 customPath / 素材库） */
export interface SkinPortableElem {
  /** 元素 key（`reader.band.top` 等） */
  k: string;
  /** 有选择 = true；false 表示该元素「无」（零渲染，透出真实背景） */
  has: boolean;
  /** 素材通道（code / image / svg） */
  t: string;
  /** 包内素材文件名 */
  a: string;
  /** 预制包 id（目标端据此在 rawfile 里找同一张图） */
  sp: string;
  /** 纯色通道起始色 */
  co: string;
  /** 纯色通道结束色（渐变用） */
  ce: string;
  /** 九宫格四边（vp） */
  st: number;
  sr: number;
  sb: number;
  sl: number;
  /** 图层 1~4（1=最顶） */
  l: number;
  /** 上下微调 vp（±50） */
  y: number;
  /** 增宽 / 增高 vp */
  dw: number;
  dh: number;
}

/**
 * 自定义素材（相册导入）的**传输条目**（2026-11-13 缺口 A）。
 * 只在启用资产通道（`SKIN_ASSET_TRANSFER_ENABLED`）时出现；不参与签名 ——
 * 素材落到对端后会**换新文件名**，若进签名会永久"不一致"。
 */
export interface SkinPortableCust {
  /** 元素 key（`SYNC_KEYS` 之一） */
  k: string;
  /** 传输文件名（= `Asset.name`；对端在落地目录里按此名查找） */
  n: string;
}

/**
 * 信息窗（信息条）其余参数的便携快照（2026-11-13，缺口 B 扩展：用户要求"信息窗要迁"）。
 *
 * 全部字段 `null` = **未携带**（老版本源端没有 `iwx` ⇒ 整体 null ⇒ 一个键都不动对端）。
 * 为什么用 null 而不是 -1 哨兵：`SET_INFO_WIN_GAP` 的合法值本身包含负数（默认 -4，范围 ±50），
 * `-1` 会和真实值撞车。
 *
 * 为什么这些属于"要迁的外观"：信息窗是阅读页固定可见的一块（时间/电量/书签/防窥/定时/页码），
 * 位置与间距直接决定正文与皮肤留白带的边界（`ReaderPage3` 的 `infoWinPos/infoWinGapVp`），
 * 两端不一致 = 观感断裂 + 皮肤避让错位。
 */
export interface SkinPortableInfoWin {
  /** 位置：0 = 顶部 / 1 = 底部（`SET_INFO_WIN_POS`） */
  pos: number | null;
  /** 与正文的间距（vp，`SET_INFO_WIN_GAP`，默认 -4，收敛 ±50） */
  gap: number | null;
  /** 时间三档：0 关 / 1 时:分 / 2 时:分:秒（`SET_INFO_WIN_TIME`） */
  time: number | null;
  /** 电量三档：0 关 / 1 仅图标 / 2 图标+百分比（`SET_INFO_WIN_BATTERY`） */
  battery: number | null;
  /** 书签显示 0/1（`SET_INFO_WIN_BOOKMARK`） */
  bookmark: number | null;
  /** 防窥显示 0/1（`SET_INFO_WIN_ANTIPEEP`） */
  antiPeep: number | null;
  /** 定时显示 0/1（`SET_INFO_WIN_TIMER`） */
  timer: number | null;
  /** 页码显示 0/1（`SET_INFO_WIN_PAGENO`） */
  pageNo: number | null;
  /** 间距锁定 0/1（`SET_INFO_WIN_GAP_LOCK`） */
  gapLock: number | null;
}

/**
 * 信息窗·边框的可迁移状态（2026-11-10 快照 v2 新增）：**配置型**元素（无素材选择），
 * 整套配置 + 图层/微调/尺寸一并带走。
 */
export interface SkinPortableBorder {
  /** 是否启用（false = 不渲染；v1 快照无此字段 ⇒ 对端对齐为「关」） */
  on: boolean;
  /** 线型：0 = 实线 / 1 = 虚线 */
  st: number;
  /** 线粗（vp，1~10） */
  w: number;
  /** 线色（#AARRGGBB，采集/解析统一转小写，签名大小写不敏感） */
  c: string;
  /** 圆角（vp，0~50） */
  r: number;
  /** 图层 1~4（1=最顶） */
  l: number;
  /** 上下微调 vp（±50） */
  y: number;
  /** 增宽 / 增高 vp */
  dw: number;
  dh: number;
}

/** 一份可迁移的皮肤状态 */
export interface SkinPortable {
  /** 版本号（将来字段变化时据此兼容；v2 = 增 leanX / bd，旧端解析忽略新字段） */
  v: number;
  /** 皮肤总开关 `SET_READER_SKIN_ON` */
  on: boolean;
  /** 留白带等比平铺 `SET_READER_SKIN_TILE` */
  tile: boolean;
  /** 跃显趴伏位置 `SET_READER_SKIN_LEAN_POS`（0/1） */
  lean: number;
  /** 跃显横向位置百分比（0~100，默认 50 居中；`readerSkinElemPosX`，2026-11-10 v2 新增） */
  leanX: number;
  /** 跃显大小百分比（−100~100，默认 0 = 标准；`readerSkinElemScale`，2026-11-12 v2 内扩展） */
  leanS: number;
  /** 信息窗·边框整套（2026-11-10 v2 新增；v1 快照无此字段 ⇒ 对端对齐为「关」） */
  bd: SkinPortableBorder | null;
  /**
   * 信息窗总开关（`SET_INFO_WIN`，2026-11-13 缺口 B 新增）：**-1 = 未携带（不动对端）**，
   * 0 = 关，1 = 开。老版本源端没有该字段 ⇒ 解析为 -1，对端保持自己的设置。
   * 为什么要带：信息窗三组皮肤（传统/边框/跃显）渲染被它硬门禁
   * （`ReaderPage3.resolveSkinSlots` 的 `if (this.infoWinOn)`）⇒ 不对齐就会出现
   * "皮肤包带过去了、素材却整组不显示"。
   */
  iw: number;
  /**
   * 信息窗其余参数（2026-11-13 缺口 B 扩展）：`null` = 未携带（一个键都不动对端）。
   * 与 `iw` 一起构成"信息窗整套"，见 `SkinPortableInfoWin` 的注释。
   */
  iwx: SkinPortableInfoWin | null;
  /** 外观状态旗（`readerSkinStateCustom`，2026-11-13 缺口 C）：-1 = 未携带 / 0 = 默认外观 / 1 = 自定义外观 */
  st: number;
  /** 自定义素材传输表（缺口 A；空 = 没有或未启用资产通道；不参与签名） */
  cust: SkinPortableCust[];
  /** 逐元素状态（顺序 = SYNC_KEYS） */
  elems: SkinPortableElem[];
}

/** `align()` 的结果（调用方只用来打日志/判定，不参与业务分支） */
export interface SkinAlignResult {
  /** none = 没带皮肤 / same = 一致已跳过 / applied = 已应用 / mismatch = 应用后复核不符 / bad = 数据非法 */
  status: string;
  /** 目标机对齐**之前**的签名 */
  before: string;
  /** 目标机对齐**之后**的签名（复核用） */
  after: string;
  /**
   * 目标端**重建不出来**的元素 key（2026-11-13 缺口 D）：包不存在 / 包里没这个 key /
   * 自定义素材没收到 ⇒ 已写回"无"（= 默认外观），调用方据此记日志 + 提示用户。
   */
  degraded: string[];
}

export class SkinContinuity {
  /**
   * 当前皮肤格式版本（与 `SkinCore.SKIN_FORMAT_VERSION` 解耦：这是"便携快照"的版本）。
   * v2（2026-11-10）：增 `leanX`（跃显横向位置）与 `bd`（信息窗·边框整套）；
   * 2026-11-12 在 v2 内扩展 `leanS`（跃显大小）——v2 从未发版，无兼容包袱。
   * 旧端（v1）解析忽略新字段（parse 宽松），新端收 v1 快照按"无边框/居中/标准大小"对齐。
   */
  static readonly PORTABLE_VERSION: number = 2;

  // ══════════════════════════════════════════════════════════════════════════
  // 采集 / 归一化 / 签名
  // ══════════════════════════════════════════════════════════════════════════

  /** 采集本机当前的可迁移皮肤状态（纯读 AppStorage/Preferences，无副作用） */
  static snapshot(): SkinPortable {
    const elems: SkinPortableElem[] = [];
    for (let i = 0; i < SYNC_KEYS.length; i++) {
      elems.push(SkinContinuity.readElem(SYNC_KEYS[i]));
    }
    const out: SkinPortable = {
      v: SkinContinuity.PORTABLE_VERSION,
      on: SkinContinuity.skinOn(),
      tile: PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_TILE, false) as boolean,
      lean: PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_LEAN_POS, 0) as number,
      leanX: SkinStore.elemPosX(SkinElementKey.INFOBAR_LEAN),
      leanS: SkinStore.elemScale(SkinElementKey.INFOBAR_LEAN),
      bd: SkinContinuity.readBorder(),
      // ── 2026-11-13 补齐的三项（都不进签名，见文件头 §四）────────────────────
      iw: (PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN, true) as boolean) ? 1 : 0,
      iwx: SkinContinuity.readInfoWin(),
      st: SkinStore.isCustomState() ? 1 : 0,
      cust: SkinContinuity.collectCust(),
      elems: elems
    };
    return out;
  }

  /**
   * 采集"正在使用"的自定义素材（缺口 A）：只收 6 个元素**当前选中**的相册图，
   * 素材库里没用上的不传（用户口径：只保证"看到的一致"）。
   * 未启用资产通道 ⇒ 返回空（与旧行为逐字节一致）。
   */
  private static collectCust(): SkinPortableCust[] {
    const out: SkinPortableCust[] = [];
    if (!SKIN_ASSET_TRANSFER_ENABLED) {
      return out;
    }
    for (let i = 0; i < SYNC_KEYS.length; i++) {
      const sel: SkinElemSel | null = SkinStore.elemSel(SYNC_KEYS[i]);
      if (sel === null || sel === undefined) {
        continue;
      }
      const p: string = sel.customPath ?? '';
      if (p.length === 0) {
        continue;
      }
      const n: string = SkinContinuity.baseName(p);
      if (n.length === 0) {
        continue;
      }
      out.push({ k: SYNC_KEYS[i], n: n });
    }
    return out;
  }

  /**
   * 源端（`EntryAbility.onContinue` 调用）：当前正在使用的自定义素材**绝对路径**列表
   * （已去重、已剔除不存在的文件）。未启用资产通道 ⇒ 空数组。
   */
  static customPathsInUse(): string[] {
    const out: string[] = [];
    if (!SKIN_ASSET_TRANSFER_ENABLED) {
      return out;
    }
    const cust: SkinPortableCust[] = SkinContinuity.collectCust();
    for (let i = 0; i < cust.length; i++) {
      const sel: SkinElemSel | null = SkinStore.elemSel(cust[i].k);
      const p: string = sel?.customPath ?? '';
      const abs: string = p.startsWith('file://') ? p.substring('file://'.length) : p;
      if (abs.length === 0 || out.indexOf(abs) >= 0) {
        continue;
      }
      try {
        if (!fs.accessSync(abs)) {
          continue;
        }
      } catch (e) {
        continue;
      }
      out.push(abs);
    }
    return out;
  }

  /**
   * 只看载荷里"带了几个自定义素材"（缺口 A 的等待闸门用，`Index.continueOpenReader`）。
   * 只做一次轻量 JSON 解析、不校验其余字段（真正的严格校验在 `parse()`）；
   * 任何异常 ⇒ 0（= 不等，按常规对齐走）。
   */
  static pendingCustCount(json: string): number {
    if (!SKIN_ASSET_TRANSFER_ENABLED || json.length === 0) {
      return 0;
    }
    try {
      const raw = JSON.parse(json) as SkinPortable;
      if (raw === null || raw === undefined) {
        return 0;
      }
      const arr: SkinPortableCust[] | undefined = raw.cust;
      return (arr === undefined || arr === null) ? 0 : arr.length;
    } catch (e) {
      return 0;
    }
  }

  /**
   * 采集信息窗其余参数（2026-11-13 缺口 B 扩展）。
   * 默认值与设置页 `aboutToAppear` / 阅读页 `aboutToAppear` 三方一致
   * （`MySetPage.ets:310-328`、`ReaderPage3.ets:5252-5261`），改默认值要三处一起改。
   */
  private static readInfoWin(): SkinPortableInfoWin {
    const out: SkinPortableInfoWin = {
      pos: SkinContinuity.num(PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_POS, 0) as number),
      gap: SkinContinuity.num(PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_GAP, -4) as number),
      time: SkinContinuity.num(PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_TIME, 1) as number),
      battery: SkinContinuity.num(
        PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_BATTERY, 1) as number),
      bookmark: (PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_BOOKMARK, true) as boolean) ? 1 : 0,
      antiPeep: (PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_ANTIPEEP, true) as boolean) ? 1 : 0,
      timer: (PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_TIMER, true) as boolean) ? 1 : 0,
      pageNo: (PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_PAGENO, true) as boolean) ? 1 : 0,
      gapLock: (PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_GAP_LOCK, false) as boolean) ? 1 : 0
    };
    return out;
  }

  /**
   * 取文件名（`file://` 前缀与目录一并剥掉；空串 = 非法路径） */
  private static baseName(filePath: string): string {
    let p: string = filePath;
    if (p.startsWith('file://')) {
      p = p.substring('file://'.length);
    }
    const i: number = p.lastIndexOf('/');
    const n: string = i >= 0 ? p.substring(i + 1) : p;
    return n;
  }

  /** 采集信息窗·边框（2026-11-10 v2）：配置 + 图层/微调/尺寸一并带走（颜色统一转小写进签名） */
  private static readBorder(): SkinPortableBorder {
    const cfg: SkinElemBorder = SkinStore.elemBorder(SkinElementKey.INFOBAR_BORDER);
    const layer: number = SkinStore.elemLayer(SkinElementKey.INFOBAR_BORDER);
    const offY: number = SkinStore.elemOffsetY(SkinElementKey.INFOBAR_BORDER);
    const size: SkinElemSize = SkinStore.elemSize(SkinElementKey.INFOBAR_BORDER);
    const out: SkinPortableBorder = {
      on: cfg.on,
      st: cfg.style === SKIN_BORDER_STYLE_DASHED ? 1 : 0,
      w: cfg.widthVp,
      c: cfg.color.toLowerCase(),
      r: cfg.radiusVp,
      l: layer,
      y: offY,
      dw: size !== undefined && size !== null ? size.dw : 0,
      dh: size !== undefined && size !== null ? size.dh : 0
    };
    return out;
  }

  /** 采集单个元素（自定义素材的条目按"无"处理 —— 它过不了河，见文件头 §一） */
  private static readElem(key: string): SkinPortableElem {
    const sel: SkinElemSel | null = SkinStore.elemSel(key);
    const layer: number = SkinStore.elemLayer(key);
    const offY: number = SkinStore.elemOffsetY(key);
    const size: SkinElemSize = SkinStore.elemSize(key);
    const dw: number = size !== undefined && size !== null ? size.dw : 0;
    const dh: number = size !== undefined && size !== null ? size.dh : 0;
    // 自定义素材（customPath 非空）= 不可迁移 ⇒ 当"无"处理。
    // 否则会出现"对端以为自己也选了这张图，实际读不到"的空图。
    const portable: boolean = sel !== null && sel !== undefined
      && (sel.customPath === undefined || sel.customPath === null || sel.customPath.length === 0);
    const slice: SkinSlice | undefined = portable ? sel?.slice : undefined;
    const out: SkinPortableElem = {
      k: key,
      has: portable,
      t: portable ? (sel?.type ?? '') : '',
      a: portable ? (sel?.asset ?? '') : '',
      sp: portable ? (sel?.sourcePack ?? '') : '',
      co: portable ? (sel?.color ?? '') : '',
      ce: portable ? (sel?.colorEnd ?? '') : '',
      st: slice !== undefined && slice !== null ? slice.top : 0,
      sr: slice !== undefined && slice !== null ? slice.right : 0,
      sb: slice !== undefined && slice !== null ? slice.bottom : 0,
      sl: slice !== undefined && slice !== null ? slice.left : 0,
      l: layer,
      y: offY,
      dw: dw,
      dh: dh
    };
    return out;
  }

  /**
   * 归一化成**规范串**（字段顺序固定、元素顺序固定、无空白）。
   * 签名与"是否一致"的判定都只认这个串 ⇒ 不受 JSON 排版/字段序影响。
   *
   * ⚠️ 2026-11-13：`iw` / `st` / `cust` **刻意不进本串** —— 三者要么是"门禁/显示态"
   * （不改变皮肤像素），要么带的是文件名（落地后会变），进签名会造成两点坏处：
   * ① 与旧版本签名格式分叉 ⇒ 跨版本永远报"不一致"（丢掉"一致即跳过"的优化）；
   * ② 自定义素材换名 ⇒ 两端签名永久不等。三者改在 `align()` 里单独比。
   */
  static canonical(p: SkinPortable): string {
    const parts: string[] = [];
    parts.push('v' + p.v);
    parts.push(p.on ? 'on1' : 'on0');
    parts.push(p.tile ? 'tile1' : 'tile0');
    parts.push('lean' + p.lean);
    // 跃显横向位置（v2）：v1 快照缺字段 ⇒ 归一为默认 50（居中），两端签名仍可比
    parts.push('leanX' + (p.leanX === undefined || p.leanX === null ? 50 : p.leanX));
    // 跃显大小（v2 内扩展 2026-11-12）：v1 快照缺字段 ⇒ 归一为默认 0（标准）
    parts.push('leanS' + (p.leanS === undefined || p.leanS === null ? 0 : p.leanS));
    for (let i = 0; i < p.elems.length; i++) {
      const e: SkinPortableElem = p.elems[i];
      parts.push(e.k + ',' + (e.has ? '1' : '0') + ',' + e.t + ',' + e.a + ',' + e.sp + ','
        + e.co + ',' + e.ce + ',' + e.st + ',' + e.sr + ',' + e.sb + ',' + e.sl + ','
        + e.l + ',' + e.y + ',' + e.dw + ',' + e.dh);
    }
    // 信息窗·边框（v2）：**关态归一为 '-'**——边框不渲染时线粗/颜色等细节不影响观感，
    // 折叠进 '-' 可避免"两端都没开边框但因残余配置不同而假报不一致"，v1 快照（无 bd）
    // 也天然落在同一形态；开态才比完整配置。
    parts.push('bd' + (p.bd === undefined || p.bd === null || !p.bd.on ? '-'
      : '1,' + p.bd.st + ',' + p.bd.w + ',' + p.bd.c + ',' + p.bd.r
        + ',' + p.bd.l + ',' + p.bd.y + ',' + p.bd.dw + ',' + p.bd.dh));
    return parts.join('|');
  }

  /** 32 位多项式哈希（字符集小、串短；不依赖 `Math.imul`，double 内不溢出） */
  static signature(p: SkinPortable): string {
    const s: string = SkinContinuity.canonical(p);
    let h: number = 5381;
    for (let i = 0; i < s.length; i++) {
      h = (h * 33 + s.charCodeAt(i)) % 4294967296;
    }
    return h.toString(16);
  }

  /** 本机当前签名（源端打包、对端比对都用它） */
  static localSignature(): string {
    return SkinContinuity.signature(SkinContinuity.snapshot());
  }

  /** 打包成 wantParam 用的 JSON（源端） */
  static toJson(p: SkinPortable): string {
    return JSON.stringify(p);
  }

  /** 解析 + **严格校验**（任何一项类型不对 ⇒ 整份丢，绝不半套写入） */
  static parse(json: string): SkinPortable | null {
    if (json.length === 0) {
      return null;
    }
    let raw: SkinPortable | null = null;
    try {
      raw = JSON.parse(json) as SkinPortable;
    } catch (e) {
      return null;
    }
    if (raw === null || raw === undefined) {
      return null;
    }
    if (raw.elems === undefined || raw.elems === null || raw.elems.length === 0) {
      return null;
    }
    const elems: SkinPortableElem[] = [];
    for (let i = 0; i < raw.elems.length; i++) {
      const e: SkinPortableElem = raw.elems[i];
      if (e === undefined || e === null || typeof e.k !== 'string' || e.k.length === 0) {
        return null;
      }
      if (SYNC_KEYS.indexOf(e.k) < 0) {
        continue; // 未知元素（高版本带过来的新元素）⇒ 忽略，不阻断
      }
      const item: SkinPortableElem = {
        k: e.k,
        has: e.has === true,
        t: typeof e.t === 'string' ? e.t : '',
        a: typeof e.a === 'string' ? e.a : '',
        sp: typeof e.sp === 'string' ? e.sp : '',
        co: typeof e.co === 'string' ? e.co : '',
        ce: typeof e.ce === 'string' ? e.ce : '',
        st: SkinContinuity.num(e.st),
        sr: SkinContinuity.num(e.sr),
        sb: SkinContinuity.num(e.sb),
        sl: SkinContinuity.num(e.sl),
        l: SkinContinuity.num(e.l),
        y: SkinContinuity.num(e.y),
        dw: SkinContinuity.num(e.dw),
        dh: SkinContinuity.num(e.dh)
      };
      // 有选择就必须有"从包里重建"的依据：sourcePack 或 asset 至少一个非空
      if (item.has && item.sp.length === 0 && item.a.length === 0 && item.co.length === 0) {
        item.has = false;
      }
      elems.push(item);
    }
    if (elems.length === 0) {
      return null;
    }
    // 补齐源端没带的元素（按"无"处理）⇒ 保证 canonical 结构对得上
    for (let i = 0; i < SYNC_KEYS.length; i++) {
      const key: string = SYNC_KEYS[i];
      let found: boolean = false;
      for (let j = 0; j < elems.length; j++) {
        if (elems[j].k === key) {
          found = true;
          break;
        }
      }
      if (!found) {
        const empty: SkinPortableElem = {
          k: key, has: false, t: '', a: '', sp: '', co: '', ce: '',
          st: 0, sr: 0, sb: 0, sl: 0, l: 1, y: 0, dw: 0, dh: 0
        };
        elems.push(empty);
      }
    }
    // ── v2 字段（旧端 v1 快照缺省 ⇒ leanX 归一 50 居中 / bd = null ⇒ apply 对齐为「关」）──
    const leanX: number = raw.leanX === undefined || raw.leanX === null
      ? 50
      : Math.max(0, Math.min(100, SkinContinuity.num(raw.leanX)));
    const leanS: number = raw.leanS === undefined || raw.leanS === null
      ? 0
      : Math.max(-100, Math.min(100, SkinContinuity.num(raw.leanS)));
    let bd: SkinPortableBorder | null = null;
    if (raw.bd !== undefined && raw.bd !== null) {
      const b: SkinPortableBorder = raw.bd as SkinPortableBorder;
      if (b !== undefined && b !== null) {
        bd = {
          on: b.on === true,
          st: SkinContinuity.num(b.st) === 1 ? 1 : 0,
          w: Math.max(1, Math.min(10, SkinContinuity.num(b.w))),
          c: typeof b.c === 'string' && b.c.length > 0
            ? b.c.toLowerCase() : SKIN_BORDER_DEFAULT.color.toLowerCase(),
          r: Math.max(0, Math.min(50, SkinContinuity.num(b.r))),
          l: Math.max(1, Math.min(4, SkinContinuity.num(b.l))),
          y: SkinContinuity.num(b.y),
          dw: SkinContinuity.num(b.dw),
          dh: SkinContinuity.num(b.dh)
        };
      }
    }
    // ── 2026-11-13 三项：缺省 = 未携带/空表 ⇒ 与旧版载荷逐字节兼容 ──────────────
    const iwRaw: number = raw.iw === undefined || raw.iw === null ? -1 : SkinContinuity.num(raw.iw);
    const iw: number = iwRaw < 0 ? -1 : (iwRaw >= 1 ? 1 : 0);
    const stRaw: number = raw.st === undefined || raw.st === null ? -1 : SkinContinuity.num(raw.st);
    const st: number = stRaw < 0 ? -1 : (stRaw >= 1 ? 1 : 0);
    const cust: SkinPortableCust[] = [];
    if (raw.cust !== undefined && raw.cust !== null) {
      for (let i = 0; i < raw.cust.length; i++) {
        const c: SkinPortableCust = raw.cust[i];
        if (c === undefined || c === null) {
          continue;
        }
        const k: string = typeof c.k === 'string' ? c.k : '';
        const n: string = typeof c.n === 'string' ? c.n : '';
        // 未知元素 / 空名 ⇒ 丢该条，**不阻断整包**（与 elems 的宽松口径一致）
        if (k.length === 0 || n.length === 0 || SYNC_KEYS.indexOf(k) < 0) {
          continue;
        }
        cust.push({ k: k, n: n });
      }
    }
    // 信息窗其余参数（缺口 B 扩展）：整块缺省 = null（一个键都不动对端）；单字段非法 = null
    let iwx: SkinPortableInfoWin | null = null;
    if (raw.iwx !== undefined && raw.iwx !== null) {
      const x: SkinPortableInfoWin = raw.iwx as SkinPortableInfoWin;
      iwx = {
        pos: SkinContinuity.iwNum(x.pos, 0, 1),
        gap: SkinContinuity.iwNum(x.gap, -50, 50),
        time: SkinContinuity.iwNum(x.time, 0, 2),
        battery: SkinContinuity.iwNum(x.battery, 0, 2),
        bookmark: SkinContinuity.iwNum(x.bookmark, 0, 1),
        antiPeep: SkinContinuity.iwNum(x.antiPeep, 0, 1),
        timer: SkinContinuity.iwNum(x.timer, 0, 1),
        pageNo: SkinContinuity.iwNum(x.pageNo, 0, 1),
        gapLock: SkinContinuity.iwNum(x.gapLock, 0, 1)
      };
    }
    const out: SkinPortable = {
      v: SkinContinuity.num(raw.v),
      on: raw.on === true,
      tile: raw.tile === true,
      lean: SkinContinuity.num(raw.lean) >= 1 ? 1 : 0,
      leanX: leanX,
      leanS: leanS,
      bd: bd,
      iw: iw,
      iwx: iwx,
      st: st,
      cust: cust,
      elems: SkinContinuity.sortByKeys(elems)
    };
    return out;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 对端对齐（比较 → 应用 → 复核 → 消费即丢）
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 对齐目标机的皮肤到源端状态。
   * @param json 源端 `toJson()` 的产物（空串 = 没带）
   * @param remoteSig 源端签名（空串 = 源端没算，退化为"只比 JSON"）
   */
  static align(json: string, remoteSig: string): SkinAlignResult {
    // 本地快照只采一次：before 签名与 iw/st 比对共用，避免两次采集之间状态漂移
    const local: SkinPortable = SkinContinuity.snapshot();
    const before: string = SkinContinuity.signature(local);
    if (json.length === 0) {
      hilog.info(DOMAIN, TAG, 'align: none (source carried no skin), local=%{public}s', before);
      const skip: SkinAlignResult = { status: 'none', before: before, after: before, degraded: [] };
      return skip;
    }
    const remote: SkinPortable | null = SkinContinuity.parse(json);
    if (remote === null) {
      hilog.warn(DOMAIN, TAG, 'align: bad payload, keep local (local=%{public}s)', before);
      const bad: SkinAlignResult = { status: 'bad', before: before, after: before, degraded: [] };
      return bad;
    }
    const remoteReal: string = SkinContinuity.signature(remote);
    // ② 不进签名的状态单独比：未携带（-1/null/空表）= 视为一致（不打扰对端现状）。
    //    自定义素材无法比身份（落地会换名）⇒ 源端带了就必须应用。
    const iwSame: boolean = remote.iw < 0 || remote.iw === local.iw;
    const iwxSame: boolean = SkinContinuity.sameIwx(remote.iwx, local.iwx);
    const stSame: boolean = remote.st < 0 || remote.st === local.st;
    const custSame: boolean = remote.cust.length === 0;
    if (before === remoteReal && iwSame && iwxSame && stSame && custSame) {
      // ① 一致 ⇒ **一个键都不写**（不冗余）。清理交给调用方的 clearPending。
      hilog.info(DOMAIN, TAG, 'align: SAME, nothing written (sig=%{public}s)', before);
      const same: SkinAlignResult = { status: 'same', before: before, after: before, degraded: [] };
      return same;
    }
    const degraded: string[] = SkinContinuity.apply(remote);
    const after: string = SkinContinuity.localSignature();
    const ok: boolean = after === remoteReal;
    hilog.info(DOMAIN, TAG,
      'align: APPLIED verify=%{public}s before=%{public}s remote=%{public}s(sent=%{public}s) after=%{public}s iw=%{public}d st=%{public}d cust=%{public}d degraded=%{public}d',
      ok ? 'ok' : 'MISMATCH', before, remoteReal, remoteSig, after,
      remote.iw, remote.st, remote.cust.length, degraded.length);
    const res: SkinAlignResult = {
      status: ok ? 'applied' : 'mismatch', before: before, after: after, degraded: degraded
    };
    return res;
  }

  /**
   * 整表对齐（源端有的写上、源端没有的清掉）—— 只在 `align()` 判定"不一致"后调用。
   * @returns 目标端重建不出来的元素 key（已写回"无"= 默认外观；缺口 D）
   */
  private static apply(p: SkinPortable): string[] {
    const degraded: string[] = [];
    // ① 自定义素材（2026-11-13，缺口 A；资产通道）：**最先**写选择，
    //    后面逐元素循环要跳过这些 key（否则会被"无"覆盖）。
    const custKeys: string[] = [];
    for (let i = 0; i < p.cust.length; i++) {
      const c: SkinPortableCust = p.cust[i];
      custKeys.push(c.k);
      const path: string = ContinueBridge.skinAssetPathOf(c.n);
      if (path.length === 0) {
        // 没收到文件（通道未启用 / 传输失败 / 已被清理）⇒ 该元素回落"无"，并上报降级
        SkinStore.setElemSel(c.k, null);
        degraded.push(c.k);
        hilog.warn(DOMAIN, TAG, 'apply: custom asset missing %{public}s (name=%{public}s)', c.k, c.n);
        continue;
      }
      const uri: string = path.startsWith('file://') ? path : ('file://' + path);
      SkinStore.setElemSel(c.k, {
        key: c.k, type: SkinAssetType.IMAGE, customPath: uri
      });
      // 与面板导入同一落点：补进素材库（满则不加，不阻断对齐）
      if (!SkinStore.customLibFull(c.k)) {
        const lib: string[] = SkinStore.customLib(c.k);
        let dup: boolean = false;
        for (let j = 0; j < lib.length; j++) {
          if (lib[j] === uri) {
            dup = true;
            break;
          }
        }
        if (!dup) {
          SkinStore.addCustomLib(c.k, uri);
        }
      }
    }
    // ② 三个呈现开关
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_ON, p.on);
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_TILE, p.tile);
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_LEAN_POS, p.lean);
    // ③ 跃显横向位置 + 大小（v2 字段；v1 快照 parse 归一为默认 50 居中 / 0 标准，两端观感一致）
    SkinStore.setElemPosX(SkinElementKey.INFOBAR_LEAN, p.leanX);
    SkinStore.setElemScale(SkinElementKey.INFOBAR_LEAN, p.leanS);
    // ④ 逐元素：选择 + 图层 + 微调 + 尺寸（全部走 SkinStore 的唯一写入口）
    for (let i = 0; i < p.elems.length; i++) {
      const e: SkinPortableElem = p.elems[i];
      const isCust: boolean = custKeys.indexOf(e.k) >= 0;
      if (e.has && !isCust) {
        // 缺口 D：目标端 rebuild 不出来（包不存在 / 包里没这个 key）⇒ 写回"无"（= 默认外观），
        // 并收进 degraded 让调用方提示 —— 不许"面板显示选了、阅读页什么都没有"。
        if (e.sp.length > 0 && !SkinStore.packHasSlot(e.sp, e.k)) {
          SkinStore.setElemSel(e.k, null);
          degraded.push(e.k);
          hilog.warn(DOMAIN, TAG,
            'apply: pack/slot missing %{public}s (pack=%{public}s), degrade to default',
            e.k, e.sp);
        } else {
          const sel: SkinElemSel = {
            key: e.k,
            type: e.t,
            asset: e.a.length > 0 ? e.a : undefined,
            sourcePack: e.sp.length > 0 ? e.sp : undefined,
            color: e.co.length > 0 ? e.co : undefined,
            colorEnd: e.ce.length > 0 ? e.ce : undefined,
            slice: SkinContinuity.sliceOf(e)
          };
          SkinStore.setElemSel(e.k, sel);
        }
      } else if (!isCust) {
        // 源端这个元素是「无」⇒ 目标机也必须「无」，否则两边观感不同
        SkinStore.setElemSel(e.k, null);
      }
      SkinStore.setElemLayer(e.k, e.l);
      SkinStore.setElemOffsetY(e.k, e.y);
      SkinStore.setElemSize(e.k, e.dw, e.dh);
    }
    // ⑤ 信息窗·边框（v2 字段；配置型元素，不走 elems）：
    //    源端关/无（bd = null 或 on=false）⇒ 对端也对齐为「关」+ 参数归默认，保证观感一致；
    //    源端开 ⇒ 整套配置 + 图层/微调/尺寸照搬。
    const d: SkinElemBorder = SKIN_BORDER_DEFAULT;
    if (p.bd !== undefined && p.bd !== null) {
      SkinStore.setElemBorder(SkinElementKey.INFOBAR_BORDER, {
        on: p.bd.on, style: p.bd.st, widthVp: p.bd.w, color: p.bd.c, radiusVp: p.bd.r
      });
      SkinStore.setElemLayer(SkinElementKey.INFOBAR_BORDER, p.bd.l);
      SkinStore.setElemOffsetY(SkinElementKey.INFOBAR_BORDER, p.bd.y);
      SkinStore.setElemSize(SkinElementKey.INFOBAR_BORDER, p.bd.dw, p.bd.dh);
    } else {
      SkinStore.setElemBorder(SkinElementKey.INFOBAR_BORDER, {
        on: false, style: d.style, widthVp: d.widthVp, color: d.color, radiusVp: d.radiusVp
      });
      SkinStore.setElemLayer(SkinElementKey.INFOBAR_BORDER, 1);
      SkinStore.setElemOffsetY(SkinElementKey.INFOBAR_BORDER, 0);
      SkinStore.setElemSize(SkinElementKey.INFOBAR_BORDER, 0, 0);
    }
    // ⑥ 信息窗整套（2026-11-13，缺口 B；用户口径「信息窗要迁」）：
    //    · 主开关 `iw`：写 Preferences **真源 + AppStorage 广播**（主题面板 `@StorageProp` 订阅它，
    //      设置页 `@StorageLink` 也靠广播刷新）——先例 `EntryAbility.ets:508-509`；
    //    · 其余 `iwx`：只写 Preferences（设置页 `MySetPage.ets:310-328` 与阅读页
    //      `ReaderPage3.ets:5252-5261` 都是 aboutToAppear 现读，没有订阅者）；
    //    · 未携带（`iw = -1` / `iwx = null` / 单字段 `null`）⇒ 该字段一个键都不动，保持对端现状。
    let iwApplied: number = 0;
    if (p.iw >= 0) {
      const cur: boolean = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN, true) as boolean;
      const want: boolean = p.iw === 1;
      if (cur !== want) {
        PreferencesUtil.putSync(MySetConstants.SET_INFO_WIN, want);
        AppStorage.setOrCreate<boolean>(MySetConstants.SET_INFO_WIN, want);
        iwApplied++;
        hilog.info(DOMAIN, TAG, 'apply: infoWin on %{public}s -> %{public}s',
          String(cur), String(want));
      }
    }
    if (p.iwx !== null && p.iwx !== undefined) {
      const x: SkinPortableInfoWin = p.iwx;
      iwApplied += SkinContinuity.putIwNum(MySetConstants.SET_INFO_WIN_POS, x.pos);
      iwApplied += SkinContinuity.putIwNum(MySetConstants.SET_INFO_WIN_GAP, x.gap);
      iwApplied += SkinContinuity.putIwNum(MySetConstants.SET_INFO_WIN_TIME, x.time);
      iwApplied += SkinContinuity.putIwNum(MySetConstants.SET_INFO_WIN_BATTERY, x.battery);
      iwApplied += SkinContinuity.putIwBool(MySetConstants.SET_INFO_WIN_BOOKMARK, x.bookmark);
      iwApplied += SkinContinuity.putIwBool(MySetConstants.SET_INFO_WIN_ANTIPEEP, x.antiPeep);
      iwApplied += SkinContinuity.putIwBool(MySetConstants.SET_INFO_WIN_TIMER, x.timer);
      iwApplied += SkinContinuity.putIwBool(MySetConstants.SET_INFO_WIN_PAGENO, x.pageNo);
      iwApplied += SkinContinuity.putIwBool(MySetConstants.SET_INFO_WIN_GAP_LOCK, x.gapLock);
      hilog.info(DOMAIN, TAG,
        'apply: infoWin extra pos=%{public}s gap=%{public}s time=%{public}s battery=%{public}s gapLock=%{public}s',
        String(x.pos), String(x.gap), String(x.time), String(x.battery), String(x.gapLock));
    }
    if (iwApplied > 0) {
      hilog.info(DOMAIN, TAG, 'apply: infoWin keys written=%{public}d', iwApplied);
    }
    // ⑦ 外观状态旗（2026-11-13，缺口 C）：**必须最后写** —— 上面每个 setter 都会
    //    `touchCustom()` 把旗子翻成 '1'，先写会被覆盖（面板"默认外观"口径的单点写回）。
    if (p.st >= 0) {
      SkinStore.setCustomState(p.st === 1);
    }
    return degraded;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 小工具
  // ══════════════════════════════════════════════════════════════════════════

  private static skinOn(): boolean {
    return PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_ON, false) as boolean;
  }

  /**
   * 信息窗子项写入口（数字型）：`null` = 未携带 ⇒ 不写；返回写了几个键（统一计数/日志）。
   * 与设置页同一个持久层入口（`PreferencesUtil.putSync`），不另起一套。
   */
  private static putIwNum(key: string, v: number | null): number {
    if (v === null || v === undefined) {
      return 0;
    }
    PreferencesUtil.putSync(key, v);
    return 1;
  }

  /** 信息窗子项写入口（布尔型）：载荷里 0/1 ⇒ Preferences 的 boolean */
  private static putIwBool(key: string, v: number | null): number {
    if (v === null || v === undefined) {
      return 0;
    }
    PreferencesUtil.putSync(key, v === 1);
    return 1;
  }

  /** 信息窗子项解析：null/非数 ⇒ 未携带(null)；数值收敛到 [min,max] */
  private static iwNum(v: number | null, min: number, max: number): number | null {
    if (v === undefined || v === null || typeof v !== 'number' || Number.isNaN(v)
      || !Number.isFinite(v)) {
      return null;
    }
    const n: number = Math.round(v);
    return n < min ? min : (n > max ? max : n);
  }

  /** 单个信息窗字段是否一致（源端未携带 ⇒ 视为一致） */
  private static sameIw(remoteV: number | null, localV: number | null): boolean {
    if (remoteV === null || remoteV === undefined) {
      return true;
    }
    return remoteV === localV;
  }

  /** 信息窗整套是否一致（`iwx` 未携带 ⇒ 一致；逐字段比，未携带字段不参与） */
  private static sameIwx(remoteV: SkinPortableInfoWin | null,
    localV: SkinPortableInfoWin | null): boolean {
    if (remoteV === null || remoteV === undefined) {
      return true;
    }
    if (localV === null || localV === undefined) {
      return false;
    }
    return SkinContinuity.sameIw(remoteV.pos, localV.pos)
      && SkinContinuity.sameIw(remoteV.gap, localV.gap)
      && SkinContinuity.sameIw(remoteV.time, localV.time)
      && SkinContinuity.sameIw(remoteV.battery, localV.battery)
      && SkinContinuity.sameIw(remoteV.bookmark, localV.bookmark)
      && SkinContinuity.sameIw(remoteV.antiPeep, localV.antiPeep)
      && SkinContinuity.sameIw(remoteV.timer, localV.timer)
      && SkinContinuity.sameIw(remoteV.pageNo, localV.pageNo)
      && SkinContinuity.sameIw(remoteV.gapLock, localV.gapLock);
  }

  private static num(v: number): number {
    if (typeof v !== 'number' || Number.isNaN(v) || !Number.isFinite(v)) {
      return 0;
    }
    return Math.round(v);
  }

  private static sliceOf(e: SkinPortableElem): SkinSlice | undefined {
    if (e.st <= 0 && e.sr <= 0 && e.sb <= 0 && e.sl <= 0) {
      return undefined;
    }
    const s: SkinSlice = { top: e.st, right: e.sr, bottom: e.sb, left: e.sl };
    return s;
  }

  /** 按 SYNC_KEYS 固定顺序重排（canonical 依赖这个顺序） */
  private static sortByKeys(list: SkinPortableElem[]): SkinPortableElem[] {
    const out: SkinPortableElem[] = [];
    for (let i = 0; i < SYNC_KEYS.length; i++) {
      const key: string = SYNC_KEYS[i];
      for (let j = 0; j < list.length; j++) {
        if (list[j].k === key) {
          out.push(list[j]);
          break;
        }
      }
    }
    return out;
  }
}

export default SkinContinuity;
