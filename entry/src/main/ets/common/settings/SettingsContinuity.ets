/**
 * 应用接续 · 「**设置包**」（2026-11-13 新增；用户 2026-11-13 口径：
 * 「相对于皮肤包，设置页就像是**设置包**，信息窗配置也可以划分在设置包里面」）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 一、为什么要有"设置包"，和"皮肤包"怎么分工
 * ══════════════════════════════════════════════════════════════════════════
 *   皮肤包（`SkinContinuity`）：**主题-阅读器**里的东西 —— 6 个区域元素的素材选择、
 *     图层/微调/尺寸、边框、跃显位置/大小、平铺与姿势、外观状态旗。全局一份。
 *   设置包（本文件）：**设置页里的开关/档位** —— 信息窗整套（原本临时塞在皮肤包里，
 *     2026-11-13 迁到这里，皮肤包从此只管"皮肤像素"）、左右点按互换、音量键翻页、
 *     显示系统状态栏、显示文件拓展名、App 主题色。
 *   书级设置（不在这里）：字体/字色/主题色/背景/日夜/翻页/字号/行距 —— 按书持久化在
 *     `ReaderSetting_<书名>` / `ReaderBg_<书名>`，已由 `ContinuePayload` 的视觉字段单独接续。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 二、白名单（**只迁"换台设备继续读也该一样"的设置**）
 * ══════════════════════════════════════════════════════════════════════════
 *   迁：信息窗 9 项 + 左右点按互换 + 音量键翻页 + 显示系统状态栏 + 显示文件拓展名
 *      + App 主题色 + **日夜模式（亮色/自动/暗色，2026-11-13 用户拍板纳入）**。
 *   不迁（**刻意**）：
 *   · 设备/环境相关：离线模式（`SET_OFFLINE_MODE`，跟网络环境走）、防截屏/防窥（VIP + 隐私）、
 *     标定模式与正文调试浮层（开发者）、听书引擎（`SET_EDGE_TTS`）、智控键（`SET_KEY_FP`，无 UI）；
 *   · 振动反馈（`SET_HAPTICS` 只是 UI 态，真源是 Preferences `HapticsEnabled`；
 *     且平板/2in1 几乎无马达 —— **2026-11-13 用户拍板：不纳入**）；
 *   · 书架偏好（`ShelfPrefs`：宫格/列表、一行几本、排序键+方向、当前分组、隐私排序、chip 顺序）——
 *     **2026-11-13 用户拍板：全都不纳入**。理由：一行几本是"按设备形态自适应"的
 *     （`ShelfPrefs.effectiveColumns(用户值, 断点)`，手机恒 3 列），迁过去会跟断点逻辑打架；
 *     排序/宫格是书架本地组织习惯，两台设备的书库本就不同，迁过去"意义不大"；
 *     当前分组/chip 顺序属会话态或纯排列，更不该覆盖对端。
 *   · 皮肤三项（`SET_READER_SKIN_*`）—— 属于皮肤包。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 三、通道与冲突口径
 * ══════════════════════════════════════════════════════════════════════════
 *   · wantParam 键 `ljContinueSettings`（JSON，<1KB）+ 无签名：设置项数量少、逐项比较成本
 *     可忽略，**逐项 diff 后再写**（相同的项一个键都不写），不需要皮肤那套签名优化；
 *   · 写值入口 = 设置页同一套：`PreferencesUtil.putSync(真源) + AppStorage.setOrCreate(广播)`
 *     （设置页各开关是 `@StorageLink`，见 `MySetPage.ets:100/439/449`）；
 *   · 旧版本源端没有本字段 ⇒ `apply('')` 直接 0 写入，对端现状不动；
 *   · 未来加键：只往 `SPECS` 里加一行 + 在 `MySetConstants` 有真源默认值，**旧对端自动忽略
 *     未知键**（parse 只认白名单）。
 *
 * 回退：`Index.continueOpenReader` 里把 `SettingsContinuity.apply(...)` 一行注释即整体退回；
 * 单项回退 = 从 `SPECS` 删那一行。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PreferencesUtil } from '@pura/harmony-utils';
import { common } from '@kit.AbilityKit';
import MySetConstants from '../constants/MySetConstants';
import { ThemeStorageKey } from '../constants/Theme';
import { ThemeItem } from '../model/Theme';
// 日夜模式三档（`appThemeMode`）：**唯一合法写入口**是 `NightMode.setMode()`（会先落盘再 sync）
import { NightMode } from '../utils/NightMode';

const TAG: string = 'SetCont';
const DOMAIN: number = 0x0000;

/** 一个可迁移设置项的规格：键名与 Preferences/AppStorage **完全一致**，以及真源默认值 */
interface SetSpec {
  /** Preferences 键（= AppStorage 键 = 设置页 SET_* 常量值） */
  key: string;
  /** 真源默认值（boolean 或 number；`getSync` 的第二个参数，与设置页三处默认值对齐） */
  def: boolean | number;
}

