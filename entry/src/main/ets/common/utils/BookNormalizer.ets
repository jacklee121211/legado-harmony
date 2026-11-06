/**
 * 书籍「转译版」生成器（2026-10-09，用户拍板方案）。
 *
 * ── 它解决什么 ─────────────────────────────────────────────────────────────
 * 真机日志实证：有一类书 ReaderKit **解析不了**——
 *   `E  Engine parse epub or txt content failed!`
 *   `catalog list length: 1`（整本零目录）
 *   开书 10:24:05.459 → 首个 pageShow 10:24:10.047 ⇒ **4.59 秒黑屏**
 * 用户原话：「我用其他软件看这个书都没问题…我怀疑是因为全文都是一个行段」。
 *
 * ⇒ 方案：**我们自己先解一遍、规整一次，缓存成"转译版"**，之后每次打开都读转译版
 *   ⇒ ReaderKit 一次解析成功 ⇒ 既快、又有目录。
 *   （用户原话：「相当于我们做了一个转译版本」「第二次进入默认有缓存加载」）
 *
 * ── 三个关键设计决定（都有依据）────────────────────────────────────────────
 * ① **编码**：`util.TextDecoder` 官方支持 gbk / gb18030 / big5 / gb2312 / utf-16le 等
 *    （SDK `@ohos.util.d.ts:289-292` 原文：「The following formats are supported:
 *      utf-8, … gbk, gb18030, big5, euc-jp, …, utf-16be, utf-16le, gb2312, and iso-8859-1.」）
 *    ⇒ 我们自己解，不依赖 ReaderKit 的编码识别（那正是它失败的环节之一）。
 * ② **目录单层级**：用户确认「我们当前的目录是单层级」⇒ 只产出 `string[]` 章标题，
 *    不建树。切章正则**放宽**（第X章/回/节/卷/篇/部/集、Chapter/Part/Section、
 *    序章/前言/后记/尾声/番外/楔子/引子，以及纯数字行兜底）。
 * ③ **缓存新鲜度**：文件名里带上源文件的 `size + mtime` ⇒ 源文件一变（重导/替换）
 *    自动换缓存，**不需要额外元数据、也不会读到过期缓存**。
 *
 * ── 一键回退 ───────────────────────────────────────────────────────────────
 * `ENABLED = false` ⇒ `ensure()` 直接返回 null，全工程行为与改造前一致。
 * 回退后要验证：那本"零目录 + 首屏 4 秒"的书恢复原样（能开、但慢且没目录）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Books } from '../../database/entities/Books';

const DOMAIN: number = 0x0000;
const TAG: string = 'normalize';

/** 规整结果：转译版文件路径 + 单层级目录 */
export interface NormalizeResult {
  path: string;
  toc: string[];
}

/** 合成章节的结果（正文 + 目录） */
interface SynthesizedBook {
  text: string;
  toc: string[];
}

export class BookNormalizer {
  /** **一键回退开关**：false ⇒ 本模块整体旁路 */
  static readonly ENABLED: boolean = true;

  /** 缓存目录（应用沙箱内，随卸载清除） */
  private static readonly SUB_DIR: string = 'normalized';

  /**
   * 规整算法版本 —— 参与缓存文件名，改算法即自动作废旧缓存。
   *
   * v2 → v3（2026-10-12）：新增「格式门禁」。
   *   旧版本错误地把 epub 等二进制格式也转译成了脏 `.txt` 缓存
   *   （真机取证：4,298,929 字节的 epub → 6,111,782 字节的"txt"，
   *   文件头是 ZIP 的 `PK\x03\x04`）⇒ **必须换版本号让那批脏缓存彻底作废**，
   *   否则门禁只挡住"新转译"，老的脏文件仍会被 `hitCache()` 命中。
   */
  private static readonly FORMAT_VERSION: string = 'v3';

