/**
 * 主题皮肤系统 · 皮肤存储与回落解析（2026-11-06，P1.3）。
 *
 * 规范：`docs/主题皮肤系统-设计规范与交接-2026-11-06.md` §4（皮肤包格式）/ §5.3（优先级）。
 *
 * 职责：
 * · 注册内置皮肤包（P1 只有一份 code 通道占位包；P2 起增加 rawfile manifest 解析）；
 * · 当前皮肤 id 持久化（`PersistentStorage` 挂 `readerSkinPackId`，默认 '' = 全默认外观）；
 * · 逐元素缺省回落解析：`resolve()` 查不到返回 null ⇒ 渲染层跳过该元素（= 默认外观）。
 *
 * 初始化：`EntryAbility` 里与 `themeManager.init()` 同点调用 `SkinStore.init()`（同一先例）。
 * ⚠️ 本文件不出现任何对齐常量（88/62/0.861/12/8/18/20）；区域几何由渲染层调既有函数（§5.8）。
 */
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { SkinAssetType, SkinElementKey, SkinPack, SkinSlice, SkinSlot,
  findDarkSlot, findSlot, SKIN_FORMAT_VERSION } from './SkinCore';

/** AppStorage/PersistentStorage 键：当前皮肤包 id（v2 起仅作兼容保留，渲染不再消费） */
const SKIN_ID_KEY: string = 'readerSkinPackId';

/** AppStorage/PersistentStorage 键：按元素选择表（v2 模型，JSON 字符串） */
const SKIN_ELEM_KEY: string = 'readerSkinElemSel';

/** AppStorage/PersistentStorage 键：元素图层排布表（2026-11-08，JSON map：key → 1~4） */
const SKIN_LAYER_KEY: string = 'readerSkinElemLayer';

/** AppStorage/PersistentStorage 键：元素上下微调表（2026-11-08，JSON map：key → ±50vp，0=原位） */
const SKIN_OFFSET_KEY: string = 'readerSkinElemOffsetY';

/**
 * 单元素皮肤选择（2026-11-06 v2 按元素模型：正文区/信息窗/顶部留白/底部留白各自独立）。
 * · 预制元素：sourcePack + asset（深浅档在渲染期按包内 light/dark 自动取，规范 §4.1 回落链）；
 * · 自定义导入：customPath（file:// 沙箱路径，亮暗共用同一张，走整体拉伸）；
 * · 「无」= 表中不存在该 key ⇒ 该元素零渲染（透出真实背景）。
 */
export interface SkinElemSel {
  key: string;
  type: string;
  asset?: string;
  sourcePack?: string;
  customPath?: string;
  color?: string;
  colorEnd?: string;
  slice?: SkinSlice;
}

/** 兜底皮肤包 id（用户没选过包但总开关打开 ⇒ 用它，否则开关是死的；2026-11-06 P1.7 验证前置） */
const SKIN_FALLBACK_PACK_ID: string = 'warm-paper-lite';

/** rawfile 皮肤包清单索引（规范 §4.4：rawfile/skins/index.json 列出全部内置包 id） */
interface SkinIndex {
  packs: string[];
}

export class SkinStore {
  private static packs: SkinPack[] = [];
  private static appContext: common.UIAbilityContext | null = null;

  /**
   * 应用启动时调用一次（EntryAbility，与 themeManager.init() 同点）。
   * context 用于读 rawfile 皮肤包（P2.1）；不传 = 只注册 code 内置包（向后兼容）。
   */
  static init(context?: common.UIAbilityContext): void {
    PersistentStorage.persistProp<string>(SKIN_ID_KEY, '');
    PersistentStorage.persistProp<string>(SKIN_ELEM_KEY, '[]');
    PersistentStorage.persistProp<string>(SKIN_LAYER_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_OFFSET_KEY, '{}');
    SkinStore.registerBuiltin(SkinStore.builtinCodePack());
    if (context !== undefined && context !== null) {
      SkinStore.appContext = context;
      SkinStore.loadRawfilePacks();
    }
  }

