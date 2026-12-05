/**
 * 书籍封面文件：**自带封面提取** + **用户选图落地沙箱** + **文件清理**。
 *
 * ── 为什么需要这个文件（2026-10-13，方案 C）──────────────────────────────
 * ① **自带封面**：`txt` 没有封面，但 `epub / mobi / azw / azw3` 有。ReaderKit 的
 *    `bookParser` 已经把书封暴露出来，本文件负责"导入时取出来 → 落成沙箱文件 →
 *    把**路径**写进 `Books.builtinCoverUrl`"。
 * ② **用户选图落地**：`pickerAvatar()` 返回的是**相册媒体 URI**，
 *    `photoViewPicker.ets:29-32` 的头注释已点名隐患（SDK 原文「can be used only by
 *    calling photoAccessHelper.getAssets」，而调用方直接拿它当图片地址）。
 *    真机症状：选完图预览位**不刷新**（首帧解码失败），退出重进才显示。
 *    ⇒ 选完立刻拷进沙箱，用**沙箱 URI** 去显示/落库：
 *      · 官方 FAQ `faqs-arkui-154`：「Image组件不能直接传入应用沙箱路径，
 *        需要传入应用沙箱URI」；
 *      · 沙箱文件无权限时序问题、也不会因相册授权过期而失效。
 * ③ **清理**：删书时把该书的封面文件真删掉（只删本模块管理的 `covers/` 目录）。
 *
 * ── 目录约定 ───────────────────────────────────────────────────────────────
 * 封面统一放 `<书籍文件所在目录>/covers/`（即 `filesDir/covers/`），命名：
 *   · 自带封面（epub / mobi / azw / azw3，2026-12-05 起走自己的提取器）：
 *     `<书籍文件名净化后>.<内容指纹 8 位>.<扩展名>`
 *     —— 带内容指纹 ⇒ 两本书即便书名净化后相同、封面不同，也不会共用一个文件、互相覆盖；
 *   · 自定义图：`custom_<时间戳>.<扩展名>`
 * 存**路径**给 `builtinCoverUrl`、存**URI** 给 `customCoverUrl`（历史契约不变）。
 *
 * ── 2026-12-05：epub / mobi / azw / azw3 的封面不再经过 ReaderKit ─────────────
 * 原因见 `common/format/EpubZipCover.ets` 文件头。一句话：ReaderKit 的默认解析器是**全局共享**的，
 * 导入 / 听书 / 阅读页互相抢绑定 ⇒ 取到别人的封面；2026-12-02 只让「导入与导入之间」排队。
 * 现在四种格式都自己读文件（epub 见 `EpubZipCover.ets`，mobi 系见 `MobiCover.ets`），不碰共享解析器。
 * PDF / DOCX 的封面本来就不经过 ReaderKit（系统 PDF 服务渲染首页 / 解压读缩略图），不受影响。
 * 回退：`OWN_COVER_EXTRACTOR = false` ⇒ 四种格式回到下面的 ReaderKit 通路。
 */

import fs from '@ohos.file.fs'
import { common } from '@kit.AbilityKit'
import { fileUri } from '@kit.CoreFileKit'
import { bookParser } from '@kit.ReaderKit'
import { AppUtil } from '@pura/harmony-utils'
import { ByteSource, extractEpubCover, crc32, crcHex } from '../format/EpubZipCover'
import { extractMobiCover } from '../format/MobiCover'

/**
 * **epub / mobi / azw / azw3 的封面走自己的提取器**（2026-12-05）。`false` = 回到旧的 ReaderKit 通路
 * （一键回退点）。回退后要验证：导入这四种格式能取到自带封面；日志重新出现 ReaderKit 通路那几条。
 */
const OWN_COVER_EXTRACTOR: boolean = true

/**
 * 自带封面提取总开关。
 * `false` = **完全回到旧行为**（导入不写 `builtinCoverUrl`，渲染端因该列为空而
 * 自动等价于"三层" ⇒ 行为与本次改造前逐字一致）。回退只需改这一行。
 */
