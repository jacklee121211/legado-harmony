/**
 * EPUB 内媒体索引（v1 数据层）—— 动图 / 音频 / 视频。
 *
 * ── 为什么需要它（背景，全部来自真机实测）
 * ReaderKit 的排版引擎只画**文字 + 图片**：`<img>` 能显示（含 gif 的**首帧**），
 * 而 `<audio>` / `<video>` 在解析阶段就被整个丢弃 ——
 * 真机日志（Mate 80 Pro Max，2026-11-25）：
 *   音频页 `Statistics[element:25;text:35;textChar:2069;img:0;…]`，全程**没有**一次
 *   `OPEN_BOOK_RESOURCE … media/beep.mp3`；视频页同样 `img:0`、从不取 `clip.mp4`。
 * 而同类页里图片是取了的：`OPEN_BOOK_RESOURCE get file start: media/anim.gif`。
 * ⇒ 引擎既不渲染也不取资源，**App 无法通过引擎拿到"本章有没有媒体"这个信息**。
 *
 * 唯一可行的一手来源是解析器自己：
 *   `bookParser.BookParserHandler.getSpineItemContent(spineIndex): Promise<string>`
 *   （SDK `@hms.core.readerservice.bookParser.d.ts:84`）
 * 拿章节 xhtml 原文，自己扫标签 —— 本模块就做这一件事。
 *
 * ── 职责边界（单一通路）
 * · 只**识别与归类**，不取媒体字节（字节由播放器按需 `getResourceContent` 取，避免进书时全量 IO）；
 * · 不做 UI、不碰排版、不碰 ReaderKit 控制器；
 * · 结果按 (spineIndex, href, kind) 去重，供"媒体全览面板"与将来的"原位标记"共用。
 *
 * ── 一键回退
 * `MediaIndex.ENABLED = false` ⇒ `build()` 立即返回空数组，调用方零改动、行为回到改造前。
 */
import { bookParser } from '@kit.ReaderKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 媒体种类（只收"引擎处理不了"的三类；普通 png/jpg 是引擎的活，不在索引里） */
export enum MediaKind {
  GIF = 0,
  AUDIO = 1,
  VIDEO = 2
}

/** 一个媒体条目 */
export class MediaItem {
  kind: MediaKind = MediaKind.GIF;
  /** 所属章（spine 下标，与 `pageRange.resourceIndex` 同源） */
  spineIndex: number = 0;
  /** epub 内相对路径，例如 `media/beep.mp3` */
  href: string = '';
  /** 展示名（href 的最后一段） */
  label: string = '';
  /** 由扩展名推断的 MIME，例如 `audio/mpeg`；未知为空串 */
  mediaType: string = '';
}

/** 一章的媒体集合（空 items 的章不进结果） */
export class ChapterMedia {
  spineIndex: number = 0;
  /** 目录名（取不到则回落成 spine 的 href） */
  title: string = '';
  items: MediaItem[] = [];
}

const TAG: string = 'MediaIndex';

/** `<img src>` 里哪些扩展名算"动图" —— 只有 gif（APNG/WebP 动图暂不识别，避免误报） */
const ANIM_IMG_EXT: string[] = ['.gif'];

/** 按扩展名猜 MIME（只用于展示/日志，不参与解码） */
const MIME_BY_EXT: Map<string, string> = new Map<string, string>([
  ['.mp3', 'audio/mpeg'],
  ['.m4a', 'audio/mp4'],
  ['.aac', 'audio/aac'],
  ['.ogg', 'audio/ogg'],
  ['.oga', 'audio/ogg'],
  ['.wav', 'audio/wav'],
  ['.flac', 'audio/flac'],
  ['.mp4', 'video/mp4'],
  ['.m4v', 'video/mp4'],
  ['.webm', 'video/webm'],
  ['.mkv', 'video/x-matroska'],
  ['.mov', 'video/quicktime'],
  ['.gif', 'image/gif']
]);

/** 视频扩展名集合（`<source>` 无父标签上下文时靠它分类） */
const VIDEO_EXT: string[] = ['.mp4', '.m4v', '.webm', '.mkv', '.mov'];

/** 音频扩展名集合（同上） */
const AUDIO_EXT: string[] = ['.mp3', '.m4a', '.aac', '.ogg', '.oga', '.wav', '.flac'];

