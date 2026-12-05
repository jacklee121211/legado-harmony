/**
 * 阅读进度 · **唯一真源与唯一读写口**（2026-12-01 进度系统重构，步骤 1）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、为什么必须有它（重构前的病根，逐条见 `docs/重构-进度系统-事实清单-2026-12-01.md`）
 * ════════════════════════════════════════════════════════════════════════════
 * 同一份「读到哪儿」的事实，重构前被存进 **9 处介质**（Preferences ×3 / RDB ×3 / 内存 ×3），
 * 有 **3 条写入链** 各写各的，读取时靠 **5 套硬编码优先级** 拼凑 —— 没有一处是权威真源。
 * 后果就是「修好一个场景，另一个场景就坏」，且出现过真机实锤的进度回退：
 *   `persistFinalPosition: spine=225 domPos=3=0#0`（写盘 char=0）
 *   `startPlay from MEMORY: spine=225 domPos=3=0#303`（内存里明明有 #303）
 * ⇒ 磁盘存的 `char` 恒 0，重进退到该段起点所在的页。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、本类的职责边界（只做一件事：**把"读到哪儿"收成一份**）
 * ════════════════════════════════════════════════════════════════════════════
 *   · `save()`  —— 唯一写口。位置一变就调它，内部决定"内存立刻更、RDB 按节流写"。
 *   · `load()`  —— 唯一读口。内部解决"内存与磁盘谁新"，**调用方不需要知道有几层**。
 *   · `flush()` —— 强制落盘（退书 / 切档 / 后台），绕过节流。
 *   · `clear()` —— 清理（删书记录时）。
 *
 * ⚠️ 本类**不做**的事（避免它变成第二个"万能类"）：
 *   · 不管目录号（`durChapterIndex`）—— 那是**另一个坐标系**，由阅读页 `syncCatalogIndex` 维护；
 *   · 不管 PDF 页码（`pdfPage`）—— PDF 是独立页 `PdfViewerPage`，用自己的列；
 *   · 不管阅读时长、书签、统计、跨端同步、应用接续（它们各自有通道）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 三、坐标系（**只认这一套**，改之前务必看清）
 * ════════════════════════════════════════════════════════════════════════════
 *   spine : ReaderKit 的正文号（`PageDataInfo.resourceIndex`），`startPlay(spine, domPos)` 的主坐标
 *   node  : 章内**块节点**下标（0 基）
 *   char  : 该块节点内的**字符偏移** —— 重构前最常被丢的一维（丢了就"退一页"）
 *
 *   domPos 字符串格式与 ReaderKit 同构：`"${2*node+1}=0#${char};@;0"`
 *   换算**只有一份**：`common/reader/ReaderProgressIo.ets` 的 `domPosFor` / `parseDomPos`。
 *   ⚠️ 本类**不自己拼 domPos 字符串**，一律 import 那两个函数（防两处各写一份而漂）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 四、为什么 `load()` 是**同步**的（技术依据，不是随手选的）
 * ════════════════════════════════════════════════════════════════════════════
 * 调用方全是同步上下文（`aboutToAppear` 的 `startPlay` 分支 / `onOuterMinimalChanged` /
 * `switchReadMode`），改成 async 会拖坏进书首帧。而工程既有 `DbUtil.queryForList` /
 * `querySqlForList` **全部返回 Promise**（`DbUtil.ets:218-251`）。
 * ⇒ 本类**不复用** `DbUtil` 的查询层，改用 SDK 的同步查询：
 *   证据：`@ohos.data.relationalStore.d.ts:4837`
 *   `querySqlSync(sql: string, bindArgs?: Array<ValueType>): ResultSet;`（**@since 12**）
 *   本机 SDK API 26 ⇒ 可用。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 五、落点与列（复用已存在的两列，**不新增列**）
 * ════════════════════════════════════════════════════════════════════════════
 *   RDB `books.localSpine  INTEGER`  —— 正文号；`-1` = 从未记录
 *   RDB `books.localDomPos TEXT`     —— domPos 字符串（**char 就在里面**）
 * ⇒ 这两列是 2026-12-08 加的（提交 `c97d1ed`），格式本身就能装 char，
 *   所以「char 丢失」不是 schema 缺陷，是**写的时候传了 0** —— 修复点在生产端，不在本类。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 六、键的前提：**书名全局唯一**（2026-12-05，P3-6 —— 把隐含前提写成显式声明）
 * ════════════════════════════════════════════════════════════════════════════
 * 本类的键是 `books.bookName`。而数据库的唯一约束是 **`(bookName, author)`**
 * （`MigrationSteps.ets` v3 的 `index_books_bookName_author`）—— 结构上并不禁止
 * 「同名不同作者」的两行。目前"同名不存在"靠的是下面这条链，**改任何一环都要回来看这里**：
 *   ① 本地导入只以文件名作书名、`author` 恒为 `'暂无'`；撞名在导入时就改名
 *      （`FileHandler.uniqueFileName()` / `WifiBookServer`，名单取 `bookNamesByAuthor('暂无')`）；
 *   ② 手工改名把「仅同名」也拦掉（`BookRename.nameConflictMessage()`：
 *      同名同作者、同名不同作者两种都拒）；
 *   ③ 合并 / 解散里的「(2)」改名走同一个 `BookRename.rename()`。
 * ⇒ 一旦出现同名两行：`writeRdb()` 的 `UPDATE … WHERE bookName = ?` 会**同时改两行**，
 *   `readRdb()` 只取第一行 —— 两本书的进度会串。
 * 守卫：`readRdb()` 发现同名多行时打 `POS AMBIGUOUS` 日志（每本书每进程一次），
 *   **不做自动纠正**（那是数据问题，要人来判断该留哪一行）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 七、回退方式
 * ════════════════════════════════════════════════════════════════════════════
 * 本文件是**纯新增**，重构完成前无人引用。回退 = 删掉本文件 + `git revert` 引用的提交。
 * 落盘列与既有 `ReaderPosMemory`/`BookCurrentData_` 并存期间互不影响。
 */

