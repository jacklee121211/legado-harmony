/**
 * EPUB 媒体字节缓存（v1）—— 把书里的动图/音频/视频取出来落成沙箱文件。
 *
 * ── 为什么必须有这一层
 * ReaderKit 的排版引擎丢弃 `<audio>/<video>`（真机实测：既不渲染也不取资源，见 `MediaIndex`
 * 文件头），所以播放必须由 App 自己来；而 ArkUI 的 `Image` / `Video` / `AVPlayer` 都吃
 * **文件 / 沙箱 URI**，不吃"书内 zip 条目"。中间的取字节 + 落盘就是本类。
 *
 * ── 取字节的唯一来源（官方声明）
 * `bookParser.BookParserHandler.getResourceContent(spineIndex, filePath): ArrayBuffer`
 *   SDK `@hms.core.readerservice.bookParser.d.ts:102`
 *   「@param { string } filePath - The path of resource in spine item.」
 * ⇒ 直接传章节 HTML 里写的那个相对路径（例如 `media/beep.mp3`）即可，无需自己解 zip。
 *
 * ── 落盘位置
 * `<filesDir>/media_cache/<书指纹>/<扁平化文件名>`
 * · 按**书**分目录：文件名在不同书里可能重名（`cover.jpg`），混放会串书；
 * · 文件已存在 ⇒ 直接返回（同一本书重复打开不再解一次）；
 * · 删书/换书不管：`filesDir` 属于应用数据，随 App 卸载/清数据一起清；单条体积小（几十 KB~几 MB）。
 *
 * ── 一键回退
 * `MediaCache.ENABLED = false` ⇒ `ensure()` 恒返回空串，播放入口自然失效。
 */
import { bookParser } from '@kit.ReaderKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'MediaCache';

export class MediaCache {
  /** 一键回退：false ⇒ 不取字节、不落盘（播放功能整体失效，行为回到改造前） */
  static readonly ENABLED: boolean = true;

  /** 缓存根目录名（在 `context.filesDir` 下） */
  static readonly DIR: string = 'media_cache';

  /** 书指纹：对书路径做 FNV-1a，16 进制 8 位。同一本书恒定，不同书不同 */
  static bookKey(bookPath: string): string {
    let h: number = 0x811c9dc5;
    for (let i = 0; i < bookPath.length; i++) {
      h = h ^ bookPath.charCodeAt(i);
      // FNV 素数 16777619，用移位避免 32 位溢出语义问题
      h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
    }
    const s: string = h.toString(16);
    return ('00000000' + s).substring(s.length);
  }