/** App 主题（当前生效的一枚 + 索引） */
export interface ThemePortable {
  text: string;
  mainColor: string;
  secondColor: string;
  /** 被选中主题在主题列表里的索引（主题页"使用中"角标用） */
  index: number;
}

/** 一份可迁移的设置包 */
export interface SettingsPortable {
  /** 版本号（字段变化时据此兼容；当前 1） */
  v: number;
  /** 白名单键 → 值（boolean / number，键名与 Preferences 一致） */
  m: Record<string, boolean | number>;
  /** App 主题色；null = 不携带 */
  th: ThemePortable | null;
  /**
   * 日夜模式（`NightMode.MODE_KEY = 'appThemeMode'`，2026-11-13 用户拍板纳入）：
   * `'light' | 'auto' | 'dark'`；`''` = 未携带（老版本源端，不动对端）。
   * ⚠️ 不走 `m` 表：它的写入口必须调 `NightMode.setMode()`（先落盘 → 广播 → `setColorMode`），
   * 只写 Preferences 不会立刻切换界面。
   */
  dm: string;
}

export class SettingsContinuity {
  /** 设置包版本 */
  static readonly VERSION: number = 1;

  /**
   * 可迁移设置的**唯一清单**（加一项就加一行）。
   * ⚠️ 默认值必须与设置页 `aboutToAppear`/`@StorageLink` 初值、消费端 `getSync(..., def)` 三处一致
   * （`MySetPage.ets`、`ReaderPage3.ets:5240/5252-5261`、`ReaderKeyTurn`）。
   */
  private static readonly SPECS: SetSpec[] = [
    // ── 阅读器信息窗（9 项；主开关 + 位置/间距 + 时间/电量三档 + 五/四个布尔）────────
    { key: MySetConstants.SET_INFO_WIN, def: true },
    { key: MySetConstants.SET_INFO_WIN_POS, def: 0 },
    { key: MySetConstants.SET_INFO_WIN_GAP, def: -4 },
    { key: MySetConstants.SET_INFO_WIN_TIME, def: 1 },
    { key: MySetConstants.SET_INFO_WIN_BATTERY, def: 1 },
    { key: MySetConstants.SET_INFO_WIN_BOOKMARK, def: true },
    { key: MySetConstants.SET_INFO_WIN_ANTIPEEP, def: true },
    { key: MySetConstants.SET_INFO_WIN_TIMER, def: true },
    { key: MySetConstants.SET_INFO_WIN_PAGENO, def: true },
    { key: MySetConstants.SET_INFO_WIN_GAP_LOCK, def: false },
    // ── 阅读交互 ────────────────────────────────────────────────────────────
    { key: MySetConstants.SET_READER_TAP_SWAP, def: false },
    { key: MySetConstants.SET_KEY_VOL, def: true },
    { key: MySetConstants.SET_READER_STATUS_BAR, def: false },
    // ── 书架显示 ────────────────────────────────────────────────────────────
    { key: MySetConstants.SET_EXT_NAME, def: false }
  ];

  // ══════════════════════════════════════════════════════════════════════════
  // 采集 / 序列化 / 解析
  // ══════════════════════════════════════════════════════════════════════════

