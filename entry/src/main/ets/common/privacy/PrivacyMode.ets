/**
 * 隐私模式 · 域切换门面（2026-11-10，架构整改）。
 *
 * ── 为什么必须有一个门面 ────────────────────────────────────────────────────
 * 旧实现 `PrivacyStore.setMode()` 只写 AppStorage，刷新由每个调用方自己补
 * `ShelfRefresh.books()`。这正是 `ShelfRefresh.ets:4-16` 记录的「56 处写点」型
 * 缺陷：改 A 忘 B。实际已发生两次——进域漏刷（Bug 2）、分组管理恢复验证路径漏刷。
 *
 * 本类把「域状态 + 渲染刷新」收成一个动作：
 *   · `enter()`：仅当当前是正常域时写 `privacyModeOn=true`，随后**一次** `structure()`
 *     （书列表 + 分组树都重查，因为隐私域的分组可见性语义整体翻转）；
 *   · `exit()`：对称。
 *
 * ⚠️ 视图归一化（bookTypeNumber / onRecentChip / chip 选中态）不在这里做：
 *   那是书架宿主的 UI 状态，由 `IndexShelf` 的 `@Watch('privacyModeOn')` 统一接管，
 *   这样从**任何**出口（更多弹窗 / 面包屑）退出都会走同一条恢复链。
 * ⚠️ 本类不落盘：privacyModeOn 仍是内存态，杀进程回正常域（设计 §1）。
 */
import { PrivacyStore } from './PrivacyStore';
import { ShelfRefresh } from '../shelf/ShelfRefresh';

export class PrivacyMode {
  /** 进入隐私域；重复调用无副作用 */
  static enter(): void {
    if (PrivacyStore.isOn()) {
      return;
    }
    PrivacyStore.setMode(true);
    ShelfRefresh.structure();
  }

  /** 退出隐私域；重复调用无副作用 */
  static exit(): void {
    if (!PrivacyStore.isOn()) {
      return;
    }
    PrivacyStore.setMode(false);
    ShelfRefresh.structure();
  }
}
