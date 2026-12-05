/**
 * EPUB 自带封面提取 —— **纯计算**（2026-12-05，彻底治理「导入封面错位」）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、为什么要自己读 EPUB（而不是继续用 ReaderKit 取封面）
 * ════════════════════════════════════════════════════════════════════════════
 * 旧做法：`bookParser.getDefaultHandler(path)` 拿到解析器，再 `getBookInfo().bookCoverImage`
 * + `getResourceContent(-1, rel)` 取封面字节。
 * 问题：SDK 的 `bookParser` 模块**只导出这一个函数**
 * （`@hms.core.readerservice.bookParser.d.ts:418`），拿到的是**全局共享**的默认解析器 ——
 * 同一时刻只能绑定一本书，而导入、书架听书、阅读页都在用它。谁的绑定落在中间，
 * 谁就取到**另一本书的封面**（工程自己的真机记录：`tts/TtsEngine.ets:1917`
 * 「releaseBook() 会连带作废 TtsEngine 手里的 BookParserHandler」）。
 * 2026-12-02 的修复只让「导入与导入之间」排队；导入与听书 / 阅读页之间仍会互相抢。
 * 另外它要解析整本书，大书动辄超过 5 秒，超时就丢封面。
 *
 * ⇒ EPUB 本身就是一个 ZIP + 一个描述文件（OPF），封面就是其中一张图。自己读：
 *   · 不碰共享解析器 ⇒ 谁也串不了台；
 *   · 只读几百 KB ⇒ 大书也秒出封面，没有超时问题；
 *   · 解压后校验 CRC-32 ⇒ 能证明「拿到的就是这本书里的这个条目」，校验不过就不要。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、本文件的边界
 * ════════════════════════════════════════════════════════════════════════════
 *   · **不 import 任何平台模块**（不依赖 ReaderKit / fs / zlib）⇒ 可在电脑上用脚本直接测试
 *     （`scripts/tests/epub-cover.test.mjs`）；
 *   · 文件读取经 `ByteSource` 抽象，设备上由 `BookCover.ets` 用 `fs` 实现；
 *   · 解压（DEFLATE）、CRC-32、UTF-8 解码都是本文件里的纯实现，不依赖未验证的平台行为；
 *   · 只支持 ZIP 的 store(0) / deflate(8) 两种条目（EPUB 规范要求；其余一律视为取不到）。
 *
 * 口径：**「没有封面」可以接受，「拿到别人的 / 错的封面」不可接受** ⇒ 任何一步对不上就返回 null。
 *
 * 回退：`BookCover.EPUB_OWN_EXTRACTOR = false` ⇒ epub 回到旧的 ReaderKit 通路（本文件不删）。
 */

/** ZIP 中央目录里的一个条目 */
export interface ZipEntry {
  name: string;
  method: number;
  crc: number;
  csize: number;
  usize: number;
  offset: number;
}

/** 随机读字节源（设备上由 `fs` 实现；测试里由内存实现） */
export interface ByteSource {
  size(): number;
  read(offset: number, length: number): Uint8Array;
}

/** OPF `<item>` */
interface OpfItem {
  id: string;
  href: string;
  mediaType: string;
  properties: string;
}

const SIG_EOCD: number = 0x06054b50;
const SIG_CD: number = 0x02014b50;
const SIG_LH: number = 0x04034b50;
const SIG_Z64_LOC: number = 0x07064b50;
const SIG_Z64_EOCD: number = 0x06064b50;

/** 中央目录大小上限：超过说明文件结构异常（正常 EPUB 的目录只有几 KB 到几十 KB） */
const MAX_CD_BYTES: number = 4 * 1024 * 1024;
/** 描述文件（container / OPF / XHTML）大小上限 */
const MAX_TEXT_BYTES: number = 4 * 1024 * 1024;

// ════════════════════════════════════════════════════════════════════════════
// 一、基础：小端整数 / 字节串 / CRC-32
// ════════════════════════════════════════════════════════════════════════════

function u16(b: Uint8Array, o: number): number {
  return new DataView(b.buffer, b.byteOffset, b.byteLength).getUint16(o, true);
}

