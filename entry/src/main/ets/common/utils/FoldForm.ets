/**
 * 折叠形态判定（2026-11-26 新增，2026-11-27 按用户口径重做）。
 *
 * ── 用户口径（2026-11-27 当面确认，本文件的唯一需求源）──────────────────────
 * 「单屏也就是正常手机态，不出现一行显示书籍数这个选项，正常使用一镜到底动画，
 *   没有横竖屏切换按钮。
 *   双屏，也就是 matex 系列这种，还有 purax，puraxmax 展开后有一行显示书籍数这个选项，
 *   但是和单屏状态下是隔离的……是否理解呢？都有一镜到底动画，
 *   但是除了 puraxmax 都没有横竖屏切换按钮，puraxmax 给横竖屏切换按钮因为
 *   puraxmax 的比例更趋近于长方形。
 *   三折叠最特别，他在单屏下和正常手机态一样，双屏下和正常 matex 系列这种一样，
 *   但是在三屏下完全不同，和平板一样，取消一镜到底动画，有横竖屏切换按钮，
 *   一行显示书籍数三折叠做三种，单屏默认，双屏调节是单独的，三屏调节还是单独的。」
 *
 * ── 用户口径（2026-11-28 第三次修正，**当前有效**；上面引文作历史记录保留）──────
 * 「只有标准形态，purax 展开态，purax view，matex 系列的折叠态也就是单屏保持有
 *   一镜到底，其他的全都取消」+「平板/2n1 默认横屏，其他都是默认竖屏，
 *   所有的形态都不能自动旋转只能靠手动」。
 * ⇒ 一镜到底保留 = SINGLE 档 ∪（DUAL 档 ∧ 竖屏 ∧ 宽<600vp）——见
 *   `UiMotion.longTakeAllowed()`（唯一判定源）；
 * ⇒ 横竖屏按钮 = 平板/2in1 ∪ 三屏 ∪（DUAL 档 ∧ 短边≥600vp ∧ 长短比≥1.3）——见
 *   `hasOrientationButton()`；
 * ⇒ 方向策略 = 全应用无自动旋转，手机全形态默认竖屏、平板/2in1 默认横屏
 *   （`EntryAbility.initWindowProcess` 启动设一次，阅读页按钮手动切换）。
 *   本文件不再承载方向判定（2026-11-27 版 `hasOrientationButton` 的"比例定向"逻辑
 *   已按真机标定数据重做，见该方法注释）。
 *
 * ⇒ 归纳成**三档形态**（本文件唯一对外语义，行为以 2026-11-28 口径为准）：
 *   · `FORM_SINGLE` 单屏（手机态）：无列数滑块、**有**一镜到底、无横竖屏按钮；
 *     覆盖普通直板机 / 一切折叠态 / 外屏态 / 阔直板 Pura X View；
 *   · `FORM_DUAL`   双屏（两折叠展开 / 三折叠的双屏 / XT2 LM·RM / PuraX Max 展开）：
 *                   有列数滑块；一镜到底仅"窄竖窗（<600vp，即 Pura X 展开）"保留；
 *                   横竖屏按钮仅"长方形大屏（短边≥600vp 且比≥1.3，即 PuraX Max）"显示；
 *   · `FORM_TRIPLE` 三屏（三折叠全展开）：对齐平板 —— 有列数滑块、
 *                   **取消**一镜到底、**有**横竖屏按钮。
 *
 * ── 关键机理：为什么要同时看 FoldStatus 和 FoldDisplayMode ──────────────────
 * 官方 `hmos-multidevice-fold-state` 技能 `references/fold_status_detection.md:45` 原文：
 *   「`FoldStatus` 仅表示折叠程度；显示区域由 `FoldDisplayMode` 决定。」
 * ⇒ 只读 `FoldStatus` 会把"折着但用外屏"误判成单屏、把"半折"误判成展开。
 *   本文件**两个都读**（见 `form()`），任一缺失都退回保守档。
 *
 * ── 官方 API 取证（SDK 原文，`ets/api/@ohos.display.d.ts`）───────────────────
 *   · `:209` `function isFoldable(): boolean;`                          @since 10
 *   · `:220` `function getFoldStatus(): FoldStatus;`                    @since 10
 *   · `:376` `function getFoldDisplayMode(): FoldDisplayMode;`          @since 10
 *   · `:708` `enum FoldStatus`
 *       `:717` `FOLD_STATUS_UNKNOWN = 0`   未知 / 不可折叠
 *       `:727` `FOLD_STATUS_EXPANDED = 1`  完全打开（双折轴设备：第一折轴开、第二折轴折）
 *       `:736` `FOLD_STATUS_FOLDED = 2`    完全闭合（双折轴设备：两个折轴都折）
 *       `:746` `FOLD_STATUS_HALF_FOLDED = 3` 半折（双折轴设备：第一折轴半折、第二折轴折）
 *       `:754` `FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED = 11`  两个折轴都全开（三屏）
 *       `:762` `..._EXPANDED_WITH_SECOND_HALF_FOLDED = 21`       第一全开、第二半折
 *       `:770` `..._FOLDED_WITH_SECOND_HALF_FOLDED = 22`
 *       `:778` `..._HALF_FOLDED_WITH_SECOND_HALF_FOLDED = 23`
 *       `:786` `..._FOLDED_WITH_SECOND_EXPANDED = 12`            第一折、第二全开
 *       `:794` `..._HALF_FOLDED_WITH_SECOND_EXPANDED = 13`       第一半折、第二全开
 *   · `:814` `enum FoldDisplayMode`
 *       `:822` `FOLD_DISPLAY_MODE_UNKNOWN = 0`
 *       `:830` `FOLD_DISPLAY_MODE_FULL = 1`          全屏
 *       `:838` `FOLD_DISPLAY_MODE_MAIN = 2`          主屏
 *       `:846` `FOLD_DISPLAY_MODE_SUB = 3`           副屏（外屏）
 *       `:854` `FOLD_DISPLAY_MODE_COORDINATION`      协同（隐式 = 4）
 *
 * ⚠️ 注意：`FoldStatus` 的枚举名与 SDK 注释在 22 号值上**自相矛盾**
 *   （名字 `FOLDED_WITH_SECOND_HALF_FOLDED` = 第一折 + 第二半折，但注释写
 *   "both the first and second fold axes are folded"）。
 *   ⇒ 本文件**不依赖**该注释做推理，只在明确的三档语义上用 1 / 11 / 2 这几个
 *     注释与名字一致的取值，其余一律归入保守档（见 `form()`）。
 *
 * ── 探针 ----------------------------------------------------------------
 * `FoldForm.DIAG` 打开后，每次 `form()` 求值都会打印
 *   `foldable / foldStatus / displayMode / form`（TAG = `MYPROBE`，全工程探针统一标签）。
 * ⚠️ 这是定位"哪个形态被判成什么"的唯一手段。云真机日志有 24501 行导出上限，
 *   系统日志会把冷启动探针滚掉 ⇒ 面板用关键词 `MYPROBE` 过滤后再导出。收尾置回 false。
 *
 * ── 【待验证】声明 ──────────────────────────────────────────────────────────
 * 本机没有折叠屏真机（`SIG-AL10` 是普通手机，已断线；`MRO-W00` 是平板）。
 * 因此**任何**折叠态分支都未经真机验证，全部挂在 `ENABLED` 总开关下。
 *
 * ── 一键回退 ────────────────────────────────────────────────────────────────
 * `FoldForm.ENABLED = false` ⇒ `form()` 恒 `FORM_SINGLE`
 * ⇒ 所有调用点退回"只有 `deviceType !== 'phone'`"的旧行为，零其它副作用。
 */
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'MYPROBE';