  /** 把 `media/anim.gif` 这类路径拍平成安全的文件名（保留扩展名） */
  static safeName(href: string): string {
    let out: string = '';
    for (let i = 0; i < href.length; i++) {
      const c: string = href.charAt(i);
      if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
        || c === '.' || c === '-' || c === '_') {
        out += c;
      } else {
        out += '_';
      }
    }
    return out.length > 0 ? out : 'media.bin';
  }

  /** 沙箱路径 → 沙箱 URI（`Image`/`Video` 吃这个形态；官方原文见 CoverThumb 注释） */
  static uriOf(path: string): string {
    if (path.length === 0) {
      return '';
    }
    try {
      return fileUri.getUriFromPath(path);
    } catch (e) {
      hilog.warn(0x0000, TAG, 'getUriFromPath failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return '';
    }
  }

  /** 缓存文件是否已存在（不做 IO 以外的副作用） */
  static exists(path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    try {
      return fs.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  /**
   * 书内容的**版本指纹**（2026-11-26 新增，修"缓存永不失效"）。
   *
   * ── 为什么必须有它（真机实测抓到的真 bug）
   * 旧实现只用 `bookKey(bookPath)` 分目录，而**同名书重导入时路径不变**
   *   ⇒ 命中旧缓存，用户看到的是**上一版文件里的媒体**。
   * 现场日志（2026-11-26 16:29，测试书换成有效多帧 GIF 之后）：
   *   `MediaCache: cache hit: …/media_cache/c50cf416/.._Images_anim.gif`
   *   ⇒ 真机显示的仍是旧的一帧黑图，误以为"我们的播放器不支持动图"。
   *
   * 修法：把书的 **mtime + size** 并进目录名 ⇒ 书文件一变，指纹就变，缓存自然失效。
   * ⚠️ 必须是"书文件"的 mtime，不是媒体文件的（媒体在 zip 里，拿不到独立 mtime）。
   *
   * @returns 形如 `v<size>-<mtimeMs>`；stat 失败时回落 `v0`（保守：仍可用旧缓存，
   *          但至少不会崩；正常路径不会走到）
   */
  static versionKey(bookPath: string): string {
    try {
      const st = fs.statSync(bookPath);
      const mt: number = Math.round(st.mtime * 1000); // mtime 单位是秒
      return 'v' + st.size + '-' + mt;
    } catch (e) {
      hilog.warn(0x0000, TAG, 'stat(book) failed, version=v0: %{public}s',
        e instanceof Error ? e.message : String(e));
      return 'v0';
    }
  }

  /**
   * 清掉**同一本书**的其它版本目录（防止反复重导入把缓存越堆越大）。
   *
   * ⚠️ 只在 `<filesDir>/media_cache/<bookKey>/` 这一层里删，
   *   **绝不动别的书的目录**（不同书 = 不同 bookKey）。
   */
  private static pruneOldVersions(bookDir: string, keepVer: string): void {
    let names: string[] = [];
    try {
      names = fs.listFileSync(bookDir);
    } catch (e) {
      return; // 目录还不存在 / 读不了：什么都不做
    }
    for (const n of names) {
      if (n === keepVer) {
        continue;
      }
      try {
        fs.rmdirSync(bookDir + '/' + n);
        hilog.info(0x0000, TAG, 'pruned stale version: %{public}s', n);
      } catch (e) {
        // 删不掉就留着（不影响正确性，只是占空间）
      }
    }
  }

  /**
   * 确保媒体已落盘，返回**沙箱绝对路径**（失败返回空串）。
   *
   * @param handler    解析器（`BookHandler`，须已 `registerBookParser` 就绪）
   * @param ctx        UIAbilityContext（取 `filesDir`）
   * @param spineIndex 章下标（与 `pageRange.resourceIndex` 同一坐标系）
   * @param href       章节 HTML 里写的相对路径
   * @param bookPath   当前书的沙箱路径（算书指纹 + 版本指纹）
   */
  static async ensure(handler: bookParser.BookParserHandler | null,
    ctx: common.UIAbilityContext, spineIndex: number, href: string,
    bookPath: string): Promise<string> {
    if (!MediaCache.ENABLED || handler === null || href.length === 0) {
      return '';
    }
    // 两级：<filesDir>/media_cache/<书指纹>/<版本指纹>/<扁平文件名>
    //   书指纹 = 同一本书；版本指纹 = 这本书的**这一版文件**（mtime+size）
    const bookDir: string = ctx.filesDir + '/' + MediaCache.DIR + '/' + MediaCache.bookKey(bookPath);
    const ver: string = MediaCache.versionKey(bookPath);
    const dir: string = bookDir + '/' + ver;
    const dst: string = dir + '/' + MediaCache.safeName(href);
    if (MediaCache.exists(dst)) {
      hilog.info(0x0000, TAG, 'cache hit: %{public}s', dst);
      return dst;
    }
    let buf: ArrayBuffer;
    try {
      buf = handler.getResourceContent(spineIndex, href);
    } catch (e) {
      hilog.error(0x0000, TAG, 'getResourceContent failed spine=%{public}d href=%{public}s: %{public}s',
        spineIndex, href, e instanceof Error ? e.message : String(e));
      return '';
    }
    if (buf === undefined || buf.byteLength <= 0) {
      hilog.warn(0x0000, TAG, 'empty resource spine=%{public}d href=%{public}s', spineIndex, href);
      return '';
    }
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      // 新版本落盘成功后再清旧版本（顺序不能反：先删后写，写失败就两头空）
      MediaCache.pruneOldVersions(bookDir, ver);
      const f = fs.openSync(dst, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, buf);
      fs.closeSync(f);
    } catch (e) {
      hilog.error(0x0000, TAG, 'write failed %{public}s: %{public}s', dst,
        e instanceof Error ? e.message : String(e));
      return '';
    }
    hilog.info(0x0000, TAG, 'extracted spine=%{public}d href=%{public}s bytes=%{public}d path=%{public}s',
      spineIndex, href, buf.byteLength, dst);
    return dst;
  }
}