function u32(b: Uint8Array, o: number): number {
  return new DataView(b.buffer, b.byteOffset, b.byteLength).getUint32(o, true);
}

function buildCrcTable(): number[] {
  const t: number[] = [];
  for (let n = 0; n < 256; n++) {
    let c: number = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    t.push(c >>> 0);
  }
  return t;
}

const CRC_TABLE: number[] = buildCrcTable();

/** 标准 CRC-32（ZIP / PNG 用的那个），返回无符号 32 位 */
export function crc32(data: Uint8Array): number {
  let c: number = 0xFFFFFFFF;
  for (let i = 0; i < data.length; i++) {
    c = CRC_TABLE[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) >>> 0;
}

/** 8 位十六进制（给封面文件名当内容指纹） */
export function crcHex(c: number): string {
  let s: string = '';
  for (let i = 7; i >= 0; i--) {
    s += ((c >>> (i * 4)) & 0xF).toString(16);
  }
  return s;
}

/** 严格 UTF-8 解码；遇到非法序列返回 null（调用方回落 latin-1） */
function decodeUtf8(b: Uint8Array): string | null {
  let s: string = '';
  let i: number = 0;
  while (i < b.length) {
    const c: number = b[i];
    if (c < 0x80) {
      s += String.fromCharCode(c);
      i++;
    } else {
      let n: number = 0;
      let cp: number = 0;
      if ((c & 0xE0) === 0xC0) {
        n = 1;
        cp = c & 0x1F;
      } else if ((c & 0xF0) === 0xE0) {
        n = 2;
        cp = c & 0x0F;
      } else if ((c & 0xF8) === 0xF0) {
        n = 3;
        cp = c & 0x07;
      } else {
        return null;
      }
      if (i + n >= b.length) {
        return null;
      }
      for (let k = 1; k <= n; k++) {
        const cc: number = b[i + k];
        if ((cc & 0xC0) !== 0x80) {
          return null;
        }
        cp = (cp << 6) | (cc & 0x3F);
      }
      if (n === 1 && cp < 0x80) {
        return null;
      }
      if (n === 2 && cp < 0x800) {
        return null;
      }
      if (n === 3 && cp < 0x10000) {
        return null;
      }
      if (cp > 0xFFFF) {
        const v: number = cp - 0x10000;
        s += String.fromCharCode(0xD800 + (v >>> 10), 0xDC00 + (v & 0x3FF));
      } else {
        s += String.fromCharCode(cp);
      }
      i += n + 1;
    }
  }
  return s;
}

function decodeLatin1(b: Uint8Array): string {
  let s: string = '';
  for (let i = 0; i < b.length; i++) {
    s += String.fromCharCode(b[i]);
  }
  return s;
}

/**
 * ZIP 条目名解码。合法 UTF-8 ⇒ 按 UTF-8（纯 ASCII 时与 latin-1 等价）；
 * 否则按 latin-1 逐字节映射（老工具用本地编码写文件名时至少不丢字节）。
 */
function decodeName(b: Uint8Array): string {
  const s: string | null = decodeUtf8(b);
  return s !== null ? s : decodeLatin1(b);
}

// ════════════════════════════════════════════════════════════════════════════
// 二、DEFLATE 解压（RFC 1951，纯实现）
// ════════════════════════════════════════════════════════════════════════════

const MAX_BITS: number = 15;
const LEN_BASE: number[] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
  67, 83, 99, 115, 131, 163, 195, 227, 258];
const LEN_EXTRA: number[] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
const DIST_BASE: number[] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513,
  769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577];
const DIST_EXTRA: number[] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
const CL_ORDER: number[] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

/** 低位先行的位读取器；读到末尾之后再取位 ⇒ `over = true` */
class BitReader {
  data: Uint8Array;
  pos: number = 0;
  bitBuf: number = 0;
  bitCnt: number = 0;
  over: boolean = false;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  bit(): number {
    if (this.bitCnt === 0) {
      if (this.pos >= this.data.length) {
        this.over = true;
        return 0;
      }
      this.bitBuf = this.data[this.pos];
      this.pos++;
      this.bitCnt = 8;
    }
    const b: number = this.bitBuf & 1;
    this.bitBuf = this.bitBuf >>> 1;
    this.bitCnt--;
    return b;
  }

