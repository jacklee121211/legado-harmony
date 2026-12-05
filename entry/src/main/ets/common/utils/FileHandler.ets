import { BookNaming } from '../books/BookNaming'
import { BooksMutation } from '../books/BooksMutation'
import { BusinessError } from '@ohos.base';
import fs, { Options } from '@ohos.file.fs';
import { common, Context } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { chaptersItem } from 'ets/componets/dataList/ReaderChaptersItem';
import { showMessage } from '../../componets/common/promptShow';
import { picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { buffer } from '@kit.ArkTS'
import { Books } from '../../database/entities/Books';
import booksUtil from './booksUtils';
import booksDao from '../../database/dao/BooksDao';
import { AppUtil, PreferencesUtil } from '@pura/harmony-utils';
import bookCover from './BookCover';
import { BookSourceResolver } from '../format/BookSourceResolver';

/**
 * ── T13/D-17b：把**模块顶层**的 `getContext()` + `context.filesDir` 改为惰性求值 ──────────
 * 原来这里是模块顶层两行：
 *   `let context = getContext(this) as common.UIAbilityContext;`
 *   `let filePath = context.filesDir;`
 * 它们在**模块首次被 import 时**求值。SDK `…\ets\component\common.d.ts:1346-1366`（全局 `getContext`）原文：
 *   「The default context is the context obtained by **tracing the call chain** of the API.
 *     **If this API is used in an asynchronous callback or not initially called on the current page,
 *     the context of the instance may fail to be traced. In this case, `undefined` is returned.**」
 * ⇒ 若回溯失败，`context.filesDir` 会在**模块求值期**抛 `TypeError` = **应用启动崩溃**
 *   （而不是某个功能不可用）。
 *
 * 现在改为"**调用时才取**"：`CopyFile` / `documentPickerFile` 都发生在应用起来之后，
 * 那时 `AppUtil.init(this.context)`（`EntryAbility.ets:43`）已把 Context 存好，
 * `AppUtil.getContext()`（`…/harmony-utils/src/main/ets/utils/AppUtil.ets:57-63`）是**确定性**取值。
 *
 * **默认 `false` = 旧取值语义**（`getContext()`，只是从"模块加载"推迟到"首次调用"）；
 * 回退 = 把下面这一行改回 `false`。
 * 无论开关如何，**"模块顶层求值"这个结构性风险都已消除**（本项主要目的）。
 * 说明：`context` / `filePath` 都是**模块私有**（无 `export`），故本次改动的影响面仅限本文件。
 */
const USE_APPUTIL_CONTEXT: boolean = false;

function appCtx(): common.Context {
  if (USE_APPUTIL_CONTEXT) {
    // onCreate 已 init ⇒ 确定性；其内部仍有 getContext() 兜底
    return AppUtil.getContext();
  }
  return getContext() as common.Context;
}

let options: Options = {
  encoding: 'utf-8'
};

/**
 * **给导入文件算一个唯一的目标文件名**（2026-12-02 封面错位修复 · 缺陷 A/B 的核心）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 修的是什么病
 * ══════════════════════════════════════════════════════════════════════════
 * 旧实现 `const dstPath = filesDir + '/' + file.name;` **直接用原文件名**，
 * 而同名的 `BookNaming.nextFreeName()` 去重发生在**拷贝和取封面之后**。
 * 后果（两本同名的书，例如重复导入同一本 / 同系列的相同文件名）：
 *   ① `fs.copyFile` 把**上一本的书文件覆盖**掉（第一本内容变成第二本 —— 比封面错位严重）；
 *   ② 封面文件按书名命名，也被覆盖 ⇒ 两本显示同一张封面（用户看到的"封面错位"）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 为什么后缀加在**扩展名之前**
 * ══════════════════════════════════════════════════════════════════════════
 * `BookNaming.nextFreeName()` 是给"书名"用的，加在末尾会得到 `神墓.epub (2)`
 * ⇒ 扩展名不再是 `.epub`，`BookSourceResolver.extOf()` / `COVER_BOOK_EXT` 全部认不出，
 * 书籍会退化成"格式异常"路径。所以这里把 stem 与 ext 拆开，产出 `神墓 (2).epub`。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 唯一性判据 = **DB 书名 ∪ 磁盘已存在文件**
 * ══════════════════════════════════════════════════════════════════════════
 * 只看 DB 不够：用户可能删过书（DB 行没了但文件残留），也可能反过来。
 * 两者都查才能保证"既不撞库里的书、也不覆盖磁盘上的文件"。
 *
 * 用尽 99 个后缀时**不再退回原名**（`BookNaming` 对"书名"是宁可重名也不造怪名，
 * 但这里重名 = 覆盖 = 数据丢失）⇒ 改用时间戳兜底，保证**永不覆盖**。
 *
 * @param dir 目标目录（沙箱 filesDir）
 * @param base 原始文件名（含扩展名，如 `神墓.epub`）
 * @param takenNames DB 里已占用的书名（与文件名同口径：`books.bookName` 就是文件名）
 * @returns 唯一文件名（含原扩展名）
 */
function uniqueFileName(dir: string, base: string, takenNames: string[]): string {
  const name: string = (base ?? '').trim()
  if (name === '') {
    return 'book_' + Date.now()
  }
  const dot: number = name.lastIndexOf('.')
  const hasExt: boolean = dot > 0
  const stem: string = hasExt ? name.substring(0, dot) : name
  const ext: string = hasExt ? name.substring(dot) : ''
  // 候选判定：既不在 DB 名单里，也不在磁盘上
  const free = (cand: string): boolean => {
    if (BookNaming.isTaken(cand, takenNames)) {
      return false
    }
    let exists: boolean = false
    try {
      exists = fs.accessSync(dir + '/' + cand)
    } catch (e) {
      exists = false   // access 失败按"不存在"处理，交给后续 copyFile 报错
    }
    return !exists
  }
  if (free(name)) {
    return name
  }
  for (let n = 2; n <= BookNaming.MAX_SUFFIX; n++) {
    const cand: string = stem + ' (' + n + ')' + ext
    if (free(cand)) {
      return cand
    }
  }
  // 后缀用尽：时间戳兜底（**绝不覆盖**，这是与 BookNaming 的刻意差异，理由见上）
  return stem + ' (' + Date.now() + ')' + ext
}

export class FileHandler {
  /**
   * 拷贝单本书进沙箱并写入书架数据库。
   *
   * ⚠️ 2026-09-24 导入竞态修复：旧实现是"先写库、拷贝不等待、逐个弹 toast"，
   * 调用方（IndexShelf.pickLocalBooks）只能靠固定 500ms 定时器盲刷 UI ⇒ 批量导入时
   * 刷新查询落在写库完成之前，书架只出现一部分。现在：
   *   ① 先 `await` 拷贝、拷贝**成功后**再写库（失败不留脏书目）；
   *   ② `booksUtil.addBooks` 内部也改为 `await BooksDao.insert`；
   *   ③ resolve 即代表"该书已完整入库"，调用方 await 全部完成后再刷 UI，不再猜时间。
   *
   * @returns true = 已入库；false = 拷贝或写库失败（未入库）
   */
  /**
   * 正在进行的导入数（2026-12-05）。沙箱死文件清理（`SandboxSweeper`）据此停手：
   * 导入进行中时刚拷进沙箱的书文件还没入库，不能被当成死文件。
   */
  static importing: number = 0;

  /**
   * **全工程唯一的导入互斥锁**（2026-12-05，用户决策）。
   *
   * 为什么需要：导入有多个入口（书架文件选择器、分享接收页、应用接续、种子书），此前各自串行、
   * 彼此之间却不互斥。两个入口同时导入**同名文件**时，`uniqueFileName()` 会各自算出同一个名字
   * （都看到「磁盘上还没有」），后写的盖掉先写的；DOCX 取封面的临时目录按「大小_修改时间」命名，
   * 两本大小与时间都相同的 DOCX 并发时也会共用同一个目录。
   * ⇒ 所有入口最终都走 `copyFileInner()`，在这里排一次队，就等于给全部导入入口加了同一把锁。
   * 实现：Promise 链（前一个无论成败都放行下一个），不依赖任何平台 API。
   */
  private static importQueue: Promise<void> = Promise.resolve();

  /** 排在当前导入链的末尾执行；前一个失败不影响后续 */
  private static runExclusive<T>(job: () => Promise<T>): Promise<T> {
    const run: Promise<T> = FileHandler.importQueue.then(job, job);
    FileHandler.importQueue = run.then((): void => {
    }, (): void => {
    });
    return run;
  }

  static async CopyFile(srcUrl: string, currentIndex: number): Promise<boolean> {
    return await FileHandler.runExclusive((): Promise<boolean> =>
      FileHandler.copyFileInner(srcUrl, currentIndex, null));
  }

  /**
   * 带回执的导入（2026-12-05，导入进度弹窗与「取消 = 清掉本次导入」用）。
   *
   * 每成功入库一本就回调一次，把**带 id 的那本书**交回调用方（`BooksDao.insert` 会把新 rowid
   * 回填到对象上），调用方据此回滚。行为与 `CopyFile` 逐字一致，只多了一次回调。
   */
  static async CopyFileTracked(srcUrl: string, currentIndex: number,
    onImported: (book: Books) => void): Promise<boolean> {
    return await FileHandler.runExclusive((): Promise<boolean> =>
      FileHandler.copyFileInner(srcUrl, currentIndex, onImported));
  }

  private static async copyFileInner(srcUrl: string, currentIndex: number,
    onImported: ((book: Books) => void) | null): Promise<boolean> {
    let file: fs.File | null = null;
    FileHandler.importing++;
    try {
      file = fs.openSync(srcUrl, fs.OpenMode.READ_WRITE);
      const dir: string = appCtx().filesDir
      // ★ 2026-12-02 封面错位修复（缺陷 A/B）：**先把目标文件名确定成唯一的，再拷贝**。
      //   旧实现直接 `dir + '/' + file.name`，而同名去重发生在拷贝之后 ⇒
      //   同名书会**覆盖上一本的书文件**，封面也因同名而互相覆盖。
      //   详见 `uniqueFileName()` 的头注释（含为什么后缀加在扩展名之前）。
      //   ⚠️ 必须先查 DB 名单：`book.bookName` 与文件名同口径，`uniqueFileName` 会绕开它们。
      const takenNames: string[] = await booksDao.bookNamesByAuthor('暂无')
      const uniqueName: string = uniqueFileName(dir, file.name, takenNames)
      const dstPath = dir + '/' + uniqueName; // uniqueName 例：`神墓 (2).epub`
      // ⚠️ 自拷贝防护（2026-10-19）：外部入口（分享/用其他应用打开）可能把**已经在沙箱里**的
      //    文件再次送进来（例如从"最近文件"里重开）。此时 src==dst，
      //    `fs.copyFile(fd, dstPath)` 会先截断目标再读源 ⇒ 文件被清零（书直接损坏）。
      //    这里按路径相等直接跳过拷贝（文件已经就位）。
      if (file.path === dstPath) {
        hilog.info(0x0000, 'testTag', 'CopyFile: src==dst, skip copy %{public}s', dstPath);
      } else {
        await fs.copyFile(file.fd, dstPath, 0);
      }
      // ── 书籍**自带封面**（2026-10-13，方案 C）──────────────────────────────
      // epub/mobi/azw/azw3 自己读文件取书封并落成沙箱文件（2026-12-05 起不再经过 ReaderKit，
      // 见 BookCover.ets 文件头）；txt 没有封面 ⇒ 内部直接跳过。
      // ⚠️ 必须放在**插入之前**：这样只需一次 insert 就带齐字段，不会出现
      //    "先入库、再异步补封面"导致的二次写库与刷新竞态。
      // ⚠️ 提取失败/超时必须静默（`BookCover` 内部吞异常并返回 ''）——
      //    它只是"这本书没有自带封面"，绝不能把导入本身判成失败。
      // ★ 2026-12-02：第二个实参从 `file.name` 改成 `uniqueName`。
      //   封面文件按这个 stem 命名（`BookCover.sanitizeStem`），
      //   传原名会让同名书共用同一个封面文件 ⇒ 互相覆盖（缺陷 B）。
      const builtinCover: string = await bookCover.extractBuiltinCover(dstPath, uniqueName)
      // ── 新格式（2026-10-19）：PDF / DOCX 的封面 ─────────────────────────────
      // `BookCover` 只认 epub/mobi/azw/azw3（其 `COVER_BOOK_EXT`），
      // 所以 PDF/DOCX 在这里补一手：
      //   · PDF   → pdfService 渲染第 0 页（实测 ~60ms，见 PdfImporter.renderCover）
      //   · DOCX  → 解压取 docProps/thumbnail.jpeg，退而取 word/media 首图
      // 失败一律返回 ''（默认封面），绝不阻塞导入。
      let coverPath: string = builtinCover
      if (coverPath === '') {
        // ★ 2026-12-02：同样传 `uniqueName`（PDF/DOCX 的封面也按它命名，见缺陷 B）
        coverPath = await BookSourceResolver.ensureBuiltinCover(
          appCtx() as common.UIAbilityContext, dstPath, uniqueName)
      }
      const book: Books = {
        // ★ 2026-12-02 封面错位修复：书名直接用**唯一的文件名**。
        //   旧实现写 `file.name`，再在下面用 `BookNaming.nextFreeName` 改名 ——
        //   但那时文件已经按旧名拷好、封面也按旧名存好了 ⇒ 改名只改了 DB，
        //   文件与封面仍然是"共享/被覆盖"的那一份（这才是封面错位的真因）。
        //   现在 `uniqueName` 同时满足"不撞 DB 书名 + 不覆盖磁盘文件"，一步到位。
        bookName: uniqueName,
        bookUrl: dstPath,
        author: '暂无',
        bookGroup: 3,  // v3.21：导入默认「未分组」组（3）——用户心智：未归组即未分组（原 4=本地）
        latestChapterTime: 0,
        totalChapterNum: 0,
        durChapterIndex: 0,
        durChapterPos: 0,
        durChapterTime: 0,
        canUpdate: false,
        sort: 0,
        originOrder: 0,
        syncTime: 0,
        bookType: currentIndex,
        isTop: false,
        isJoin: true,
        isLocalBook: true
      }
      if (coverPath !== '') {
        book.builtinCoverUrl = coverPath
      }
      // ── 文件大小（2026-10-19 新增，排序面板「文件大小」用）────────────────────
      // 在**拷贝完成之后** stat 目标文件（dstPath），而不是 stat 源文件：
      // 源可能是跨设备 URI，且目标大小才是我们真正占用的大小。
      // 失败一律写 0（`buildOrderByClause` 的 case 4 会把 0 压到最后，不会污染排序）。
      try {
        book.fileSize = fs.statSync(dstPath).size;
      } catch (e) {
        book.fileSize = 0;
        hilog.warn(0x0000, 'testTag', 'CopyFile: stat %{public}s failed, fileSize=0', dstPath);
      }
      // 2026-11-04（决策 4 / 批 R-2）：同名同作者即冲突，按分组样板改名（书名 (2)、(3)…）。
      // ★ 2026-12-02：**这一步已上移**到拷贝之前（`uniqueFileName()`）——
      //   放在这里太晚：文件与封面都已按原名落地，改名只会让 DB 名字与磁盘文件脱钩，
      //   而同名文件/封面仍然互相覆盖。这里只做一次断言式日志，不再改名。
      //   （保留 `BookNaming` 的引用是因为 `uniqueFileName()` 用了它的 `isTaken`/`MAX_SUFFIX`，
      //     语义与分组改名保持一致：后缀格式同为 `原名 (n)`、上限同为 99。）
      hilog.info(0x0000, 'testTag', 'CopyFile: import as %{public}s (src=%{public}s)',
        uniqueName, file.name)
      await BooksMutation.add(book)
      // 回执：此时 `book.id` 已由 BooksDao.insert 回填（T5-1），调用方可据此回滚
      if (onImported !== null) {
        onImported(book);
      }
      return true
    } catch (err) {
      const e = err as BusinessError;
      showMessage('导入失败：' + (e && e.message ? e.message : String(err)))
      console.error("copy file failed with error message: " + (e && e.message ? e.message : String(err))
        + ", error code: " + (e && e.code ? e.code : ''));
      return false
    } finally {
      FileHandler.importing--;
      // ⚠️ 源句柄必须在拷贝**结束后**关闭。
      //    SDK `@ohos.file.fs.d.ts`：`openSync(path, mode?): File` / `closeSync(file: number | File): void`
      //    —— openSync 返回的 File 占用一个 fd。旧实现全程无 closeSync ⇒ 每次导入书籍泄漏 1 个 fd。
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (e) {
          // 已关闭则忽略
        }
      }
    }
  }

  /**
   * 新用户种子书（2026-09-27 定稿）：把 rawfile 里的《默认协议》以**"用户导入"同款流程**
   * 拷进沙箱并入库书架 —— 调用点在 `BookContent.aboutToAppear`（书架组件加载最前，
   * await 串行 ⇒ 必然先于书架查询，新用户首启即见）。
   * · 幂等：Preferences 标志 + 静态 Promise 去重（并发调用复用同一次执行）；
   * · 老用户不受影响；用户删书后不会复活（标志已置位）；
   * · 失败不打标志 ⇒ 下次启动自动重试；**每一步都留日志**（教训：上一版全静默，
   *   accessSync 抛异常吞掉后无从排查）。
   */
  private static seedPromise: Promise<void> | null = null;

  static seedDefaultBook(): Promise<void> {
    if (FileHandler.seedPromise === null) {
      FileHandler.seedPromise = FileHandler.doSeed();
    }
    return FileHandler.seedPromise;
  }

  private static async doSeed(): Promise<void> {
    try {
      if (PreferencesUtil.getSync('defaultBookSeededV3', false) === true) {
        console.info('seedDefaultBook: already seeded, skip');
        return;
      }
      // ⚠️ 上下文必须走 AppUtil（EntryAbility.onCreate 已 init ⇒ 确定性）。
      //   `getContext()` 在模块级函数的异步链里链路回溯不可靠（FileHandler 文件头注释），
      //   上一版正是它拿到 undefined 导致种子静默失败（真机日志 09-27 08:31 新装无书）。
      const ctx = AppUtil.getContext() as common.UIAbilityContext;
      const dstPath = ctx.filesDir + '/默认协议.txt';
      // 语义定案（2026-11-09 真机探针）：accessSync 对不存在的路径**返回 false、不抛异常**
      //   （SDK `@ohos.file.fs.d.ts:131` 签名 `: boolean`；hilog [AccessProbe] 实证）。
      //   ⚠️ 历史教训修正：09-27 的"种子静默失败"根因是旧代码在异步链里拿到 undefined
      //   的上下文（见 :184 注释），不是 accessSync 抛异常——旧注释口徘认定有误，已按
      //   真机探针更正；try/catch 保留为无害双保险。
      let dstExists: boolean = false;
      try {
        dstExists = fs.accessSync(dstPath);
      } catch (e) {
        dstExists = false;
      }
      if (!dstExists) {
        const v: Uint8Array = ctx.resourceManager.getRawFileContentSync('default_agreement.txt');
        console.info('seedDefaultBook: rawfile bytes=' + v.byteLength);
        if (v.byteLength === 0) {
          console.error('seedDefaultBook: rawfile empty, abort (will retry next launch)');
          return;
        }
        const f = fs.openSync(dstPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(f.fd, v.buffer as ArrayBuffer);
        } finally {
          fs.closeSync(f);
        }
        console.info('seedDefaultBook: copied to ' + dstPath);
      }
      // 插入 + **验证落库**（2026-09-27 教训：首启窗口里建表/加列迁移与插入并发，
      //   日志 09-27 17:23 实证插入失败 14800021 但被 DAO 吞错、标志被误置 ⇒ 死循环）。
      // isExistBooks 的守卫要求 bookUrl 与 bookName **都非空**（缺一返回空数组）。
      for (let attempt = 1; attempt <= 3; attempt++) {
        const existed: Books[] = await booksDao.isExistBooks(dstPath, '默认协议.txt');
        if (existed.length > 0) {
          const row = existed[0];
          if (row.bookType !== 0) {
            row.bookType = 0;
            // 2026-11-03（Ⅳ-1）：边界 lane 不直写事实 —— 走书籍适配器（它现在会 await 到提交完）
            await booksUtil.partialUpdate(row);
            console.info('seedDefaultBook: legacy row fixed, bookType -> 0');
          }
          PreferencesUtil.putSync('defaultBookSeededV3', true);
          console.info('seedDefaultBook: book verified in db, done');
          return;
        }
        const book: Books = {
          bookName: '默认协议.txt',
          bookUrl: dstPath,
          author: '暂无',
          bookGroup: 3,  // v3.21：导入默认「未分组」组（3）——用户心智：未归组即未分组（原 4=本地）
          latestChapterTime: 0,
          totalChapterNum: 0,
          durChapterIndex: 0,
          durChapterPos: 0,
          durChapterTime: 0,
          canUpdate: false,
          sort: 0,
          originOrder: 0,
          syncTime: 0,
          // ⚠️ bookType = 书架页签（0=小说 1=漫画 2=有声书）。新用户默认停在**小说**页签，
          //   BookContent 按 `bookType = 当前页签` 查询 ⇒ 种子书必须落 0，否则永远不显示。
          bookType: 0,
          isTop: false,
          isJoin: true,
          isLocalBook: true
        };
        await BooksMutation.add(book);
        const check: Books[] = await booksDao.isExistBooks(dstPath, '默认协议.txt');
        if (check.length > 0) {
          PreferencesUtil.putSync('defaultBookSeededV3', true);
          console.info('seedDefaultBook: verified inserted, done');
          return;
        }
        console.error('seedDefaultBook: insert not landed (attempt ' + attempt + '/3), wait 1.5s and retry');
        await new Promise<void>((resolve: () => void) => setTimeout(resolve, 1500));
      }
      console.error('seedDefaultBook: all attempts failed, flag NOT set ⇒ next launch retries');
    } catch (e) {
      // 失败不打标志 ⇒ 下次启动重试；但必须留下原因（上一版全静默无法排查）
      const msg = e instanceof Error ? e.message : String(e);
      console.error('seedDefaultBook failed: ' + msg);
    }
  }

  //动态获取文件大小
  static async ReadJSONFile(srcUrl: string) {
    let file: fs.File | null = null;
    try {
      file = fs.openSync(srcUrl, fs.OpenMode.READ_WRITE);
      let stat = fs.statSync(file.path)
      let arrayBuffer = new ArrayBuffer(stat.size);
      let readLen: number = await fs.read(file.fd, arrayBuffer)
      let JSONString = buffer.from(arrayBuffer, 0, readLen).toString();
      return JSONString
    } catch (e) {
      console.error(`读取失败：${e}`);
      return ''
    } finally {
      // ⚠️ 句柄必须关闭（旧实现只 open 不 close ⇒ 每次调用泄漏 1 个 fd）
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (e) {
          // 已关闭则忽略
        }
      }
    }
  }

  static async readFile(readFileUrl: string) {
    let chapterNumber = 0
    const chapters: chaptersItem[] = [];
    console.info('readFileUrl:' + readFileUrl)
    //const regex = /===第(.*?)章 (.*?)===/g;
    const regex =
      /^[=|<]{0,4}((?:序章|楔子|番外|第\s{0,4})([\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\s{0,4})(?:章|回(?!合)|话(?!说)|节(?!课)|卷|篇(?!张)))(.{0,30})/g;
    await fs.readLines(readFileUrl, options).then((readerIterator: fs.ReaderIterator) => {
      for (let it = readerIterator.next();!it.done; it = readerIterator.next()) {
        const match = regex.exec(it.value);
        if (match) {
          const chapterTitleNumber = match[1]; // 书源内部章节
          const chapterTitle = match[3];
          chapterNumber++
          chapters.push(new chaptersItem(chapterNumber, chapterTitle, chapterTitleNumber, ''))
        } else {
          if (chapters.length > 0) {
            chapters[chapters.length - 1].content += it.value
          }
        }
      }
    }).catch((err: BusinessError) => {
      console.error("readLines failed with error message: " + err.message + ", error code: " + err.code);
    });
    // 移除chapters中content内容字符不超过5个字符的删除
    for (let i = 0; i < chapters.length; i++) {
      if (chapters[i].content.length < 5) {
        chapters.splice(i, 1)
        i--
      }
    }
    return chapters
  }

  static async documentPickerFile(maxSelectNumber: number | undefined = undefined, fileSuffixFilters: Array<string>) {
    // 尝试写一个通用的picker
    try {
      const documentSelectOptions = new picker.DocumentSelectOptions();
      // 选择文档的最大数目（可选）
      documentSelectOptions.maxSelectNumber = maxSelectNumber;
      // 选择文件的后缀类型，若选择项存在多个后缀名，则每一个后缀名之间用英文逗号进行分隔（可选），后缀类型名不能超过100
      documentSelectOptions.fileSuffixFilters = fileSuffixFilters;
      let documentViewPicker = new picker.DocumentViewPicker(appCtx());
      const documentSelectResult: Array<string> = await documentViewPicker.select(documentSelectOptions)
      return documentSelectResult
    } catch (err) {
      console.error(`读取失败：${err}`);
      return Promise.reject(err)
    }
  }

  static async pickerFile(context: Context) {
    try {
      const documentSelectOptions = new picker.DocumentSelectOptions();
      // 选择文档的最大数目（可选）
      documentSelectOptions.maxSelectNumber = 1;
      // 选择文件的后缀类型，若选择项存在多个后缀名，则每一个后缀名之间用英文逗号进行分隔（可选），后缀类型名不能超过100
      documentSelectOptions.fileSuffixFilters = ['.json'];
      let documentViewPicker = new picker.DocumentViewPicker(context);
      const documentSelectResult: Array<string> = await documentViewPicker.select(documentSelectOptions)
      const pathUrl = documentSelectResult[0];
      console.info('文件目录：' + pathUrl);
      let file = fs.openSync(pathUrl, fs.OpenMode.READ_WRITE);
      let buf: ArrayBuffer = new ArrayBuffer(0);
      try {
        // 按文件真实大小分配：旧实现无条件 `new ArrayBuffer(40960000)`（≈39MB 峰值）
        buf = new ArrayBuffer(fs.statSync(file.path).size);
        fs.readSync(file.fd, buf);
      } finally {
        // ⚠️ 异常路径也必须关闭句柄：旧实现只在正常路径 closeSync，抛错即泄漏
        try {
          fs.closeSync(file);
        } catch (e) {
          // 已关闭则忽略
        }
      }
      let uint8View = new Uint8Array(buf);
      // 设置编码格式为“utf-8”
      let textDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      // 解码输后获取对应文本
      let readString = textDecoder.decodeWithStream(uint8View, { stream: false });
      console.log('读取的数据内容：' + readString);
      return JSON.parse(readString)
    } catch (err) {
      console.error(`读取失败：${err}`);
      return Promise.reject(err)
    }
  }

  static async readJsonFile<T>(pathUrl: string): Promise<T | undefined> {
    console.info('TagInfo', '文件路径：' + pathUrl);
    try {
      const readString = await fs.readText(pathUrl);
      console.info('TagInfo', '读取的数据内容：' + readString);
      const data: T = JSON.parse(readString)
      return data
    } catch (err) {
      console.error('TagInfo', `未读取到：${err}`);
      return undefined
    }
  }

  static writeJsonFile(pathUrl: string, context: ArrayBuffer | string) {
    console.info('TagInfo', '文件地址：' + pathUrl);
    try {
      // 创建文件，并且写入内容，若是存在则重写内容
      let res = fs.accessSync(pathUrl);
      let file: fs.File
      if (res) {
        file = fs.openSync(pathUrl, fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      } else {
        file = fs.openSync(pathUrl, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      }
      fs.writeSync(file.fd, context)
      fs.close(file);
      return '写入成功'
    } catch (e) {
      console.error('TagInfo', '写入失败' + JSON.stringify(e))
      return '写入失败' + JSON.stringify(e)
    }
  }

  static deleteJsonFile(pathUrl: string) {
    try {
      fs.unlinkSync(pathUrl);
      return '删除成功'
    } catch (e) {
      console.error('TagError', '删除失败' + JSON.stringify(e))
      return '删除失败'
    }
  }
}