  /**
   * P2.1：从 rawfile 加载皮肤包。约定（规范 §4.4）：
   *   `rawfile/skins/index.json` = `{"packs":["<id>",…]}`（rawfile 无目录列举 API，用索引文件）；
   *   `rawfile/skins/<id>/manifest.json` = SkinPack。
   * 任一文件缺失/损坏 ⇒ 跳过该包（内置 code 包兜底），不抛错不崩。
   */
  private static loadRawfilePacks(): void {
    const ctx: common.UIAbilityContext | null = SkinStore.appContext;
    if (ctx === null) {
      return;
    }
    ctx.resourceManager.getRawFileContent('skins/index.json')
      .then((bytes: Uint8Array): void => {
        const idx = JSON.parse(SkinStore.utf8(bytes)) as SkinIndex;
        const ids: string[] = (idx !== undefined && idx !== null
          && idx.packs !== undefined && idx.packs !== null) ? idx.packs : [];
        SkinStore.loadEachRawfilePack(ids);
      })
      .catch((e: BusinessError): void => {
        // 工程没放 skins/index.json = 没有图片皮肤包 ⇒ 静默走内置 code 包
        SkinStore.logSkip('index.json', e);
      });
  }

  private static loadEachRawfilePack(ids: string[]): void {
    const ctx: common.UIAbilityContext | null = SkinStore.appContext;
    if (ctx === null) {
      return;
    }
    for (let i = 0; i < ids.length; i++) {
      const id: string = ids[i];
      ctx.resourceManager.getRawFileContent('skins/' + id + '/manifest.json')
        .then((bytes: Uint8Array): void => {
          const pack = JSON.parse(SkinStore.utf8(bytes)) as SkinPack;
          SkinStore.registerBuiltin(pack); // 幂等 + formatVersion 校验
        })
        .catch((e: BusinessError): void => {
          SkinStore.logSkip(id + '/manifest.json', e);
        });
    }
  }

  private static logSkip(what: string, e: BusinessError): void {
    // 静默降级是设计行为（没有皮肤包 ≠ 错误）；只在有 message 时留一行便于排查
    if (e !== null && e !== undefined && e.message !== undefined && e.message !== '') {
      console.info('[SkinStore] skip ' + what + ': ' + e.message);
    }
  }

  private static utf8(bytes: Uint8Array): string {
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(bytes);
  }

  /** 元素素材的 rawfile 路径：`skins/<包id>/<素材相对路径>`（规范 §4.4；渲染层 $rawfile 用） */
  static rawfilePath(packId: string, slot: SkinSlot): string {
    return 'skins/' + packId + '/' + (slot.asset ?? '');
  }

  /** 注册内置皮肤包（幂等：同 id 只注册一次） */
  static registerBuiltin(pack: SkinPack): void {
    if (pack.formatVersion !== SKIN_FORMAT_VERSION) {
      return; // 协议不匹配整包拒绝（规范 §4.1）
    }
    for (let i = 0; i < SkinStore.packs.length; i++) {
      if (SkinStore.packs[i].id === pack.id) {
        return;
      }
    }
    SkinStore.packs.push(pack);
  }

  static listPacks(): SkinPack[] {
    return SkinStore.packs;
  }

  /** 当前皮肤包 id（'' = 未启用） */
  static activePackId(): string {
    const v: string | undefined = AppStorage.get<string>(SKIN_ID_KEY);
    if (v === undefined || v === null) {
      return '';
    }
    return v;
  }

  /** 切换皮肤包（id='' = 回到全默认外观）；未注册的 id 视为未启用 */
  static setActivePackId(id: string): void {
    if (id !== '') {
      let found = false;
      for (let i = 0; i < SkinStore.packs.length; i++) {
        if (SkinStore.packs[i].id === id) {
          found = true;
          break;
        }
      }
      if (!found) {
        return;
      }
    }
    AppStorage.setOrCreate<string>(SKIN_ID_KEY, id);
  }

  /** 当前生效皮肤包；未启用或 id 未注册 → null（所有元素走默认外观） */
  static activePack(): SkinPack | null {
    const id: string = SkinStore.activePackId();
    if (id === '') {
      return null;
    }
    for (let i = 0; i < SkinStore.packs.length; i++) {
      if (SkinStore.packs[i].id === id) {
        return SkinStore.packs[i];
      }
    }
    return null;
  }