import { relationalStore } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import DbUtil from '../../common/utils/DbUtil';
import { domPosFor, parseDomPos } from './ReaderProgressIo';

const DOMAIN: number = 0x0000;
const TAG: string = 'ProgressStore';

/** RDB 表名（与 `BooksDao.TABLE_NAME` 同值；这里独立声明避免 import DAO 造成循环依赖） */
const TABLE_BOOKS: string = 'books';

/**
 * 立即落盘的最短间隔（ms）。
 *
 * 为什么需要节流：`save()` 会被高频调用（分页档每次 `pageShow`、自绘档每次位置上报）。
 * 每次 `UPDATE` 都是异步 SQL，不节流会让高频翻页时堆积大量写。
 * 1200ms 与既有 `SCROLL_PERSIST_GAP_MS`（`ReaderPage3.ets:410`）**保持同值**，
 * 保证"重构前后落盘频率一致"，不引入可感知的行为变化。
 *
 * ⚠️ 退书 / 切档 / 进后台一律走 `flush()`，**不受此值限制** —— 否则最后一段必丢。
 */
const PERSIST_GAP_MS: number = 1200;

/**
 * 一条进度记录（本类对外暴露的唯一数据结构）。
 *
 * ⚠️ 刻意用 class 而非 interface：ArkTS 不允许把匿名对象字面量当返回类型用
 *   （工程已踩过，见 `ReaderPosMemory.ets:72` 的同类注释）。
 */
export class ProgressRecord {
  /** 正文号（ReaderKit resourceIndex）；`-1` = 无效/从未记录 */
  spine: number = -1;
  /** 章内块节点下标（0 基） */
  node: number = 0;
  /** 块节点内字符偏移 */
  char: number = 0;
  /**
   * 写入时刻（ms）。**唯一用途 = 裁决"内存与磁盘谁新"**。
   * 只在本类内部读写；调用方不应依赖它的绝对值。
   */
  updatedAt: number = 0;

  static of(spine: number, node: number, char: number, updatedAt: number): ProgressRecord {
    const r: ProgressRecord = new ProgressRecord();
    r.spine = spine;
    r.node = node;
    r.char = char;
    r.updatedAt = updatedAt;
    return r;
  }

  /** 是否是一条可用记录（spine 有效） */
  valid(): boolean {
    return this.spine >= 0 && Number.isFinite(this.spine)
      && Number.isFinite(this.node) && this.node >= 0
      && Number.isFinite(this.char) && this.char >= 0;
  }

  toDomPos(): string {
    return domPosFor(Math.max(0, this.node), Math.max(0, this.char));
  }
}

