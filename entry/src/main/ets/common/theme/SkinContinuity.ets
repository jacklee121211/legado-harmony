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
 * 回退方式：删掉 `Index` 里 `SkinContinuity.align(...)` 那一处调用即完全退回
 * 「皮肤不随接续」（源端仍会带字段，但对端不消费，无副作用）。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PreferencesUtil } from '@pura/harmony-utils';
import MySetConstants from '../constants/MySetConstants';
import { SkinElemBorder, SkinElemSel, SkinElemSize, SkinStore,
  SKIN_BORDER_DEFAULT } from './SkinStore';
import { SkinElementKey, SkinSlice, SKIN_BORDER_STYLE_DASHED } from './SkinCore';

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
      elems: elems
    };
    return out;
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
    const out: SkinPortable = {
      v: SkinContinuity.num(raw.v),
      on: raw.on === true,
      tile: raw.tile === true,
      lean: SkinContinuity.num(raw.lean) >= 1 ? 1 : 0,
      leanX: leanX,
      leanS: leanS,
      bd: bd,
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
    const before: string = SkinContinuity.localSignature();
    if (json.length === 0) {
      hilog.info(DOMAIN, TAG, 'align: none (source carried no skin), local=%{public}s', before);
      const skip: SkinAlignResult = { status: 'none', before: before, after: before };
      return skip;
    }
    const remote: SkinPortable | null = SkinContinuity.parse(json);
    if (remote === null) {
      hilog.warn(DOMAIN, TAG, 'align: bad payload, keep local (local=%{public}s)', before);
      const bad: SkinAlignResult = { status: 'bad', before: before, after: before };
      return bad;
    }
    const remoteReal: string = SkinContinuity.signature(remote);
    if (before === remoteReal) {
      // ① 一致 ⇒ **一个键都不写**（不冗余）。清理交给调用方的 clearPending。
      hilog.info(DOMAIN, TAG, 'align: SAME, nothing written (sig=%{public}s)', before);
      const same: SkinAlignResult = { status: 'same', before: before, after: before };
      return same;
    }
    SkinContinuity.apply(remote);
    const after: string = SkinContinuity.localSignature();
    const ok: boolean = after === remoteReal;
    hilog.info(DOMAIN, TAG,
      'align: APPLIED verify=%{public}s before=%{public}s remote=%{public}s(sent=%{public}s) after=%{public}s',
      ok ? 'ok' : 'MISMATCH', before, remoteReal, remoteSig, after);
    const res: SkinAlignResult = { status: ok ? 'applied' : 'mismatch', before: before, after: after };
    return res;
  }

  /** 整表对齐（源端有的写上、源端没有的清掉）—— 只在 `align()` 判定"不一致"后调用 */
  private static apply(p: SkinPortable): void {
    // ① 三个呈现开关
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_ON, p.on);
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_TILE, p.tile);
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_LEAN_POS, p.lean);
    // ② 跃显横向位置 + 大小（v2 字段；v1 快照 parse 归一为默认 50 居中 / 0 标准，两端观感一致）
    SkinStore.setElemPosX(SkinElementKey.INFOBAR_LEAN, p.leanX);
    SkinStore.setElemScale(SkinElementKey.INFOBAR_LEAN, p.leanS);
    // ③ 逐元素：选择 + 图层 + 微调 + 尺寸（全部走 SkinStore 的唯一写入口）
    for (let i = 0; i < p.elems.length; i++) {
      const e: SkinPortableElem = p.elems[i];
      if (e.has) {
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
      } else {
        // 源端这个元素是「无」⇒ 目标机也必须「无」，否则两边观感不同
        SkinStore.setElemSel(e.k, null);
      }
      SkinStore.setElemLayer(e.k, e.l);
      SkinStore.setElemOffsetY(e.k, e.y);
      SkinStore.setElemSize(e.k, e.dw, e.dh);
    }
    // ④ 信息窗·边框（v2 字段；配置型元素，不走 elems）：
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
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 小工具
  // ══════════════════════════════════════════════════════════════════════════

  private static skinOn(): boolean {
    return PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_ON, false) as boolean;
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