const EXTRACT_LOCAL_COVER: boolean = true

/** 支持从文件里提取封面的扩展名（`txt` 没有封面，不在列表里 ⇒ 天然跳过） */
const COVER_BOOK_EXT: string[] = ['.epub', '.mobi', '.azw', '.azw3']

/**
 * 单次提取的超时（ms）。ReaderKit 的 `getDefaultHandler` 会解析整本书，
 * 超大 epub 可能较慢；导入是**逐本 await** 的（`IndexShelf.pickLocalBooks:718-723`），
 * 不能让它无限期拖住导入进度 ⇒ 超时即当作"这本书没有自带封面"，静默继续。
 */
const EXTRACT_TIMEOUT_MS: number = 5000

/** 封面文件大小上限（异常/损坏的书可能给出巨大 buffer，直接放弃而不是写盘） */
const MAX_COVER_BYTES: number = 16 * 1024 * 1024

/** 目录名 */
const COVER_DIR_NAME: string = 'covers'

// ── 基础工具 ────────────────────────────────────────────────────────────────

function errMsg(e: Object): string {
  return e instanceof Error ? e.message : String(e)
}

/**
 * 目录不存在则递归创建。
 * 语义定案（2026-11-09 真机探针）：`accessSync` 对不存在的路径**返回 false、不抛异常**
 * （SDK `@ohos.file.fs.d.ts:131` 签名 `: boolean`；hilog [AccessProbe] 实证
 * `RETURNED false (no throw)`）⇒ 直接读返回值判断即可；try/catch 为无害双保险。
 */
function ensureDir(dir: string): void {
  let exists: boolean = false
  try {
    exists = fs.accessSync(dir)
  } catch (e) {
    exists = false
  }
  if (!exists) {
    fs.mkdirSync(dir, true)
  }
}

/** 从书籍文件路径推出封面目录：`/…/files/书.epub` ⇒ `/…/files/covers` */
function coversDirOfBook(bookPath: string): string {
  const slash: number = bookPath.lastIndexOf('/')
  const dir: string = slash > 0 ? bookPath.substring(0, slash) : bookPath
  return dir + '/' + COVER_DIR_NAME
}

/** 选图落地用的封面目录（沙箱 `filesDir/covers`） */
function coversDirApp(): string {
  try {
    // 走 AppUtil 而不是模块级 getContext()：`EntryAbility.onCreate` 已 init ⇒ 确定性
    // （理由与 `FileHandler.doSeed:133-136` 完全相同）
    const ctx: common.Context = AppUtil.getContext() as common.Context
    return ctx.filesDir + '/' + COVER_DIR_NAME
  } catch (e) {
    console.error('BookCover.coversDirApp failed: ' + errMsg(e as Object))
    return ''
  }
}

/**
 * 按文件头魔数判断图片格式。
 * 只用于**给落盘文件起一个可读的扩展名**；Image 解码看内容不看后缀，
 * 所以猜错也只是文件名不好看，不影响显示。
 */
function sniffImageExt(head: Uint8Array): string {
  const n: number = head.length
  if (n >= 3 && head[0] === 0xFF && head[1] === 0xD8 && head[2] === 0xFF) {
    return 'jpg'
  }
  if (n >= 8 && head[0] === 0x89 && head[1] === 0x50 && head[2] === 0x4E && head[3] === 0x47) {
    return 'png'
  }
  if (n >= 6 && head[0] === 0x47 && head[1] === 0x49 && head[2] === 0x46) {
    return 'gif'
  }
  if (n >= 12 && head[0] === 0x52 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x46
    && head[8] === 0x57 && head[9] === 0x45 && head[10] === 0x42 && head[11] === 0x50) {
    return 'webp'
  }
  if (n >= 2 && head[0] === 0x42 && head[1] === 0x4D) {
    return 'bmp'
  }
  return 'jpg'
}