  bits(n: number): number {
    let v: number = 0;
    for (let i = 0; i < n; i++) {
      v = v | (this.bit() << i);
    }
    return v;
  }

  align(): void {
    this.bitBuf = 0;
    this.bitCnt = 0;
  }
}

/** 规范哈夫曼表：由「每个符号的码长」构建 */
class Huff {
  counts: number[] = [];
  symbols: number[] = [];
  /** true = 码长超订（非法） */
  bad: boolean = false;

  constructor(lengths: number[]) {
    for (let i = 0; i <= MAX_BITS; i++) {
      this.counts.push(0);
    }
    for (let i = 0; i < lengths.length; i++) {
      this.counts[lengths[i]]++;
    }
    let left: number = 1;
    for (let len = 1; len <= MAX_BITS; len++) {
      left = left << 1;
      left -= this.counts[len];
      if (left < 0) {
        this.bad = true;
        return;
      }
    }
    const offs: number[] = [];
    for (let i = 0; i <= MAX_BITS; i++) {
      offs.push(0);
    }
    for (let len = 1; len < MAX_BITS; len++) {
      offs[len + 1] = offs[len] + this.counts[len];
    }
    for (let sym = 0; sym < lengths.length; sym++) {
      if (lengths[sym] !== 0) {
        this.symbols[offs[lengths[sym]]] = sym;
        offs[lengths[sym]]++;
      }
    }
  }
}

function decodeSymbol(br: BitReader, h: Huff): number {
  let code: number = 0;
  let first: number = 0;
  let index: number = 0;
  for (let len = 1; len <= MAX_BITS; len++) {
    code = code | br.bit();
    const count: number = h.counts[len];
    if (code - first < count) {
      return h.symbols[index + (code - first)];
    }
    index += count;
    first = (first + count) << 1;
    code = code << 1;
  }
  return -1;
}

let fixedLit: Huff | null = null;
let fixedDist: Huff | null = null;

function ensureFixed(): void {
  if (fixedLit !== null) {
    return;
  }
  const lit: number[] = [];
  for (let i = 0; i < 144; i++) {
    lit.push(8);
  }
  for (let i = 144; i < 256; i++) {
    lit.push(9);
  }
  for (let i = 256; i < 280; i++) {
    lit.push(7);
  }
  for (let i = 280; i < 288; i++) {
    lit.push(8);
  }
  const dist: number[] = [];
  for (let i = 0; i < 30; i++) {
    dist.push(5);
  }
  fixedLit = new Huff(lit);
  fixedDist = new Huff(dist);
}

/** 读动态表的码长序列，返回 [字面量/长度表, 距离表]；非法返回 null */
function readDynamicTables(br: BitReader): Huff[] | null {
  const hlit: number = br.bits(5) + 257;
  const hdist: number = br.bits(5) + 1;
  const hclen: number = br.bits(4) + 4;
  if (hlit > 286 || hdist > 30) {
    return null;
  }
  const clLens: number[] = [];
  for (let i = 0; i < 19; i++) {
    clLens.push(0);
  }
  for (let i = 0; i < hclen; i++) {
    clLens[CL_ORDER[i]] = br.bits(3);
  }
  const clH: Huff = new Huff(clLens);
  if (clH.bad) {
    return null;
  }
  const total: number = hlit + hdist;
  const lens: number[] = [];
  while (lens.length < total) {
    const sym: number = decodeSymbol(br, clH);
    if (sym < 0 || br.over) {
      return null;
    }
    if (sym < 16) {
      lens.push(sym);
    } else {
      let val: number = 0;
      let rep: number = 0;
      if (sym === 16) {
        if (lens.length === 0) {
          return null;
        }
        val = lens[lens.length - 1];
        rep = 3 + br.bits(2);
      } else if (sym === 17) {
        rep = 3 + br.bits(3);
      } else {
        rep = 11 + br.bits(7);
      }
      if (lens.length + rep > total) {
        return null;
      }
      for (let i = 0; i < rep; i++) {
        lens.push(val);
      }
    }
  }
  if (lens.length !== total || hlit <= 256) {
    return null;
  }
  const litH: Huff = new Huff(lens.slice(0, hlit));
  const distH: Huff = new Huff(lens.slice(hlit));
  if (litH.bad || distH.bad) {
    return null;
  }
  const out: Huff[] = [litH, distH];
  return out;
}