export class MediaIndex {
  /**
   * 一键回退开关：false ⇒ `scanChapter()` 立即返回空数组，调用方零改动、行为回到改造前。
   *
   * ⚠️ 2026-11-26 事故与定案（**这一版已改成"单章扫描"，不再扫全书**）：
   *   v1 的 `build()` 在 `startPlay` 里**逐章串行**扫全书，真实书 784 / 840 / 1217 章，
   *   主线程被占 **5057 / 5413 / 6009 / 6208 / 4178 ms**（日志 pid==tid），后果：
   *     · `THREAD_BLOCK_6S` → AMS 杀进程（`kill_id:2000`，pid 49870，09:34:42.9）；
   *     · 扫描中途切章 ⇒ `BookHandler` 被释放、循环仍在调 ⇒
   *       ReaderKit `libbookparser.so` 在 zlib inflate 里 `SIGSEGV`（cppcrash，pid 36099）。
   *   现场日志：`D:\Arkts\3.8.11\_dsh_shots\2026-11-25-ux-issue\hilog-live.log`。
   *   ⇒ 定案：**只扫当前章**（一次 `getSpineItemContent` ≈ 6ms，用户无感），
   *     全书清单按用户明确表态「毫无意义、完全不重要」永久不做。
   *   ⇒ 同时补上 v1 缺的那道护栏：**handler 身份校验**（见 `scanChapter` 注释），
   *     防止"扫描中途 handler 被释放"再次把原生库搞崩。
   */
  static readonly ENABLED: boolean = true;

  /** 取小写扩展名（含点）：`a/b/C.MP3` → `.mp3`；无扩展名 → '' */
  static extOf(href: string): string {
    if (href.length === 0) {
      return '';
    }
    const q: number = href.indexOf('?');
    const clean: string = q >= 0 ? href.substring(0, q) : href;
    const slash: number = clean.lastIndexOf('/');
    const name: string = slash >= 0 ? clean.substring(slash + 1) : clean;
    const dot: number = name.lastIndexOf('.');
    return dot >= 0 ? name.substring(dot).toLowerCase() : '';
  }

  /** href 的最后一段，作为展示名 */
  static labelOf(href: string): string {
    const slash: number = href.lastIndexOf('/');
    return slash >= 0 ? href.substring(slash + 1) : href;
  }

  static mimeOf(href: string): string {
    const m: string | undefined = MIME_BY_EXT.get(MediaIndex.extOf(href));
    return m === undefined ? '' : m;
  }

  /** 从一段标签文本里取属性值；取不到返回 ''。支持双引号/单引号/无引号三种写法 */
  private static attrOf(tagText: string, attr: string): string {
    const re: RegExp = new RegExp('\\s' + attr + '\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))', 'i');
    const m: RegExpExecArray | null = re.exec(tagText);
    if (m === null) {
      return '';
    }
    if (m[1] !== undefined && m[1].length > 0) {
      return m[1];
    }
    if (m[2] !== undefined && m[2].length > 0) {
      return m[2];
    }
    return m[3] === undefined ? '' : m[3];
  }

  /** 收集一个正则的所有匹配文本（`exec` 循环，避免依赖 matchAll） */
  private static allTags(html: string, pattern: RegExp): string[] {
    const out: string[] = [];
    const re: RegExp = new RegExp(pattern.source, pattern.flags.indexOf('g') >= 0 ? pattern.flags : pattern.flags + 'g');
    let m: RegExpExecArray | null = re.exec(html);
    let guard: number = 0;
    while (m !== null && guard < 2000) {
      out.push(m[0]);
      m = re.exec(html);
      guard++;
    }
    return out;
  }