/** 文件名净化：去掉路径分隔符 / Windows 非法字符 / 换行 / 空格 */
function sanitizeStem(name: string): string {
  let s: string = name.replace(/[\/\\:*?"<>|\r\n\t ]/g, '_')
  s = s.replace(/^\.+/, '')
  if (s.length > 60) {
    s = s.substring(0, 60)
  }
  return s === '' ? 'cover_' + Date.now() : s
}

/** URI / 路径取扩展名（不含点）；未知返回 jpg */
function extOfPath(uri: string): string {
  const dot: number = uri.lastIndexOf('.')
  if (dot < 0 || dot < uri.lastIndexOf('/')) {
    return 'jpg'
  }
  const ext: string = uri.substring(dot + 1).toLowerCase()
  const known: string[] = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif']
  return known.includes(ext) ? ext : 'jpg'
}

/** 把 ArrayBuffer 写成一个封面文件，返回**沙箱绝对路径** */
function saveBytes(dir: string, stem: string, buffer: ArrayBuffer): string {
  ensureDir(dir)
  const headLen: number = Math.min(16, buffer.byteLength)
  const head: Uint8Array = new Uint8Array(buffer, 0, headLen)
  const ext: string = sniffImageExt(head)
  const path: string = dir + '/' + stem + '.' + ext
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
  try {
    fs.writeSync(file.fd, buffer)
  } finally {
    try {
      fs.closeSync(file)
    } catch (e) {
      // 已关闭则忽略
    }
  }
  return path
}

function isCoverBook(bookPath: string): boolean {
  const lower: string = bookPath.toLowerCase()
  for (const ext of COVER_BOOK_EXT) {
    if (lower.endsWith(ext)) {
      return true
    }
  }
  return false
}

/**
 * 设备上的字节源（给 `EpubZipCover` 用）。
 *
 * ⚠️ 每次按位置读都**新开一个句柄**：`fs.readSync` 的 `offset` 是相对**当前文件指针**的
 * （SDK `@ohos.file.fs.d.ts:5691`「current filePointer plus offset」），新句柄指针为 0 ⇒ 定位确定。
 * 每本书只读三四次（文件尾 / 中央目录 / 两三个条目），开销可忽略。
 */
class FileByteSource implements ByteSource {
  private path: string
  private cachedSize: number = -1

  constructor(path: string) {
    this.path = path
  }

  size(): number {
    if (this.cachedSize < 0) {
      this.cachedSize = fs.statSync(this.path).size
    }
    return this.cachedSize
  }

  read(offset: number, length: number): Uint8Array {
    if (offset < 0 || length < 0 || offset + length > this.size()) {
      return new Uint8Array(0)
    }
    const buf: ArrayBuffer = new ArrayBuffer(length)
    const file: fs.File = fs.openSync(this.path, fs.OpenMode.READ_ONLY)
    try {
      const got: number = fs.readSync(file.fd, buf, { offset: offset, length: length })
      return new Uint8Array(buf, 0, got)
    } finally {
      try {
        fs.closeSync(file)
      } catch (e) {
        // 已关闭则忽略
      }
    }
  }
}

/** `Uint8Array` → 独占的 `ArrayBuffer`（去掉对更大缓冲区的视图引用） */
function toBuffer(bytes: Uint8Array): ArrayBuffer {
  const ab: ArrayBuffer = new ArrayBuffer(bytes.byteLength)
  new Uint8Array(ab).set(bytes)
  return ab
}

/**
 * ══════════════════════════════════════════════════════════════════════════
 * **解析器串台防护**（2026-12-02 封面错位修复 · 缺陷 C）
 * ══════════════════════════════════════════════════════════════════════════
 * ── 旧实现为什么会产生"错的封面"而不是"没有封面" ─────────────────────────────
 * 旧 `handlerWithTimeout()` 在 5s 时 `resolve(null)` 就算放弃 —— 但**底层解析继续在跑**。
 * `bookParser.getDefaultHandler()` 是共享的默认解析器实例，工程自己留过记录：
 *   「`releaseBook()` 会连带作废 TtsEngine 手里的 `BookParserHandler`」
 *   （`tts/TtsEngine.ets:1718-1719`）
 * ⇒ 上一本还在解析时就去解析下一本，拿到的 handler 可能**仍绑在上一本上**，
 *   于是 `getBookContent(-1, rel)` 取到**上一本的封面字节**，写进**下一本的文件名**。
 *   用户看到的就是"封面错位"，而且错得很随机。
 *
 * ── 新做法：串台窗口从结构上消除 ─────────────────────────────────────────────
 * 关键洞察：**"本书没有封面"是可接受的，"本书拿到别人的封面"不可接受。**
 * 所以超时语义改成：
 *   · 超时只表示**本书这次不取封面**（`inflight` 仍保留）；
 *   · 下一本进来时，**先 `await` 上一次真正 settle**，然后才发起自己的解析。
 * ⇒ 任何时刻都只有"一个已结束的解析 + 一个新的解析"，不存在两个在飞。
 *
 * ── 为什么不依赖"校验 handler 归属" ─────────────────────────────────────────
 * SDK 未提供 handler → 书路径的反查接口（`BookParserHandler` 只有
 * `getBookInfo/getCatalogList/getSpineList/getSpineItemContent/getResourceContent/
 * getDomPosByCatalogHref/getAbsoluteResourcePath`，见
 * `@hms.core.readerservice.bookParser.d.ts:28-136`），
 * `getAbsoluteResourcePath()` 是否包含书路径**未验证**。⇒ 用"串行化"这种
 * 不依赖未验证行为的做法，结论确定。
 *
 * ── 死锁兜底 ───────────────────────────────────────────────────────────────
 * 若上一次解析**永不 settle**（原生挂死），下一本最多等 `HARD_WAIT_MS`；
 * 等不到就**本书放弃封面**（返回 null），但 `inflight` 依旧保留 ——
 * 后面每一本都会再试等一次，一旦它终于结束就自动恢复。
 * ⇒ 既不会死锁导入，也永远不会拿到串台的封面。
 */
let inflight: Promise<bookParser.BookParserHandler> | null = null

/** 等上一次解析结束的硬上限：超了就本书不取封面（宁缺勿错） */
const HARD_WAIT_MS: number = 30000

function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms)
  })
}