  /**
   * 生效皮肤包（**含兜底**，2026-11-06 P1.7 验证前置）：
   * 显式 id → 注册表查找；id 为空或未注册 → 内置 code 兜底包（`SKIN_FALLBACK_PACK_ID`）。
   * 语义：「主题皮肤层」开关打开但用户没选过包 ⇒ 用内置兜底包（否则开关打开也无任何渲染）。
   * 皮肤包选择 UI 属 P3.3（ASK-USER），落地前这就是唯一的包来源。
   */
  static activeOrFallbackPack(): SkinPack | null {
    const p: SkinPack | null = SkinStore.activePack();
    if (p !== null) {
      return p;
    }
    for (let i = 0; i < SkinStore.packs.length; i++) {
      if (SkinStore.packs[i].id === SKIN_FALLBACK_PACK_ID) {
        return SkinStore.packs[i];
      }
    }
    return null;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // v2 按元素选择模型（2026-11-06 UI 层改版：正文区/信息窗/顶部留白/底部留白各自独立）
  // ══════════════════════════════════════════════════════════════════════════

  /** 全部元素选择（每次从 AppStorage 解析；表很小，不做缓存） */
  static elemSels(): SkinElemSel[] {
    const raw: string | undefined = AppStorage.get<string>(SKIN_ELEM_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return [];
    }
    const arr = JSON.parse(raw) as SkinElemSel[];
    return arr !== undefined && arr !== null ? arr : [];
  }

  /** 读单个元素的当前选择；无 = 该元素「无」⇒ 零渲染透出真实背景 */
  static elemSel(key: string): SkinElemSel | null {
    const arr: SkinElemSel[] = SkinStore.elemSels();
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].key === key) {
        return arr[i];
      }
    }
    return null;
  }

  /**
   * 写/清单个元素选择（**按 key 精确作用域**：null = 只删这一个 key。
   * ⚠️ 2026-11-06 修一个真 bug：旧签名 setElemSel(null) 会把**整张表**清空——
   * 「无/默认外观」一动就殃及全部元素，m80 上表现为点了没反应/状态乱。
   * 写后由 AppStorage 持久化链路自动落盘。）
   */
  static setElemSel(key: string, sel: SkinElemSel | null): void {
    const arr: SkinElemSel[] = SkinStore.elemSels();
    const out: SkinElemSel[] = [];
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].key !== key) {
        out.push(arr[i]);
      }
    }
    if (sel !== null) {
      out.push(sel);
    }
    AppStorage.setOrCreate<string>(SKIN_ELEM_KEY, JSON.stringify(out));
  }

  /**
   * 一键整套方案：把某个包的 五组元素 写进选择表（信息窗传统一个选择写 top+bottom 两个键，
   * 跃显单键；2026-11-07）。
   * packId = '' ⇒ 按键清空全部组（默认外观），不动其它键。
   */
  static applyPresetPack(packId: string): void {
    const keys: string[] = [
      SkinElementKey.BAND_TOP, SkinElementKey.BAND_BOTTOM,
      SkinElementKey.TEXT_FRAME, SkinElementKey.INFOBAR_BG_TOP,
      SkinElementKey.INFOBAR_BG_BOTTOM, SkinElementKey.INFOBAR_LEAN
    ];
    if (packId === '') {
      for (let i = 0; i < keys.length; i++) {
        SkinStore.setElemSel(keys[i], null);
      }
      return;
    }
    const pack: SkinPack | null = SkinStore.activePackById(packId);
    if (pack === null) {
      return;
    }
    for (let i = 0; i < keys.length; i++) {
      const slot: SkinSlot | null = findSlot(pack, keys[i]);
      if (slot === null) {
        SkinStore.setElemSel(keys[i], null); // 包里没配这个元素 = 无（透出真实背景）
        continue;
      }
      const sel: SkinElemSel = {
        key: keys[i], type: slot.type,
        asset: slot.asset, sourcePack: pack.id,
        color: slot.color, colorEnd: slot.colorEnd, slice: slot.slice
      };
      SkinStore.setElemSel(keys[i], sel);
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 元素图层排布（2026-11-08 用户拍板）：五元素各设图层 1~4，**1=最顶**，默认全 1。
  // 同层冲突时按固定优先序渲染（SKIN_TIE_ORDER，SkinCore）：跃显 > 信息窗·传统 > 框 > 留白带
  // ⇒ 默认状态下信息窗/绝对显示区域皮肤覆盖在上下留白之上。
  // 持久化与选择表同款（AppStorage PersistentStorage JSON map），阅读页进场解析一次。
  // ══════════════════════════════════════════════════════════════════════════

  /** 读元素图层（1~4，越界/缺失收敛到默认 1） */
  static elemLayer(key: string): number {
    const raw: string | undefined = AppStorage.get<string>(SKIN_LAYER_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return 1;
    }
    const map = JSON.parse(raw) as Record<string, number>;
    const v: number | undefined = map[key];
    const n: number = (v === undefined || v === null) ? 1 : Math.round(v);
    return n < 1 ? 1 : (n > 4 ? 4 : n);
  }

  /** 写元素图层（越界收敛 1~4；只动本 key，不殃及其它元素） */
  static setElemLayer(key: string, layer: number): void {
    let map = {} as Record<string, number>;
    const raw: string | undefined = AppStorage.get<string>(SKIN_LAYER_KEY);
    if (raw !== undefined && raw !== null && raw !== '') {
      map = JSON.parse(raw) as Record<string, number>;
    }
    const n: number = layer < 1 ? 1 : (layer > 4 ? 4 : Math.round(layer));
    map[key] = n;
    AppStorage.setOrCreate<string>(SKIN_LAYER_KEY, JSON.stringify(map));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 元素上下微调（2026-11-08 用户拍板）：每元素独立 Y 偏移，±50vp，**0 = 元素原位**，
  // 正 = 下移。渲染层在几何/避让算完后整体平移渲染 y（不改尺寸、不参与避让）。
  // 持久化与图层表同款（AppStorage PersistentStorage JSON map），阅读页进场读一次。
  // ══════════════════════════════════════════════════════════════════════════

  /** 上下微调的收敛上下限（vp） */
  private static readonly OFFSET_LIMIT_VP: number = 50;

  /** 全表读取（渲染层进场一次；键缺失/表空 = 全 0 原位） */
  static elemOffsetYMap(): Record<string, number> {
    const raw: string | undefined = AppStorage.get<string>(SKIN_OFFSET_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return {} as Record<string, number>;
    }
    const map = JSON.parse(raw) as Record<string, number>;
    return map !== undefined && map !== null ? map : {} as Record<string, number>;
  }

  /** 读单元素偏移（缺失/越界收敛到 ±50 内，默认 0） */
  static elemOffsetY(key: string): number {
    const map: Record<string, number> = SkinStore.elemOffsetYMap();
    const v: number | undefined = map[key];
    if (v === undefined || v === null) {
      return 0;
    }
    return Math.max(-SkinStore.OFFSET_LIMIT_VP,
      Math.min(SkinStore.OFFSET_LIMIT_VP, Math.round(v)));
  }

  /** 写单元素偏移（越界收敛 ±50；只动本 key） */
  static setElemOffsetY(key: string, vp: number): void {
    const map: Record<string, number> = SkinStore.elemOffsetYMap();
    map[key] = Math.max(-SkinStore.OFFSET_LIMIT_VP,
      Math.min(SkinStore.OFFSET_LIMIT_VP, Math.round(vp)));
    AppStorage.setOrCreate<string>(SKIN_OFFSET_KEY, JSON.stringify(map));
  }

  /** 选择 UI 可见的包（内置兜底包 visible=false 不列出；2026-11-06） */  static visiblePacks(): SkinPack[] {
    const out: SkinPack[] = [];
    for (let i = 0; i < SkinStore.packs.length; i++) {
      if (SkinStore.packs[i].visible !== false) {
        out.push(SkinStore.packs[i]);
      }
    }
    return out;
  }

  /** 按 id 直查注册表里的包（activePack 依赖当前选中 id，这里独立查） */
  static activePackById(packId: string): SkinPack | null {
    for (let i = 0; i < SkinStore.packs.length; i++) {
      if (SkinStore.packs[i].id === packId) {
        return SkinStore.packs[i];
      }
    }
    return null;
  }

  /**
   * 选择 → 渲染槽位（ReaderPage3.resolveSkinSlots 消费）。
   * · 预制：按 dark 从来源包取 light/dark 变体（规范 §4.1 回落链），resolvedPath =
   *   `skins/<包id>/<素材>`；
   * · 自定义：resolvedPath = customPath（file://，亮暗同图）；
   * · sel = null 或来源包已不存在 ⇒ null（零渲染）。
   */
  static selToSlot(sel: SkinElemSel | null, dark: boolean): SkinSlot | null {
    if (sel === null) {
      return null;
    }
    if (sel.customPath !== undefined && sel.customPath !== '') {
      const custom: SkinSlot = {
        key: sel.key, type: SkinAssetType.IMAGE,
        resolvedPath: sel.customPath, slice: sel.slice
      };
      return custom;
    }
    if (sel.sourcePack === undefined || sel.sourcePack === '') {
      return null;
    }
    const pack: SkinPack | null = SkinStore.activePackById(sel.sourcePack);
    if (pack === null) {
      return null;
    }
    const slot: SkinSlot | null = dark ? findDarkSlot(pack, sel.key) : findSlot(pack, sel.key);
    if (slot === null) {
      return null;
    }
    const out: SkinSlot = {
      key: slot.key, type: slot.type, color: slot.color, colorEnd: slot.colorEnd,
      slice: slot.slice, insetExtraVp: slot.insetExtraVp,
      resolvedPath: slot.asset !== undefined && slot.asset !== ''
        ? SkinStore.rawfilePath(pack.id, slot) : undefined
    };
    return out;
  }

  /**
   * 解析一个元素的皮肤槽位（回落链，规范 §4.1 / §5.3）：
   *   深色档：dark[key] → elements[key] → null；亮色档：elements[key] → null。
   * 返回 null = 该元素无皮肤 ⇒ 渲染层跳过（默认外观，一行不改现状）。
   */
  static resolve(pack: SkinPack, key: string, dark: boolean): SkinSlot | null {
    if (dark) {
      const d: SkinSlot | null = findDarkSlot(pack, key);
      if (d !== null) {
        return d;
      }
    }
    return findSlot(pack, key);
  }

  /**
   * 内置占位皮肤包（code 通道，P1 用；素材为"暖纸"极简配色，正式素材 P2 换）。
   * ⚠️ 不含 `reader.text.fill`：该元素必须画在正文层之下，P1 的插入槽位在正文之上
   *    （规范 §5.2 方案 A：RK 档的芯由 themeColor 承担；自绘档的芯 P2 单独开槽位）。
   * ⚠️ 颜色即素材：换素材不改代码（P2 走 manifest 后本包降级为兜底演示包）。
   */
  private static builtinCodePack(): SkinPack {
    const light: SkinSlot[] = [
      { key: SkinElementKey.BAND_TOP, type: SkinAssetType.CODE,
        color: '#FFF1DE', colorEnd: '#FFFBF3' },
      { key: SkinElementKey.BAND_BOTTOM, type: SkinAssetType.CODE,
        color: '#FFFBF3', colorEnd: '#FFF1DE' },
      { key: SkinElementKey.TEXT_FRAME, type: SkinAssetType.CODE,
        color: '#C8A272' },
      { key: SkinElementKey.INFOBAR_BG_TOP, type: SkinAssetType.CODE,
        color: '#80F6E9D2' },
      { key: SkinElementKey.INFOBAR_BG_BOTTOM, type: SkinAssetType.CODE,
        color: '#80F6E9D2' }
    ];
    const dark: SkinSlot[] = [
      { key: SkinElementKey.BAND_TOP, type: SkinAssetType.CODE,
        color: '#241C17', colorEnd: '#1C1613' },
      { key: SkinElementKey.BAND_BOTTOM, type: SkinAssetType.CODE,
        color: '#1C1613', colorEnd: '#241C17' },
      { key: SkinElementKey.TEXT_FRAME, type: SkinAssetType.CODE,
        color: '#7A5C42' },
      { key: SkinElementKey.INFOBAR_BG_TOP, type: SkinAssetType.CODE,
        color: '#802E241E' },
      { key: SkinElementKey.INFOBAR_BG_BOTTOM, type: SkinAssetType.CODE,
        color: '#802E241E' }
    ];
    const pack: SkinPack = {
      formatVersion: SKIN_FORMAT_VERSION,
      id: 'warm-paper-lite',
      name: '暖纸·极简（内置占位）',
      previewColor: '#FFF1DE',
      visible: false,
      elements: light,
      dark: dark
    };
    return pack;
  }
}
