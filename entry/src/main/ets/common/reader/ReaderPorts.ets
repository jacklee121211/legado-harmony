import { Books } from '../../database/entities/Books'
import BooksDao from '../../database/dao/BooksDao'
import { ShelfRefresh } from '../shelf/ShelfRefresh'
// 2026-12-05：`nameOfSync()` 需要直接拿 RDB 句柄做同步查询（`BooksDao` 的查询层全是异步的）
import DbUtil from '../utils/DbUtil'
import { relationalStore } from '@kit.ArkData'

/**
 * 2026-11-03（阶段 Ⅴ-1）：**阅读器对外的两个窄接口**（进书快照 / 退书结算）。
 *
 * ── 为什么必须有它 ───────────────────────────────────────────────────────────
 * 阅读器（`ReaderPage3` / `PdfViewerPage`）原来自己拿 `BooksDao` 写 `books` 表：
 *   · `ReaderPage3`（历史行号 `:735` 节流保存 / `:799` 退出前补写 / `:765` 读完标记）
 *   · `PdfViewerPage:349`（PDF 换页保存）
 * ★ 2026-11-04（P3 批 A-4）**审计点已收拢**（下面是改后的真实位置）：
 *   · `common/reader/ReaderSession.ets:121`（`persistReadProgress`，写调用 `:133`）
 *   · `common/reader/ReaderSession.ets:155`（`checkFinished`，写调用 `:165`）
 *   · `ReaderPage3:634`（`flushReadProgressThenNotifyShelf` → `settleOnExit`）
 *   · `PdfViewerPage:352`（→ `settleOnExit`）
 *   ⇒ `ReaderPage3` 的写点 **3 → 1**（全仓仍 4 处，但全部经本类窄口，无一处直接碰 `BooksDao`）。
 * ★ 2026-11-04（P3 批 A-5）**审计点再收拢**（`flushReadProgressThenNotifyShelf` 也搬进 `ReaderSession`）：
 *   · `common/reader/ReaderSession.ets:133`（`persistReadProgress` → `saveProgress`）
 *   · `common/reader/ReaderSession.ets:165`（`checkFinished` → `markFinished`）
 *   · `common/reader/ReaderSession.ets`（`flushReadProgressThenNotifyShelf` → `settleOnExit`）
 *   · `PdfViewerPage:352`（→ `settleOnExit`）
 *   ⇒ `ReaderPage3` 的写点 **1 → 0**（该文件已不 import 本类）；全仓仍 4 处，全经本类窄口。
 * 于是"阅读进度"这条事实有 4 个写点，且各自决定是否 `await`、是否广播书架刷新 ——
 * 这正是本项目反复吃亏的模式（同一语义多条写入口）。
 *
 * ── 契约（用户 2026-11-03 定的边界）──────────────────────────────────────────
 * 阅读器只允许两个动作：
 *   ① **进书取快照**：`enterBook(bookId)` / `snapshotOf(book)` —— **只读**，不改任何状态；
 *   ② **退书结算**：`settleOnExit(...)` —— 写最终进度 + 广播书架刷新（一次）。
 * 其余一律不动：阅读器内部的排版/翻页/听书状态**不经过这里**。
 *
 * ── 与既有实现的关系（行为等价，勿改语义）──────────────────────────────────
 * · `stampReadProgress` 的 SQL 与节流（5 秒）都保留：节流仍在调用方（阅读器）判，
 *   因为"多久落一次库"是阅读体验参数，不是数据契约；
 * · `markFinished` 的"只写一次"由 `BooksDao` 的 SQL 保证（`finishedTime IS NULL OR = 0`）；
 * · 退出结算必须 **先 await 写库、再自增刷新键**（`ShelfRefresh.books()`），
 *   否则书架重查会读到旧行（2026-10-07 已踩，见 `ReaderSession.flushReadProgressThenNotifyShelf` 注释）。
 */
export interface ReaderBookSnapshot {
  /** `books.id`；<=0 表示这次进书没有可写的实体行（搜索→详情→直接阅读等路径） */
  bookId: number
  bookName: string
  bookGroup: number
  durChapterIndex: number
  durChapterTitle: string
  totalChapterNum: number
  finishedTime: number
  /**
   * PDF 当前页码（0 基；`-1` = 非 PDF / 本次不涉及 PDF）。
   * 2026-12-01（Q2=B）新增：PDF 进度**只**走这一列，不再污染 `durChapterIndex`。
   */
  pdfPage?: number
}

export class ReaderPorts {
  /**
   * ① 进书快照（纯投影，不查库）。
   *
   * 用于阅读器**已经持有** `Books` 对象的场景（书架/详情页把书带进来了）——
   * 保持"单一数据来源"，不在这里再查一次库（避免比它带来的那个对象更新/更旧的分叉）。
     */
    static snapshotOf(book: Books): ReaderBookSnapshot {
      const snap: ReaderBookSnapshot = {
        bookId: book.id ?? 0,
        bookName: book.bookName ?? '',
        bookGroup: book.bookGroup ?? 3,
        durChapterIndex: book.durChapterIndex ?? 0,
        durChapterTitle: book.durChapterTitle ?? '',
        totalChapterNum: book.totalChapterNum ?? 0,
        finishedTime: book.finishedTime ?? 0,
        // PDF 页码（Q2=B）：从 `book.pdfPage` 投影；`-1` = 本次不涉及 PDF ⇒ 落库时不覆盖。
        pdfPage: book.pdfPage ?? -1
      }
      return snap
    }

