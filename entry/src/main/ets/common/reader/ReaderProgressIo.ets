// 阅读器**进度 / 书签 IO 的纯计算与读取投影**（2026-11-04 P3 批 A-3：从 `ReaderPage3.ets` 搬出）。
//
// 为什么独立成模块（判据三条，逐条满足才搬）：
//   ① 只依赖入参 + 模块常量（`ReaderConst` / `ReaderCalibMath`）—— 本文件不持有任何
//      实例/单例状态，`hasBookmarkInRange` 走 `BookmarkPorts.list()` **只读**；
//   ② 函数体内不出现 `this.`（原来的 `this.<成员>` 全部改成显式形参）；
//   ③ 不写 DB、不写 AppStorage、不改 `@State`、不发事件。
//
// ⚠️ 函数体除 `this.<成员>` → 形参名外**逐字未改**（连注释一起搬）：值、顺序、边界、
//   判定阈值全部原样。唯一的结构性变化是把"隐式 this 读取"改成显式形参。
//
// ⚠️ **本批不搬**（留 `ReaderPage3.ets`，A-3 的硬边界）：
//   · `persistReadProgress` / `checkFinished` / `flushReadProgressThenNotifyShelf`
//     —— 写 `books` 表（经 `ReaderPorts`）+ 广播书架刷新；
//     ✅ 2026-11-04（P3 批 A-4/A-5）三者**均已搬进 `common/reader/ReaderSession.ets`**。
//   · `toggleBookmark` —— 写/删书签行（`BookmarkPorts.removeByTime` / `add`）+ toast +
//     改 `@State isBookmarked`；
//   · `syncBookmarkState` —— 读库 + 改 `@State isBookmarked`，且查库去重键
//     `bmProbeKey` 是页面字段；
//   · `tryBookmarkJump` / `jumpToBookmark` / `jumpToCatalogItem` / `seekToChapterRatio`
//     —— 导航 + toast + `TtsEngine.seekToChapter`；
//   · `commitProgressSeek` —— 改 `bookData.durChapterIndex/durChapterTitle` + toast + 触感；
//   · `syncSliderPctFromPosition` —— 写 `@State progressUnit`；
//   · `currentPageFirstLine` —— 命中判据 ①③ 的边缘：它读 `TtsEngine.currentNodeTexts()/
//     currentChapter()` 单例，且 `TtsEngine.previewNodeTexts()` **会写引擎内部缓存**
//     （`previewNodes`/`previewSpine`，见 `tts/TtsEngine.ets:1243-1256`）⇒ 不属于"纯"。
//     等 `ReaderSession` 把 TtsEngine 的归属收口后再搬。
//
// 回退：把本文件的函数原样搬回 `ReaderPage3.ets`（git revert 对应提交即可）。

import { BookmarkPorts } from './BookmarkPorts';
import { BookmarkRow } from '../../database/dao/BookmarksDao';
import { PROGRESS_TIP_W, PROGRESS_UNIT_MAX } from './ReaderConst';
// 2026-12-01 终态：`readerCore` / `PageRange` 两个 import 已删除 ——
//   `currentPosition()` 简化为"纯规范化"后不再需要 `PageDataInfo` 与页范围参数。

// ══════════════════════════════════════════════════════════════════════════════
// 一、位置换算（ReaderKit 坐标系：spine / 块节点 / 节点内字符）
// ══════════════════════════════════════════════════════════════════════════════

/**
 * "19=0#43;@;0" → [块节点下标(0 基), 节点内字符偏移]。
 * 官方 FAQ：domPos = 章节标识=子节点索引=子孙节点索引#文字索引;@;进度；
 * 本工程实际形态 "<子节点索引>=0#<字符下标>"，且 X 段序号满足 X = 2k−1
 * （见文件头注释：偶数 X 是不渲染的块间空节点）。
 * 因此 node = floor((X−1)/2)；遇到偶数 X 也归到它前面那个渲染块。
 */