/**
 * 解压一段**裸 DEFLATE**（ZIP 条目的压缩数据，不含 zlib 头尾）。
 * @param outSize 解压后应有的字节数（取自 ZIP 中央目录）
 * @returns 解压结果；任何不一致（输入截断 / 码非法 / 长度对不上）返回 null
 */
export function inflateRaw(src: Uint8Array, outSize: number): Uint8Array | null {
  if (outSize === 0) {
    return new Uint8Array(0);
  }
  const out: Uint8Array = new Uint8Array(outSize);
  const br: BitReader = new BitReader(src);
  let pos: number = 0;
  ensureFixed();
  const fl: Huff = fixedLit as Huff;
  const fd: Huff = fixedDist as Huff;
  let running: boolean = true;
  while (running) {
    if (br.over) {
      return null;
    }
    const last: number = br.bit();
    const type: number = br.bits(2);
    if (type === 0) {
      br.align();
      if (br.pos + 4 > br.data.length) {
        return null;
      }
      const len: number = br.data[br.pos] | (br.data[br.pos + 1] << 8);
      const nlen: number = br.data[br.pos + 2] | (br.data[br.pos + 3] << 8);
      br.pos += 4;
      if ((len ^ 0xFFFF) !== nlen || br.pos + len > br.data.length || pos + len > out.length) {
        return null;
      }
      for (let i = 0; i < len; i++) {
        out[pos++] = br.data[br.pos++];
      }
    } else if (type === 1 || type === 2) {
      let litH: Huff = fl;
      let distH: Huff = fd;
      if (type === 2) {
        const tables: Huff[] | null = readDynamicTables(br);
        if (tables === null) {
          return null;
        }
        litH = tables[0];
        distH = tables[1];
      }
      let done: boolean = false;
      while (!done) {
        const sym: number = decodeSymbol(br, litH);
        if (sym < 0 || br.over) {
          return null;
        }
        if (sym < 256) {
          if (pos >= out.length) {
            return null;
          }
          out[pos++] = sym;
        } else if (sym === 256) {
          done = true;
        } else {
          const li: number = sym - 257;
          if (li >= 29) {
            return null;
          }
          const len: number = LEN_BASE[li] + br.bits(LEN_EXTRA[li]);
          const ds: number = decodeSymbol(br, distH);
          if (ds < 0 || ds > 29 || br.over) {
            return null;
          }
          const dist: number = DIST_BASE[ds] + br.bits(DIST_EXTRA[ds]);
          if (dist > pos || pos + len > out.length) {
            return null;
          }
          let from: number = pos - dist;
          for (let i = 0; i < len; i++) {
            out[pos++] = out[from++];
          }
        }
      }
    } else {
      return null;
    }
    if (last === 1) {
      running = false;
    }
  }
  if (pos !== out.length) {
    return null;
  }
  return out;
}

// ════════════════════════════════════════════════════════════════════════════
// 三、ZIP：读中央目录、读单个条目
// ════════════════════════════════════════════════════════════════════════════

/**
 * 解析 ZIP 中央目录 ⇒ 条目名 → 条目。找不到 / 结构异常 / 越界 ⇒ null。
 * 只读取文件尾部与中央目录本身，不解压任何内容。
 */