export class ProgressStore {
  /**
   * 进程内缓存：bookName → 最近一次已知位置。
   *
   * 它**取代**了 `ReaderPosMemory`（重构前那个静态类：TTL 5 分钟 + 无条件优先于磁盘，
   * 且 `clear()` 全仓 0 调用 ⇒ 永不失效）。
   * 现在它只是**纯缓存**：不再有"内存优先"这条规则，裁决权全部交给 `updatedAt`。
   */
  private static mem: Map<string, ProgressRecord> = new Map<string, ProgressRecord>();

  /** 上次落盘时刻（按书）：bookName → ms。用于 `PERSIST_GAP_MS` 节流 */
  private static lastWriteAt: Map<string, number> = new Map<string, number>();

  /**
   * Preferences 兼容镜像回调（用户决策 Q1=A：保留 `BookCurrentData_` 写入）。
   *
   * ── 为什么要有它（而不是删掉 Preferences 那份）──────────────────────────────
   * 用户 2026-12-01 拍板：**保留** Preferences 的 `BookCurrentData_<书名>` 写入。
   *   代价是每本几百字节，换来的是「回退到旧版本 App 时进度仍可读」。
   *
   * ── 为什么用"回调注入"而不是让 ProgressStore 直接写 Preferences ──────────────
   * `BookCurrentData_` 存的是**整个 `Books` 对象**（含 `localBookDurChapterPos` 等），
   * 而 `Books` 是页面 `@State`、会被整体替换。ProgressStore 若持有它就会拿到空壳/旧壳
   * （工程文件头已记过这个坑）。⇒ 由页面注入一个闭包，ProgressStore 只回传
   * 「书名 + 这条记录」，页面自己决定怎么把它写进 Preferences。
   *
   * ⚠️ 会话内只在**真正落盘 RDB 成功**时才镜像（见 `writeRdb` 的 then 分支），
   *   两份存储的写入节奏一致。两个刻意的例外（2026-12-05）：
   *   · 退书时的**最后一笔**由阅读页在 `aboutToDisappear` 里同步写镜像 ——
   *     RDB 写是异步的，等它的 `.then` 再镜像会晚于回调注销 ⇒ 那一拍落空；
   *   · 没有阅读页时（书架听书）**不镜像**：它是只写的旧版兼容投影，没有页面就没有
   *     `Books` 快照可写；本版从不读它，所以不产生任何可见差异。
   *   阅读页退出时会用 `dropPrefsMirror()` 注销自己注册的回调
   *   （防页面实例泄漏、防退出后陈旧回写）。
   *
   * ⚠️ 回调只传**书名**：镜像端（阅读页）需要的坐标从它自己的**唯一真理**
   *   `liveSpine/liveNode/liveChar` 投影得到（见 `ReaderPage3.mirrorPrefsProgress`），
   *   这里再传一遍等于给同一事实开第二个来源。
   */
  private static prefsMirror: ((bookName: string) => void) | null = null;

  /** 注入 Preferences 镜像回调（传 null 关闭镜像） */
  static setPrefsMirror(fn: ((bookName: string) => void) | null): void {
    ProgressStore.prefsMirror = fn;
  }

  /**
   * 注销镜像回调 —— **只注销自己注册的那一个**（2026-12-05，P2-5）。
   *
   * 为什么不直接 `setPrefsMirror(null)`：折叠重建时旧页的 `aboutToDisappear` 晚于
   * 新页的 `aboutToAppear`，无条件置 null 会把新页刚注册的镜像一起摘掉。
   *
   * @param fn 当初经 `setPrefsMirror` 注入的那个函数引用（不是同一个 ⇒ 什么都不做）
   */
  static dropPrefsMirror(fn: (bookName: string) => void): void {
    if (ProgressStore.prefsMirror === fn) {
      ProgressStore.prefsMirror = null;
    }
  }

  /**
   * 校验用：当前书的正文总数（由阅读页在 `startPlay` 后注入）。
   *
   * ── 为什么需要它（**防御性，不是功能**）─────────────────────────────────────
   * 本工程已确认 `bookParser.getDefaultHandler` 是**全局单例**，多消费者会互相作废
   * （工程自认注释：`TtsEngine.ets:1624-1627`「releaseBook 会连带作废 TtsEngine 手里的
   *  BookParserHandler」）。若解析器串台，`getSpineList()` 可能给出**另一本书**的章数，
   * 于是落盘一个越界 `spine`，下次进书被送到不存在的页。
   * ⇒ 有了它就能在 `save()` 里拒写越界坐标（打 `POS REJECT` 日志），
   *   把「解析器串台」的污染**挡在进度数据之外**。
   *   `<= 0` 表示"未知"⇒ 不做上界校验（不能因为取不到总数就拒绝一切写入）。
   */
  private static spineTotal: Map<string, number> = new Map<string, number>();

