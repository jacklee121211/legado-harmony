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
   * 一键回退开关。
   *
   * ⚠️ 2026-11-26 **紧急关闭**（真机事故，不是性能优化）：
   *   真实书 784 / 840 / 1217 章，本模块在 `startPlay` 里**逐章串行**调
   *   `getSpineItemContent`，且全部跑在**主线程**（日志 pid==tid）。
   *   实测每次开书主线程被占 **5057 / 5413 / 6009 / 6208 / 4178 ms**，
   *   直接触发了系统的两次处置：
   *     · `THREAD_BLOCK_6S` → AMS 杀进程（`kill_id:2000`，pid 49870，09:34:42.9）；
   *     · ReaderKit `libbookparser.so` 在 zlib inflate 里 `SIGSEGV`（cppcrash，pid 36099，09:35:02）。
   *   现场日志：`D:\Arkts\3.8.11\_dsh_shots\2026-11-25-ux-issue\hilog-live.log`。
   *   ⇒ 在改成"按需/分片/可中断"之前，开关必须保持 false（媒体入口随之消失，
   *     因为 `bookMedia` 恒为空；其余功能不受影响）。
   */
  static readonly ENABLED: boolean = false;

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
   *
   * ⚠️ 不处理 `<a href>`：那是链接不是媒体，且引擎里点了只会翻页（真机实测）。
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
    return out;
  }

  /** 章标题：优先用目录名（按 resourceFile / 去锚点 href 对上），否则回落 spine href */
  private static titleFor(spine: bookParser.SpineItem, catalogs: bookParser.CatalogItem[]): string {
    const spineHref: string = spine.href;
    const spinePath: string = spineHref.startsWith('/') ? spineHref.substring(1) : spineHref;
    for (const c of catalogs) {
      const rf: string | undefined = c.resourceFile;
      if (rf !== undefined && rf.length > 0 && rf === spinePath) {
        return c.catalogName;
      }
      const href: string | undefined = c.href;
      if (href !== undefined && href.length > 0) {
        const anchor: number = href.indexOf('#');
        const bare: string = anchor >= 0 ? href.substring(0, anchor) : href;
        const barePath: string = bare.startsWith('/') ? bare.substring(1) : bare;
        if (barePath === spinePath && c.catalogName.length > 0) {
          return c.catalogName;
        }
      }
    }
    return spinePath.length > 0 ? spinePath : ('spine#' + spine.index);
  }

  /**
   * 扫整本书。**逐章串行**调 `getSpineItemContent`（解析器内部有缓存与线程模型，
   * 并发调用未验证，先用串行，代价在真机日志里量出来）。
   *
   * 返回：只含"有媒体"的章，按 spine 顺序。
   */
  static async build(handler: bookParser.BookParserHandler | null,
    catalogs: bookParser.CatalogItem[]): Promise<ChapterMedia[]> {
    const out: ChapterMedia[] = [];
    if (!MediaIndex.ENABLED || handler === null) {
      return out;
    }
    const t0: number = Date.now();
    let spineCount: number = 0;
    let itemCount: number = 0;
    let failed: number = 0;
    try {
      const spines: bookParser.SpineItem[] = handler.getSpineList();
      spineCount = spines.length;
      for (let i = 0; i < spines.length; i++) {
        let html: string = '';
        try {
          html = await handler.getSpineItemContent(i);
        } catch (e) {
          failed++;
          hilog.warn(0x0000, TAG, 'spine=%{public}d getSpineItemContent failed: %{public}s',
            i, e instanceof Error ? e.message : String(e));
          continue;
        }
        const items: MediaItem[] = MediaIndex.scanHtml(html, i);
        if (items.length === 0) {
          continue;
        }
        const cm: ChapterMedia = new ChapterMedia();
        cm.spineIndex = i;
        cm.title = MediaIndex.titleFor(spines[i], catalogs);
        cm.items = items;
        out.push(cm);
        itemCount += items.length;
      }
    } catch (e) {
      hilog.error(0x0000, TAG, 'build failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return out;
    }
    const cost: number = Date.now() - t0;
    hilog.info(0x0000, TAG,
      'build: spines=%{public}d chaptersWithMedia=%{public}d items=%{public}d failed=%{public}d costMs=%{public}d',
      spineCount, out.length, itemCount, failed, cost);
    // 逐章明细（数量少，便于真机对照"面板里该出现几项"）
    for (const cm of out) {
      let detail: string = '';
      for (const it of cm.items) {
        detail += '[' + (it.kind === MediaKind.GIF ? 'gif' : (it.kind === MediaKind.AUDIO ? 'audio' : 'video'))
          + ':' + it.href + ']';
      }
      hilog.info(0x0000, TAG, 'spine=%{public}d title=%{public}s %{public}s',
        cm.spineIndex, cm.title, detail);
    }
    return out;
  }
}