  /** 采集本机当前设置包（纯读，无副作用） */
  static snapshot(): SettingsPortable {
    const m = {} as Record<string, boolean | number>;
    for (let i = 0; i < SettingsContinuity.SPECS.length; i++) {
      const s: SetSpec = SettingsContinuity.SPECS[i];
      if (typeof s.def === 'boolean') {
        m[s.key] = PreferencesUtil.getSync(s.key, s.def as boolean) as boolean;
      } else {
        m[s.key] = PreferencesUtil.getSync(s.key, s.def as number) as number;
      }
    }
    const out: SettingsPortable = {
      v: SettingsContinuity.VERSION,
      m: m,
      th: SettingsContinuity.readTheme(),
      // 日夜模式：真源 = Preferences `appThemeMode`（`NightMode.getMode()` 现读）
      dm: NightMode.getMode()
    };
    return out;
  }

  /** 采集 App 主题（AppStorage 由 `themeManager.init()` 灌值 + PersistentStorage 持久化） */
  private static readTheme(): ThemePortable | null {
    const t: ThemeItem | undefined = AppStorage.get<ThemeItem>(ThemeStorageKey.THEME);
    if (t === undefined || t === null) {
      return null;
    }
    const idx: number = AppStorage.get<number>(ThemeStorageKey.THEMEINDEX) ?? 0;
    const out: ThemePortable = {
      text: t.text ?? '',
      mainColor: t.mainColor ?? '',
      secondColor: t.secondColor ?? '',
      index: idx
    };
    return out;
  }

  static toJson(p: SettingsPortable): string {
    return JSON.stringify(p);
  }

