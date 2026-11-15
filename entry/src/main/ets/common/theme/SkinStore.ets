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
import { fileIo as fs } from '@kit.CoreFileKit';
// 「阅读皮肤」总开关读写（ensureOn 唯一写入口；键在 MySetConstants）
import { PreferencesUtil } from '@pura/harmony-utils';
import MySetConstants from '../constants/MySetConstants';
import { SkinAssetType, SkinElementKey, SkinPack, SkinSlice, SkinSlot,
  findDarkSlot, findSlot, SKIN_FORMAT_VERSION, SKIN_SOURCE_LOCAL,
  SKIN_BORDER_STYLE_SOLID, SKIN_BORDER_STYLE_DASHED,
  SKIN_BORDER_WIDTH_MIN_VP, SKIN_BORDER_WIDTH_MAX_VP,
  SKIN_BORDER_RADIUS_MIN_VP, SKIN_BORDER_RADIUS_MAX_VP,
  SKIN_PREVIEW_DIR, SKIN_PREVIEW_LEAN_FILE } from './SkinCore';

/** AppStorage/PersistentStorage 键：当前皮肤包 id（v2 起仅作兼容保留，渲染不再消费） */
const SKIN_ID_KEY: string = 'readerSkinPackId';

/** AppStorage/PersistentStorage 键：按元素选择表（v2 模型，JSON 字符串） */
const SKIN_ELEM_KEY: string = 'readerSkinElemSel';

/** AppStorage/PersistentStorage 键：元素图层排布表（2026-11-08，JSON map：key → 1~4） */
const SKIN_LAYER_KEY: string = 'readerSkinElemLayer';

/** AppStorage/PersistentStorage 键：元素上下微调表（2026-11-08，JSON map：key → ±50vp，0=原位） */
const SKIN_OFFSET_KEY: string = 'readerSkinElemOffsetY';

/** AppStorage/PersistentStorage 键：自定义素材库（2026-11-08，JSON map：key → 路径数组，≤5） */
const SKIN_LIB_KEY: string = 'readerSkinCustomLib';

/** AppStorage/PersistentStorage 键：元素增宽增高表（2026-11-08，JSON map：key → {dw,dh} vp） */
const SKIN_SIZE_KEY: string = 'readerSkinElemSize';

/** AppStorage/PersistentStorage 键：元素横向位置表（2026-11-10，JSON map：key → 0~100%，跃显专用） */
const SKIN_POSX_KEY: string = 'readerSkinElemPosX';

/** AppStorage/PersistentStorage 键：元素大小百分比表（2026-11-12，JSON map：key → −100~100，跃显专用；0 = 标准） */
const SKIN_SCALE_KEY: string = 'readerSkinElemScale';

/** AppStorage/PersistentStorage 键：信息窗·边框配置表（2026-11-10，JSON map：key → 配置对象） */
const SKIN_BORDER_KEY: string = 'readerSkinElemBorder';

/** AppStorage/PersistentStorage 键：外观状态旗（2026-11-12，'0'=默认外观 / '1'=自定义外观） */
const SKIN_CUSTOM_FLAG_KEY: string = 'readerSkinStateCustom';

/** 单元素素材库容量上限（2026-11-08 用户拍板：最多 5 张，1-5 排序，弹窗内删除，删除后自动前移补位） */
export const SKIN_LIB_MAX: number = 5;

/** 增宽/增高单项收敛上下限（vp） */
export const SKIN_SIZE_LIMIT_VP: number = 50;

/** 元素尺寸增量（信息窗·传统 / 阅读区框 / 信息窗·边框 / 上下留白带，2026-11-08 拍板、2026-11-10 扩围） */
export interface SkinElemSize {
  /** 增宽（vp，正=变宽；对称增减中心不动，留白带超屏对称外扩） */
  dw: number;
  /** 增高（vp，正=变高；框/信息窗中心不动，留白带向正文方向生长） */
  dh: number;
}

/**
 * 信息窗·边框配置（2026-11-10 用户拍板）：code 通道线框，与传统底板/跃显相互独立可同开。
 * 边框是**配置型**元素（无素材选择）⇒「开启」必须显式（on），默认关 = 老用户零变化。
 */
export interface SkinElemBorder {
  /** 是否启用（false = 不渲染） */
  on: boolean;
  /** 线型：0 = 实线 / 1 = 虚线（SkinCore.SKIN_BORDER_STYLE_*） */
  style: number;
  /** 线粗（vp，1~10） */
  widthVp: number;
  /** 线色（#AARRGGBB，含不透明度；取色弹窗产出） */
  color: string;
  /** 圆角（vp，0~50） */
  radiusVp: number;
}

/** 信息窗·边框默认配置（on = false ⇒ 不渲染；颜色 = 半透明暖灰，面板取色可随时改） */
export const SKIN_BORDER_DEFAULT: SkinElemBorder = {
  on: false,
  style: SKIN_BORDER_STYLE_SOLID,
  widthVp: 2,
  color: '#80B0AFA8',
  radiusVp: 0
};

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

/** rawfile 皮肤包清单索引（规范 §4.4：rawfile/skins/index.json 列出全部内置包 id） */
interface SkinIndex {
  packs: string[];
}

export class SkinStore {
  private static packs: SkinPack[] = [];
  private static appContext: common.UIAbilityContext | null = null;

  /**
   * 渲染层实际消费的 6 个**素材型**元素 key（2026-11-13 单一通路提取）：
   * 整套应用（applyPresetPack）、在用包判定（localPackInUse / isPackInUse）、
   * 卸载清选择（unregister）、接续对齐（SkinContinuity.SYNC_KEYS）都以同一份为准。
   * ⚠️ 新增元素先改规范文档再改这里（§3.1 注册表）。
   */
  private static readonly RENDER_KEYS: string[] = [
    SkinElementKey.BAND_TOP, SkinElementKey.BAND_BOTTOM, SkinElementKey.TEXT_FRAME,
    SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BG_BOTTOM, SkinElementKey.INFOBAR_LEAN
  ];