  /**
   * 扫一段章节 xhtml，返回媒体条目（已按 href+kind 去重，保序）。
   *
   * 识别的写法（覆盖 epub2/epub3 常见形态）：
   *   `<img src="…">`      —— 仅当扩展名是动图（gif）
   *   `<audio src="…">`    —— 一律算音频
   *   `<video src="…">`    —— 一律算视频
   *   `<source src="…">`   —— 按扩展名分类（`<audio>`/`<video>` 的备选源）
   *   `<embed src="…">` / `<object data="…">` —— epub2 兼容写法，按扩展名分类
   *   `<a href="…">`       —— **仅当扩展名是音频/视频/动图**（2026-11-26 补，见 ⑤ 的注释）
   *
   * ⚠️ `<a>` 的守卫不能松：绝大多数 `<a>` 是章节跳转（`ch1.xhtml`/`#anchor`/`http://…`），
   *   只认媒体扩展名，否则每章都会误报一堆"媒体"。
   */
  static scanHtml(html: string, spineIndex: number): MediaItem[] {
    const out: MediaItem[] = [];
    if (html.length === 0) {
      return out;
    }
    const seen: Set<string> = new Set<string>();

    const push = (href: string, kind: MediaKind): void => {
      const h: string = href.trim();
      if (h.length === 0) {
        return;
      }
      const key: string = kind.toString() + '|' + h;
      if (seen.has(key)) {
        return;
      }
      seen.add(key);
      const item: MediaItem = new MediaItem();
      item.kind = kind;
      item.spineIndex = spineIndex;
      item.href = h;
      item.label = MediaIndex.labelOf(h);
      item.mediaType = MediaIndex.mimeOf(h);
      out.push(item);
    };

    // ① <img src> —— 只有动图才收
    for (const tag of MediaIndex.allTags(html, /<img\b[^>]*>/i)) {
      const src: string = MediaIndex.attrOf(tag, 'src');
      if (src.length > 0 && ANIM_IMG_EXT.indexOf(MediaIndex.extOf(src)) >= 0) {
        push(src, MediaKind.GIF);
      }
    }
    // ② <audio src> / <video src>
    for (const tag of MediaIndex.allTags(html, /<audio\b[^>]*>/i)) {
      const src: string = MediaIndex.attrOf(tag, 'src');
      if (src.length > 0) {
        push(src, MediaKind.AUDIO);
      }
    }
    for (const tag of MediaIndex.allTags(html, /<video\b[^>]*>/i)) {
      const src: string = MediaIndex.attrOf(tag, 'src');
      if (src.length > 0) {
        push(src, MediaKind.VIDEO);
      }
    }
    // ③ <source src>（按扩展名分类；audio/video 的备选源）
    for (const tag of MediaIndex.allTags(html, /<source\b[^>]*>/i)) {
      const src: string = MediaIndex.attrOf(tag, 'src');
      const ext: string = MediaIndex.extOf(src);
      if (VIDEO_EXT.indexOf(ext) >= 0) {
        push(src, MediaKind.VIDEO);
      } else if (AUDIO_EXT.indexOf(ext) >= 0) {
        push(src, MediaKind.AUDIO);
      }
    }
    // ④ epub2 兼容：<embed src> / <object data>
    for (const tag of MediaIndex.allTags(html, /<embed\b[^>]*>/i)) {
      const src: string = MediaIndex.attrOf(tag, 'src');
      const ext: string = MediaIndex.extOf(src);
      if (VIDEO_EXT.indexOf(ext) >= 0) {
        push(src, MediaKind.VIDEO);
      } else if (AUDIO_EXT.indexOf(ext) >= 0) {
        push(src, MediaKind.AUDIO);
      }
    }
    for (const tag of MediaIndex.allTags(html, /<object\b[^>]*>/i)) {
      const data: string = MediaIndex.attrOf(tag, 'data');
      const ext: string = MediaIndex.extOf(data);
      if (VIDEO_EXT.indexOf(ext) >= 0) {
        push(data, MediaKind.VIDEO);
      } else if (AUDIO_EXT.indexOf(ext) >= 0) {
        push(data, MediaKind.AUDIO);
      }
    }
    // ⑤ <a href="…"> —— 媒体文件被做成"点这里播放"的链接（2026-11-26 用户要求补）
    //
    // 为什么之前**故意**不收、现在又收：
    //   v1 的注释写着"不处理 `<a href>`：那是链接不是媒体，且引擎里点了只会翻页（真机实测）"。
    //   那句话本身没错 —— **引擎**点了确实只会翻页。但用户要的是"我们自己的播放器"能识别到它：
    //   用户原话：「我记得当时是一个备选方案，想要点击进行唤起播放，但是似乎点击没用，
    //   但是可以进行支持…以后要是真遇到有这个的 epub 我们能支持肯定是最好。」
    //   ⇒ 收到索引里，用户点顶栏图标就能播，不依赖引擎的链接行为。
    //
    // ⚠️ 只认**媒体扩展名**（音频/视频/动图）：`<a>` 绝大多数是章节跳转链接
    //   （`ch1.xhtml`、`#anchor`、`http://…`），一律排除，否则每章都会误报一堆"媒体"。
    //   这条守卫是本节的关键，改动前务必保留。
    for (const tag of MediaIndex.allTags(html, /<a\b[^>]*>/i)) {
      const href: string = MediaIndex.attrOf(tag, 'href');
      if (href.length === 0) {
        continue;
      }
      // 外链/锚点直接跳过：不是书内资源，`getResourceContent` 也取不到
      if (href.indexOf('://') >= 0 || href.startsWith('#') || href.startsWith('mailto:')) {
        continue;
      }
      const ext: string = MediaIndex.extOf(href);
      if (VIDEO_EXT.indexOf(ext) >= 0) {
        push(href, MediaKind.VIDEO);
      } else if (AUDIO_EXT.indexOf(ext) >= 0) {
        push(href, MediaKind.AUDIO);
      } else if (ANIM_IMG_EXT.indexOf(ext) >= 0) {
        push(href, MediaKind.GIF);
      }
    }
    return out;
  }