export function listZipEntries(src: ByteSource): Map<string, ZipEntry> | null {
  const size: number = src.size();
  if (size < 22) {
    return null;
  }
  // EOCD 固定 22 字节 + 注释最多 65535 + ZIP64 定位器 20
  const tailLen: number = Math.min(size, 22 + 65535 + 20);
  const tail: Uint8Array = src.read(size - tailLen, tailLen);
  if (tail.length !== tailLen) {
    return null;
  }
  const base: number = size - tailLen;
  let eocd: number = -1;
  for (let i: number = tail.length - 22; i >= 0; i--) {
    if (u32(tail, i) === SIG_EOCD) {
      const clen: number = u16(tail, i + 20);
      if (i + 22 + clen === tail.length) {
        eocd = i;
        break;
      }
    }
  }
  if (eocd < 0) {
    return null;
  }
  let count: number = u16(tail, eocd + 10);
  let cdSize: number = u32(tail, eocd + 12);
  let cdOff: number = u32(tail, eocd + 16);
  if (count === 0xFFFF || cdSize === 0xFFFFFFFF || cdOff === 0xFFFFFFFF) {
    // ZIP64：EOCD 之前 20 字节是定位器，它指向 ZIP64 EOCD 记录
    const loc: number = eocd - 20;
    if (loc < 0 || u32(tail, loc) !== SIG_Z64_LOC) {
      return null;
    }
    const z64Off: number = u32(tail, loc + 8) + u32(tail, loc + 12) * 4294967296;
    const rec: Uint8Array = src.read(z64Off, 56);
    if (rec.length !== 56 || u32(rec, 0) !== SIG_Z64_EOCD) {
      return null;
    }
    count = u32(rec, 32) + u32(rec, 36) * 4294967296;
    cdSize = u32(rec, 40) + u32(rec, 44) * 4294967296;
    cdOff = u32(rec, 48) + u32(rec, 52) * 4294967296;
  }
  if (cdSize > MAX_CD_BYTES || cdOff + cdSize > size) {
    return null;
  }
  const cd: Uint8Array = src.read(cdOff, cdSize);
  if (cd.length !== cdSize) {
    return null;
  }
  const map: Map<string, ZipEntry> = new Map<string, ZipEntry>();
  let p: number = 0;
  let seen: number = 0;
  while (p + 46 <= cd.length && seen < count) {
    if (u32(cd, p) !== SIG_CD) {
      return null;
    }
    const nl: number = u16(cd, p + 28);
    const el: number = u16(cd, p + 30);
    const cl: number = u16(cd, p + 32);
    const end: number = p + 46 + nl + el + cl;
    if (end > cd.length) {
      return null;
    }
    const csize: number = u32(cd, p + 20);
    const usize: number = u32(cd, p + 24);
    const offset: number = u32(cd, p + 42);
    // ZIP64 扩展的条目（大小 / 偏移用 64 位存）不支持：封面很小，用不到 ⇒ 跳过该条目
    if (csize !== 0xFFFFFFFF && usize !== 0xFFFFFFFF && offset !== 0xFFFFFFFF) {
      const e: ZipEntry = {
        name: decodeName(cd.subarray(p + 46, p + 46 + nl)),
        method: u16(cd, p + 10),
        crc: u32(cd, p + 16),
        csize: csize,
        usize: usize,
        offset: offset
      };
      if (!map.has(e.name)) {
        map.set(e.name, e);
      }
    }
    seen++;
    p = end;
  }
  if (seen !== count) {
    return null;
  }
  return map;
}

/**
 * 读出并解压一个条目；**校验 CRC-32**。任何不一致返回 null。
 */
export function readZipEntry(src: ByteSource, e: ZipEntry): Uint8Array | null {
  const lh: Uint8Array = src.read(e.offset, 30);
  if (lh.length !== 30 || u32(lh, 0) !== SIG_LH) {
    return null;
  }
  const dataStart: number = e.offset + 30 + u16(lh, 26) + u16(lh, 28);
  const data: Uint8Array = src.read(dataStart, e.csize);
  if (data.length !== e.csize) {
    return null;
  }
  let out: Uint8Array | null = null;
  if (e.method === 0) {
    if (data.length !== e.usize) {
      return null;
    }
    out = data;
  } else if (e.method === 8) {
    out = inflateRaw(data, e.usize);
  }
  if (out === null) {
    return null;
  }
  // CRC 对不上 = 内容被改 / 读错位置 / 不是这个条目 ⇒ 宁缺勿错
  if (crc32(out) !== e.crc) {
    return null;
  }
  return out;
}

// ════════════════════════════════════════════════════════════════════════════
// 四、EPUB：container → OPF → 选封面
// ════════════════════════════════════════════════════════════════════════════

function pctDecode(s: string): string {
  if (s.indexOf('%') < 0) {
    return s;
  }
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s;
  }
}