  /**
   * 「无需转译」判定记账（2026-11-07，A1：治"点书后、起飞前僵约半秒"）。
   *
   * ── 它修的是什么（真机日志 2026-11-07 00:31，四轮打开全部一致）──────────────
   * 对"我们切得出章节 ⇒ 不需要转译"的书（绝大多数正常 txt），`ensure()` **每次打开**
   *   都全量 `readText()`（同步 `fs.readSync` 读整本书 + TextDecoder 解码）+
   *   `splitChapters()`（全文切行 + 逐行正则），**判定完却什么都不落盘** ⇒
   *   结论无记忆，下次打开原样重付。实测《江山美色.txt》每轮 413~483ms，全部压在
   *   主线程上 ⇒ 一镜到底的转场回调被排队推迟（框架日志 `transition start` →
   *   `probe enter-start` 空窗 420~500ms，且与 normalize 完成时刻仅差 9~17ms，4/4 轮）
   *   ⇒ 用户读感 =「点击后书僵住半秒才开始飞」。
   *
   * ── 做法（两级记账，键 = 源文件指纹，见 `fingerprintOf()`）──────────────────
   *   ① 进程内 Map：本会话第二次打开起跳过全文读取；
   *   ② 侧挂标记文件 `<指纹>.nonormal`（空壳小文件，写法同 `writeTocSidecar`）：
   *      冷启动第一次打开也不付这笔钱。
   *   源文件被替换/重导（size/mtime 变）⇒ 指纹变 ⇒ 缓存与记账自动重判，
   *   与转译版缓存的新鲜度口径完全同源（`cachePathFor` 的既有设计）。
   *   ⚠️ 只记「切得出章节 ⇒ 不转译」这一个结论：`readText` 失败（null）**不记**
   *      （下次打开可能成功）；真正转译过的书由 `hitCache()` 命中，不经此处。
   *
   * ── 一键回退 ──────────────────────────────────────────────────────────────
   * `MEMO_ENABLED = false` ⇒ 记账读写全部旁路，`ensure()` 行为与本改动前逐位一致。
   * 回退后要验证：点书打开恢复正常（但会重新出现"起飞前僵约半秒"，属预期）。
   */
  private static readonly MEMO_ENABLED: boolean = true;

  /** 「无需转译」进程内记账：指纹 → true（仅 `MEMO_ENABLED` 时读写） */
  private static readonly noNeedMemo: Map<string, boolean> = new Map();

  /**
   * 采样快判（2026-11-07，A3）：首开不再为"下结论"全量读整本书。
   *
   * ── 它修的是什么 ──────────────────────────────────────────────────────────
   * A1 记账后，只剩**每本书的第一次打开**仍要付全量读取（几百 ms，主线程，真机实测
   *   《江山美色.txt》413~483ms）——因为"不用转译"的结论必须读一次全文才能得出。
   *   用户实测口径：「第一次进入一本书还是有点停顿，第二次以后再进无比丝滑」。
   *
   * ── 做法：从头按块顺序采样 ────────────────────────────────────────────────
   *   · 每块 `SAMPLE_CHUNK_BYTES`，顺序读（fd 指针自然前进，不用 `ReadOptions.offset`，
   *     SDK 原文其语义是"当前 filePointer 加 offset"——顺序读完全不需要碰它）；
   *   · 每读一块就对**已解码累计文本**跑一遍 `splitChapters`，凑够 `MIN_CHAPTERS`
   *     个章名 ⇒ 结论提前成立，立即收工（章名行是文件里真实存在的行，判据与
   *     全量扫描完全同一条，只是没扫完——结论只会提前、不会错）；
   *   · 最多读 `SAMPLE_MAX_BYTES`（约 2MB）还定不了论 ⇒ 采样不定论 ⇒
   *     **回落全量路径**（行为与本方法加入前逐位一致，结论仍由原逻辑把关）。
   *
   * ── 成本 ──────────────────────────────────────────────────────────────────
   * 正常小说第一块（512KB）内就有章名 ⇒ 首开判定从"整本书"降到 512KB；
   * 章名稀疏的书按需多读几块、2MB 内收工；
   * 零章名书：采样 2MB 不定论 + 全量再读一次（首开一次性多付 ≤2MB IO），
   * 之后转译版缓存永久命中，与现状一致。
   *
   * ── 一键回退 ──────────────────────────────────────────────────────────────
   * `SAMPLE_VERDICT_ENABLED = false` ⇒ 不采样直接走全量路径（A1 记账仍生效）。
   */
  private static readonly SAMPLE_VERDICT_ENABLED: boolean = true;
  /** 采样块大小（字节）：512KB —— 绝大多数小说第一块内就有章名 */
  private static readonly SAMPLE_CHUNK_BYTES: number = 512 * 1024;
  /** 采样总量上限（字节）：约 2MB —— 超过还定不了论就回落全量路径 */
  private static readonly SAMPLE_MAX_BYTES: number = 2 * 1024 * 1024;