  /**
   * 已打过 `POS AMBIGUOUS` 守卫日志的书名（每本书每进程只打一次，防刷屏）。
   * 见文件头「六、键的前提」。
   */
  private static ambiguousWarned: Set<string> = new Set<string>();

  // ══════════════════════════════════════════════════════════════════════════
  // 一、唯一写口
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 记一次位置。**内存立刻更新**；RDB 按 `PERSIST_GAP_MS` 节流写。
   *
   * 调用点（重构后应当只有这几处）：
   *   · 分页档 `pageShow`
   *   · 自绘档 `applySelfDrawnPos`
   *
   * @param bookName 书名（进度按书名存储，与既有 `BookCurrentData_<书名>` 同口径）
   * @param spine 正文号
   * @param node 块节点号
   * @param char 块内字符偏移
   * @param force true = 无视节流立即落盘（等价于随后调 `flush`）
   * @returns true = 已接受；false = 被拒（坐标非法/越界，**不会污染数据**）
   */
  static save(bookName: string, spine: number, node: number, char: number,
    force: boolean = false): boolean {
    if (bookName === undefined || bookName === null || bookName.length === 0) {
      return false;
    }
    const sp: number = Math.floor(spine);
    const nd: number = Math.floor(node);
    const ch: number = Math.floor(char);
    // ── 坐标合法性（拒写，不夹取）────────────────────────────────────────────
    // 为什么拒写而不是钳到 0：钳到 0 等于"静默退到章首"，用户会看到进度跳回开头，
    // 比"这次不更新、保留上一份正确值"糟糕得多。
    if (!Number.isFinite(sp) || sp < 0
      || !Number.isFinite(nd) || nd < 0
      || !Number.isFinite(ch) || ch < 0) {
      hilog.warn(DOMAIN, TAG, 'POS REJECT(illegal) spine=%{public}d node=%{public}d char=%{public}d book=%{public}s',
        spine, node, char, bookName);
      return false;
    }
    // ── 上界防御（防解析器串台把越界坐标写进来，见 `spineTotal` 注释）──────────
    const total: number = ProgressStore.spineTotal.get(bookName) ?? -1;
    if (total > 0 && sp >= total) {
      hilog.warn(DOMAIN, TAG, 'POS REJECT(out of range) spine=%{public}d total=%{public}d book=%{public}s',
        sp, total, bookName);
      return false;
    }
    const now: number = Date.now();
    ProgressStore.mem.set(bookName, ProgressRecord.of(sp, nd, ch, now));
    // 节流落盘
    const last: number = ProgressStore.lastWriteAt.get(bookName) ?? 0;
    if (force || now - last >= PERSIST_GAP_MS) {
      ProgressStore.writeRdb(bookName, sp, nd, ch);
    }
    return true;
  }