function xmlUnescape(s: string): string {
  return s.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&apos;/g, '\'');
}

/** `dir + '/' + href` 规范化（去掉 `./`、`../`、空段），返回 ZIP 内的绝对路径 */
function normalizePath(dir: string, href: string): string {
  const raw: string = dir === '' ? href : dir + '/' + href;
  const segs: string[] = raw.split('/');
  const out: string[] = [];
  for (let i = 0; i < segs.length; i++) {
    const s: string = pctDecode(segs[i]);
    if (s === '' || s === '.') {
      continue;
    }
    if (s === '..') {
      if (out.length > 0) {
        out.pop();
      }
      continue;
    }
    out.push(s);
  }
  return out.join('/');
}

function dirOf(path: string): string {
  const i: number = path.lastIndexOf('/');
  return i >= 0 ? path.substring(0, i) : '';
}

/** 宽松查找：原名 → 解码后 → 遍历比较解码后的名字 */
function findEntry(entries: Map<string, ZipEntry>, path: string): ZipEntry | null {
  const direct: ZipEntry | undefined = entries.get(path);
  if (direct !== undefined) {
    return direct;
  }
  let found: ZipEntry | null = null;
  entries.forEach((e: ZipEntry, k: string): void => {
    if (found === null && pctDecode(k) === path) {
      found = e;
    }
  });
  return found;
}

function readText(entries: Map<string, ZipEntry>, src: ByteSource, path: string): string | null {
  const e: ZipEntry | null = findEntry(entries, path);
  if (e === null || e.usize > MAX_TEXT_BYTES) {
    return null;
  }
  const bytes: Uint8Array | null = readZipEntry(src, e);
  if (bytes === null) {
    return null;
  }
  const s: string | null = decodeUtf8(bytes);
  return s === null ? decodeLatin1(bytes) : s;
}

function attrOf(tag: string, name: string): string {
  const m: RegExpMatchArray | null = tag.match(new RegExp('(?:^|\\s)' + name + '\\s*=\\s*["\']([^"\']*)["\']', 'i'));
  return m === null ? '' : m[1];
}

function isImageType(mt: string): boolean {
  return mt.toLowerCase().startsWith('image/');
}

function isXhtmlItem(it: OpfItem): boolean {
  const mt: string = it.mediaType.toLowerCase();
  return mt.indexOf('xhtml') >= 0 || mt === 'text/html' || /\.x?html$/i.test(it.href);
}

function parseItems(opf: string, opfDir: string): OpfItem[] {
  const items: OpfItem[] = [];
  const m: RegExpMatchArray | null = opf.match(/<item\b[^>]*>/gi);
  const tags: string[] = m === null ? [] : m;
  for (let i = 0; i < tags.length; i++) {
    const t: string = tags[i];
    const it: OpfItem = {
      id: xmlUnescape(attrOf(t, 'id')),
      href: normalizePath(opfDir, xmlUnescape(attrOf(t, 'href'))),
      mediaType: attrOf(t, 'media-type'),
      properties: attrOf(t, 'properties')
    };
    items.push(it);
  }
  return items;
}

/** 去标签后的可见文字长度（判断一个 XHTML 是不是「整页基本只有一张图」） */
function visibleTextLength(html: string): number {
  return html.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim().length;
}

/** 从一个 XHTML 里取第一张图的引用，解析成 ZIP 内路径；取不到返回 '' */
function imageInXhtml(entries: Map<string, ZipEntry>, src: ByteSource, it: OpfItem): string {
  const html: string | null = readText(entries, src, it.href);
  if (html === null) {
    return '';
  }
  let ref: string = '';
  const m1: RegExpMatchArray | null = html.match(/<img\b[^>]*\ssrc\s*=\s*["']([^"']+)["']/i);
  if (m1 !== null) {
    ref = m1[1];
  } else {
    const m2: RegExpMatchArray | null = html.match(/<image\b[^>]*xlink:href\s*=\s*["']([^"']+)["']/i);
    if (m2 !== null) {
      ref = m2[1];
    }
  }
  if (ref === '') {
    return '';
  }
  return normalizePath(dirOf(it.href), xmlUnescape(ref));
}