  /**
   * ① 进书快照（按 id 读一行）。只给"只有 id、没有实体"的入口用。
   * @returns null = 库里没有这一行（调用方应据此跳过所有写操作，而不是拿 id<=0 硬写）
   */
  static async enterBook(bookId: number): Promise<ReaderBookSnapshot | null> {
    if (bookId <= 0) {
      return null
    }
    try {
      const rows: Books[] = await BooksDao.getBookByIds([bookId])
      if (rows.length === 0) {
        return null
      }
      return ReaderPorts.snapshotOf(rows[0])
    } catch (e) {
      console.error('[READER-PORT] enterBook failed: ' + JSON.stringify(e))
      return null
    }
  }

  /**
   * ① 进书取快照的**同步**补充：按 id 同步取书名（2026-12-05，修「改名对账」的时序）。
   *
   * ── 为什么需要它 ───────────────────────────────────────────────────────────
   * 阅读页 `aboutToAppear` 是一串**同步**步骤：拿到书 → 取排版设置（`ReaderSetting_<书名>`）→
   * 取进度（`ProgressStore.load(书名)`）→ 起屏，全部以**书名**为键。而路由传进来的
   * `bookData` 可能是改名前读出的旧快照（改名提交之后、书架重查完成之前就点开了这本书）。
   * 旧名必须在这串步骤的**最前面**换成数据库真值，否则会连锁出错：
   *   · 排版设置按旧名取不到（键已随改名迁到新名下）⇒ 页面用一套默认值；
   *   · 进度按旧名找不到行 ⇒ 落到章首；
   *   · 落盘 `UPDATE … WHERE bookName = 旧名` 命中 0 行，且不报错。
   * 异步查来不及：旧实现 `ReaderPage3.refreshResolvedBookName()`（2026-10-12）等它回来时，
   * 设置和进度都已按旧名取完 —— 而且它被调用得比 `bookData` 赋值还早，首次进书读到空 id
   * 直接返回，等于从没生效过。
   *
   * ── 依据 ──────────────────────────────────────────────────────────────────
   * SDK `@ohos.data.relationalStore.d.ts:4837`：
   *   `querySqlSync(sql: string, bindArgs?: Array<ValueType>): ResultSet;`（@since 12）
   * 与 `ProgressStore.readRdb()` 用的是同一个 API；本机 SDK API 26。主键查询，开销可忽略。
   * 声明里列了会抛的 BusinessError（14800000 / 14800014 / 14800015）⇒ 这里必须兜异常。
   *
   * @param bookId `books.id`（主键，不随改名变）
   * @returns 数据库里的书名；`''` = 没有有效 id / 库未就绪 / 查不到行 / 抛异常
   *          ⇒ 调用方保持手里现有的名字
   */
  static nameOfSync(bookId: number): string {
    if (bookId === undefined || bookId === null || !Number.isFinite(bookId) || bookId <= 0) {
      return ''
    }
    const store: relationalStore.RdbStore | undefined = DbUtil.rdbStore
    if (store === undefined) {
      return ''
    }
    let rs: relationalStore.ResultSet | null = null
    try {
      // 参数绑定而不是拼字符串；表名与 `BooksDao.TABLE_NAME` 同值（字面量，避免为此再引 DAO 实例）
      rs = store.querySqlSync('SELECT bookName FROM books WHERE id = ? LIMIT 1', [Math.floor(bookId)])
      if (!rs.goToFirstRow()) {
        return ''
      }
      const i: number = rs.getColumnIndex('bookName')
      return i >= 0 ? (rs.getString(i) ?? '') : ''
    } catch (e) {
      console.error('[READER-PORT] nameOfSync failed: ' + JSON.stringify(e))
      return ''
    } finally {
      if (rs !== null) {
        try {
          rs.close()
        } catch (e) {
          // 已关闭则忽略
        }
      }
    }
  }

  /**
   * 阅读中保存进度（调用方自己决定节流节奏）。
   * @returns true = 已提交（bookId>0 且没抛错）
   */
  static async saveProgress(snap: ReaderBookSnapshot, index: number, chapterTitle: string,
    totalChapterNum: number): Promise<boolean> {
    if (snap.bookId <= 0) {
      return false
    }
    try {
      await BooksDao.stampReadProgress(snap.bookId, index, chapterTitle, totalChapterNum,
        snap.pdfPage ?? -1)
      return true
    } catch (e) {
      // 落库失败不得影响阅读
      console.error('[READER-PORT] saveProgress failed: ' + JSON.stringify(e))
      return false
    }
  }

  /** 读完标记（SQL 保证只写一次；重复调用安全） */
  static async markFinished(snap: ReaderBookSnapshot): Promise<boolean> {
    if (snap.bookId <= 0) {
      return false
    }
    try {
      await BooksDao.markFinished(snap.bookId)
      return true
    } catch (e) {
      console.error('[READER-PORT] markFinished failed: ' + JSON.stringify(e))
      return false
    }
  }

  /**
   * ② 退书结算：写最终进度（不节流）→ 刷新书架。
   *
   * ⚠️ 顺序不可调：必须 `await` 写库之后再 `ShelfRefresh.books()`，
   *   否则书架重查读到旧行，"刚读完的书不回顶"（2026-10-07 真机实证）。
   */
  static async settleOnExit(snap: ReaderBookSnapshot, index: number, chapterTitle: string,
    totalChapterNum: number): Promise<void> {
    if (snap.bookId > 0) {
      await ReaderPorts.saveProgress(snap, index, chapterTitle, totalChapterNum)
    }
    // 广播语义与传书入库（WifiBookServer.registerImportedBook）一致：自增刷新键
    ShelfRefresh.books()
  }
}

export default ReaderPorts