  /**
   * 扫**一章**的媒体（v2 唯一入口；全书扫描已按用户决定永久移除）。
   *
   * 为什么是单章：
   *   · 真实书 784~1217 章，全书扫描实测 4.2~6.2 秒主线程占用 ⇒ 被系统杀进程（见 `ENABLED` 注释）；
   *   · 用户明确表态：全书媒体清单「毫无意义，完全不重要」，当前章就够；
   *   · 单次 `getSpineItemContent` 实测 ≈6ms（5 秒 / 784 章），用户完全无感。
   *
   * ── 护栏：handler 身份校验（v1 崩溃的直接修复）────────────────────────────
   * 崩溃现场：扫描中途切章 ⇒ `BookHandler` 被释放 ⇒ 循环仍调它 ⇒
   *   `getSpineItemContent failed: Book parser is not initialized.`（3ms 内 92 条）
   *   ⇒ ReaderKit `libbookparser.so` 空指针 SIGSEGV。
   * 修法：调用方传入"调用时刻的 handler 引用"，`await` 回来后在**写入结果前**比对
   *   `handler === 当前 this.BookHandler`；不等则**直接放弃结果**（不写状态、不弹 UI）。
   *   ⚠️ 这不是"防抖"，是防原生崩溃：比对必须发生在**使用任何结果之前**。
   *
   * @param handler 调用时刻的解析器引用（由调用方传入，用于身份校验）
   * @param current 当前页持有的解析器（`this.BookHandler`），用于比对是否已换书/已释放
   * @param spineIndex 要扫的章
   *   ⚠️ 不再接收 `catalogs`：章名的**唯一真源**是阅读页的 `CatalogList`
   *   （`durChapterTitle` 也从它取），这里算一遍会出现两套口径（v1 的教训）。
   */
  static async scanChapter(handler: bookParser.BookParserHandler | null,
    current: bookParser.BookParserHandler | null,
    spineIndex: number): Promise<ChapterMedia | null> {
    if (!MediaIndex.ENABLED || handler === null || spineIndex < 0) {
      return null;
    }
    // 入口先比一次：调用瞬间就已经不是同一本书 ⇒ 连调用都不发（少一次原生往返）
    if (handler !== current) {
      return null;
    }
    let html: string = '';
    try {
      html = await handler.getSpineItemContent(spineIndex);
    } catch (e) {
      // 换书/切章导致 parser 失效：正常路径，只记一行 warn（v1 在这里打了 92 行并崩了）
      hilog.warn(0x0000, TAG, 'spine=%{public}d skipped: %{public}s',
        spineIndex, e instanceof Error ? e.message : String(e));
      return null;
    }
    // ★★ 关键护栏：await 之后**再比一次**。不相等说明这期间换书/释放了，
    //    结果属于上一本书，绝不能写进当前页（否则会串书，且可能已触发原生崩溃）。
    if (handler !== current) {
      hilog.info(0x0000, TAG, 'spine=%{public}d discarded: handler changed during await', spineIndex);
      return null;
    }
    const items: MediaItem[] = MediaIndex.scanHtml(html, spineIndex);
    if (items.length === 0) {
      return null;
    }
    const cm: ChapterMedia = new ChapterMedia();
    cm.spineIndex = spineIndex;
    // 章名不在这里算：全工程章名的**唯一真源**是阅读页的 `CatalogList`
    // （`syncCatalogIndex` / `durChapterTitle` 都从它取）。这里留空，由调用方填，
    // 避免出现"面板显示第 N 章、顶栏显示目录名"两套口径。
    cm.title = '';
    cm.items = items;
    let detail: string = '';
    for (const it of items) {
      detail += '[' + (it.kind === MediaKind.GIF ? 'gif' : (it.kind === MediaKind.AUDIO ? 'audio' : 'video'))
        + ':' + it.href + ']';
    }
    hilog.info(0x0000, TAG, 'chapter spine=%{public}d %{public}s', spineIndex, detail);
    return cm;
  }
}