  /**
   * 强制落盘。退书 / 切档 / 进后台必须调它。
   *
   * 与 `save(..., true)` 等价，但语义更明确（"我只要保证落盘，不一定产生新位置"）。
   * 若内存里没有该书的记录 ⇒ 什么都不做（不能凭空造一条）。
   */
  static flush(bookName: string): void {
    if (bookName === undefined || bookName === null || bookName.length === 0) {
      return;
    }
    const rec: ProgressRecord | null = ProgressStore.mem.get(bookName) ?? null;
    if (rec === null || !rec.valid()) {
      return;
    }
    ProgressStore.writeRdb(bookName, rec.spine, rec.node, rec.char);
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 二、唯一读口
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 取"此刻该用哪个位置"：**内存与磁盘比 `updatedAt`，取新者**。
   *
   * 这条规则是重构的核心 —— 它**取代**了重构前的两套硬编码：
   *   · `ReaderPosMemory` 无条件优先（`ReaderPage3.ets:5707-5711`）
   *   · 内存 TTL 过期后才回退磁盘（`ReaderPosMemory.ets:25`）
   * 两套都不判断"谁新"，于是「退出瞬间最后一次上报还没到」时会用旧内存顶掉新磁盘。
   *
   * @returns 有效记录；`null` = 该书从未记录过位置（调用方回退"章首"）
   */
  static load(bookName: string): ProgressRecord | null {
    if (bookName === undefined || bookName === null || bookName.length === 0) {
      return null;
    }
    const memRec: ProgressRecord | null = ProgressStore.mem.get(bookName) ?? null;
    const dbRec: ProgressRecord | null = ProgressStore.readRdb(bookName);
    if (memRec === null) {
      return dbRec;
    }
    if (dbRec === null) {
      return memRec;
    }
    // ★ 谁新用谁（相等时取内存）。
    //
    // ⚠️ 诚实说明（2026-12-01 自查）：**磁盘记录的 `updatedAt` 恒为 0** ——
    //   `books` 表没有"进度写入时刻"这一列，`readRdb()` 只能返回 0。
    //   所以这条比较的**实际效果是"进程内只要有内存记录，就由内存胜出"**。
    //
    //   这样为什么是安全的（不是又一次"内存无条件优先"）：
    //     · `save()` 是本类**唯一写口**，它在每次位置变化时**先写内存**（同步），
    //       再按节流写 RDB（异步）⇒ **进程内内存永远不旧于磁盘**；
    //     · 进程被杀/冷启动后内存为空 ⇒ 直接走 `dbRec`（`memRec === null` 分支）；
    //     · 会让"内存变旧"的路径（删读过记录）走 `clear()`，内存一并失效。
    //   ⇒ 与重构前 `ReaderPosMemory`（TTL 5 分钟 + 无条件优先、且 `clear()` 从不调用）
    //     的本质区别在于：**写口唯一 + 每次变化都同步内存 + 有明确失效点**。
    //
    // 【待验证】若要支持"外部写入方（如将来恢复的跨端同步）写出比内存更新的值"，
    //   需要给 `books` 加一列 `localPosAt` 并在此比较真实时间戳。
    //   当前 `SyncConfig.pendingWebPos()` 恒返回 null（电脑→手机未启用），故尚无此需求。
    return memRec.updatedAt >= dbRec.updatedAt ? memRec : dbRec;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 三、清理
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 清理某书的进度缓存（**不动 RDB**）。
   *
   * 用于「删书记录」：`BooksDao.clearReadRecord` 清 RDB 列之后，缓存也必须同步失效，
   * 否则同一进程内再进这本书仍会读到旧内存值（重构前 `ReaderPosMemory.clear()`
   * 全仓 0 调用，正是这类"清了库没清缓存"的根源）。
   */
  static clear(bookName: string): void {
    if (bookName === undefined || bookName === null || bookName.length === 0) {
      return;
    }
    ProgressStore.mem.delete(bookName);
    ProgressStore.lastWriteAt.delete(bookName);
    ProgressStore.spineTotal.delete(bookName);
    ProgressStore.ambiguousWarned.delete(bookName);
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 四、外部注入
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 注入"本书正文总数"，供 `save()` 做上界防御。
   *
   * 调用点：阅读页 `startPlay` 拿到 `BookHandler` 之后（此时 `getSpineList()` 可用）。
   * 传 `<= 0` 表示未知 ⇒ 关闭上界校验。
   */
  static setSpineTotal(bookName: string, total: number): void {
    if (bookName === undefined || bookName === null || bookName.length === 0) {
      return;
    }
    ProgressStore.spineTotal.set(bookName, Math.floor(total));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 五、RDB 读写（私有；同步 API + 兜异常）
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 同步读一行进度。
   *
   * 依据：`@ohos.data.relationalStore.d.ts:4837`
   *   `querySqlSync(sql: string, bindArgs?: Array<ValueType>): ResultSet;`（@since 12）
   *
   * ⚠️ 三条硬约束：
   *   ① `ResultSet` **必须 close**（否则句柄泄漏）；
   *   ② 任何异常一律吞掉返回 `null` —— 读进度**绝不能**拖垮进书；
   *      库未就绪（冷启动极早期）/ 老库缺列（迁移没跑完）都会走这条路；
   *   ③ `localSpine < 0` 视为"从未记录"，返回 null 让调用方回退章首。
   */
  private static readRdb(bookName: string): ProgressRecord | null {
    const store: relationalStore.RdbStore | undefined = ProgressStore.store();
    if (store === undefined) {
      return null;
    }
    let rs: relationalStore.ResultSet | null = null;
    try {
      // 用参数绑定而不是字符串拼接：书名含单引号时拼接会语法错误（工程既有教训）
      // `LIMIT 2` 而不是 1：多取一行只为发现"同名多行"（见文件头「六、键的前提」）。
      rs = store.querySqlSync(
        `SELECT localSpine, localDomPos FROM ${TABLE_BOOKS} WHERE bookName = ? LIMIT 2`,
        [bookName]);
      if (!rs.goToFirstRow()) {
        return null;
      }
      const iSpine: number = rs.getColumnIndex('localSpine');
      const iPos: number = rs.getColumnIndex('localDomPos');
      if (iSpine < 0) {
        return null;   // 老库缺列（v4 迁移未跑）⇒ 当作没有记录
      }
      const sp: number = rs.getLong(iSpine);
      if (!Number.isFinite(sp) || sp < 0) {
        return null;   // -1 = 从未记录
      }
      const dp: string = iPos >= 0 ? (rs.getString(iPos) ?? '') : '';
      // 同名守卫（文件头「六、键的前提」）：库里竟有第二行同名 ⇒ 进度会串，只报不纠。
      if (rs.goToNextRow() && !ProgressStore.ambiguousWarned.has(bookName)) {
        ProgressStore.ambiguousWarned.add(bookName);
        hilog.warn(DOMAIN, TAG,
          'POS AMBIGUOUS: 2+ rows share bookName=%{public}s, progress will cross-contaminate',
          bookName);
      }
      const parsed: number[] = parseDomPos(dp);
      // 磁盘记录的 updatedAt 无从得知（表里没有该列）⇒ 用一个"足够旧"的值。
      // 效果：只要本次会话内存里有值，就一定优先于磁盘 —— 与重构前行为一致的部分；
      // 差别在于"内存值是否可信"由 `save()` 的坐标校验保证，不再靠"无条件优先"。
      return ProgressRecord.of(sp, parsed[0], parsed[1], 0);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'readRdb failed book=%{public}s: %{public}s',
        bookName, e instanceof Error ? e.message : String(e));
      return null;
    } finally {
      if (rs !== null) {
        try {
          rs.close();
        } catch (e) {
          // 已关闭则忽略
        }
      }
    }
  }

  /**
   * 异步写一行进度（**不 await**：调用方是同步上下文，不能等）。
   *
   * 为什么用异步 `executeSql` 而不是同步 API：
   *   落盘是"写完就不管"的操作，不需要返回值；用异步可以避免阻塞主线程。
   *   而**读**必须同步（见 `load()` 的技术依据），两者诉求不同。
   *
   * ⚠️ 写失败只记日志、绝不抛：进度落盘失败不得影响阅读（与既有 `ReaderPorts.saveProgress` 同口径）。
   */
  private static writeRdb(bookName: string, spine: number, node: number, char: number): void {
    const store: relationalStore.RdbStore | undefined = ProgressStore.store();
    if (store === undefined) {
      return;
    }
    ProgressStore.lastWriteAt.set(bookName, Date.now());
    const dp: string = domPosFor(node, char);
    // 走 executeSql 的参数绑定版本，避免书名/domPos 里的引号破坏 SQL
    store.executeSql(
      `UPDATE ${TABLE_BOOKS} SET localSpine = ?, localDomPos = ? WHERE bookName = ?`,
      [spine, dp, bookName])
      .then((): void => {
        hilog.info(DOMAIN, TAG, 'persisted spine=%{public}d domPos=%{public}s book=%{public}s',
          spine, dp, bookName);
        // 用户决策 Q1=A：RDB 落盘成功后，镜像一份到 Preferences（供旧版本回退读）
        const mirror = ProgressStore.prefsMirror;
        if (mirror !== null) {
          try {
            mirror(bookName);
          } catch (e) {
            hilog.warn(DOMAIN, TAG, 'prefsMirror failed book=%{public}s: %{public}s',
              bookName, e instanceof Error ? e.message : String(e));
          }
        }
      })
      .catch((e: Error): void => {
        hilog.warn(DOMAIN, TAG, 'writeRdb failed book=%{public}s: %{public}s', bookName, e.message);
      });
  }

  /**
   * 取 RDB 句柄。
   *
   * 直接用 `DbUtil` 的默认导出单例：`DbUtil` 并不 import 本文件
   * （它只依赖 `CommonConstants` / `Logger` / `ColumnInfo`），**不存在循环依赖**。
   * 冷启动极早期 `rdbStore` 还是 `undefined` ⇒ 读返回 null、写直接跳过，
   * 由后续 `save()` 补上，不需要额外处理。
   */
  private static store(): relationalStore.RdbStore | undefined {
    return DbUtil.rdbStore;
  }
}

export default ProgressStore;