  /**
   * 应用启动时调用一次（EntryAbility，与 themeManager.init() 同点）。
   * context 用于读 rawfile 皮肤包（P2.1）；不传 = 只注册 code 内置包（向后兼容）。
   */
  static init(context?: common.UIAbilityContext): void {
    PersistentStorage.persistProp<string>(SKIN_ID_KEY, '');
    PersistentStorage.persistProp<string>(SKIN_ELEM_KEY, '[]');
    PersistentStorage.persistProp<string>(SKIN_LAYER_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_OFFSET_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_LIB_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_SIZE_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_POSX_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_SCALE_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_BORDER_KEY, '{}');
    PersistentStorage.persistProp<string>(SKIN_CUSTOM_FLAG_KEY, '0');
    SkinStore.registerBuiltin(SkinStore.builtinCodePack());
    // VIP 预览专用内置包（2026-11-15）：code 通道零素材，visible=false 不进任何选择 UI；
    // 只在「VIP 弹窗 → 预览效果」的固定排布预览里由 previewSlotFor() 消费。
    // 口子：将来把预览做成在线主题包时，只改 PREVIEW_PACK_ID 指向那个包 id（或换 rawfile/素材包）。
    SkinStore.registerBuiltin(SkinStore.vipPreviewPack());
    if (context !== undefined && context !== null) {
      SkinStore.appContext = context;
      SkinStore.loadRawfilePacks();
      // 在线主题库（2026-11-13）：把下载到沙箱的包一并注册（同步扫描，失败静默）
      SkinStore.loadLocalPacks();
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

  // ══════════════════════════════════════════════════════════════════════════
  // 在线主题库 · 沙箱包（2026-11-13）
  //   结构与 rawfile 包**完全一致**（`manifest.json` + 素材），只是根目录在沙箱：
  //   `<filesDir>/skins/<packId>/`；zip 副本留在 `<filesDir>/skins_zips/<id>_v<ver>.zip`
  //   （接续传包直接复用副本，不重新压缩）。
  // ══════════════════════════════════════════════════════════════════════════

  /** 沙箱皮肤包根目录（'' = 尚未 init） */
  static localRoot(): string {
    const ctx: common.UIAbilityContext | null = SkinStore.appContext;
    return ctx === null ? '' : ctx.filesDir + '/skins';
  }

  /** zip 副本目录（接续传包/重装用） */
  static localZipRoot(): string {
    const ctx: common.UIAbilityContext | null = SkinStore.appContext;
    return ctx === null ? '' : ctx.filesDir + '/skins_zips';
  }

  /** 单个下载包的目录：`<filesDir>/skins/<id>` */
  static localDir(packId: string): string {
    return SkinStore.localRoot() + '/' + packId;
  }

  /** zip 副本路径：`<id>_v<version>.zip` */
  static localZipPath(packId: string, version: number): string {
    return SkinStore.localZipRoot() + '/' + packId + '_v' + String(version) + '.zip';
  }

  /**
   * 启动时扫描沙箱包并注册（同步，失败静默）。
   * 约定：`skins/<id>/manifest.json`，且**目录名必须等于 manifest.id**（防手滑改名导致路径对不上）。
   */
  static loadLocalPacks(): void {
    const root: string = SkinStore.localRoot();
    if (root.length === 0 || !fs.accessSync(root)) {
      return;
    }
    let names: string[] = [];
    try {
      names = fs.listFileSync(root);
    } catch (e) {
      console.info('[SkinStore] local list failed: ' + String(e));
      return;
    }
    for (let i = 0; i < names.length; i++) {
      const dir: string = names[i];
      if (dir.startsWith('.incoming') || dir.endsWith('.bak')) {
        continue; // 安装中的临时目录 / 回滚备份
      }
      const mf: string = root + '/' + dir + '/manifest.json';
      if (!fs.accessSync(mf)) {
        continue;
      }
      try {
        const pack: SkinPack = JSON.parse(fs.readTextSync(mf)) as SkinPack;
        if (pack === null || pack === undefined || pack.id !== dir) {
          console.info('[SkinStore] local pack skipped (id mismatch): ' + dir);
          continue;
        }
        // `_installed.json`：安装器写的运行时信息（zip 的 sha256 / 体积 / 安装时间）。
        // 接续传包时源端要带 `PackSha` ⇒ 必须从这里取，而不是从 manifest（manifest 里没有也不该有）。
        const stampPath: string = root + '/' + dir + '/_installed.json';
        if (fs.accessSync(stampPath)) {
          try {
            const st = JSON.parse(fs.readTextSync(stampPath)) as Record<string, Object>;
            if (st !== null && st !== undefined) {
              const sha: Object | undefined = st['sha256'];
              if (typeof sha === 'string' && sha.length === 64) {
                pack.sha256 = sha;
              }
            }
          } catch (e2) {
            console.info('[SkinStore] stamp unreadable: ' + dir);
          }
        }
        SkinStore.registerLocal(pack);
      } catch (e) {
        console.info('[SkinStore] local pack skipped: ' + dir + ' ' + String(e));
      }
    }
  }

  /** 下载包缩略图的本地缓存路径（'' = 没缓存；列表优先用它，断网也有图） */
  static localPreviewPath(packId: string): string {
    const ctx: common.UIAbilityContext | null = SkinStore.appContext;
    if (ctx === null) {
      return '';
    }
    const p: string = ctx.filesDir + '/skins_preview/' + packId + '.png';
    return fs.accessSync(p) ? ('file://' + p) : '';
  }

  /**
   * 注册下载包（`source = local`；同 id 旧版本直接替换）。
   * ⚠️ 与内置包同 id 时**内置优先**（永不覆盖 rawfile 包），避免"下载包顶掉内置素材"。
   */
  static registerLocal(pack: SkinPack): void {
    if (pack.formatVersion !== SKIN_FORMAT_VERSION) {
      return;
    }
    pack.source = SKIN_SOURCE_LOCAL;
    for (let i = SkinStore.packs.length - 1; i >= 0; i--) {
      if (SkinStore.packs[i].id !== pack.id) {
        continue;
      }
      if (SkinStore.packs[i].source !== SKIN_SOURCE_LOCAL) {
        return; // 内置包占用该 id ⇒ 拒绝
      }
      SkinStore.packs.splice(i, 1);
    }
    SkinStore.packs.push(pack);
  }

  /** 已安装的下载包版本（未安装 = -1） */
  static installedVersion(packId: string): number {
    for (let i = 0; i < SkinStore.packs.length; i++) {
      const p: SkinPack = SkinStore.packs[i];
      if (p.id === packId && p.source === SKIN_SOURCE_LOCAL) {
        return p.version ?? 0;
      }
    }
    return -1;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // VIP 预览（2026-11-15）：固定排布（上下动画 + 信息窗顶部）+ 固定预览包。
  // 渲染层在预览模式下用 previewSlotFor() 换数据源，**不写用户选择表** ——
  // 退出预览零恢复、崩溃零残留（标志丢了自然回落用户皮肤）。
  // ══════════════════════════════════════════════════════════════════════════

  /** 预览专用内置包 id（口子：回头做成在线/素材主题包时只改这一行 + vipPreviewPack 实现） */
  static readonly PREVIEW_PACK_ID: string = 'vip-preview';

  // ══════════════════════════════════════════════════════════════════════════
  // 预览固定参数（2026-11-16 用户拍板：「我们设备实际的参数」= 非 VIP 预览效果）
  // 取值 = 2026-11-16 开发机 SGT-AL10 主题面板逐项读数（devecocli ui layout dump 的
  // Slider text + 面板文本），不是拍脑袋的默认值：
  //   正文·边框   实线 / 线粗 2 / 圆角 10 / 线色 #80B0AFA8 / 竖向 0 / 增宽增高 0 / 图层 1
  //   信息窗·边框 同上（两份配置型元素共用一套读数）
  //   信息窗·跃显 横向位置 85% / 大小 0（标准）/ 竖向 +17vp / 趴在上方 / 图层 1
  // ⚠️ 配置型边框**不在皮肤包里**（主题包写这两个 key 会被安装器整包拒），所以预览的边框
  //    必须由本方法单独给；渲染层在预览模式下用它替换 `elemBorder()` 的用户表。
  // ══════════════════════════════════════════════════════════════════════════

  /** 预览跃显横向位置（0~100%，0=条左缘 / 100=条右缘） */
  static readonly PREVIEW_LEAN_POS_X: number = 85;
  /** 预览跃显大小滑条值（−100~100，0=标准） */
  static readonly PREVIEW_LEAN_SCALE: number = 0;
  /** 预览跃显竖向微调（vp，正=下移；2026-11-16 用户按真机观感改成 17） */
  static readonly PREVIEW_LEAN_OFF_Y: number = 17;
  /** 预览跃显趴伏位置（0=趴在上方 / 1=趴在下方） */
  static readonly PREVIEW_LEAN_POS: number = 0;

  /** 预览边框配置（正文·边框 / 信息窗·边框 共用一份读数） */
  static readonly PREVIEW_BORDER: SkinElemBorder = {
    on: true, style: SKIN_BORDER_STYLE_SOLID, widthVp: 2, color: '#80B0AFA8', radiusVp: 10
  };

  /** 预览模式下的边框配置源：两个配置型 key 给固定读数，其它 key 一律 null（回落用户表） */
  static previewBorderFor(key: string): SkinElemBorder | null {
    if (key === SkinElementKey.TEXT_BORDER || key === SkinElementKey.INFOBAR_BORDER) {
      return SkinStore.PREVIEW_BORDER;
    }
    return null;
  }

  /**
   * 预览跃显素材的沙箱副本（`file://…`；空 = 副本不存在/无 context ⇒ 回落 rawfile 路径）。
   * 副本由 `SkinPreviewBook.openSkinPreviewBook(fixedLayout=true)` 同步写出。
   */
  static previewLeanCopyPath(): string {
    const ctx: common.UIAbilityContext | null = SkinStore.appContext;
    if (ctx === null) {
      return '';
    }
    const p: string = ctx.filesDir + '/' + SKIN_PREVIEW_DIR + '/' + SKIN_PREVIEW_LEAN_FILE;
    return fs.accessSync(p) ? 'file://' + p : '';
  }

  /** VIP 预览模式：直接从内置预览包 resolve 槽位（**不走用户选择表**）；包/槽位缺 = null（渲染回落） */
  static previewSlotFor(key: string, dark: boolean): SkinSlot | null {
    const pack: SkinPack | null = SkinStore.activePackById(SkinStore.PREVIEW_PACK_ID);
    if (pack === null) {
      return null;
    }
    const slot: SkinSlot | null = SkinStore.resolve(pack, key, dark);
    if (slot === null) {
      return null;
    }
    const out: SkinSlot = {
      key: slot.key, type: slot.type,
      color: slot.color, colorEnd: slot.colorEnd,
      slice: slot.slice, insetExtraVp: slot.insetExtraVp
    };
    if (slot.asset !== undefined && slot.asset !== '') {
      out.asset = slot.asset;
      // 跃显素材优先用沙箱副本（file:// ⇒ 走内容归一）；副本缺失才回落 rawfile 相对路径
      const copy: string = slot.key === SkinElementKey.INFOBAR_LEAN
        ? SkinStore.previewLeanCopyPath() : '';
      out.resolvedPath = copy !== '' ? copy
        : SkinStore.rawfilePath(SkinStore.PREVIEW_PACK_ID, slot);
    }
    return out;
  }

  /**
   * 预览专用内置包（2026-11-16 用户拍板：「我们设备当前的效果」就当作非 VIP 预览效果）。
   *
   * 形态 = 开发机实测那份配置的三个元素，**多一个都不放**：
   * · 跃显 → 位图槽位 `lean.png`（rawfile 随包出；跃显只收 IMAGE 通道，SkinInstaller 硬约束）；
   * · 正文·边框 / 信息窗·边框 → 配置型元素**不在包里**，由 `previewBorderFor()` 单独给；
   * · 留白带 / 阅读区框 / 信息窗底板 → 开发机上是「无」，所以本包**不留槽位**（留了就会
   *   多出插件色块/棕线框，与"当前效果"不符）。
   * ⚠️ 缺槽位时渲染层回落用户选择表（`skinSlotOf`）—— 非 VIP 用户的选择表本来就是空，
   *    所以回落等于"不渲染"，正好。
   */
  private static vipPreviewPack(): SkinPack {
    const light: SkinSlot[] = [
      { key: SkinElementKey.INFOBAR_LEAN, type: SkinAssetType.IMAGE,
        asset: SKIN_PREVIEW_LEAN_FILE }
    ];
    const dark: SkinSlot[] = [
      { key: SkinElementKey.INFOBAR_LEAN, type: SkinAssetType.IMAGE,
        asset: SKIN_PREVIEW_LEAN_FILE }
    ];
    const pack: SkinPack = {
      formatVersion: SKIN_FORMAT_VERSION,
      id: 'vip-preview',
      name: '喵阅预览·暖金',
      previewColor: '#FFE3CF',
      visible: false,
      elements: light,
      dark: dark
    };
    return pack;
  }

  /**
   * 当前正在使用的**下载包**（接续传包用，2026-11-13）：
   * 扫 6 个可选元素的 `sourcePack`，第一个指向 local 包的就是"正在用的主题包"。
   * 内置包（rawfile）不算 —— 两端都有，不需要传。没有任何下载包在用 ⇒ null。
   */
  static localPackInUse(): SkinPack | null {
    const keys: string[] = SkinStore.RENDER_KEYS;
    for (let i = 0; i < keys.length; i++) {
      const sel: SkinElemSel | null = SkinStore.elemSel(keys[i]);
      if (sel === null || sel.sourcePack === undefined || sel.sourcePack === '') {
        continue;
      }
      const pack: SkinPack | null = SkinStore.activePackById(sel.sourcePack);
      if (pack !== null && pack.source === SKIN_SOURCE_LOCAL) {
        return pack;
      }
    }
    return null;
  }

  /** 正在使用的下载包的 zip 副本路径（'' = 没有/文件不在） */
  static zipOfInUse(): string {
    const pack: SkinPack | null = SkinStore.localPackInUse();
    if (pack === null) {
      return '';
    }
    const p: string = SkinStore.localZipPath(pack.id, pack.version ?? 0);
    return fs.accessSync(p) ? p : '';
  }

  /** 是否已安装为该 id 的下载包 */
  static isLocalInstalled(packId: string): boolean {
    return SkinStore.installedVersion(packId) >= 0;
  }

  /**
   * 卸载下载包：从注册表移除 + 把所有指向它的元素选择写回"无"。
   * ⚠️ 清选择走 **silent** 写入口（2026-11-13）：删除包不是"用户调参"动作，不该把
   * 「外观状态旗」翻成自定义（旗子已是 '1' 时无影响；防的是未来"默认外观态删包"路径）。
   */
  static unregister(packId: string): void {
    for (let i = SkinStore.packs.length - 1; i >= 0; i--) {
      const p: SkinPack = SkinStore.packs[i];
      if (p.id === packId && p.source === SKIN_SOURCE_LOCAL) {
        SkinStore.packs.splice(i, 1);
      }
    }
    const keys: string[] = SkinStore.RENDER_KEYS;
    for (let i = 0; i < keys.length; i++) {
      const sel: SkinElemSel | null = SkinStore.elemSel(keys[i]);
      if (sel !== null && sel.sourcePack === packId) {
        SkinStore.setElemSelSilent(keys[i], null);
      }
    }
  }

  /** 该下载包是否正被 6 个元素之一使用（删除确认弹窗的"正在使用中"提示用） */
  static isPackInUse(packId: string): boolean {
    const keys: string[] = SkinStore.RENDER_KEYS;
    for (let i = 0; i < keys.length; i++) {
      const sel: SkinElemSel | null = SkinStore.elemSel(keys[i]);
      if (sel !== null && sel.sourcePack === packId) {
        return true;
      }
    }
    return false;
  }

  /** 当前皮肤包 id（'' = 未启用） */
  static activePackId(): string {
    const v: string | undefined = AppStorage.get<string>(SKIN_ID_KEY);
    if (v === undefined || v === null) {
      return '';
    }
    return v;
  }

  /**
   * 目标端**能否按包名重建**该元素（接续跨版本降级用，2026-11-13 缺口 D）。
   * · `packId` 为空 = 不是包内素材（code 通道 / 自定义导入）⇒ 不需要包，恒 true；
   * · 包不在本机（对端版本没有这个包）⇒ false；
   * · 包在、但包里没这个 key 的槽位（包改版删元素）⇒ false。
   * 与渲染侧 `selToSlot()` 的判据同源（那里包/槽位缺失也返回 null），不要各写一套。
   */
  static packHasSlot(packId: string, key: string): boolean {
    if (packId.length === 0) {
      return true;
    }
    const pack: SkinPack | null = SkinStore.activePackById(packId);
    if (pack === null) {
      return false;
    }
    return findSlot(pack, key) !== null || findDarkSlot(pack, key) !== null;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // v2 按元素选择模型（2026-11-06 UI 层改版：正文区/信息窗/顶部留白/底部留白各自独立）
  // ══════════════════════════════════════════════════════════════════════════

  /** 全部元素选择（每次从 AppStorage 解析；表很小，不做缓存；损坏数据兜底为空表不抛出） */
  static elemSels(): SkinElemSel[] {
    const raw: string | undefined = AppStorage.get<string>(SKIN_ELEM_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as SkinElemSel[];
      return arr !== undefined && arr !== null ? arr : [];
    } catch (e) {
      console.error('SkinStore: elemSels corrupted, fallback to empty: ' + String(e));
      return [];
    }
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
    SkinStore.touchCustom();
    SkinStore.setElemSelSilent(key, sel);
  }

  /**
   * silent 写（不触发 touchCustom）：**只有"非用户调参"的系统动作**用——
   * 目前唯一调用方 = `unregister()`（卸载包清选择）。面板/主题库/接续对齐等
   * 一切"用户可感知的外观变化"必须走 `setElemSel`（保持外观状态旗口径）。
   */
  static setElemSelSilent(key: string, sel: SkinElemSel | null): void {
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
   * 一键整套方案：把某个包的全部可渲染元素写进选择表。
   * packId = '' ⇒ 清空全部组（默认外观），不动其它键。
   * ⚠️ **2026-11-15 部分包口径（用户拍板）**：包里**没配**的元素不再清成"无"，
   * 而是**保留用户现状** —— 在线主题库接受不完整包（只有个别元素），应用时只动包内有的。
   * "全部回默认"的入口是面板「默认外观 = 全部重置」（applyPresetPack('') 分支）。
   */
  static applyPresetPack(packId: string): void {
    const keys: string[] = SkinStore.RENDER_KEYS;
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
        continue; // 部分包：没配的元素保留用户现状（旧实现写 null = 静默清掉其它皮肤）
      }
      SkinStore.setElemSel(keys[i], SkinStore.selFromSlot(keys[i], slot, pack.id));
    }
  }

  /**
   * 只应用一个包的**一个元素组**（2026-11-15，总弹窗子分类卡与元素皮肤弹窗的入口）：
   * 组内 key 包里有槽位就写入、没槽位就跳过（不动用户现状）——"精准换装"。
   * 与 `applyPresetPack` 的区别：不碰组外任何元素。
   * 调用后通常要跟 `SkinStore.ensureOn()`（总开关门禁）。
   */
  static applyPackGroup(packId: string, keys: string[]): void {
    const pack: SkinPack | null = SkinStore.activePackById(packId);
    if (pack === null) {
      return;
    }
    for (let i = 0; i < keys.length; i++) {
      const slot: SkinSlot | null = findSlot(pack, keys[i]);
      if (slot === null) {
        continue;
      }
      SkinStore.setElemSel(keys[i], SkinStore.selFromSlot(keys[i], slot, pack.id));
    }
  }

  /** 包槽位 → 元素选择（applyPresetPack / applyPackGroup 共用一条构造通路） */
  private static selFromSlot(key: string, slot: SkinSlot, packId: string): SkinElemSel {
    const sel: SkinElemSel = {
      key: key, type: slot.type,
      asset: slot.asset, sourcePack: packId,
      color: slot.color, colorEnd: slot.colorEnd, slice: slot.slice
    };
    return sel;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 外观状态旗（2026-11-12 用户拍板）：状态只有 默认外观 / 自定义外观 两态。
  // '0' = 默认外观 / '1' = 自定义外观。任何参数写动作经 touchCustom 自动翻 '1'
  // （单点埋在各 setter 内，防遗漏）；「默认外观 = 全部重置」完成后由面板显式写 '0'；
  // Preferences 路径（等比平铺/趴伏位置）不走 SkinStore setter，由面板补写旗子。
  // ══════════════════════════════════════════════════════════════════════════

  /** 当前是否「自定义外观」态（面板渲染唯一读法） */
  static isCustomState(): boolean {
    return AppStorage.get<string>(SKIN_CUSTOM_FLAG_KEY) === '1';
  }

  /** 显式写状态旗（true = 自定义外观；false 仅「默认外观全重置」完成后调用） */
  static setCustomState(custom: boolean): void {
    AppStorage.setOrCreate<string>(SKIN_CUSTOM_FLAG_KEY, custom ? '1' : '0');
  }

  /** 参数写动作统一入口（各 setter 内调用）：自动切「自定义外观」 */
  private static touchCustom(): void {
    if (!SkinStore.isCustomState()) {
      SkinStore.setCustomState(true);
    }
  }

  /**
   * 打开「阅读皮肤」总开关（阅读页渲染门禁 `SET_READER_SKIN_ON`）。
   *
   * 2026-11-13 收口：以前只有面板私有的 `ensureOn()` 写它 ⇒ 从**主题库安装/应用**
   * 或从素材库重应用时漏写，表现为"面板显示选了、阅读页什么都不显示"。
   * 现在唯一写入口 = 本方法（面板、主题库弹窗都调它）；「默认外观」的关闸仍在面板里。
   */
  static ensureOn(): void {
    PreferencesUtil.putSync(MySetConstants.SET_READER_SKIN_ON, true);
  }

  /**
   * 参数表全部归零（2026-11-12「默认外观 = 全部重置」口径）：图层/微调/增高/横位/大小
   * 清空（缺 key = 各自默认值），边框整表清空（elemBorder 缺 key = 默认关）。
   * 不碰选择表（面板配合 applyPresetPack('') 清）、呈现开关与状态旗（面板收口写）。
   */
  static resetAllParams(): void {
    AppStorage.setOrCreate<string>(SKIN_LAYER_KEY, '{}');
    AppStorage.setOrCreate<string>(SKIN_OFFSET_KEY, '{}');
    AppStorage.setOrCreate<string>(SKIN_SIZE_KEY, '{}');
    AppStorage.setOrCreate<string>(SKIN_POSX_KEY, '{}');
    AppStorage.setOrCreate<string>(SKIN_SCALE_KEY, '{}');
    AppStorage.setOrCreate<string>(SKIN_BORDER_KEY, '{}');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 元素图层排布（2026-11-08 用户拍板）：五元素各设图层 1~4，**1=最顶**，默认全 1。
  // 同层冲突时按固定优先序渲染（SKIN_TIE_ORDER，SkinCore）：跃显 > 信息窗·传统 > 框 > 留白带
  // ⇒ 默认状态下信息窗/绝对显示区域皮肤覆盖在上下留白之上。
  // 持久化与选择表同款（AppStorage PersistentStorage JSON map），阅读页进场解析一次。
  // ══════════════════════════════════════════════════════════════════════════

  /** 读元素图层（1~4，越界/缺失收敛到默认 1；损坏数据兜底 1） */
  static elemLayer(key: string): number {
    const raw: string | undefined = AppStorage.get<string>(SKIN_LAYER_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return 1;
    }
    try {
      const map = JSON.parse(raw) as Record<string, number>;
      const v: number | undefined = map[key];
      const n: number = (v === undefined || v === null) ? 1 : Math.round(v);
      return n < 1 ? 1 : (n > 4 ? 4 : n);
    } catch (e) {
      console.error('SkinStore: elemLayer corrupted, fallback to 1: ' + String(e));
      return 1;
    }
  }

  /** 写元素图层（越界收敛 1~4；只动本 key，不殃及其它元素） */
  static setElemLayer(key: string, layer: number): void {
    SkinStore.touchCustom();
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

  /** 全表读取（渲染层进场一次；键缺失/表空 = 全 0 原位；损坏数据兜底空表不抛出） */
  static elemOffsetYMap(): Record<string, number> {
    const raw: string | undefined = AppStorage.get<string>(SKIN_OFFSET_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return {} as Record<string, number>;
    }
    try {
      const map = JSON.parse(raw) as Record<string, number>;
      return map !== undefined && map !== null ? map : {} as Record<string, number>;
    } catch (e) {
      console.error('SkinStore: elemOffsetYMap corrupted, fallback to empty: ' + String(e));
      return {} as Record<string, number>;
    }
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
    SkinStore.touchCustom();
    const map: Record<string, number> = SkinStore.elemOffsetYMap();
    map[key] = Math.max(-SkinStore.OFFSET_LIMIT_VP,
      Math.min(SkinStore.OFFSET_LIMIT_VP, Math.round(vp)));
    AppStorage.setOrCreate<string>(SKIN_OFFSET_KEY, JSON.stringify(map));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 自定义素材库（2026-11-08 用户拍板）：每元素最多 SKIN_LIB_MAX 张（1-5 排序），
  // 点按缩略图 = 弹出操作窗（应用/删除/取消，2026-11-08 弃用长按——真机失灵）；
  // 库满后再导入被拦截（UI 层提示先删除）。删除的是当前选中素材时连带清该元素选择。
  // 存的是裁剪器落盘后的沙箱 file:// 路径（已按元素比例裁好）。
  // ══════════════════════════════════════════════════════════════════════════

  private static libMap(): Record<string, string[]> {
    const raw: string | undefined = AppStorage.get<string>(SKIN_LIB_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return {} as Record<string, string[]>;
    }
    try {
      const map = JSON.parse(raw) as Record<string, string[]>;
      return map !== undefined && map !== null ? map : {} as Record<string, string[]>;
    } catch (e) {
      console.error('SkinStore: customLib corrupted, fallback to empty: ' + String(e));
      return {} as Record<string, string[]>;
    }
  }

  /** 读元素素材库（1-5 排序；缺失 = 空库） */
  static customLib(key: string): string[] {
    const map: Record<string, string[]> = SkinStore.libMap();
    const arr: string[] | undefined = map[key];
    return arr !== undefined && arr !== null ? arr : [];
  }

  /** 库是否已满（UI 层导入入口据此拦截） */
  static customLibFull(key: string): boolean {
    return SkinStore.customLib(key).length >= SKIN_LIB_MAX;
  }

  /** 追加素材（已满返回 -1 不写；成功返回其在库中的序号 0 起） */
  static addCustomLib(key: string, path: string): number {
    const map: Record<string, string[]> = SkinStore.libMap();
    const arr: string[] = SkinStore.customLib(key);
    if (arr.length >= SKIN_LIB_MAX) {
      return -1;
    }
    arr.push(path);
    map[key] = arr;
    AppStorage.setOrCreate<string>(SKIN_LIB_KEY, JSON.stringify(map));
    return arr.length - 1;
  }

  /**
   * 删除库中第 index 个素材并**前移补位**（用户拍板：无论删哪个，后面的自动跟进排序）。
   * 若删的是该元素当前选中的素材 ⇒ 连带清该元素选择（透出真实背景）。
   */
  static removeCustomLib(key: string, index: number): void {
    const map: Record<string, string[]> = SkinStore.libMap();
    const arr: string[] = SkinStore.customLib(key);
    if (index < 0 || index >= arr.length) {
      return;
    }
    const removed: string = arr[index];
    arr.splice(index, 1);
    map[key] = arr;
    AppStorage.setOrCreate<string>(SKIN_LIB_KEY, JSON.stringify(map));
    const sel: SkinElemSel | null = SkinStore.elemSel(key);
    if (sel !== null && sel.customPath !== undefined && sel.customPath === removed) {
      SkinStore.setElemSel(key, null);
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 元素增宽/增高（2026-11-08 拍板；2026-11-10 扩围）：信息窗·传统 / 阅读区框 /
  // 信息窗·边框 / 上下留白带 —— 导入的图片想高矮胖瘦自己调节。
  // 框/信息窗/边框对称增减（中心不动），留白带增高向正文方向生长（顶带顶缘不动、
  // 底带底缘不动）、增宽超屏对称外扩；±SKIN_SIZE_LIMIT_VP，渲染层兜底最小高度。
  // 存 JSON map：key → {dw, dh}；0/0 = 原尺寸。
  // ══════════════════════════════════════════════════════════════════════════

  /** 读元素尺寸增量（缺失 = 0/0；损坏数据兜底 0/0 不抛出） */
  static elemSize(key: string): SkinElemSize {
    const raw: string | undefined = AppStorage.get<string>(SKIN_SIZE_KEY);
    const out: SkinElemSize = { dw: 0, dh: 0 };
    if (raw === undefined || raw === null || raw === '') {
      return out;
    }
    try {
      const map = JSON.parse(raw) as Record<string, SkinElemSize>;
      if (map === undefined || map === null) {
        return out;
      }
      const v: SkinElemSize | undefined = map[key];
      if (v === undefined || v === null) {
        return out;
      }
      out.dw = typeof v.dw === 'number'
        ? Math.max(-SKIN_SIZE_LIMIT_VP, Math.min(SKIN_SIZE_LIMIT_VP, Math.round(v.dw))) : 0;
      out.dh = typeof v.dh === 'number'
        ? Math.max(-SKIN_SIZE_LIMIT_VP, Math.min(SKIN_SIZE_LIMIT_VP, Math.round(v.dh))) : 0;
      return out;
    } catch (e) {
      console.error('SkinStore: elemSize corrupted, fallback to 0/0: ' + String(e));
      return out;
    }
  }

  /** 全表读取（渲染层进场一次；消费方 ReaderPage3.skinSizeOf；损坏数据兜底空表不抛出） */
  static elemSizeMap(): Record<string, SkinElemSize> {
    const raw: string | undefined = AppStorage.get<string>(SKIN_SIZE_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return {} as Record<string, SkinElemSize>;
    }
    try {
      const map = JSON.parse(raw) as Record<string, SkinElemSize>;
      return map !== undefined && map !== null ? map : {} as Record<string, SkinElemSize>;
    } catch (e) {
      console.error('SkinStore: elemSizeMap corrupted, fallback to empty: ' + String(e));
      return {} as Record<string, SkinElemSize>;
    }
  }

  /** 写元素尺寸增量（越界收敛；只动本 key） */
  static setElemSize(key: string, dw: number, dh: number): void {
    SkinStore.touchCustom();
    const raw: string | undefined = AppStorage.get<string>(SKIN_SIZE_KEY);
    let map = {} as Record<string, SkinElemSize>;
    if (raw !== undefined && raw !== null && raw !== '') {
      map = JSON.parse(raw) as Record<string, SkinElemSize>;
    }
    const size: SkinElemSize = {
      dw: Math.max(-SKIN_SIZE_LIMIT_VP, Math.min(SKIN_SIZE_LIMIT_VP, Math.round(dw))),
      dh: Math.max(-SKIN_SIZE_LIMIT_VP, Math.min(SKIN_SIZE_LIMIT_VP, Math.round(dh)))
    };
    map[key] = size;
    AppStorage.setOrCreate<string>(SKIN_SIZE_KEY, JSON.stringify(map));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 元素横向位置（2026-11-10 用户拍板）：跃显方形改版配套 —— 信息条内的相对位置
  // 百分比（0 = 条左缘 / 100 = 条右缘，默认 50 居中）。存 JSON map：key → number。
  // ══════════════════════════════════════════════════════════════════════════

  /** 全表读取（渲染层进场一次；损坏数据兜底空表不抛出） */
  static elemPosXMap(): Record<string, number> {
    const raw: string | undefined = AppStorage.get<string>(SKIN_POSX_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return {} as Record<string, number>;
    }
    try {
      const map = JSON.parse(raw) as Record<string, number>;
      return map !== undefined && map !== null ? map : {} as Record<string, number>;
    } catch (e) {
      console.error('SkinStore: elemPosXMap corrupted, fallback to empty: ' + String(e));
      return {} as Record<string, number>;
    }
  }

  /** 读单元素横向位置（缺失收敛默认 50 = 居中） */
  static elemPosX(key: string): number {
    const map: Record<string, number> = SkinStore.elemPosXMap();
    const v: number | undefined = map[key];
    if (v === undefined || v === null) {
      return 50;
    }
    return Math.max(0, Math.min(100, Math.round(v)));
  }

  /** 写单元素横向位置（收敛 0~100；只动本 key） */
  static setElemPosX(key: string, pct: number): void {
    SkinStore.touchCustom();
    const map: Record<string, number> = SkinStore.elemPosXMap();
    map[key] = Math.max(0, Math.min(100, Math.round(pct)));
    AppStorage.setOrCreate<string>(SKIN_POSX_KEY, JSON.stringify(map));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 元素大小百分比（2026-11-12 用户拍板）：跃显内容归一后的叠乘缩放 ——
  // −100~100，0 = 标准（内容最长边 = SKIN_LEAN_ICON_SIDE_VP），两端 = 50%~150%。
  // 存 JSON map：key → number；换算 scale = 1 + pct / 200（渲染层消费）。
  // ══════════════════════════════════════════════════════════════════════════

  /** 全表读取（渲染层进场一次；损坏数据兜底空表不抛出） */
  static elemScaleMap(): Record<string, number> {
    const raw: string | undefined = AppStorage.get<string>(SKIN_SCALE_KEY);
    if (raw === undefined || raw === null || raw === '') {
      return {} as Record<string, number>;
    }
    try {
      const map = JSON.parse(raw) as Record<string, number>;
      return map !== undefined && map !== null ? map : {} as Record<string, number>;
    } catch (e) {
      console.error('SkinStore: elemScaleMap corrupted, fallback to empty: ' + String(e));
      return {} as Record<string, number>;
    }
  }

  /** 读单元素大小百分比（−100~100，缺失收敛默认 0 = 标准） */
  static elemScale(key: string): number {
    const map: Record<string, number> = SkinStore.elemScaleMap();
    const v: number | undefined = map[key];
    if (v === undefined || v === null) {
      return 0;
    }
    return Math.max(-100, Math.min(100, Math.round(v)));
  }

  /** 写单元素大小百分比（收敛 −100~100；只动本 key） */
  static setElemScale(key: string, pct: number): void {
    SkinStore.touchCustom();
    const map: Record<string, number> = SkinStore.elemScaleMap();
    map[key] = Math.max(-100, Math.min(100, Math.round(pct)));
    AppStorage.setOrCreate<string>(SKIN_SCALE_KEY, JSON.stringify(map));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 信息窗·边框配置（2026-11-10 用户拍板）：code 通道线框（线型/线粗/线色/圆角），
  // 配置型元素（无素材选择），启用 = 显式开关。存 JSON map：key → SkinElemBorder。
  // ══════════════════════════════════════════════════════════════════════════

  /** 读元素边框配置（缺失/损坏 = 默认值兜底，不抛出） */
  static elemBorder(key: string): SkinElemBorder {
    const raw: string | undefined = AppStorage.get<string>(SKIN_BORDER_KEY);
    const out: SkinElemBorder = {
      on: SKIN_BORDER_DEFAULT.on,
      style: SKIN_BORDER_DEFAULT.style,
      widthVp: SKIN_BORDER_DEFAULT.widthVp,
      color: SKIN_BORDER_DEFAULT.color,
      radiusVp: SKIN_BORDER_DEFAULT.radiusVp
    };
    if (raw === undefined || raw === null || raw === '') {
      return out;
    }
    try {
      const map = JSON.parse(raw) as Record<string, SkinElemBorder>;
      if (map === undefined || map === null) {
        return out;
      }
      const v: SkinElemBorder | undefined = map[key];
      if (v === undefined || v === null) {
        return out;
      }
      out.on = v.on === true;
      out.style = v.style === SKIN_BORDER_STYLE_DASHED
        ? SKIN_BORDER_STYLE_DASHED : SKIN_BORDER_STYLE_SOLID;
      out.widthVp = typeof v.widthVp === 'number'
        ? Math.max(SKIN_BORDER_WIDTH_MIN_VP, Math.min(SKIN_BORDER_WIDTH_MAX_VP, Math.round(v.widthVp)))
        : SKIN_BORDER_DEFAULT.widthVp;
      out.color = typeof v.color === 'string' && v.color.length > 0
        ? v.color : SKIN_BORDER_DEFAULT.color;
      out.radiusVp = typeof v.radiusVp === 'number'
        ? Math.max(SKIN_BORDER_RADIUS_MIN_VP, Math.min(SKIN_BORDER_RADIUS_MAX_VP, Math.round(v.radiusVp)))
        : SKIN_BORDER_DEFAULT.radiusVp;
      return out;
    } catch (e) {
      console.error('SkinStore: elemBorder corrupted, fallback to default: ' + String(e));
      return out;
    }
  }

  /** 写元素边框配置（各字段收敛限值；只动本 key） */
  static setElemBorder(key: string, cfg: SkinElemBorder): void {
    SkinStore.touchCustom();
    const raw: string | undefined = AppStorage.get<string>(SKIN_BORDER_KEY);
    let map = {} as Record<string, SkinElemBorder>;
    if (raw !== undefined && raw !== null && raw !== '') {
      try {
        map = JSON.parse(raw) as Record<string, SkinElemBorder>;
      } catch (e) {
        map = {} as Record<string, SkinElemBorder>;
      }
    }
    const out: SkinElemBorder = {
      on: cfg.on === true,
      style: cfg.style === SKIN_BORDER_STYLE_DASHED
        ? SKIN_BORDER_STYLE_DASHED : SKIN_BORDER_STYLE_SOLID,
      widthVp: Math.max(SKIN_BORDER_WIDTH_MIN_VP,
        Math.min(SKIN_BORDER_WIDTH_MAX_VP, Math.round(cfg.widthVp))),
      color: cfg.color,
      radiusVp: Math.max(SKIN_BORDER_RADIUS_MIN_VP,
        Math.min(SKIN_BORDER_RADIUS_MAX_VP, Math.round(cfg.radiusVp)))
    };
    map[key] = out;
    AppStorage.setOrCreate<string>(SKIN_BORDER_KEY, JSON.stringify(map));
  }

  /** 选择 UI 可见的包（内置兜底包 visible=false 不列出；2026-11-06） */
  static visiblePacks(): SkinPack[] {
    const out: SkinPack[] = [];
    for (let i = 0; i < SkinStore.packs.length; i++) {
      if (SkinStore.packs[i].visible !== false) {
        out.push(SkinStore.packs[i]);
      }
    }
    return out;
  }

  /** 按 id 直查注册表里的包（不依赖当前选中 id，独立查） */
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
    // ⚠️ 2026-11-13 修：旧实现 `dark ? findDarkSlot : findSlot` **没有回落** ——
    // 没有 `dark` 段的包在深色档下整块渲染为 null（表现为"面板选了、阅读页什么都没有"）。
    // 规范 §4.1 规则 2 要求：dark[key] → elements[key] → 默认，`resolve()` 就是这条链。
    const slot: SkinSlot | null = SkinStore.resolve(pack, sel.key, dark);
    if (slot === null) {
      return null;
    }
    // 下载包（source = local）：素材在沙箱 ⇒ file:// 绝对路径；且**按规范画布整体拉伸**（fit=fill），
    // 不能沿用"自定义导入 ⇒ Cover"的默认（否则留白带纹样会被裁掉边缘，2026-11-13 在线主题库）。
    const isLocal: boolean = pack.source === SKIN_SOURCE_LOCAL;
    const hasAsset: boolean = slot.asset !== undefined && slot.asset !== '';
    const out: SkinSlot = {
      key: slot.key, type: slot.type, color: slot.color, colorEnd: slot.colorEnd,
      slice: slot.slice, insetExtraVp: slot.insetExtraVp,
      fit: (hasAsset && isLocal) ? 'fill' : undefined,
      resolvedPath: hasAsset
        ? (isLocal
            ? 'file://' + SkinStore.localDir(pack.id) + '/' + (slot.asset ?? '')
            : SkinStore.rawfilePath(pack.id, slot))
        : undefined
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