  /** 解析 + 白名单过滤（未知键直接丢；类型不对的项丢；整份非法 ⇒ null） */
  static parse(json: string): SettingsPortable | null {
    if (json.length === 0) {
      return null;
    }
    let raw: SettingsPortable | null = null;
    try {
      raw = JSON.parse(json) as SettingsPortable;
    } catch (e) {
      return null;
    }
    if (raw === null || raw === undefined || raw.m === undefined || raw.m === null) {
      return null;
    }
    const m = {} as Record<string, boolean | number>;
    for (let i = 0; i < SettingsContinuity.SPECS.length; i++) {
      const key: string = SettingsContinuity.SPECS[i].key;
      const v: boolean | number | undefined = raw.m[key];
      if (v === undefined || v === null) {
        continue;
      }
      if (typeof v === 'boolean' || typeof v === 'number') {
        m[key] = v;
      }
    }
    let th: ThemePortable | null = null;
    if (raw.th !== undefined && raw.th !== null) {
      const r: ThemePortable = raw.th;
      const mainColor: string = typeof r.mainColor === 'string' ? r.mainColor : '';
      if (mainColor.length > 0) {
        th = {
          text: typeof r.text === 'string' ? r.text : '',
          mainColor: mainColor,
          secondColor: typeof r.secondColor === 'string' ? r.secondColor : '',
          index: (typeof r.index === 'number' && r.index >= 0) ? Math.round(r.index) : 0
        };
      }
    }
    // 日夜模式：只认三档常量，其余（含缺失）⇒ 不携带
    let dm: string = '';
    if (typeof raw.dm === 'string') {
      const s: string = raw.dm;
      if (s === NightMode.MODE_LIGHT || s === NightMode.MODE_DARK || s === NightMode.MODE_AUTO) {
        dm = s;
      }
    }
    const out: SettingsPortable = { v: SettingsContinuity.num(raw.v), m: m, th: th, dm: dm };
    return out;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 对端应用（逐项 diff，只写不同项）
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 把源端设置包对齐到本机。**必须在 push 阅读页之前**（阅读页 `aboutToAppear` 只读一次）。
   * @param ctx 用于日夜模式的 `setColorMode` 下发；undefined 时日夜模式只落盘（下次冷启动生效）
   * @returns 实际写入的项数（0 = 完全一致或载荷非法）
   */
  static apply(json: string, ctx: common.UIAbilityContext | undefined): number {
    if (json.length === 0) {
      return 0;
    }
    const p: SettingsPortable | null = SettingsContinuity.parse(json);
    if (p === null) {
      hilog.warn(DOMAIN, TAG, 'apply: bad payload, keep local');
      return 0;
    }
    let n: number = 0;
    for (let i = 0; i < SettingsContinuity.SPECS.length; i++) {
      const s: SetSpec = SettingsContinuity.SPECS[i];
      const v: boolean | number | undefined = p.m[s.key];
      if (v === undefined || v === null) {
        continue;
      }
      if (typeof s.def === 'boolean') {
        if (typeof v !== 'boolean') {
          continue;
        }
        const cur: boolean = PreferencesUtil.getSync(s.key, s.def as boolean) as boolean;
        if (cur !== v) {
          // 与设置页同一套：Preferences 真源 + AppStorage 广播（@StorageLink 当场跟随）
          PreferencesUtil.putSync(s.key, v);
          AppStorage.setOrCreate<boolean>(s.key, v);
          n++;
          hilog.info(DOMAIN, TAG, 'apply: %{public}s %{public}s -> %{public}s',
            s.key, String(cur), String(v));
        }
        continue;
      }
      if (typeof v !== 'number') {
        continue;
      }
      const curN: number = PreferencesUtil.getSync(s.key, s.def as number) as number;
      if (curN !== v) {
        PreferencesUtil.putSync(s.key, v);
        AppStorage.setOrCreate<number>(s.key, v);
        n++;
        hilog.info(DOMAIN, TAG, 'apply: %{public}s %{public}d -> %{public}d', s.key, curN, v);
      }
    }
    if (p.th !== null) {
      n += SettingsContinuity.applyTheme(p.th);
    }
    // 日夜模式（2026-11-13 纳入）：**唯一合法写入口** `NightMode.setMode()` ——
    // 先落盘 → AppStorage 广播 → sync(setColorMode)。只 putSync 不会立刻切界面。
    // ⚠️ setColorMode 会同步重入 `onConfigurationUpdate`（工程有 JSCrash 教训，
    //    `NightMode.ets:91-108`），所以调用点必须在 push 阅读页**之前**、且不夹在
    //    其它窗口操作中间；`ctx` 为空时只落盘（下次冷启动生效）。
    if (p.dm.length > 0) {
      const cur: string = NightMode.getMode();
      if (cur !== p.dm) {
        NightMode.setMode(p.dm, ctx);
        n++;
        hilog.info(DOMAIN, TAG, 'apply: darkMode %{public}s -> %{public}s (ctx=%{public}s)',
          cur, p.dm, String(ctx !== undefined && ctx !== null));
      }
    }
    hilog.info(DOMAIN, TAG, 'apply: done, written=%{public}d (theme=%{public}s)',
      n, p.th === null ? 'none' : p.th.mainColor);
    return n;
  }

  /** App 主题：写 AppStorage `theme` + `themeindex`（PersistentStorage 挂着 ⇒ 自动落盘） */
  private static applyTheme(t: ThemePortable): number {
    const cur: ThemeItem | undefined = AppStorage.get<ThemeItem>(ThemeStorageKey.THEME);
    const curIdx: number = AppStorage.get<number>(ThemeStorageKey.THEMEINDEX) ?? -1;
    const same: boolean = cur !== undefined && cur !== null
      && cur.mainColor === t.mainColor && cur.secondColor === t.secondColor
      && cur.text === t.text;
    if (same && curIdx === t.index) {
      return 0;
    }
    const next: ThemeItem = {
      text: t.text, mainColor: t.mainColor, secondColor: t.secondColor
    };
    AppStorage.setOrCreate<ThemeItem>(ThemeStorageKey.THEME, next);
    AppStorage.setOrCreate<number>(ThemeStorageKey.THEMEINDEX, t.index);
    hilog.info(DOMAIN, TAG, 'apply: theme %{public}s -> %{public}s (idx=%{public}d)',
      cur === undefined || cur === null ? '?' : cur.mainColor, t.mainColor, t.index);
    return 1;
  }

  private static num(v: number): number {
    if (typeof v !== 'number' || Number.isNaN(v) || !Number.isFinite(v)) {
      return 0;
    }
    return Math.round(v);
  }

  /** 本机设置包的简短摘要（日志用） */
  static summary(j: string): string {
    const p: SettingsPortable | null = SettingsContinuity.parse(j);
    if (p === null) {
      return '';
    }
    let cnt: number = 0;
    for (let i = 0; i < SettingsContinuity.SPECS.length; i++) {
      if (p.m[SettingsContinuity.SPECS[i].key] !== undefined) {
        cnt++;
      }
    }
    return 'keys=' + String(cnt) + ',theme=' + (p.th === null ? 'none' : p.th.mainColor)
      + ',dm=' + (p.dm.length === 0 ? 'none' : p.dm);
  }
}

export default SettingsContinuity;
