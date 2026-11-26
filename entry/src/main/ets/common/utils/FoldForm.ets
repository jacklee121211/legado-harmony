/**
 * 折叠形态判定（2026-11-26 新增）。
 *
 * ── 为什么需要单独一个模块 ────────────────────────────────────────────────
 * 需求（用户 2026-11-26）：
 *   · 「一行显示书籍数」滑块 —— 折叠屏**展开态**也要出现（现在只在平板出现）；
 *   · 书架横竖屏按钮 —— 折叠屏**全展开**时也要出现（现在只在平板出现）；
 *   · 展开/折叠两份列数**独立持久化**，互不影响；
 *   · 折叠态**固定手机默认 3 列**。
 *
 * 根本障碍：`deviceInfo.deviceType` 对折叠屏**恒为 `phone`**。
 *   官方 FAQ `faqs-arkui-340` 原文：「手机设备（包括普通手机和折叠屏手机）的
 *   DeviceTypes 接口均返回 phone」（本仓库 `.deveco/plans/1792820215890-happy-wizard.md:211`
 *   已引用过同一条）。
 *   ⇒ 现有两处 `deviceType !== 'phone'` 判定（`MySetPage.ets:201`、`UiMotion.ets:386`）
 *     在折叠屏上**全部落空**，这正是"折叠屏展开后还是竖屏手机"的直接原因。
 *
 * 所以必须改用 `display` 的折叠状态，而不是 deviceType。
 *
 * ── 官方 API 取证（SDK 原文，`DEVECO_SDK_HOME` 指向的 API 26 SDK）────────────
 * 文件：`ets/api/@ohos.display.d.ts`
 *   · `:220` `function getFoldStatus(): FoldStatus;`（@since 10）
 *   · `:246` `function on(type: 'foldStatusChange', callback: Callback<FoldStatus>): void;`
 *           （@since 10）
 *   · `:708` `enum FoldStatus`
 *       `:717` `FOLD_STATUS_UNKNOWN = 0`                  —— 未知 / 不可折叠
 *       `:727` `FOLD_STATUS_EXPANDED = 1`                 —— 展开
 *       `:736` `FOLD_STATUS_FOLDED = 2`                   —— 完全折叠
 *       `:746` `FOLD_STATUS_HALF_FOLDED = 3`              —— 半折
 *       `:754` `FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED = 11`  （@since 15，双折轴全展开）
 *       `:762` `FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED = 21`
 *       `:770` `FOLD_STATUS_FOLDED_WITH_SECOND_HALF_FOLDED = 22`
 *       `:778` `FOLD_STATUS_HALF_FOLDED_WITH_SECOND_HALF_FOLDED = 23`
 *       `:786` `FOLD_STATUS_FOLDED_WITH_SECOND_EXPANDED = 12`
 *
 * ⚠️ 关于 `isFoldable()`：`OuterScreen.ets:215` 也在用，但它**不在这里**做闸门 ——
 *   实测口径下 `getFoldStatus()` 对不可折叠设备返回 `FOLD_STATUS_UNKNOWN`，
 *   已经足够区分；再加一层 `isFoldable()` 只会多一个 try/catch 失败点。
 *   如果将来发现某机型 `getFoldStatus` 在不可折叠设备上不返回 UNKNOWN，
 *   把 `isFoldable()` 加回 `foldStatus()` 即可（单点改动）。
 *
 * ── 【待验证】声明 ────────────────────────────────────────────────────────
 * 本模块**没有折叠屏真机验证**（当前连接的设备是 MatePad Pro / MRO-W00 / tablet，
 * 不是折叠屏；`hdc shell param get const.product.model` 原文见交接文档）。
 * 因此所有调用点都必须挂在 `FoldForm.ENABLED` 总开关下，可一键回退。
 *
 * ── 一键回退 ──────────────────────────────────────────────────────────────
 * `FoldForm.ENABLED = false` ⇒ `isExpanded()` 恒 `false`、`isTrifoldFullyExpanded()`
 * 恒 `false` ⇒ 两处判定退回"只有 `deviceType !== 'phone'`"的旧行为，零其它副作用。
 */
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'FoldForm';