/**
 * 等到"上一次解析真正结束"。
 * @returns true = 已结束（可以安全发起新的解析）；false = 硬上限内仍未结束（本次放弃封面）
 */
async function waitPrevSettled(): Promise<boolean> {
  const prev: Promise<bookParser.BookParserHandler> | null = inflight
  if (prev === null) {
    return true
  }
  // 包一层：无论成功失败都算"已结束"（失败本身不污染下一本）
  const settled: Promise<boolean> = prev.then((): boolean => true, (): boolean => true)
  const timedOut: Promise<boolean> = sleepMs(HARD_WAIT_MS).then((): boolean => false)
  const ok: boolean = await Promise.race([settled, timedOut])
  if (ok) {
    inflight = null
  }
  return ok
}

/**
 * 取**本书**的解析器（带串台防护 + 取封面超时）。
 *
 * @returns handler；`null` = 本次不取封面（超时 / 上一本仍未结束 / 解析失败）
 */
async function acquireHandler(bookPath: string): Promise<bookParser.BookParserHandler | null> {
  if (!(await waitPrevSettled())) {
    console.warn('BookCover: previous parse still running, skip cover (avoid mismatch)')
    return null
  }
  const p: Promise<bookParser.BookParserHandler> = bookParser.getDefaultHandler(bookPath)
  inflight = p
  // 本次最多等 EXTRACT_TIMEOUT_MS 用于"取封面"；超时**不取消** inflight —— 下一本会先等它
  const okP: Promise<bookParser.BookParserHandler | null> =
    p.then((h: bookParser.BookParserHandler): bookParser.BookParserHandler | null => h,
      (e: Object): bookParser.BookParserHandler | null => {
        console.warn('BookCover: getDefaultHandler rejected: ' + errMsg(e))
        return null
      })
  const timeoutP: Promise<bookParser.BookParserHandler | null> =
    sleepMs(EXTRACT_TIMEOUT_MS).then((): bookParser.BookParserHandler | null => null)
  const h: bookParser.BookParserHandler | null = await Promise.race([okP, timeoutP])
  if (h === null) {
    // 超时或失败：inflight 仍指向那个在飞的 promise，交给下一本 await
    return null
  }
  inflight = null
  return h
}

