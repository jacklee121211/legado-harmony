/**
 * 书架听书启动器（2026-10-09 第二版）。
 *
 * ── 它解决什么 ─────────────────────────────────────────────────────────────
 * 用户要求（原话）：「点击圆形播放不应该进入阅读页，只是此时如果进入阅读页
 *   直接就是沉浸听读模式而已，而且进度都是同步的，这才是天然同步」。
 * ⇒ 点圆形 = **留在书架原地起播**，不 push 任何页面。
 *   「进阅读页自动进入沉浸听读」由 `ReaderPage3.registerTtsCallbacks()` 末尾的
 *   状态回拉负责（真机日志已证：`tts state restored on enter: state=playing spine=174`）。
 *
 * ── ⚠️ 这个文件为什么能成立（真机日志换来的前提）──────────────────────────
 * `getSpineItemContent` 报 **1017010002（bookParser 的 Invalid request）**
 * 只有两种成因：索引越界，或 **handler 已失效**。
 * 真机日志（10-09 01:50:39~01:50:55）里索引 175…764 连续失败 666 次，
 * 而 ReaderKit 自己停在 174 ⇒ 是后者，元凶是 `ReaderPage3.aboutToDisappear()` 的
 * `releaseBook()`。**同期已修**：听书进行中不再 releaseBook。
 * ⇒ 没有那个修复，本启动器起的播会在返回书架后立刻断流。
 *
 * ── 位置锚点（"进度天然同步"）────────────────────────────────────────────
 * 起点与阅读页是**同一条落点链**（2026-12-01 步骤 8 起；2026-12-05 对齐口径）：
 *   ① `ProgressStore.load(书名)` —— RDB `localSpine/localDomPos` + 内存，取新者；
 *   ② 取不到时用 `getLastReadBook()` 那一行上的同两列（同一份数据的静态投影）；
 *   ③ 都没有（从没记录过）⇒ 按 `durChapterIndex` 换算到**章首**（`spineForCatalog`）。
 * domPos 的解析只有一份实现：`common/reader/ReaderProgressIo.ets` 的 `parseDomPos`
 * （与 `domPosFor` 互逆）；本文件不再自己写正则。
 * 暂停后继续走 `TtsEngine.resume()`（原地续播），不会再从章首重来。
 */
import { common } from '@kit.AbilityKit';
import { bookParser } from '@kit.ReaderKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import BooksDao from '../database/dao/BooksDao';
import { Books } from '../database/entities/Books';
import { TtsEngine } from './TtsEngine';
import { TtsPrefs, loadTtsPrefs } from './TtsPrefs';
import { ListenSession } from './ListenSession';
import { ProgressStore, ProgressRecord } from '../common/reader/ProgressStore';
// 2026-12-05（P3-7）：domPos 解析改用全工程唯一的那一份实现
import { parseDomPos } from '../common/reader/ReaderProgressIo';
// 新格式（PDF/DOCX）：听书必须读**转换后的 epub**，不能读原始 .pdf/.docx
import { BookSourceResolver } from '../common/format/BookSourceResolver';
import { showMessage } from '../componets/common/promptShow';
import { isPdfPath } from '../common/format/FormatFlags';

const DOMAIN: number = 0x0000;
const TAG: string = 'listen';

export class ListenLauncher {
  /**
   * 书架圆形按钮点「播放」时调用。
   * 无阅读历史 ⇒ 静默（用户约定"新用户点了没反应"），只把 dock 收回圆形。
   */
  static startLastRead(context: common.UIAbilityContext): void {
    BooksDao.getLastReadBook().then((book: Books | null) => {
      if (book === null) {
        hilog.info(DOMAIN, TAG, 'no last read book, ignore tap');
        // 置回折叠态：`Index` 对 `listenExpanded` 挂了 @Watch，会据此把 HDS 也钉回圆形
        ListenSession.setExpanded(false);
        return;
      }
      ListenLauncher.startBook(context, book);
    }).catch((e: Error) => {
      hilog.error(DOMAIN, TAG, 'getLastReadBook err %{public}s', e.message);
      ListenSession.setExpanded(false);
    });
  }