/** 路径最后一段去掉扩展名，是否「一看就是封面」 */
function looksLikeCoverName(path: string): boolean {
  const last: string = path.substring(path.lastIndexOf('/') + 1).toLowerCase();
  const stem: string = last.replace(/\.[a-z0-9]{1,5}$/, '');
  return /^(cover|coverpage|cover_page|cover-image|coverimage|frontcover|titlepage|title_page|title-image)$/.test(stem);
}

/**
 * 按 EPUB 规范的优先级挑封面，返回它在 ZIP 里的路径；挑不出返回 ''。
 *   ① EPUB2 `<meta name="cover" content="X"/>`：X 是图片条目 ⇒ 直接用；
 *      X 是 XHTML（封面页）⇒ 取该页第一张图；
 *   ② EPUB3 `<item properties="cover-image">`；
 *   ③ EPUB2 `<guide><reference type="cover" href=…/>` 指向的封面页 ⇒ 第一张图；
 *   ③b EPUB3 landmarks `<a epub:type="cover" href=…/>` 指向的封面页 ⇒ 第一张图；
 *   ④ 文件名一看就是封面的图片条目；
 *   ⑤ spine **前两项**里若有**整页基本只有一张图**的 XHTML ⇒ 第一张图（正文页不算）；
 *   ⑥ 全书**只有一张图**才用它（最后兜底；多张图又都认不出时不猜 —— 宁可没有封面）。
 *   （2026-12-05 收紧：⑥ 原为「取 manifest 第一张图」，插图多的书会把插图当封面。）
 */
function pickCoverPath(entries: Map<string, ZipEntry>, src: ByteSource, opf: string, opfDir: string): string {
  const items: OpfItem[] = parseItems(opf, opfDir);
  const byId: Map<string, OpfItem> = new Map<string, OpfItem>();
  for (let i = 0; i < items.length; i++) {
    if (items[i].id !== '') {
      byId.set(items[i].id, items[i]);
    }
  }
  // ① meta cover
  const metas: RegExpMatchArray | null = opf.match(/<meta\b[^>]*>/gi);
  const metaTags: string[] = metas === null ? [] : metas;
  for (let i = 0; i < metaTags.length; i++) {
    if (attrOf(metaTags[i], 'name').toLowerCase() === 'cover') {
      // content 是条目 id；个别工具写成 href ⇒ id 找不到时再按 href 找一次
      const target: string = xmlUnescape(attrOf(metaTags[i], 'content'));
      let it: OpfItem | undefined = byId.get(target);
      if (it === undefined && target.length > 0) {
        const asHref: string = normalizePath(opfDir, target);
        for (let k = 0; k < items.length && it === undefined; k++) {
          if (items[k].href === asHref) {
            it = items[k];
          }
        }
      }
      if (it !== undefined) {
        if (isImageType(it.mediaType)) {
          return it.href;
        }
        if (isXhtmlItem(it)) {
          const p: string = imageInXhtml(entries, src, it);
          if (p !== '') {
            return p;
          }
        }
      }
    }
  }
  // ② EPUB3 cover-image
  for (let i = 0; i < items.length; i++) {
    if (items[i].properties.indexOf('cover-image') >= 0 && isImageType(items[i].mediaType)) {
      return items[i].href;
    }
  }
  // ③ guide reference type="cover"（EPUB2）
  const refs: RegExpMatchArray | null = opf.match(/<reference\b[^>]*>/gi);
  const refTags: string[] = refs === null ? [] : refs;
  for (let i = 0; i < refTags.length; i++) {
    if (attrOf(refTags[i], 'type').toLowerCase() === 'cover') {
      const href: string = normalizePath(opfDir, xmlUnescape(attrOf(refTags[i], 'href')));
      for (let k = 0; k < items.length; k++) {
        if (items[k].href === href) {
          const p: string = imageInXhtml(entries, src, items[k]);
          if (p !== '') {
            return p;
          }
        }
      }
    }
  }
  // ③b EPUB3 landmarks：`<a epub:type="cover" href="…"/>`（Sigil 等 EPUB3 工具用这种方式声明封面页）
  const anchors: RegExpMatchArray | null = opf.match(/<a\b[^>]*>/gi);
  const anchorTags: string[] = anchors === null ? [] : anchors;
  for (let i = 0; i < anchorTags.length; i++) {
    if (attrOf(anchorTags[i], 'epub:type').toLowerCase() === 'cover') {
      const href: string = normalizePath(opfDir, xmlUnescape(attrOf(anchorTags[i], 'href')));
      for (let k = 0; k < items.length; k++) {
        if (items[k].href === href) {
          const p: string = imageInXhtml(entries, src, items[k]);
          if (p !== '') {
            return p;
          }
        }
      }
    }
  }
  // ④ 文件名像封面
  for (let i = 0; i < items.length; i++) {
    if (isImageType(items[i].mediaType) && looksLikeCoverName(items[i].href)) {
      return items[i].href;
    }
  }
  // ⑤ spine **前两项**里是「整页基本只有一张图」的封面页 ⇒ 第一张图
  //    （常见顺序是「封面页在第一」，也有「扉页在第一、封面页在第二」；正文页不算，见文件头 ⑤）
  const spineRefs: RegExpMatchArray | null = opf.match(/<spine\b[^>]*>[\s\S]*?<\/spine>/i);
  const spineBlock: string = spineRefs === null ? '' : spineRefs[0];
  const itemrefs: RegExpMatchArray | null = spineBlock.match(/<itemref\b[^>]*>/gi);
  const refTags2: string[] = itemrefs === null ? [] : itemrefs;
  const limit: number = Math.min(2, refTags2.length);
  for (let i = 0; i < limit; i++) {
    const it: OpfItem | undefined = byId.get(xmlUnescape(attrOf(refTags2[i], 'idref')));
    if (it !== undefined && isXhtmlItem(it)) {
      const html: string | null = readText(entries, src, it.href);
      if (html !== null && visibleTextLength(html) <= 200) {
        const p: string = imageInXhtml(entries, src, it);
        if (p !== '') {
          return p;
        }
      }
    }
  }
  // ⑥ 最后兜底：全书**只有一张图**才用它。
  //    ⚠️ 2026-12-05 收紧：旧版是「取 manifest 第一张图」—— 没有任何封面声明、又有多张插图的书，
  //    第一张不一定是封面，会把插图当封面。口径是「没有封面可接受，错的封面不可接受」⇒ 多张图且
  //    都认不出时不猜，交给默认封面。
  let onlyImage: string = '';
  let imageCount: number = 0;
  for (let i = 0; i < items.length && imageCount <= 1; i++) {
    if (isImageType(items[i].mediaType)) {
      onlyImage = items[i].href;
      imageCount++;
    }
  }
  if (imageCount === 1) {
    return onlyImage;
  }
  return '';
}