export default class FoldForm {
  /**
   * 总开关（一键回退点）。
   * `false` ⇒ 所有折叠判定恒 false，调用点自动退回旧行为（只看 deviceType）。
   */
  static readonly ENABLED: boolean = true;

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
   * 是否处于**展开态**（可以当作"大屏"使用）。
   *
   * 覆盖三种展开：
   *   · `FOLD_STATUS_EXPANDED = 1`                  —— 单折轴展开（两折叠屏）
   *   · `FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED = 11` —— 双折轴全展开（三折叠）
   *   · `FOLD_STATUS_FOLDED_WITH_SECOND_EXPANDED = 12`   —— 第一折轴折、第二折轴展开
   *     （三折叠的"只展开一半"形态，可视面积仍大于普通手机）
   *
   * ⚠️ 半折（3 / 21 / 23）**不算展开**：半折是"桌面支架"形态，可视区往往比手机还小，
   *   当成大屏会让书架列数跳变。
   */
  static isExpanded(): boolean {
    const s: display.FoldStatus = FoldForm.foldStatus();
    return s === display.FoldStatus.FOLD_STATUS_EXPANDED
      || s === display.FoldStatus.FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED
      || s === display.FoldStatus.FOLD_STATUS_FOLDED_WITH_SECOND_EXPANDED;
  }

  /**
   * 是否**完全折叠**（小屏 / 手机形态）。
   *
   * 需求：「折叠态固定手机默认 3 列」⇒ 本方法为 true 时列数强制 3，忽略用户手动值。
   *
   * 覆盖：
   *   · `FOLD_STATUS_FOLDED = 2`                          —— 单折轴完全折叠
   *   · `FOLD_STATUS_FOLDED_WITH_SECOND_HALF_FOLDED = 22` —— 双折轴都折（三折叠合起）
   */
  static isFolded(): boolean {
    const s: display.FoldStatus = FoldForm.foldStatus();
    return s === display.FoldStatus.FOLD_STATUS_FOLDED
      || s === display.FoldStatus.FOLD_STATUS_FOLDED_WITH_SECOND_HALF_FOLDED;
  }

  /**
   * 是否**三折叠全展开**（`FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED = 11`）。
   *
   * 用户明确要求横竖屏按钮的显示条件之一是"三折叠全展开"。
   * 单折轴设备的 `FOLD_STATUS_EXPANDED` **不算** —— 那是普通两折叠屏，
   * 用户口径里横竖屏按钮只给"平板 / 三折叠全展开"。
   */
  static isTrifoldFullyExpanded(): boolean {
    return FoldForm.foldStatus() === display.FoldStatus.FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED;
  }

  /**
   * 当前形态是否算"大屏"（用于决定是否显示列数滑块）。
   *
   * = 非手机（平板 / 2in1 / 未知）**或** 折叠屏展开态。
   *
   * @param deviceType `deviceInfo.deviceType`（调用方传入，避免本模块依赖 deviceInfo
   *        造成循环 import）
   */
  static isLargeScreen(deviceType: string): boolean {
    if (deviceType !== 'phone') {
      return true;
    }
    return FoldForm.isExpanded();
  }

  /**
   * 折叠形态的**持久化分档键后缀**。
   *
   * 需求：「展开/折叠两份独立持久化互不影响」⇒ 列数按形态分两套存。
   *
   * 返回 `'expanded'` / `'folded'` / `''`：
   *   · `''` = 非折叠设备（平板/手机/2in1）⇒ 沿用**原键**，历史值不丢、不迁移；
   *   · 折叠设备才分档，且只在"确定展开/确定折叠"时给档位，
   *     未知/半折给 `''`（退回原键，避免出现"第三个档位"这种没人配过的状态）。
   */
  static columnBucket(): string {
    if (!FoldForm.ENABLED) {
      return '';
    }
    if (FoldForm.isFolded()) {
      return 'folded';
    }
    if (FoldForm.isExpanded()) {
      return 'expanded';
    }
    return '';
  }
}