export function parseDomPos(domPos: string): number[] {
  const eq = domPos.indexOf('=');
  const hash = domPos.indexOf('#');
  const semi = hash >= 0 ? domPos.indexOf(';', hash) : -1;
  const x = eq > 0 ? parseInt(domPos.substring(0, eq)) : NaN;
  const y = hash >= 0 && semi > hash ? parseInt(domPos.substring(hash + 1, semi)) : 0;
  if (!Number.isFinite(x)) {
    return [0, 0];
  }
  const node = Math.max(0, Math.floor((Math.max(1, x) - 1) / 2));
  return [node, Number.isFinite(y) ? Math.max(0, y) : 0];
}

/** [块节点下标(0 基), 节点内字符偏移] → domPos（与 pageShow 回报同构） */
export function domPosFor(node: number, char: number): string {
  return `${2 * Math.max(0, node) + 1}=0#${char};@;0`;
}

// ══════════════════════════════════════════════════════════════════════════════
// 二、当前位置投影（"此刻读到哪儿"的唯一投影；纯函数版）
// ══════════════════════════════════════════════════════════════════════════════

/**
 * 「当前位置」的唯一表示（ReaderKit 坐标，2026-10-24 新增）。
 * 由 `currentPosition()` 统一产出 —— 见该方法的注释。
 */
export interface ReaderPosition {
  /** 章节索引（= spineIndex = resourceIndex） */
  spine: number;
  /** 章内块节点下标（0 基） */
  node: number;
  /** 节点内字符偏移 */
  char: number;
}

/**
 * 把「页面的运行时位置真理」规范化成 `ReaderPosition`（全工程唯一出口）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 2026-12-01 进度重构（终态）—— 本函数从"4 层分支瀑布"变成"纯规范化"
 * ══════════════════════════════════════════════════════════════════════════
 * 旧实现（已删除）的签名是：
 * ```
 * currentPosition(selfDrawn, scrollSpine, scrollNode, scrollChar, durPos, range)
 *   if (selfDrawn) return scroll*
 *   if (durPos)    return parseDomPos(durPos.startDomPos)
 *   if (range)     return range 页首
 *   return (0,0,0)
 * ```
 * 那 4 层分支存在的原因，是"位置"在页面里有**多份表示**：
 *   · `scrollSpine/scrollNode/liveChar`（自绘档）
 *   · `bookData.localBookDurChapterPos`（分页档，ReaderKit 的 `PageDataInfo`）
 *   · `session.pageRange`（当前页范围）
 * 同一事实多份表示 ⇒ 每处取值都要重新判断"哪份有效" ⇒ 分支必然越来越多。
 *
 * 终态已把页面统一成**一份运行时真理** `liveSpine/liveNode/liveChar`：
 *   · 分页档由 `pageShow` 更新；
 *   · 自绘档由 `applySelfDrawnPos` 更新；
 *   · 进书落点由入口初始化。
 * 因此取值不再需要知道"当前是什么阅读模式"，本函数只剩**边界规范化**职责：
 *   去非法值（NaN/Infinity）、去负号、取整。
 *
 * ⚠️ `spine` 非法时返回 `-1`（而不是 0）：调用方普遍用 `pos.spine < 0` 判断
 *   "本次拿不到位置，别写库"。若返回 0 会变成"写到第 0 章"，那是数据污染。
 *
 * ⚠️ 不要在这里做节流/缓存：调用方语义就是"要此刻的准确位置"。
 *
 * @param spine 正文号（ReaderKit `resourceIndex` / 自绘层 spine），非法 ⇒ 返回 -1
 * @param node  块节点号（0 基）
 * @param char  块内字符偏移（0 = 该段起点）
 */