class BookCoverUtil {
  /**
   * 提取书籍**自带封面**并落盘。
   *
   * @param bookPath 沙箱内的书籍文件绝对路径（必须在**拷贝完成之后**调用）
   * @param bookName 书籍文件名（仅用于给封面文件命名）
   * @returns 封面文件**沙箱绝对路径**；无封面/失败/超时 一律返回 `''`
   *
   * ⚠️ 调用方必须把返回值当"可空"处理：本方法**永不抛异常**，
   *    失败只是没有自带封面（渲染回落默认封面），绝不能影响导入本身。
   */
  async extractBuiltinCover(bookPath: string, bookName: string): Promise<string> {
    if (!EXTRACT_LOCAL_COVER || bookPath === '') {
      return ''
    }
    if (!isCoverBook(bookPath)) {
      // txt 等：本来就没有封面，静默跳过（这是正常路径，不是错误）
      return ''
    }
    // ★ 2026-12-05：epub / mobi / azw / azw3 走自己的提取器，**不碰 ReaderKit 的共享解析器**（见文件头）。
    //   结果要么是「这本书里经校验过的封面」，要么是没有 —— 不存在拿到别人封面的可能。
    if (OWN_COVER_EXTRACTOR) {
      const lower: string = bookPath.toLowerCase()
      if (lower.endsWith('.epub')) {
        return this.extractOwnCover(bookPath, bookName, true)
      }
      if (lower.endsWith('.mobi') || lower.endsWith('.azw') || lower.endsWith('.azw3')) {
        return this.extractOwnCover(bookPath, bookName, false)
      }
    }
    // ↓ 旧的 ReaderKit 通路：`OWN_COVER_EXTRACTOR = true` 时到不了这里（四种格式都在上面返回），
    //   只作一键回退用。
    const started: number = Date.now()
    try {
      const handler: bookParser.BookParserHandler | null = await acquireHandler(bookPath)
      if (handler === null) {
        console.warn('BookCover: no handler (timeout/fail/busy), skip: ' + bookName)
        return ''
      }
      const info: bookParser.BookInfo = handler.getBookInfo()
      const rel: string = info.bookCoverImage ?? ''
      if (rel === '') {
        console.info('BookCover: no embedded cover: ' + bookName)
        return ''
      }
      // spineIndex 传 -1 = 取书封。官方 `reader-book-parser` 原文：
      // 「如果传负数，如-1，代表获取书封」
      const buffer: ArrayBuffer = handler.getResourceContent(-1, rel)
      if (buffer === undefined || buffer === null || buffer.byteLength === 0) {
        console.warn('BookCover: empty cover bytes: ' + bookName)
        return ''
      }
      if (buffer.byteLength > MAX_COVER_BYTES) {
        console.warn('BookCover: cover too large (' + buffer.byteLength + '), skip: ' + bookName)
        return ''
      }
      const path: string = saveBytes(coversDirOfBook(bookPath), sanitizeStem(bookName), buffer)
      console.info('BookCover: extracted ' + bookName + ' -> ' + path
        + ' (' + buffer.byteLength + ' bytes, ' + (Date.now() - started) + 'ms)')
      return path
    } catch (e) {
      // 解析失败（格式不支持/文件损坏/1017xxxx 错误码）⇒ 没有自带封面，不影响导入
      console.error('BookCover: extract failed for ' + bookName + ': ' + errMsg(e as Object))
      return ''
    }
  }