/**
 * 形态三档（对外唯一语义，见头注释的"用户口径"）。
 *
 * ⚠️ 为什么要单独抽一个枚举而不是散着用 boolean：
 *   用户口径里有三种形态，任何两两组合的判断（`isExpanded && !isTrifold` 之类）
 *   都是"按形态打补丁"，工程里已因此乱过两次（见 `AGENTS.md` §8 一镜到底那条）。
 *   ⇒ 统一走一个 `form()`，调用方只读这三个值。
 */
export enum FoldMode {
  /** 单屏（手机态）—— 含普通直板机、折叠屏合起、折叠屏用外屏 */
  SINGLE = 0,
  /** 双屏 —— 两折叠展开，以及三折叠的"双屏"形态 */
  DUAL = 1,
  /** 三屏 —— 三折叠全展开（对齐平板） */
  TRIPLE = 2
}

export default class FoldForm {
  /**
   * 总开关（一键回退点）。
   * `false` ⇒ `form()` 恒 `SINGLE`，调用点自动退回旧行为（只看 deviceType）。
   */
  static readonly ENABLED: boolean = true;

  /**
   * 诊断探针开关。
   *
   * 打开后每次 `form()` 求值都会打印 foldable / foldStatus / displayMode / form。
   * **定位折叠形态问题时必须打开**：本文件的映射关系无法在无折叠真机时自证，
   * 只能靠真机日志确认"某个形态上报的是什么值、被判成了哪一档"。
   * 收尾置回 false（零日志、零开销）。
   */
  static readonly DIAG: boolean = true;