  /**
   * **只对这些扩展名做转译**（2026-10-12 新增，修"epub 打开变乱码"）。
   *
   * ── 为什么必须有这道门禁（真机取证的根因）───────────────────────────────
   * 本模块的**设计前提是"全文一个行段的纯文本 txt"**（见文件头注释）。
   * 但 `ensure()` 原先**无条件对每一本书调用**，包括 `.epub`：
   *   ① `readText()` 把 EPUB 的 ZIP 二进制按文本编码（gbk/utf-8…）猜着解码；
   *   ② 解出来当然是乱码 ⇒ `splitChapters()` 切不出章节 ⇒ 走"转译"；
   *   ③ `writeNormalized()` 把这堆乱码写成 `.txt`；
   *   ④ 该 `.txt` 被当作书交给 ReaderKit ⇒ **满屏乱码**。
   *
   * 真机铁证（`docs/日志.md` + 设备文件实测）：
   *   · 源文件 `蜘蛛 - 十宗罪.epub` = **4,298,929** 字节；
   *   · 转译产物 `normalized/2_..._v2.txt` = **6,111,782** 字节（**比源文件还大**）；
   *   · `head -c 300 <那个txt> | od -c` 头两字节是 `P K 003 004`，
   *     紧接 `m i m e t y p e a p p l i c a t i o n / e p u b + z i p`
   *     ⇒ 所谓"转译版 txt"**就是原始 EPUB 的 ZIP 二进制**，
   *     满是 `EF BF BD`（U+FFFD 替换符）⇒ 解码失败的膨胀产物。
   *   · 日志里该书走的是 `Open normal txt with cache`（被当 txt 排版）。
   *
   * 对照**原版 `legado-harmony`**：全仓 grep `BookNormalizer` **零命中**，
   * 它直接把 `bookUrl` 交给 `bookParser.getDefaultHandler(path)`
   * （`legado-harmony` 的 `ReaderPage3.ets:132`）⇒ epub 由 ReaderKit 正常解析。
   *
   * 官方支持格式（documentId `开发指南/Reader_Kit_阅读服务/Reader_Kit简介/reader-introduction`）：
   *   「提供对 **txt、epub、mobi、azw、azw3** 格式书籍进行解析的能力」
   * ⇒ 除 txt 外**全部**交给 ReaderKit，本模块一律不碰。
   */
  private static readonly TEXT_EXTS: string[] = ['.txt'];

  /**
   * 这本书是否**允许**转译：只有纯文本类才允许。
   *
   * 判定用「白名单扩展名」而不是"黑名单排除 epub"——
   * 因为黑名单一旦漏一个格式，就又会把二进制喂进文本解码器。
   * 白名单下，未列出的格式（含 epub/mobi/azw/azw3 及将来任何新格式）
   * **默认不转译**，直接交 ReaderKit ⇒ 与原版行为一致，天然安全。
   */
  private static isNormalizable(bookUrl: string): boolean {
    const lower: string = bookUrl.toLowerCase();
    for (const ext of BookNormalizer.TEXT_EXTS) {
      if (lower.endsWith(ext)) {
        return true;
      }
    }
    return false;
  }

  /**
   * 判定"这本书需要转译"的阈值：我们自己的切章正则**切不出这么多章**时，
   * 就认为 ReaderKit 也切不出来（零目录）⇒ 需要转译。
   * 取 2：正常书没有低于 2 章还能读的；1 章往往就是"全文一个行段"那种。
   */
  private static readonly MIN_CHAPTERS: number = 2;

  /**
   * 章节标题正则（**单层级、尽量宽**，用户要求「最好支持范围广一点」）。
   * 逐行匹配，命中即为一个章标题。
   */
  private static readonly CHAPTER_RES: RegExp[] = [
    // 第X章 / 第X回 / 第X节 / 第X卷 / 第X篇 / 第X部 / 第X集（X 可中文数字或阿拉伯数字）
    /^第\s*[0-9零一二三四五六七八九十百千万两]{1,8}\s*[章回节卷篇部集]\s*.*$/,
    // Chapter 1 / CHAPTER 1 / Part 1 / Section 1 / Volume 1
    /^(chapter|part|section|volume|book)\s*[0-9ivxlcdm]{1,6}\b.*$/i,
    // 序章 / 序言 / 前言 / 后记 / 尾声 / 番外 / 楔子 / 引子 / 终章
    /^(序章|序言|序|前言|后记|尾声|终章|番外|楔子|引子)\s*.*$/,
    // 卷一 / 卷二 …
    /^卷\s*[0-9零一二三四五六七八九十百千万两]{1,4}\s*.*$/
  ];

  /** 纯数字行（如"123"）—— 只在其它规则都切不出时才启用，见 `splitChapters` */
  private static readonly NUMERIC_LINE: RegExp = /^\s*[0-9]{1,4}\s*$/;

  // ────────────────────────────────────────────────────────────────────────
  // 读：按编码解出文本
  // ────────────────────────────────────────────────────────────────────────