/**
 * 提取 EPUB 封面字节。任何一步对不上返回 null（调用方按「没有自带封面」处理）。
 * @param maxBytes 封面大小上限（超过视为异常，返回 null）
 */
export function extractEpubCover(src: ByteSource, maxBytes: number): Uint8Array | null {
  const entries: Map<string, ZipEntry> | null = listZipEntries(src);
  if (entries === null) {
    return null;
  }
  const container: string | null = readText(entries, src, 'META-INF/container.xml');
  if (container === null) {
    return null;
  }
  const rf: RegExpMatchArray | null = container.match(/<rootfile\b[^>]*>/gi);
  const rootTags: string[] = rf === null ? [] : rf;
  let opfPath: string = '';
  for (let i = 0; i < rootTags.length && opfPath === ''; i++) {
    if (rootTags.length === 1 || attrOf(rootTags[i], 'media-type').indexOf('oebps-package') >= 0) {
      opfPath = normalizePath('', xmlUnescape(attrOf(rootTags[i], 'full-path')));
    }
  }
  if (opfPath === '') {
    return null;
  }
  const opf: string | null = readText(entries, src, opfPath);
  if (opf === null) {
    return null;
  }
  const coverPath: string = pickCoverPath(entries, src, opf, dirOf(opfPath));
  if (coverPath === '') {
    return null;
  }
  const ce: ZipEntry | null = findEntry(entries, coverPath);
  if (ce === null || ce.usize > maxBytes) {
    return null;
  }
  return readZipEntry(src, ce);
}