  /**
   * ★ 构建标记（每次发云真机测试包手动更新一次）。
   * 随 `form=` 与 `listeners registered` 探针行一起打出 —— 云真机上装包后冷启动
   * 看一眼这行，就能确认"装的是哪一版探针包"，彻底排除"平台缓存旧包/装错包"。
   */
  static readonly PROBE_BUILD: string = 'p7-20261130';

  /**
   * 「横屏长方形大屏」识别比例（长边/短边，2026-11-28 真机标定）。
   *
   * 旧值 1.45 是未标定的猜测 —— 真机 puraxmax.log 实测 PuraX Max 展开 =
   * 939.64/664.73 = **1.4137** < 1.45 ⇒ 按钮永远不出现（P1 缺陷，已修）。
   * 阈值取 **1.3**：与 M 态（1.09 一带）、XT2 双屏 LM（1.049）保持安全间距。
   * 证据：官方《阔折叠/阔直板应用开发》939*664vp + puraxmax.log ReaderKit 配置。
   */
  static readonly PURAX_MAX_RATIO: number = 1.3;

  private static lastLogKey: string = '';

  /**
   * AppStorage 信号：**形态档位**（0=SINGLE / 1=DUAL / 2=TRIPLE）。
   *
   * 为什么要广播：用户口径要求单屏/双屏/三屏各有独立的列数持久化，
   *   而列表、设置页都只订阅**一个** AppStorage 键。形态变化后必须有人
   *   主动把新档位的值推下去，否则展开后仍在用单屏那套。
   * 约定（本工程既有做法）：谁改数据谁广播。
   */
  static readonly KEY_FOLD_FORM: string = 'foldFormMode';

  /** 监听是否已注册（只允许注册一次，避免重复回调） */
  private static listening: boolean = false;
  private static onStatusCb: ((s: display.FoldStatus) => void) | null = null;
  private static onModeCb: ((m: display.FoldDisplayMode) => void) | null = null;