  /**
   * 按声明的编码读文本；解出来"像乱码"就按常见中文编码再试一轮。
   *
   * 为什么不用 `fs.readTextSync`：它只有 utf-8 一种（读 gbk 会整篇乱码），
   *   而 gbk 正是这类书最常见的编码。
   */
  private static readText(path: string, charset: string): string | null {
    let bytes: ArrayBuffer | null = null;
    let fd: fs.File | null = null;
    try {
      const stat = fs.statSync(path);
      const size: number = stat.size;
      if (size <= 0) {
        return null;
      }
      const buf = new ArrayBuffer(size);
      fd = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const readLen: number = fs.readSync(fd.fd, buf);
      bytes = readLen === size ? buf : buf.slice(0, readLen);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'read bytes err %{public}s',
        e instanceof Error ? e.message : String(e));
      return null;
    } finally {
      if (fd !== null) {
        try {
          fs.closeSync(fd);
        } catch (e) {
          // 关不上就算了，不影响主流程
        }
      }
    }
    if (bytes === null) {
      return null;
    }
    // 候选编码：先用书里记的，再用最常见的几种
    const order: string[] = [];
    const hint: string = charset !== undefined && charset !== null ? charset.trim().toLowerCase() : '';
    if (hint.length > 0) {
      order.push(hint);
    }
    for (const c of ['utf-8', 'gb18030', 'gbk', 'big5', 'utf-16le', 'utf-16be']) {
      if (order.indexOf(c) < 0) {
        order.push(c);
      }
    }
    let best: string = '';
    let bestScore: number = -1;
    for (const enc of order) {
      const s: string = BookNormalizer.decode(bytes, enc);
      if (s.length === 0) {
        continue;
      }
      const score: number = BookNormalizer.score(s);
      if (score > bestScore) {
        bestScore = score;
        best = s;
      }
      // 乱码率极低 ⇒ 直接采纳，不再试后面的
      if (score >= 0.98) {
        break;
      }
    }
    return best.length > 0 ? best : null;
  }

  /**
   * 采样判定「是否自带可识别章节」（A3 主逻辑，见 `SAMPLE_VERDICT_ENABLED` 注释）。
   *
   * @returns true = 已凑够 `MIN_CHAPTERS` 个章名（可下「不用转译」结论）；
   *          false = 采样不定论（章名稀疏 / 零章名 / 读失败），调用方**必须**回落全量路径。
   */
  private static sampleHasChapters(src: string, charset: string): boolean {
    let fd: fs.File | null = null;
    try {
      const stat = fs.statSync(src);
      if (stat.size <= 0) {
        return false;
      }
      const chunkLen: number = Math.min(BookNormalizer.SAMPLE_CHUNK_BYTES, stat.size);
      const maxBytes: number = Math.min(BookNormalizer.SAMPLE_MAX_BYTES, stat.size);
      fd = fs.openSync(src, fs.OpenMode.READ_ONLY);
      // 编码候选与 `readText` 同一顺序（书里记的优先 → utf-8 → gb18030 → gbk → big5 → utf-16）；
      // 用第一块选定编码，后续块沿用（编码不会在文件中途变）。
      const order: string[] = [];
      const hint: string = charset !== undefined && charset !== null ? charset.trim().toLowerCase() : '';
      if (hint.length > 0) {
        order.push(hint);
      }
      for (const c of ['utf-8', 'gb18030', 'gbk', 'big5', 'utf-16le', 'utf-16be']) {
        if (order.indexOf(c) < 0) {
          order.push(c);
        }
      }
      let chosenEnc: string = '';
      let text: string = '';
      let totalRead: number = 0;
      while (totalRead < maxBytes) {
        const buf = new ArrayBuffer(chunkLen);
        // 顺序读：默认从当前 filePointer 继续（SDK `@ohos.file.fs.d.ts:2744`，不传 options）
        const readLen: number = fs.readSync(fd.fd, buf);
        if (readLen <= 0) {
          break; // EOF
        }
        totalRead += readLen;
        const bytes: ArrayBuffer = readLen === chunkLen ? buf : buf.slice(0, readLen);
        if (chosenEnc === '') {
          // 与 `readText` 同款：候选编码各解一次、取得分最高者（≥0.98 提前收工）
          let bestScore: number = -1;
          for (const enc of order) {
            const s: string = BookNormalizer.decode(bytes, enc);
            if (s.length === 0) {
              continue;
            }
            const score: number = BookNormalizer.score(s);
            if (score > bestScore) {
              bestScore = score;
              chosenEnc = enc;
            }
            if (score >= 0.98) {
              break;
            }
          }
          if (chosenEnc === '') {
            hilog.info(DOMAIN, TAG, 'sample: no decodable encoding, full read');
            return false;
          }
        }
        // 块边界可能切在多字节字符中间 ⇒ 边界处至多一个乱码行，不影响其余行的章名匹配
        text += BookNormalizer.decode(bytes, chosenEnc);
        if (BookNormalizer.splitChapters(text).length >= BookNormalizer.MIN_CHAPTERS) {
          hilog.info(DOMAIN, TAG, 'sample: chapters confirmed after %{public}d bytes (enc=%{public}s)',
            totalRead, chosenEnc);
          return true;
        }
      }
      hilog.info(DOMAIN, TAG, 'sample: inconclusive after %{public}d bytes, full read', totalRead);
      return false;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'sample failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return false;
    } finally {
      if (fd !== null) {
        try {
          fs.closeSync(fd);
        } catch (e) {
          // 关不上就算了，不影响主流程
        }
      }
    }
  }

  private static decode(bytes: ArrayBuffer, encoding: string): string {
    try {
      const dec = util.TextDecoder.create(encoding, { ignoreBOM: true });
      return dec.decodeToString(new Uint8Array(bytes));
    } catch (e) {
      // 该编码不被支持时会抛，交给调用方换下一个
      return '';
    }
  }

  /**
   * "像不像正常文本"打分（0~1）。
   * 判据：可打印字符与常见中文占比；`\uFFFD`（解码失败替换符）与不可见控制符算扣分。
   */
  private static score(s: string): number {
    const n: number = s.length;
    if (n === 0) {
      return 0;
    }
    let good: number = 0;
    const step: number = n > 4000 ? Math.floor(n / 4000) : 1;
    let sampled: number = 0;
    for (let i = 0; i < n; i += step) {
      const c: number = s.charCodeAt(i);
      sampled++;
      if (c === 0xFFFD) {
        continue;
      }
      // 中文 / 英文数字 / 常见标点 / 换行制表
      const isCjk: boolean = c >= 0x4E00 && c <= 0x9FFF;
      const isAscii: boolean = c >= 0x20 && c <= 0x7E;
      const isPunct: boolean = c === 0x0A || c === 0x0D || c === 0x09;
      const isCjkPunct: boolean = c >= 0x3000 && c <= 0x303F;
      const isFullWidth: boolean = c >= 0xFF00 && c <= 0xFFEF;
      if (isCjk || isAscii || isPunct || isCjkPunct || isFullWidth) {
        good++;
      }
    }
    return sampled > 0 ? good / sampled : 0;
  }

  // ────────────────────────────────────────────────────────────────────────
  // 切：目录（单层级）
  // ────────────────────────────────────────────────────────────────────────

  /**
   * 按行切章，返回章标题（单层级）。
   *
   * 兜底顺序：主正则 → 纯数字行。两者都切不出足够章数 ⇒ 返回空数组
   *   （调用方据此判定"这本书没救"，走固定长度切法，见 `normalize`）。
   */
  static splitChapters(text: string): string[] {
    const lines: string[] = text.split('\n');
    const toc: string[] = [];
    for (const raw of lines) {
      const line: string = raw.trim();
      // 标题行不会很长；超过 40 字基本是正文里恰好以"第X章"开头的一句
      if (line.length === 0 || line.length > 40) {
        continue;
      }
      if (BookNormalizer.isChapterTitle(line)) {
        toc.push(line);
      }
    }
    if (toc.length >= BookNormalizer.MIN_CHAPTERS) {
      return toc;
    }
    // 兜底：纯数字行（有些盗版 txt 就这么分章）
    const byNum: string[] = [];
    for (const raw of lines) {
      const line: string = raw.trim();
      if (BookNormalizer.NUMERIC_LINE.test(line)) {
        byNum.push(line);
      }
    }
    return byNum.length >= BookNormalizer.MIN_CHAPTERS ? byNum : [];
  }

  private static isChapterTitle(line: string): boolean {
    for (const re of BookNormalizer.CHAPTER_RES) {
      if (re.test(line)) {
        return true;
      }
    }
    return false;
  }

  /**
   * **兜底合成章节**（2026-10-09，用户要求「需要我们兜底生成」）。
   *
   * 什么时候用：正文里**一个可识别的章名都没有**（我们和 ReaderKit 的正则都切不出）——
   *   典型就是用户描述的"全文都是一个行段"的盗版 txt。
   *   ReaderKit 对这类书会 `Engine parse ... failed` ⇒ 零目录 + 首屏 4.6 秒。
   *
   * 做法：按**目标篇幅**切块（尽量切在句号/换行处，不切断句子），
   *   每块前面插一行 `第N章`（ReaderKit 的目录正则认这个格式）。
   *
   * ⚠️ 这是**不得已的兜底**：造出来的章号没有语义，只保证"能导航、能解析"。
   *    所以只在原文确实零章名时才走（见调用点）。
   */
  private static synthesizeChapters(body: string): SynthesizedBook {
    /** 每章目标字数：约 3000 字。太小会造出上千章（目录列表卡），太大则导航粒度太粗 */
    const TARGET: number = 3000;
    const text: string[] = [];
    const toc: string[] = [];
    let idx: number = 0;
    let n: number = 0;
    const total: number = body.length;
    while (idx < total) {
      n++;
      const title: string = '第' + n + '章';
      toc.push(title);
      text.push('\n\n' + title + '\n\n');
      let end: number = Math.min(total, idx + TARGET);
      if (end < total) {
        // 在 [idx+TARGET*0.6, idx+TARGET] 区间里找一个自然的断点，避免切断句子
        const lo: number = Math.min(end, idx + Math.floor(TARGET * 0.6));
        let cut: number = -1;
        for (let i = end; i >= lo; i--) {
          const c: string = body.charAt(i);
          if (c === '\n' || c === '。' || c === '！' || c === '？' || c === '”' || c === '"') {
            cut = i + 1;
            break;
          }
        }
        if (cut > idx) {
          end = cut;
        }
      }
      text.push(body.substring(idx, end));
      idx = end;
    }
    return { text: text.join(''), toc: toc };
  }

  // ────────────────────────────────────────────────────────────────────────
  // 缓存
  // ────────────────────────────────────────────────────────────────────────

  private static dir(context: common.UIAbilityContext): string {
    return context.filesDir + '/' + BookNormalizer.SUB_DIR;
  }

  /**
   * 源文件指纹：`id_size_mtime_FORMAT_VERSION`。
   * 转译版缓存文件名与「无需转译」记账**共用同一把钥匙**；
   * 源文件一被替换/重导，size 或 mtime 必变 ⇒ 指纹变 ⇒ 缓存与记账都自动失效，
   * 绝不读到过期结论。（用户要求：「为这种类型的书做好缓存机制」「第二次进入默认有缓存加载」。）
   */
  private static fingerprintOf(book: Books): string | null {
    const src: string = book.bookUrl ?? '';
    if (src.length === 0) {
      return null;
    }
    try {
      const st = fs.statSync(src);
      const id: number = book.id ?? -1;
      // ⚠️ 指纹里带 `FORMAT_VERSION`：**规整算法一改，旧缓存必须自动失效**。
      //   本次就踩过 —— 第一版没插入章节，命中旧缓存后新算法永远不生效（用户看到"没效果"）。
      return `${id}_${st.size}_${Math.floor(st.mtime)}_${BookNormalizer.FORMAT_VERSION}`;
    } catch (e) {
      return null;
    }
  }

  /**
   * 转译版缓存路径：`<dir>/<指纹>.txt`（文件名与历史版本逐字节一致，仅改为由
   * `fingerprintOf()` 生成——单一通路，记账与缓存用同一把钥匙）。
   */
  private static cachePathFor(context: common.UIAbilityContext, book: Books): string | null {
    const fp: string | null = BookNormalizer.fingerprintOf(book);
    if (fp === null) {
      return null;
    }
    return `${BookNormalizer.dir(context)}/${fp}.txt`;
  }

  /** 缓存是否已经存在且可用（存在即命中，因为文件名已绑定源文件指纹） */
  static hitCache(context: common.UIAbilityContext, book: Books): string | null {
    const p: string | null = BookNormalizer.cachePathFor(context, book);
    if (p === null) {
      return null;
    }
    try {
      return fs.accessSync(p) ? p : null;
    } catch (e) {
      return null;
    }
  }

  /** 「无需转译」侧挂标记文件：`<指纹>.nonormal`（空壳，存在即命中） */
  private static noNeedMarkPath(context: common.UIAbilityContext, fp: string): string {
    return `${BookNormalizer.dir(context)}/${fp}.nonormal`;
  }

  /**
   * 记下「这本书不用转译」：进程内 Map + 侧挂标记文件。
   * 两级都失败也不影响本次返回（调用方已拿到结论），只是下次重付一次全文读取。
   */
  private static storeNoNeed(context: common.UIAbilityContext, book: Books): void {
    if (!BookNormalizer.MEMO_ENABLED) {
      return;
    }
    const fp: string | null = BookNormalizer.fingerprintOf(book);
    if (fp === null) {
      return;
    }
    BookNormalizer.noNeedMemo.set(fp, true);
    // ⚠️ `fileIo` **没有** `writeTextSync`（LSP 实测报 2551，见 `writeTocSidecar` 同款注释）
    //   ⇒ 用 open + writeSync(fd, string) 自己写。
    let fd: fs.File | null = null;
    try {
      fd = fs.openSync(BookNormalizer.noNeedMarkPath(context, fp),
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(fd.fd, '1');
      hilog.info(DOMAIN, TAG, 'no-need memo stored: %{public}s', fp);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'write no-need mark failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    } finally {
      if (fd !== null) {
        try {
          fs.closeSync(fd);
        } catch (e) {
          // 忽略
        }
      }
    }
  }

  // ────────────────────────────────────────────────────────────────────────
  // 主入口
  // ────────────────────────────────────────────────────────────────────────

  /**
   * 确保这本书有"转译版"。
   *
   * @returns 转译版路径 + 目录；**不需要转译 / 转译失败时返回 null**
   *   （调用方拿到 null 就按原逻辑打开原文件，行为与改造前一致 ⇒ 天然可回退）
   */
  static async ensure(context: common.UIAbilityContext, book: Books): Promise<NormalizeResult | null> {
    if (!BookNormalizer.ENABLED) {
      return null;
    }
    const src: string = book.bookUrl ?? '';
    if (src.length === 0) {
      return null;
    }
    // ① 【格式门禁】只对纯文本（.txt）转译；epub/mobi/azw/azw3 等
    //    一律**直接放行给 ReaderKit**（与原版 legado-harmony 行为一致）。
    //    ⚠️ 必须在读缓存**之前**：旧版本已把 epub 转译成脏 .txt 缓存，
    //       若先查缓存就会命中那堆乱码（真机实测：4.29MB 的 epub
    //       被转成 6.11MB 的"txt"，文件头是 ZIP 的 PK\x03\x04）。
    if (!BookNormalizer.isNormalizable(src)) {
      hilog.info(DOMAIN, TAG, 'skip: not a plain-text book (%{public}s)', src);
      return null;
    }
    // ② 命中缓存 ⇒ 直接用（这是"第二次进入要快"的快路径）
    const cached: string | null = BookNormalizer.hitCache(context, book);
    if (cached !== null) {
      const toc: string[] = BookNormalizer.readTocSidecar(cached);
      hilog.info(DOMAIN, TAG, 'cache hit: %{public}s toc=%{public}d', cached, toc.length);
      return { path: cached, toc: toc };
    }
    // ③ 「无需转译」记账命中 ⇒ 跳过全文读取（治"点书后僵约半秒"，见 MEMO_ENABLED 注释）。
    //    放在 hitCache 之后：真有转译版缓存的书优先走缓存（那说明它曾经需要转译）。
    if (BookNormalizer.MEMO_ENABLED) {
      const fp: string | null = BookNormalizer.fingerprintOf(book);
      if (fp !== null) {
        if (BookNormalizer.noNeedMemo.get(fp) === true) {
          hilog.info(DOMAIN, TAG, 'no-need memo hit(mem): %{public}s', fp);
          return null;
        }
        try {
          if (fs.accessSync(BookNormalizer.noNeedMarkPath(context, fp))) {
            // 冷启动首开：磁盘标记在、内存 Map 空 ⇒ 回填内存，下次连 accessSync 都省了
            BookNormalizer.noNeedMemo.set(fp, true);
            hilog.info(DOMAIN, TAG, 'no-need memo hit(disk): %{public}s', fp);
            return null;
          }
        } catch (e) {
          // 标记不存在/读不了 ⇒ 按未记账继续（与原行为一致）
        }
      }
    }
    // ④ 采样快判（A3）：首开不再为"下结论"全量读整本书（见 SAMPLE_VERDICT_ENABLED 注释）。
    //    采样凑够 MIN_CHAPTERS 个章名 ⇒ 与全量扫描同一判据提前成立 ⇒ 记账 + 走原文件；
    //    采样定不了论 ⇒ 落到下面的全量路径，结论仍由原逻辑把关。
    if (BookNormalizer.SAMPLE_VERDICT_ENABLED
      && BookNormalizer.sampleHasChapters(src, book.charset ?? '')) {
      hilog.info(DOMAIN, TAG, 'sample verdict: no need to normalize');
      BookNormalizer.storeNoNeed(context, book);
      return null;
    }
    // ⑤ 读原文（按编码解）
    const text: string | null = BookNormalizer.readText(src, book.charset ?? '');
    if (text === null) {
      hilog.warn(DOMAIN, TAG, 'readText failed, skip normalize');
      return null;
    }
    // ⑥ 我们自己能切出目录吗？
    const toc: string[] = BookNormalizer.splitChapters(text);
    if (toc.length >= BookNormalizer.MIN_CHAPTERS) {
      // 我们能切出来 ⇒ 说明 ReaderKit 大概率也能 ⇒ **不折腾**，走原文件；
      // 并把这个结论记账（A1）：下次打开不再全量读取（原实现判定完什么都不落盘，
      // 每次打开都重付几百毫秒的主线程读取——2026-11-07 真机日志四轮实证）
      hilog.info(DOMAIN, TAG, 'chapters=%{public}d, no need to normalize', toc.length);
      BookNormalizer.storeNoNeed(context, book);
      return null;
    }
    // ⑦ 切不出来 ⇒ 这本书就是"零目录"那种，转译
    hilog.warn(DOMAIN, TAG, 'no chapter found (len=%{public}d), normalizing', text.length);
    return BookNormalizer.writeNormalized(context, book, text);
  }

  /**
   * 写出转译版：正文按段落规整（`\r\n`→`\n`、压缩连续空行），
   * 并保证**每个章标题独占一行**，让 ReaderKit 的目录识别也能命中。
   *
   * ⚠️ 只**新增**文件，**绝不改动原书文件、也不改 `Books.bookUrl`** ——
   *    调用方拿到返回的 path 自行决定用不用 ⇒ 一键回退零风险。
   */
  private static writeNormalized(context: common.UIAbilityContext,
    book: Books, text: string): NormalizeResult | null {
    const out: string | null = BookNormalizer.cachePathFor(context, book);
    if (out === null) {
      return null;
    }
    try {
      fs.mkdirSync(BookNormalizer.dir(context), true);
    } catch (e) {
      // 已存在
    }
    // 规整正文：统一换行 + 压缩 3 个以上连续空行为 1 个空行
    let body: string = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    body = body.replace(/\n{3,}/g, '\n\n');
    let toc: string[] = BookNormalizer.splitChapters(body);
    if (toc.length < BookNormalizer.MIN_CHAPTERS) {
      // ★★ 2026-10-09 真机日志换来的关键一步（第一版漏了它，所以用户看到"没效果"）★★
      //   日志实证：转译后 ReaderKit **依旧**
      //     `catalog list length: 1` + `Engine parse epub or txt content failed!`，
      //     首屏仍 4.58 秒 ⇒ 转译等于白转。
      //   原因：本方法原来只统一换行、**没有插入任何章节标记**；而这本书本来就没有
      //     可识别的章名（用户原话："全文都是一个行段"）
      //     ⇒ 我们的正则和 ReaderKit 的正则**都找不到东西**。
      //   ⇒ 真正的兜底是**自己造章节**：按篇幅切块，每块前插一行 `第N章`
      //     （ReaderKit 的目录正则认这个格式）⇒ 它能解析成功 ⇒ 出目录 + 不再走慢路径。
      const made: SynthesizedBook = BookNormalizer.synthesizeChapters(body);
      body = made.text;
      toc = made.toc;
      hilog.info(DOMAIN, TAG, 'synthesized %{public}d chapters (source had none)', toc.length);
    }
    let fd: fs.File | null = null;
    try {
      fd = fs.openSync(out, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(fd.fd, body);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'write normalized err %{public}s',
        e instanceof Error ? e.message : String(e));
      return null;
    } finally {
      if (fd !== null) {
        try {
          fs.closeSync(fd);
        } catch (e) {
          // 忽略
        }
      }
    }
    BookNormalizer.writeTocSidecar(out, toc);
    hilog.info(DOMAIN, TAG, 'normalized written: %{public}s toc=%{public}d bytes=%{public}d',
      out, toc.length, body.length);
    return { path: out, toc: toc };
  }

  // ── 目录旁挂文件：`<name>.txt` → `<name>.toc.json`（单层级字符串数组） ──

  private static tocPathOf(normalizedPath: string): string {
    return normalizedPath + '.toc.json';
  }

  private static writeTocSidecar(normalizedPath: string, toc: string[]): void {
    // ⚠️ `fileIo` **没有** `writeTextSync`（LSP 实测报 2551，提示改用 `writeSync`）
    //   ⇒ 用 open + writeSync(fd, string) 自己写。
    let fd: fs.File | null = null;
    try {
      fd = fs.openSync(BookNormalizer.tocPathOf(normalizedPath),
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(fd.fd, JSON.stringify(toc));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'write toc sidecar failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    } finally {
      if (fd !== null) {
        try {
          fs.closeSync(fd);
        } catch (e) {
          // 忽略
        }
      }
    }
  }

  /** 读回目录；文件缺失/损坏一律返回空数组（调用方走"无目录"的正常路径，不报错） */
  static readTocSidecar(normalizedPath: string): string[] {
    try {
      const raw: string = fs.readTextSync(BookNormalizer.tocPathOf(normalizedPath));
      const arr = JSON.parse(raw) as string[];
      return arr !== null && arr !== undefined ? arr : [];
    } catch (e) {
      return [];
    }
  }
}