export function currentPosition(spine: number, node: number, char: number): ReaderPosition {
  if (!Number.isFinite(spine)) {
    return { spine: -1, node: 0, char: 0 };
  }
  const s: number = Math.floor(spine);
  if (s < 0) {
    return { spine: -1, node: 0, char: 0 };
  }
  const n: number = Number.isFinite(node) ? Math.max(0, Math.floor(node)) : 0;
  const c: number = Number.isFinite(char) ? Math.max(0, Math.floor(char)) : 0;
  return { spine: s, node: n, char: c };
}

// ══════════════════════════════════════════════════════════════════════════════
// 三、进度单位与百分比换算（滑条内部单位 1 单位 = 0.1%）
// ══════════════════════════════════════════════════════════════════════════════

/** 夹到 `[0, PROGRESS_UNIT_MAX]` 的整数单位 */
export function clampProgressUnit(u: number): number {
  if (!Number.isFinite(u) || u < 0) {
    return 0;
  }
  return u > PROGRESS_UNIT_MAX ? PROGRESS_UNIT_MAX : u;
}

/**
 * 气泡横向位置（跟随 thumb 中心，夹在轨道内）
 *
 * @param trackW 滑条轨道实测宽度（vp，原 `this.progressTrackW`）
 * @param unit 当前进度单位（原 `this.progressUnit`）
 */
export function progressTipX(trackW: number, unit: number): number {
  const track: number = trackW;
  if (track <= 0) {
    return 0;
  }
  // thumb 直径 30 ⇒ 两端各留 15vp 才是 thumb 中心的实际行程
  const usable: number = Math.max(1, track - 30);
  const center: number = 15 + usable * (unit / PROGRESS_UNIT_MAX);
  const maxX: number = Math.max(0, track - PROGRESS_TIP_W);
  const x: number = center - PROGRESS_TIP_W / 2;
  return Math.max(0, Math.min(maxX, x));
}

// ══════════════════════════════════════════════════════════════════════════════
// 四、书签判定（只读投影）
// ══════════════════════════════════════════════════════════════════════════════

/**
 * 当前页范围内是否已有书签（**区间包含**，不要求页首节点精确相等）。
 *
 * 为什么不能用 `isBookmarked(name, idx, startNode)` 精确匹配：
 *   书签存的是"保存那一页的页首节点"，而 `startPlay` 落页只保证目标节点在页内，
 *   经常落在页尾（真机日志：书签 node=62，落页 [59..62]）⇒ 页首 59 ≠ 62
 *   ⇒ 图标不亮、用户再点一次 ⇒ 同章多叠书签。跨档（ReaderKit 页首 vs 自绘页首）同理。
 *   换成「书签节点 ∈ 当前页 [startNode, endNode]」后，落页到尾/换档/换排版都能点亮。
 *
 * ⚠️ 本章节内"书签存的是**块节点号**而不是字符偏移"的口径说明（原注释）留在
 *   `ReaderPage3.ets` 的 `bmJump*` 附近，本函数只负责判定。
 *
 * @param bookName 书名（原 `this.bookData.bookName`）
 * @param idx 目录号（由页的 spine 反推，调用方保证坐标系与存书签时一致）
 * @param startNode 当前页起始块节点号（含）
 * @param endNode 当前页结束块节点号（含）
 */
export async function hasBookmarkInRange(bookName: string, idx: number, startNode: number,
  endNode: number): Promise<boolean> {
  const name: string = bookName
  if (name === undefined || name === null || name.length === 0) {
    return false
  }
  // ⚠️ 2026-10-31 回退 listByChapter：真机出现"书签图标上来就掉"，
  //    疑似 RdbPredicates 的 equalTo 链在该表上不可靠；先回到已验证的 list()+JS 过滤，
  //    书签量级很小（几十~几百），不是卡顿主因。
  const rows: BookmarkRow[] = await BookmarkPorts.list()
  const hits: BookmarkRow[] = rows.filter((b: BookmarkRow): boolean =>
    b.bookName === name && b.chapterIndex === idx
    && b.chapterPos >= startNode && b.chapterPos <= endNode)
  return hits.length > 0
}