  /**
   * 注册折叠变化监听（**全应用注册一次**，由 `Index.aboutToAppear` 调用）。
   *
   * 为什么收口在这里：形态判定是本文件的唯一职责，监听如果散在各页面，
   *   就会出现"书架知道形态变了、设置页不知道"这类不一致。
   *
   * 触发后做两件事：
   *   ① 把新档位写进 `KEY_FOLD_FORM`（谁订阅谁重排）；
   *   ② 通知 `ShelfPrefs` 按新档位重读列数。
   * ⚠️ 不在本文件直接 import `ShelfPrefs`：那会造成 utils 之间循环依赖，
   *   改为广播 `KEY_FOLD_FORM`，由 `Index` 侧订阅后调 `ShelfPrefs.reloadColumnsForCurrentForm()`。
   */
  static registerListeners(): void {
    if (!FoldForm.ENABLED || FoldForm.listening) {
      return;
    }
    // ⚠️ 非折叠设备（含 2in1 / 平板）**不注册**折叠监听：
    //   lint 实测报 `display.isFoldable()` / `foldDisplayModeChange`
    //   「This API is unavailable to 2in1」（code 28073）——
    //   这类设备上注册监听没有意义，只会在异常路径里刷日志。
    //   ⇒ 在源头按 `isFoldable()` 闸门跳过（`isFoldable` 内部已 try/catch，
    //     2in1 上返回 false 而不是崩溃）。
    if (!FoldForm.isFoldable()) {
      return;
    }
    FoldForm.listening = true;
    // ★ 探针（统一标签 MYPROBE，云真机 HiLog 面板关键词过滤用）：注册即打一行，
    //   证明"冷启动探针在线"，与后续 form= 行互相印证。
    hilog.warn(0x0000, TAG, 'listeners registered (foldable=%{public}s) probe-build=%{public}s', String(FoldForm.isFoldable()), FoldForm.PROBE_BUILD);
    // 首帧先广播一次当前档位（页面订阅时就能拿到正确值）
    FoldForm.publish();
    const onStatus = (s: display.FoldStatus): void => {
      hilog.warn(0x0000, TAG, 'foldStatusChange=%{public}d', s as number);
      FoldForm.publish();
    };
    const onMode = (m: display.FoldDisplayMode): void => {
      hilog.warn(0x0000, TAG, 'foldDisplayModeChange=%{public}d', m as number);
      FoldForm.publish();
    };
    FoldForm.onStatusCb = onStatus;
    FoldForm.onModeCb = onMode;
    try {
      // SDK `@ohos.display.d.ts:246`，@since 10
      display.on('foldStatusChange', onStatus);
      // SDK `@ohos.display.d.ts:397`，@since 10
      display.on('foldDisplayModeChange', onMode);
    } catch (e) {
      hilog.warn(0x0000, TAG, 'register fold listeners failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /** 注销监听（与 `registerListeners()` 成对，避免泄漏） */
  static unregisterListeners(): void {
    if (!FoldForm.listening) {
      return;
    }
    FoldForm.listening = false;
    try {
      if (FoldForm.onStatusCb !== null) {
        display.off('foldStatusChange', FoldForm.onStatusCb);
      }
      if (FoldForm.onModeCb !== null) {
        display.off('foldDisplayModeChange', FoldForm.onModeCb);
      }
    } catch (e) {
      // 注销失败不影响功能
    }
    FoldForm.onStatusCb = null;
    FoldForm.onModeCb = null;
  }

  /** 把当前档位广播到 AppStorage（值没变就不写，避免无意义重排） */
  static publish(): void {
    const mode: FoldMode = FoldForm.form();
    const cur: number = (AppStorage.get<number>(FoldForm.KEY_FOLD_FORM) ?? -1) as number;
    if (cur !== (mode as number)) {
      AppStorage.setOrCreate(FoldForm.KEY_FOLD_FORM, mode as number);
    }
  }

  /** 是否可折叠设备（`@ohos.display.d.ts:209`，@since 10） */
  static isFoldable(): boolean {
    if (!FoldForm.ENABLED) {
      return false;
    }
    try {
      return display.isFoldable();
    } catch (e) {
      return false;
    }
  }

  /**
   * 当前折叠状态（读一次系统值；异常一律当"未知"）。
   *
   * 为什么每次都读而不是缓存：折叠状态会被系统在任意时刻改变（用户开合设备），
   * 缓存就要维护失效逻辑；`getFoldStatus()` 是同步轻量调用（读的是系统服务里
   * 已经算好的值，不做几何计算），按需读最省心。
   */
  static foldStatus(): display.FoldStatus {
    if (!FoldForm.ENABLED) {
      return display.FoldStatus.FOLD_STATUS_UNKNOWN;
    }
    try {
      return display.getFoldStatus();
    } catch (e) {
      // 不可折叠设备 / 服务异常 ⇒ 当未知处理（调用方一律按"没展开"走）
      hilog.warn(0x0000, TAG, 'getFoldStatus failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return display.FoldStatus.FOLD_STATUS_UNKNOWN;
    }
  }

  /**
   * 当前显示模式（`@ohos.display.d.ts:376`，@since 10）。
   *
   * 官方技能原文（`fold_status_detection.md:45`）：
   *   「`FoldStatus` 仅表示折叠程度；显示区域由 `FoldDisplayMode` 决定。」
   * ⇒ 判"用户现在看的是哪块屏"必须读它：`SUB` = 外屏（虽然 FoldStatus 可能是
   *   `EXPANDED`，但用户实际在用副屏，视觉上等同于单屏）。
   */
  static foldDisplayMode(): display.FoldDisplayMode {
    if (!FoldForm.ENABLED) {
      return display.FoldDisplayMode.FOLD_DISPLAY_MODE_UNKNOWN;
    }
    try {
      return display.getFoldDisplayMode();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'getFoldDisplayMode failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return display.FoldDisplayMode.FOLD_DISPLAY_MODE_UNKNOWN;
    }
  }

  /**
   * **当前形态三档**（唯一入口，所有调用点都读它）。
   *
   * 判定顺序（先硬信号、再几何）：
   *   ① 不可折叠 ⇒ SINGLE；
   *   ② 显示在**副屏（外屏）** ⇒ SINGLE（用户看的是一块小屏，等同手机）；
   *   ③ `FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED（11）` ⇒ **TRIPLE**
   *      （SDK `:748`「both the first and second fold axes are fully open」= 三屏全开）；
 *   ④ 其它"展开/半展开"（1 / 12 / 13 / 3 / 21 / 23）⇒ DUAL；
 *   ④.5 几何兜底：窗口本身已是展开大屏（短边 ≥600vp 且比 ≥1.3）⇒ DUAL
 *       （foldStatus 说谎时的物理事实兜底，2026-11-29 三轮真机取证）；
 *   ⑤ 完全折起（2 / 22）或无信号 ⇒ SINGLE。
   *
   * ⚠️ 为什么 12 / 13 / 21 / 23 归 DUAL 而不是 TRIPLE：它们是"只有一个折轴全开"
   *   的中间态，可视面积大于手机但小于三屏全开。用户口径里三屏才对齐平板，
   *   所以只有 11 给 TRIPLE。这几个值也【待验证】（无真机）。
   *
   * @param winW 调用方随手传入的窗口宽（仅进 DIAG 探针日志，**不参与判定**）；
   *             形态只由"折叠程度 + 显示在哪块屏"决定（见 `computeForm`）
   * @param winH 同上
   */
  static form(winW: number = 0, winH: number = 0): FoldMode {
    const mode: FoldMode = FoldForm.computeForm();
    FoldForm.logOnce(mode, winW, winH);
    return mode;
  }

  /**
   * 形态计算的纯函数（无日志、无副作用）。
   *
   * ⚠️ 刻意**不接收**窗口尺寸：形态只由"折叠程度 + 当前显示在哪块屏"决定，
   *   窗口尺寸是"这块屏多大"的结果而不是原因。PuraX Max 的宽高比判定
   *   属于"要不要显示某个按钮"，见 `hasOrientationButton()`，不参与形态划分。
   */
  private static computeForm(): FoldMode {
    if (!FoldForm.ENABLED) {
      return FoldMode.SINGLE;
    }
    // ① 不可折叠 ⇒ 一定是单屏
    if (!FoldForm.isFoldable()) {
      return FoldMode.SINGLE;
    }
    const st: display.FoldStatus = FoldForm.foldStatus();
    const dm: display.FoldDisplayMode = FoldForm.foldDisplayMode();

    // ② 外屏 ⇒ 单屏。⚠️ 这一条必须在 ③ 之前：三折叠折起时可能报 11 但显示在副屏，
    //    那种情况用户看到的是小屏，不能给三屏布局。
    if (dm === display.FoldDisplayMode.FOLD_DISPLAY_MODE_SUB) {
      return FoldMode.SINGLE;
    }

    // ③ 两个折轴都全开 ⇒ 三屏（SDK `:748`）—— 前提是窗口真的是大屏 ──────────────
    //    四轮真机实锤（xt2.log:5348 原文）：XT2 **外屏**窗口 380×814vp 时系统仍报
    //    `foldStatus=11 displayMode=2`（注意 displayMode 是 MAIN 不是 SUB，
    //    ②的外屏闸抓不到它）⇒ 无门槛会把三屏布局套在外屏小窗上（用户报"外屏不对劲"）。
    //    门槛：短边 ≥ `WIDE_WINDOW_VP`(600vp) —— G 态 776vp ✓、XT2 外屏 380vp ✗。
    //    门槛不过 → 落到 ④ / ④.5（外屏最终 SINGLE，符合"外屏=单屏"口径）。
    if (st === display.FoldStatus.FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED
      && FoldForm.displayShortSideVp() >= FoldForm.WIDE_WINDOW_VP) {
      return FoldMode.TRIPLE;
    }

    // ④ 其它展开/半展开形态 ⇒ 双屏
    if (st === display.FoldStatus.FOLD_STATUS_EXPANDED
      || st === display.FoldStatus.FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED
      || st === display.FoldStatus.FOLD_STATUS_FOLDED_WITH_SECOND_EXPANDED
      || st === display.FoldStatus.FOLD_STATUS_HALF_FOLDED_WITH_SECOND_EXPANDED
      || st === display.FoldStatus.FOLD_STATUS_HALF_FOLDED) {
      return FoldMode.DUAL;
    }

    // ④.5 几何兜底（2026-11-29 三轮真机取证）：foldStatus 会说谎 ──────────────────
    //   云真机 XTS 全展开实测（xts.log MYPROBE form= 行原文）：
    //     `form=0 foldable=true foldStatus=2 displayMode=1 disp=3184x2232 density=2.875`
    //   —— 窗口已经是 1107×776vp 的展开大屏（物理事实），`getFoldStatusSync()` 却报
    //   2（FOLDED）；同一时刻事件回调报 5（G 态内部值）、getter 报 1（FULL），三个
    //   口径互相矛盾（同日 xt2.log 同场景却报 foldStatus=11 ⇒ 云机上报按会话漂移）。
    //   官方 FAQ `faqs-arkui-1589` 亦证云调试环境折叠状态不可靠。
    //   ⇒ 折叠设备只要"窗口本身已是展开大屏"（短边 ≥600vp 且长短比 ≥1.3，与
    //     `hasOrientationButton` 双门槛同源），强制按 DUAL 展开档走。
    //   为什么是 DUAL 不是 TRIPLE：几何无法区分"三折叠 G 态"（1.427）与
    //     "PuraX Max 展开"（1.414）——两者长短比几乎重合；TRIPLE 只认 foldStatus=11
    //     （真机硬件可信），几何兜底一律给 DUAL。真机折叠态窗口短边 ≤ ~480vp
    //     （XT 351 / XT2 外屏 447 / PuraX 方屏 326），不会误触发本兜底。
    if (FoldForm.isGeometricallyWideDisplay()) {
      return FoldMode.DUAL;
    }

    // ⑤ 完全折起 / 未知 ⇒ 单屏（保守：不确定就按手机走，不会给大屏布局）
    return FoldMode.SINGLE;
  }

  /**
   * 当前 display 的**短边**（vp）。数据源 `display.getDefaultDisplaySync()`
   * （全屏应用 display≈window，工程既有口径），px→vp 用 `scaledDensity`
   * （`ReaderPage3:3463` 同款）。取不到数据（≤0 / 异常）返回 -1（调用方自行保守处理）。
   * 2026-11-29 从 `isGeometricallyWideDisplay` 抽出：步骤③的三屏门槛也要用它。
   */
  private static displayShortSideVp(): number {
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      if (d.width <= 0 || d.height <= 0) {
        return -1;
      }
      const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
      const wvp: number = d.width / den;
      const hvp: number = d.height / den;
      return wvp > hvp ? hvp : wvp;
    } catch (e) {
      return -1;
    }
  }

  /**
   * 当前 display 是否"已经是展开大屏"（几何兜底判据，2026-11-29 新增）。
   *
   * 判据与 `hasOrientationButton()` 的 DUAL 双门槛**完全同源**：
   *   短边 ≥ `WIDE_WINDOW_VP`(600vp) 且 长短比 ≥ `PURAX_MAX_RATIO`(1.3)。
   * 取不到数据（≤0 / 异常）保守返回 false —— 兜底逻辑绝不激进。
   */
  private static isGeometricallyWideDisplay(): boolean {
    const shortSide: number = FoldForm.displayShortSideVp();
    if (shortSide < FoldForm.WIDE_WINDOW_VP) {
      return false;
    }
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
      const wvp: number = d.width / den;
      const hvp: number = d.height / den;
      const longSide: number = wvp > hvp ? wvp : hvp;
      return longSide / shortSide >= FoldForm.PURAX_MAX_RATIO;
    } catch (e) {
      return false;
    }
  }

  /** 是否处于"展开可用大屏"（双屏或三屏） */
  static isExpanded(): boolean {
    return FoldForm.form() !== FoldMode.SINGLE;
  }

  /** 是否完全折叠（小屏 / 手机形态） */
  static isFolded(): boolean {
    return FoldForm.form() === FoldMode.SINGLE;
  }

  /** 是否三屏全展开（三折叠全开，对齐平板） */
  static isTrifoldFullyExpanded(): boolean {
    return FoldForm.form() === FoldMode.TRIPLE;
  }

  /**
   * 「手机像手机」的窗口宽度上限（vp，2026-11-28 新增）。
   *
   * 600 = sm/md 横向断点边界（`EntryAbility.updateBreakpoint` 同源），
   * 也是 HDS miniBarStyle「宽窄」的官方分界值（API 参考原文：
   * 「仅 HdsTabs 宽度小于 600vp 生效设置……宽度大于 600vp 则为展开样式」）。
   * 标定数据（官方规格 + 真机日志）：
   *   · 窄侧（应保留一镜到底）：Pura X 展开 440vp、Pura X View 440vp、
   *     各机型单屏态 ≤ ~480vp（XT2 外屏 447 / XTs F 350.6）；
   *   · 宽侧（应取消）：M 态 712vp、XT2 双屏 ≥803vp、PuraX Max 展开 939.6vp、G 态 ≥875vp。
   */
  static readonly WIDE_WINDOW_VP: number = 600;

  /**
   * 当前窗口是否是「阔直板比例的窄竖窗」（2026-11-28 新增）。
   *
   * 判据：**竖屏 且 宽 < `WIDE_WINDOW_VP`(600vp)**。服务于"一镜到底保留名单"里的
   * 「Pura X 展开态」——它展开后是 440×707vp 的窄竖屏，阅读体验与阔直板一致。
   * 数据源用 `display.getDefaultDisplaySync()`（手机上 display≈window，全屏应用等价）；
   * px→vp 用 `scaledDensity` 折算（工程既有口径：`ReaderPage3:3463` 同款；
   * SDK `@ohos.display.d.ts:1340`）。
   * 取不到数据时保守返回 false（= 取消，不给动画）。
   */
  static isNarrowPortraitWindow(): boolean {
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      if (d.width <= 0 || d.height <= 0) {
        return false;
      }
      if (d.width >= d.height) {
        return false;
      }
      const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
      return (d.width / den) < FoldForm.WIDE_WINDOW_VP;
    } catch (e) {
      return false;
    }
  }

  /**
   * 是否为"手机以外的大屏"（用于决定是否显示列数滑块 / 横竖屏按钮）。
   * = 非手机（平板 / 2in1 / 未知）**或** 折叠屏展开态（双屏/三屏）。
   */
  static isLargeScreen(deviceType: string): boolean {
    if (deviceType !== 'phone') {
      return true;
    }
    return FoldForm.isExpanded();
  }

  /**
   * 不可折叠的「阔直板」手机是否按大屏处理（2026-11-28 新增，服务列数滑块）。
   *
   * 需求口径（用户 2026-11-27）：「purax view……他可能需要一个一行显示书籍数开关，
   *   但是横竖屏开关、关闭一镜到底动画他不需要」。官方规格：Pura X View =
   *   440×744vp、竖屏、宽/高 = 0.591（阔折叠/阔直板应用开发 documentId）。
   * 判据：**竖屏 且 宽/高 ≥ `WIDE_PORTRAIT_RATIO`(0.55)** ——
   *   Pura X View 0.591 ✓、Pura X 展开 0.622 ✓（但它是折叠设备，走 DUAL 档），
   *   标准直板机 ~0.45 ✗。**比例判据与单位无关**（px/vp 同值），调用方传 px 即可。
   *
   * ⚠️ 只对**不可折叠**设备生效（`isFoldable()` 排除）：折叠设备的单屏态
   *   （含 PuraX Max 矮胖外屏 0.684、Pura X 方外屏 1.0）一律不给滑块 ——
   *   用户口径「折叠态固定 3 列、独一档精简适配」，这里若不放行会把它们误放进来。
   */
  static readonly WIDE_PORTRAIT_RATIO: number = 0.55;

  static isWidePortraitPhone(winW: number, winH: number): boolean {
    if (!FoldForm.ENABLED) {
      return false;
    }
    if (FoldForm.isFoldable()) {
      return false;
    }
    if (winW <= 0 || winH <= 0 || winW >= winH) {
      return false;
    }
    return winW / winH >= FoldForm.WIDE_PORTRAIT_RATIO;
  }

  /**
   * 是否显示**横竖屏切换按钮**（2026-11-28 按真机标定数据重做）。
   *
   * 规则（用户口径逐条落地）：
   *   · 平板 / 2in1 ⇒ 显示（原有行为，不变）；
   *   · 三屏（G 态）⇒ 显示；
   *   · 双屏 ⇒ 仅"PuraX Max 一类长方形大屏"显示 —— **双门槛**：
   *       短边 ≥ `WIDE_WINDOW_VP`(600vp) 且 长短比 ≥ `PURAX_MAX_RATIO`(1.3)。
   *   · 单屏 ⇒ 不显示。
   *
   * ── 为什么是"双门槛"且**不区分横竖屏**（2026-11-28 修正记录）──────────────
   *   · 旧版只看 max/min 比例 ≥1.45：真机标定 1.4137 < 1.45 ⇒ PuraX Max 按钮消失；
   *     且 Pura X 展开（440×707 竖屏，比例 1.607）会**误中**给按钮（口径要求不给）。
   *   · 若改成"只在横屏判"：新方向口径下 PuraX Max 默认竖屏起步，竖屏看不到按钮
   *     就永远进不了横屏 ⇒ 必须竖屏也能看到按钮。
   *   · 短边 ≥600vp 恰好分开 Pura X 展开（440）与 PuraX Max（664.7）；
   *     比例 ≥1.3 恰好分开 PuraX Max（1.4137）与 M 态（1.09）/XT2 LM（1.049）。
   *     两个门槛同时约束两种方向 ⇒ 默认竖屏与切横后都稳定显示。
   *
   * ⚠️ 入参单位是 **vp**（2026-11-28 从 px 改）：短边门槛需要真实 vp。
   *   调用方（`ReaderPage3.useManualOrientation`）负责用 `display.scaledDensity` 折算。
   *   窗口数据取不到（≤0）时：平板/2in1/三屏仍可判，双屏保守返回 false（不给按钮）。
   */
  static hasOrientationButton(deviceType: string, winWvp: number = 0, winHvp: number = 0): boolean {
    if (deviceType !== 'phone') {
      return true;
    }
    const mode: FoldMode = FoldForm.form();
    if (mode === FoldMode.TRIPLE) {
      return true;
    }
    if (mode === FoldMode.DUAL) {
      // PuraX Max 一类"长方形大屏"：双门槛识别（见方法头注释）
      if (winWvp <= 0 || winHvp <= 0) {
        return false;
      }
      const longSide: number = winWvp > winHvp ? winWvp : winHvp;
      const shortSide: number = winWvp > winHvp ? winHvp : winWvp;
      return shortSide >= FoldForm.WIDE_WINDOW_VP
        && longSide / shortSide >= FoldForm.PURAX_MAX_RATIO;
    }
    return false;
  }

  /**
   * 折叠形态的**持久化分档键后缀**（三档，各自独立）。
   *
   * 用户口径：「一行显示书籍数三折叠做三种，单屏默认，双屏调节是单独的，
   *   三屏调节还是单独的」+「展开/折叠两份独立持久化互不影响」。
   *
   * 返回 `'single'` / `'dual'` / `'triple'`；
   * **非折叠设备返回 `''`** ⇒ 沿用原键，历史值不丢、不迁移。
   */
  static columnBucket(): string {
    if (!FoldForm.ENABLED || !FoldForm.isFoldable()) {
      return '';
    }
    const mode: FoldMode = FoldForm.form();
    if (mode === FoldMode.TRIPLE) {
      return 'triple';
    }
    if (mode === FoldMode.DUAL) {
      return 'dual';
    }
    return 'single';
  }

  /**
   * 探针：只在"计算结果或输入"变化时打印一次，避免日志被刷爆。
   * 用一行就能回答"这个形态上报的是什么、被判成了哪一档"。
   */
  private static logOnce(mode: FoldMode, winW: number, winH: number): void {
    if (!FoldForm.DIAG) {
      return;
    }
    let st: number = -1;
    let dm: number = -1;
    let foldable: boolean = false;
    try {
      foldable = FoldForm.isFoldable();
      if (foldable) {
        st = FoldForm.foldStatus() as number;
        dm = FoldForm.foldDisplayMode() as number;
      }
    } catch (e) {
      // 探针失败不影响主流程
    }
    // 2026-11-28 探针增强：把 display 的 px 与密度一并打出来 —— 真机核对形态映射时，
    //   必须"px + 密度"两样齐全才能换算 vp（XT2 实测密度 2.55，与官方 vp 表的 3.0 标称不一致，
    //   见 docs/折叠屏多形态适配-需求-验证-隐患-交接-20261127.md §6.4）。
    let dispW: number = -1;
    let dispH: number = -1;
    let den: number = -1;
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      dispW = d.width;
      dispH = d.height;
      den = d.scaledDensity;
    } catch (e) {
      // 探针失败不影响主流程
    }
    const key: string = `${foldable}|${st}|${dm}|${mode}|${winW}|${winH}|${dispW}|${dispH}|${den}`;
    if (key === FoldForm.lastLogKey) {
      return;
    }
    FoldForm.lastLogKey = key;
    // 2026-11-29 探针增强：geoWide = 几何判据命中情况（折叠设备恒算，含 st=11 场景 ——
    //   步骤③的"短边≥600vp"门槛与 ④.5 的双门槛都依赖它，外屏小窗 st=11 一眼可见）。
    let geoWide: string = 'n/a';
    if (foldable) {
      geoWide = String(FoldForm.isGeometricallyWideDisplay());
    }
    hilog.warn(0x0000, TAG,
      'form=%{public}d foldable=%{public}s foldStatus=%{public}d displayMode=%{public}d size=%{public}dx%{public}d disp=%{public}dx%{public}d density=%{public}s geoWide=%{public}s build=%{public}s',
      mode as number, String(foldable), st, dm, winW, winH, dispW, dispH, String(den),
      geoWide, FoldForm.PROBE_BUILD);
  }
}