  /**
   * 自己读文件取封面并落盘：`isEpub` 决定用 EPUB（ZIP + OPF）还是 MOBI 系（PDB + EXTH）提取器。
   * 永不抛异常；取不到一律返回 `''`（渲染回落默认封面），绝不影响导入。
   */
  private extractOwnCover(bookPath: string, bookName: string, isEpub: boolean): string {
    const started: number = Date.now()
    const kind: string = isEpub ? 'epub' : 'mobi'
    try {
      const source: FileByteSource = new FileByteSource(bookPath)
      const bytes: Uint8Array | null = isEpub
        ? extractEpubCover(source, MAX_COVER_BYTES)
        : extractMobiCover(source, MAX_COVER_BYTES)
      if (bytes === null || bytes.byteLength === 0) {
        console.info('BookCover: own extractor (' + kind + '): no cover for ' + bookName
          + ' (' + (Date.now() - started) + 'ms)')
        return ''
      }
      // 文件名带内容指纹（见文件头「目录约定」）
      const path: string = saveBytes(coversDirOfBook(bookPath),
        sanitizeStem(bookName) + '.' + crcHex(crc32(bytes)), toBuffer(bytes))
      console.info('BookCover: extracted ' + bookName + ' -> ' + path
        + ' (' + bytes.byteLength + ' bytes, ' + (Date.now() - started) + 'ms, ' + kind + ' own)')
      return path
    } catch (e) {
      console.error('BookCover: own extract failed for ' + bookName + ': ' + errMsg(e as Object))
      return ''
    }
  }

  /**
   * 用户选中的图片 → 落地沙箱，返回**沙箱 URI**（可直接给 `Image`，也可直接存库）。
   *
   * 失败时**回退返回原始 URI**（= 旧行为），保证最坏情况只是回到改造前的表现。
   */
  async importPickedImage(uri: string): Promise<string> {
    if (uri === '') {
      return ''
    }
    try {
      const dir: string = coversDirApp()
      if (dir === '') {
        return uri
      }
      ensureDir(dir)
      const dst: string = dir + '/custom_' + Date.now() + '.' + extOfPath(uri)
      // src 用 URI 直接 open：工程先例 `FileHandler.CopyFile:65`
      // （picker 返回的 `file://docs/…` 同样直接 openSync）
      const src: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY)
      try {
        await fs.copyFile(src.fd, dst, 0)
      } finally {
        try {
          fs.closeSync(src)
        } catch (e) {
          // 已关闭则忽略
        }
      }
      const local: string = fileUri.getUriFromPath(dst)
      console.info('BookCover: picked image -> ' + local)
      return local
    } catch (e) {
      console.error('BookCover: importPickedImage failed, fallback to raw uri: ' + errMsg(e as Object))
      return uri
    }
  }

  /**
   * 删除封面文件。**只删本模块目录（`/covers/`）下的文件** ——
   * 用户自选的历史封面可能是 `datashare://` 等外部资源，绝不能误删。
   *
   * @param pathOrUri 沙箱路径（`builtinCoverUrl`）或沙箱 URI（`customCoverUrl`）
   */
  removeCoverFile(pathOrUri: string): void {
    if (pathOrUri === undefined || pathOrUri === null || pathOrUri === '') {
      return
    }
    let path: string = pathOrUri
    if (path.startsWith('file://')) {
      // 沙箱 URI 形态：file://<bundleName>/data/storage/... ⇒ 取 bundleName 之后的绝对路径
      const slash: number = path.indexOf('/', 'file://'.length)
      if (slash < 0) {
        return
      }
      path = path.substring(slash)
    }
    if (path.indexOf('/' + COVER_DIR_NAME + '/') < 0) {
      return
    }
    try {
      fs.unlinkSync(path)
      console.info('BookCover: removed ' + path)
    } catch (e) {
      // 文件不存在 / 已被删 ⇒ 忽略
    }
  }

  /** 给 UI 层用的目录（自定义封面落地目录），保证 `<filesDir>/covers` 存在 */
  ensureCustomDir(): string {
    const dir: string = coversDirApp()
    if (dir !== '') {
      try {
        ensureDir(dir)
      } catch (e) {
        console.error('BookCover.ensureCustomDir failed: ' + errMsg(e as Object))
      }
    }
    return dir
  }
}

const bookCover = new BookCoverUtil()
export default bookCover as BookCoverUtil
