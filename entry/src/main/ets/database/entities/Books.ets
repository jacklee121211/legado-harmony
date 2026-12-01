/**
 * @author 2008
 * @datetime 2024/7/22 21:21
 * @className: Books
 * 书籍
 */
import { readerCore } from '@kit.ReaderKit';

@Observed
export class Books {
  //书籍ID
  id?: number;
  //书籍存储路径
  bookUrl?: string
  //目录页Url
  toUrl?: string
  // 书源URL
  origin?: string
  //书源名称 or 本地书籍文件名
  originName?: string
  // 书籍名称(书源获取) 或则自定义书籍名称
  bookName: string = ""
  // // 作者名称(书源获取)
  author: string = ""
  //分类信息(书源获取)
  cover?: string
  //分类信息
  customTag?: string
  //封面Url(书源获取)
  coverUrl?: string
  //自定义封面Url
  customCoverUrl?: string
  /**
   * 书籍**自带封面**（导入时从书籍文件内提取，例如 epub 的 `bookCoverImage`）。
   *
   * ── 为什么是第三个字段（2026-10-13，方案 C）──────────────────────────────
   * 渲染优先级：`customCoverUrl > builtinCoverUrl > coverUrl > alt`。
   * 它是**只读事实**：只在导入时写一次，用户不可编辑；「重置」只清
   * `customCoverUrl`，本字段不动 ⇒ 重置就是"露出自带封面"。
   * 若把自带封面塞进 `customCoverUrl`（方案 B），重置就再也找不到原始值了。
   *
   * ── 为什么存**沙箱绝对路径**而不是 URI ──────────────────────────────────
   * ① 渲染端统一经 `CoverSource.resolveBookCover()` → `fileUri.getUriFromPath()`
   *    转沙箱 URI（官方 FAQ `faqs-arkui-154`：Image 不能直接吃沙箱路径）；
   * ② 删书清理时可以直接 `fs.unlinkSync(path)`，不必反解带 bundleName 的 URI。
   *
   * ⚠️ `BooksDao.getPartialColumn()` 是白名单，**不含本列** ⇒ 任何
   * `partialUpdate` 路径都不会写它；本列只经 `insert`/`update`（全列）写入，
   * 与导入路径一致。将来若要更新它，务必用 `BooksDao.update`，不要用 `partialUpdate`。
   */
  builtinCoverUrl?: string
  //简介内容(书源获取)
  intro?: string
  //简介内容(用户修改)
  customIntro?: string
  //自定义字符集名称(仅适用于本地书籍)
  charset?: string
  //在导入的情况下或则未分组默认为2 未分组
  bookGroup: number = 3;
  // 最新章节标题
  latestChapterTitle?: string
  // 最新章节标题更新时间
  latestChapterTime: number = 0;
  //最近一次更新书籍信息的时间
  lastCheckTime?: number
  //最近一次发现新章节的数量
  lastCheckCount?: number
  //书籍目录总数
  totalChapterNum: number = 0;
  //当前章节名称
  durChapterTitle?: string
  //当前章节索引
  durChapterIndex: number = 0
  //当前阅读的进度(首行字符的索引位置)
  durChapterPos: number = 0
  //本地书籍阅读的进度
  localBookDurChapterPos?:readerCore.PageDataInfo|null = null
  //最近一次阅读书籍的时间(打开正文的时间)
  durChapterTime: number = 0
  /**
   * 「曾经读完」的时间戳（0 = 从未读完）。
   *
   * 为什么不能只看 `durChapterIndex`：进度**会回退**（读完后回第一章重看），
   * 而需求是「达到过 100% 就算读完，同一本第二次 100% 不重复计」。
   * 故单独记一个**只写一次**的标记：读到末章时若本字段为 0 才写入 Date.now()。
   *
   * 迁移：本列是后加的，老库不会自动有 ⇒ 由 `AppDatabase/index.ets` 的
   * `ALTER TABLE books ADD COLUMN finishedTime INTEGER NOT NULL DEFAULT 0` 补齐
   * （try/catch 容忍"列已存在"）。
   *
   * 声明成**可选**（`?`）是必须的：工程内有多处 `Books` 字面量（`booksUtils.ets:35`、
   * `FileHandler.ets:52` 等）没有该字段，若声明为必填会直接编译失败。
   * 读取处一律用 `?? 0` 兜底。同文件 `createTime?: number = 0` 即此写法先例。
   */
  finishedTime?: number = 0
  //字数
  wordCount?: string
  //刷新书架时更新书籍信息
  canUpdate: boolean = true
  //排序
  sort: number = 0
  //书源排序
  originOrder: number = 0
  //同步时间
  syncTime: number = 0
  //小说0/漫画1/有声2
  bookType: number = 0
  //是否置顶
  isTop: boolean = false
  //创建时间
  createTime?: number = 0
  //更新时间
  updateTime?: number = 0
  //是否加入书架
  isJoin: boolean = false
  //是否本地导入
  isLocalBook: boolean = false
  /**
   * 书籍文件大小（字节，2026-10-19 新增）。
   *
   * ── 为什么必须入库而不是每次 stat ─────────────────────────────────────────
   * 需求第 6 条要求按「文件大小」排序。若排序时逐本 `fs.statSync`，
   * 上百本会出现明显卡顿，且排序面板里来回点 ↑/↓ 会反复读盘。
   * ⇒ 导入时写一次（`FileHandler.CopyFile` 拷贝完成后 stat 目标文件），
   *   存量书由 `BooksDao.backfillFileSize()` 回填一次。
   *
   * ⚠️ 声明成**可选**（`?`）：工程内多处 `Books` 字面量（`booksUtils.ets`、
   *    `FileHandler.ets` 等）不带该字段；读取处一律 `?? 0` 兜底。
   *    同文件 `finishedTime?: number = 0` 即此写法先例。
   * ⚠️ 本列**不进** `BooksDao.getPartialColumn()` 白名单（与 `builtinCoverUrl` 同理），
   *    只经 `insert` / `update`（全列）写入 —— 与导入路径一致。
   */
  fileSize?: number = 0
  /**
   * 隐私模式 · 书籍隐藏标记（2026-11-09 新增，隐私模式 P1）。
   *
   * 语义：`hide = true`（DB 1）的书在**正常域**不可见（列表/计数/搜索/最近全部排除），
   * 在**隐私模式域**可见。分组级隐藏沿用 `book_groups.show`（GroupMutation.setVisible），
   * 书级隐藏的**唯一写入口**是 `BooksMutation.setHide()`（与分组口径对称，页面禁止直接改字段）。
   *
   * ⚠️ 声明成**可选**（`?`）：工程内多处 `Books` 字面量不带该字段（先例 fileSize?: number）；
   *    读取处一律 `?? false` 兜底。
   * ⚠️ 本列**不进** `BooksDao.getPartialColumn()` 白名单（与 fileSize 同理），只经
   *    `insert` / `update`（全列）写入 —— `setHide` 走全列 update。
   * 列迁移：`BooksDao.initBooksTable()` 的 `ensureColumn('hide', ...)`（先例 finishedTime/fileSize）。
   */
  hide?: boolean = false
  /**
   * 精确阅读位置 · 正文号（ReaderKit spine，2026-12-08 新增）。
   *
   * ── 为什么必须入库（而不是继续只存 Preferences）────────────────────────────
   * 原先精确位置只存在 Preferences 的 `BookCurrentData_<书名>`（`localBookDurChapterPos`），
   * 而 `BooksDao.getLastReadBook()` 是**按 `LastReadBookName` 回查 `books` 表**的
   * ⇒ 返回的 `Books` 对象必然拿不到段级坐标 ⇒ `ListenLauncher.ets` 只能回退
   * `spineForCatalog(durChapterIndex)` = **从该章章首开始听**（句/页全丢）。
   * 这就是「书架点圆形听书 → 回到本章开头」的根因。
   *
   * ── 与 `localBookDurChapterPos` 的分工 ───────────────────────────────────
   * · `localBookDurChapterPos`（仅内存/Preferences）：ReaderKit 原生的 `PageDataInfo`
   *   实例，给 `startPlay` 直接吃；**不能入库**（不是基础类型）。
   * · `localSpine` / `localDomPos`（入库）：同一坐标的**两个基础类型投影**，
   *   专供"只有 DB 行、没有 Preferences 值"的入口（书架听书、快捷方式、跨进程）。
   * ⇒ 两者必须由**同一个写点**同步更新，见 `BooksDao.stampReadProgress`。
   *
   * `localSpine = -1` 表示"没有记录过精确位置"⇒ 调用方回退到章号换算（旧行为）。
   */
  localSpine?: number = -1
  /** 精确阅读位置 · domPos 字符串（与 `localBookDurChapterPos.startDomPos` 同构） */
  localDomPos?: string
  /**
   * **PDF 当前页码**（0 基，`-1` = 非 PDF / 从未打开）。
   *
   * ── 为什么必须单独一列（Q2=B，2026-12-01）────────────────────────────────
   * 重构前 PDF 把**页码写进 `durChapterIndex`**、把**总页数写进 `totalChapterNum`**
   * （`PdfViewerPage.ets:212,435`），而 TXT 用这两列存"目录号 / 总章数" ——
   * **同一列两种语义**。`ReaderPorts.ets:50-52` 自己就写着"不是同一个坐标系，别混用"。
   * 危害：任何按"目录号"读 PDF 行的代码都会算错（例如 `ListenLauncher` 用
   * `durChapterIndex` 换算 spine ⇒ 必然跳到错误的章）。
   *
   * ── 本列的口径 ────────────────────────────────────────────────────────────
   * PDF 页面的进度**只**写这里（`durChapterIndex` 对 PDF 不再承载进度语义）。
   * 迁移 v5 会把老 PDF 行的 `durChapterIndex`（当时存的是页码）搬进本列。
   */
  pdfPage?: number = -1
}

export class bookShelfImport {
  name: string = ""
  author: string = ""
  intro: string = ""
  bookUrl: string = ""

  constructor(bookShelf: bookShelfImport) {
    this.name = bookShelf.name
    this.author = bookShelf.author
    this.intro = bookShelf.intro
    this.bookUrl = bookShelf.bookUrl
  }
}

// （2026-10-13 删除 `export const BOOK_SEARCH_TYPE = ['最近阅读','更新排序','手动排序']`）
// 原因：排序档只剩「最近阅读」一档可达 —— 排序下拉弹窗已于 2026-10-01 按用户要求删除
// （`componets/head/IndexSearchType.ets` 这个**只剩一个纯文字 Text 的壳**也已于
//  2026-11-04 批 C-18 作为零引用死文件删除），全工程再无任何代码把 `searchValue`
// 改成另外两档 ⇒ 常量与 `booksUtils.getOrder()` 一起去掉；SQL 侧改为在
// `BooksDao.search/searchPage` 里直接判 `order !== undefined`。