  /** 用一本书直接起播（书架侧无页面 ⇒ 回调一律 headless） */
  static startBook(context: common.UIAbilityContext, book: Books): void {
    // ── 新格式（PDF/DOCX）路径解析（2026-10-19）────────────────────────────────
    // 与阅读页**同一入口** `BookSourceResolver`：只有一边走会出现
    // "ReaderKit 按 epub 排版、TTS 按原文件取正文"的错位（ReaderPage3 里记过同款教训）。
    // ⚠️ 这里用**同步**的 `cachedReadablePath`：听书不能等十几秒转换。
    //    未转换过 ⇒ 明确提示"先打开一次"，而不是让 bookParser 去解析 .pdf 然后报 1017010003。
    let resolvedPath: string = book.bookUrl ?? '';
    // PDF 的正文是「整页图片」，spine 里没有文字 ⇒ 听书无内容可读。
    // 与其让 `getSpineItemContent` 返回 `<img>` 后被 TTS 过滤成空串、静默不出声，
    // 不如在这里给一句明确提示（2026-10-19，PDF 走页图方案后的必然约束）。
    if (isPdfPath(book.bookUrl ?? '')) {
      hilog.warn(DOMAIN, TAG, 'listen: PDF 无文字层，暂不支持听书');
      showMessage('PDF 是整页图片，暂不支持听书');
      ListenSession.setExpanded(false);
      return;
    }
    const needConvert: string | null = BookSourceResolver.epubPathFor(context, book);
    if (needConvert !== null) {
      const cached: string | null = BookSourceResolver.cachedReadablePath(context, book);
      if (cached === null) {
        hilog.warn(DOMAIN, TAG, 'listen: 未转换过的新格式，先打开一次');
        showMessage('请先打开这本书完成一次准备，再开始听书');
        ListenSession.setExpanded(false);
        return;
      }
      resolvedPath = cached;
    }
    const path: string = resolvedPath;
    if (path.length === 0) {
      hilog.error(DOMAIN, TAG, 'book has empty bookUrl, ignore');
      ListenSession.setExpanded(false);
      return;
    }
    // `Books` 实体里书名只有 `bookName`（`name` 属同文件另一个类，别混用）
    const title: string = book.bookName;
    // ★ 诊断打点（2026-10-12）：书名条显示旧名时，这一行是关键分界点 ——
    //   它打出**即将登记为会话书名**的值。若这里是旧名，说明 `getLastReadBook()`
    //   返回的 `Books` 行本身带着旧名（那就是 DB 改名没落库，或按名回查取到了另一行）；
    //   若这里是新名而界面仍显示旧名，则问题在 UI 层（见 `ListenTitleBar` 的注释）。
    hilog.info(DOMAIN, TAG,
      'startBook: bookName=%{public}s id=%{public}d url=%{public}s',
      title, book.id ?? -1, path);
    const prefs: TtsPrefs = loadTtsPrefs();
    TtsEngine.init(context);
    // 记录路径：解析器被阅读页 releaseBook 作废后，TtsEngine.tryHealHandler() 靠它重开
    TtsEngine.setOwnPath(path);
    // 书架侧没有任何阅读页实例 ⇒ 必须用 headless 回调（只镜像 AppStorage）
    TtsEngine.setCallbacks(ListenSession.headless());
    // 位置提供者也要清掉：可能残留着上一个已销毁阅读页的闭包
    TtsEngine.clearReaderPositionProvider();
    // ⚠️ 用 `beginExclusive` 而不是 `begin`（2026-10-12）：听书具备**唯一性**，
    //   若当前正在听的是**另一本**，这里会先把旧会话干净停掉再登记新的。
    //   背景与根因链见 `ListenSession.beginExclusive()` 的注释（含两处开播入口
    //   无条件覆盖会话身份、而 `TtsEngine.start` 的 stop 回调被压制那一段）。
    ListenSession.beginExclusive(title, path, book.id ?? -1);
    bookParser.getDefaultHandler(path).then((h: bookParser.BookParserHandler) => {
      let spine: number = 0;
      let anchor: number[] = [-1, 0];
      // ── 2026-12-01 进度重构（步骤 8）：统一走 `ProgressStore.load()` ──────────────
      // 它内部按 `updatedAt` 裁决"内存与磁盘谁新"，读的就是 RDB `localSpine/localDomPos`
      // （迁移 v4 已把老用户的 Preferences 进度搬进来了）。
      //
      // ⚠️ 为什么不能再用 `book.localBookDurChapterPos`：
      //   `BooksDao.getLastReadBook()` 是**按 `LastReadBookName` 回查 `books` 表**返回的，
      //   而 `localBookDurChapterPos` 是**非 DB 列**（ReaderKit 的 `PageDataInfo`）⇒ 必为 null。
      //   旧实现因此落 `spineForCatalog(durChapterIndex)` = 章首，句/页全丢
      //   —— 这正是「书架点圆形听书 → 回到本章开头」的根因。
      const rec: ProgressRecord | null = ProgressStore.load(book.bookName ?? '');
      if (rec !== null && rec.spine >= 0) {
        spine = rec.spine;
        anchor = [rec.node, rec.char];
      } else if ((book.localSpine ?? -1) >= 0) {
        // 兜底：ProgressStore 读不到时，直接用 DB 行上的两列（同一份数据的静态投影）
        spine = book.localSpine ?? 0;
        anchor = ListenLauncher.anchorFrom(book.localDomPos ?? '');
      } else {
        // 最后一层：老书/从未记录 ⇒ 按目录号换算（旧行为）
        spine = ListenLauncher.spineForCatalog(h, book.durChapterIndex ?? 0);
      }
      hilog.info(DOMAIN, TAG, 'start from %{public}s: spine=%{public}d node=%{public}d char=%{public}d',
        rec !== null ? 'ProgressStore' : 'fallback', spine, anchor[0], anchor[1]);
      TtsEngine.start(context, h, spine, prefs, title, anchor[0], anchor[1])
        .catch((e: Object) => {
          hilog.error(DOMAIN, TAG, 'tts start failed: %{public}s', JSON.stringify(e));
          ListenSession.end();
        });
    }).catch((e: Error) => {
      hilog.error(DOMAIN, TAG, 'getDefaultHandler err %{public}s', e.message);
      ListenSession.end();
    });
  }

  /**
   * `domPos` → `[块节点下标, 节点内字符偏移]`；解析不出来返回 `[-1, 0]`（= 从该章章首）。
   *
   * 2026-12-05（P3-7）：换算交给 `parseDomPos`（`common/reader/ReaderProgressIo.ets`，
   * 全工程唯一的一份，与 `domPosFor` 互逆）。此前这里用正则自己实现了一遍同样的
   * `node = floor((x-1)/2)` —— 两份实现眼下一致，但 domPos 格式一旦演进必然漂。
   *
   * ⚠️ 语义差异要保留：`parseDomPos` 对解析失败返回 `[0, 0]`（= 第一段），
   *    而本方法历来返回 `[-1, 0]`（= 章首，交给引擎自己定位）⇒ 先判"能不能解析"。
   */
  private static anchorFrom(domPos: string): number[] {
    const dp: string = domPos ?? '';
    if (dp.length === 0 || dp.indexOf('=') < 0 || dp.indexOf('#') < 0) {
      return [-1, 0];
    }
    const parsed: number[] = parseDomPos(dp);
    return [parsed[0], parsed[1]];
  }

  /**
   * 目录号 → 正文号（老书没有 `localBookDurChapterPos` 时的兜底）。
   * 与阅读页 `ReaderPage3.getResourceItemByCatalog()` **同源**：目录项 `resourceFile`
   * 与 spine 的 `href` 相等即命中；找不到就退回第 0 章（绝不返回非法下标）。
   */
  private static spineForCatalog(h: bookParser.BookParserHandler, catalogIndex: number): number {
    try {
      const catalogs: bookParser.CatalogItem[] = h.getCatalogList();
      const spines: bookParser.SpineItem[] = h.getSpineList();
      if (spines.length === 0) {
        return 0;
      }
      if (catalogIndex >= 0 && catalogIndex < catalogs.length) {
        const file: string = catalogs[catalogIndex].resourceFile || '';
        for (let i = 0; i < spines.length; i++) {
          if (spines[i].href === file) {
            return spines[i].index;
          }
        }
      }
      return 0;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'spineForCatalog err %{public}s',
        e instanceof Error ? e.message : String(e));
      return 0;
    }
  }
}
