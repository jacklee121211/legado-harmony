/**
 * MOBI / AZW / AZW3 自带封面提取 —— **纯计算**（2026-12-05，与 `EpubZipCover.ets` 同一套思路）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、为什么
 * ════════════════════════════════════════════════════════════════════════════
 * 这三种格式的封面此前仍走 ReaderKit 的共享解析器（`BookCover.extractBuiltinCover` 的旧通路），
 * 也就是「导入封面错位」的原始根因（见 `EpubZipCover.ets` 文件头）。用户 2026-12-05 决策：
 * 三种格式一并改成自己读，让**所有格式**的封面都不再经过共享解析器。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、格式依据（公开格式资料原文，非记忆）
 * ════════════════════════════════════════════════════════════════════════════
 * 来源：MobileRead Wiki「MOBI」 https://wiki.mobileread.com/wiki/MOBI 与「PDB」 https://wiki.mobileread.com/wiki/PDB
 *   · 外层是标准 Palm 数据库（PDB）头，共 78 字节：偏移 60 = type（4 字节）、偏移 64 = creator（4 字节）、
 *     偏移 76 = 记录数（2 字节）；其后是记录表，**每条 8 字节**：记录数据偏移（4）、属性（1）、唯一 ID（3）。
 *     「Multi-byte numerical fields are stored in big-endian order」。
 *   · MOBI 文件「identified as Creator ID of MOBI and a Type of BOOK」。
 *   · 第 0 条记录：开头 16 字节是 PalmDOC 头 —— 偏移 0 压缩方式（2 字节：「1 == no compression,
 *     2 = PalmDOC compression, 17480 = HUFF/CDIC compression」），偏移 12 加密方式（2 字节：
 *     「0 == no encryption, 1 == Old Mobipocket Encryption, 2 == Mobipocket Encryption」）。
 *   · 偏移 16（0x10）起是 MOBI 头：标识符「the characters M O B I」；0x14 是头长度（4 字节，
 *     含这 4 字节本身）；0x6C 是「First record number (starting with 0) that contains an image.
 *     Image records should be sequential」；0x80 是位域，「if bit 6 (0x40) is set, then there's an EXTH record」。
 *   · EXTH 头紧跟 MOBI 头：标识符「EXTH」、头长度（4 字节，含前 4 字节、不含末尾填充）、记录数（4 字节）；
 *     每条：类型（4）、长度（4，「length of EXTH record = L , including the 8 bytes in the type and length
 *     fields」）、数据。
 *   · 步长：资料没写数据的 4 字节补齐算不算进 L。**实测三本真实电子书**（2026-12-05，2 本 azw3 + 1 本 mobi，
 *     共 95 条 EXTH 记录）L 就是步长（补齐算在内），走完恰好停在头部长度处；三本都取到了正确的书封。
 *     解析器兼容另一种写法（L 不含补齐），见 `readExthOffsets`。
 *   · 类型 201：「coveroffset — Add to first image field in Mobi Header to find PDB record containing
 *     the cover image」；202：thumboffset，同样加到 first image 上得到缩略图所在记录。
 *   · 图片：「If the file contains images, they follow the text blocks, with each image using a single block」
 *     —— 图片各占一条记录、原样存放，不需要解压正文。
 * azw / azw3 与 mobi 是同一套容器（AZW3 = KF8，MOBI 头版本不同），封面仍由 EXTH 201 指出。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 三、口径：拿不准就不要
 * ════════════════════════════════════════════════════════════════════════════
 *   · 只读文件头、记录表、第 0 条记录和选中的那一条图片记录，不解压正文；
 *   · 类型 / 创建者标识、各头长度、记录偏移任一不对 ⇒ null；
 *   · 加密的书 ⇒ null（DRM 书正文读不了，封面也不必取）；
 *   · 封面记录必须有合法的图片开头与结尾标记；末尾多余的字节按结尾标记裁掉，
 *     找不到结尾标记 ⇒ null；
 *   · 没有 201 / 202 时，仅当全书**只有一张图片记录**才用它；多张图又没有声明 ⇒ 不猜。
 *
 * 回退：`BookCover.OWN_COVER_EXTRACTOR = false` ⇒ 三种格式回到旧的 ReaderKit 通路。
 */

import { ByteSource } from './EpubZipCover';

const PDB_HEADER_BYTES: number = 78;
const PDB_RECORD_ENTRY_BYTES: number = 8;
/** EXTH 类型：封面偏移 / 缩略图偏移 */
const EXTH_COVER_OFFSET: number = 201;
const EXTH_THUMB_OFFSET: number = 202;
/** 「不可用」哨兵 */
const NOT_AVAILABLE: number = 0xFFFFFFFF;
/** MOBI 头里这两个字段的最小长度要求：0x6C（第一张图）、0x80（EXTH 位域） */
const MOBI_MIN_FOR_FIRST_IMAGE: number = 0x70;
const MOBI_MIN_FOR_EXTH_FLAG: number = 0x84;
/** 最多接受多少条 EXTH 记录（防脏数据导致的超长循环） */
const MAX_EXTH_RECORDS: number = 4096;
/** 在记录末尾多大范围内找图片结尾标记 */
const TAIL_SCAN_BYTES: number = 64 * 1024;

function be16(b: Uint8Array, o: number): number {
  return new DataView(b.buffer, b.byteOffset, b.byteLength).getUint16(o, false);
}

function be32(b: Uint8Array, o: number): number {
  return new DataView(b.buffer, b.byteOffset, b.byteLength).getUint32(o, false);
}

function asciiAt(b: Uint8Array, o: number, len: number): string {
  if (o + len > b.length) {
    return '';
  }
  let s: string = '';
  for (let i = 0; i < len; i++) {
    s += String.fromCharCode(b[o + i]);
  }
  return s;
}

/** 图片类型（按开头字节判定） */
function imageKindOf(head: Uint8Array): string {
  if (head.length >= 3 && head[0] === 0xFF && head[1] === 0xD8 && head[2] === 0xFF) {
    return 'jpeg';
  }
  if (head.length >= 8 && head[0] === 0x89 && head[1] === 0x50 && head[2] === 0x4E && head[3] === 0x47) {
    return 'png';
  }
  if (head.length >= 6 && head[0] === 0x47 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x38) {
    return 'gif';
  }
  if (head.length >= 12 && head[0] === 0x52 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x46
    && head[8] === 0x57 && head[9] === 0x45 && head[10] === 0x42 && head[11] === 0x50) {
    return 'webp';
  }
  if (head.length >= 2 && head[0] === 0x42 && head[1] === 0x4D) {
    return 'bmp';
  }
  return '';
}

/** 从尾部向前找一段字节序列，返回其起始下标；找不到返回 -1 */
function lastIndexOf(data: Uint8Array, needle: number[]): number {
  const last: number = data.length - 1;
  const from: number = Math.max(0, data.length - TAIL_SCAN_BYTES);
  for (let i = last - needle.length + 1; i >= from; i--) {
    let hit: boolean = true;
    for (let k = 0; k < needle.length; k++) {
      if (data[i + k] !== needle[k]) {
        hit = false;
        break;
      }
    }
    if (hit) {
      return i;
    }
  }
  return -1;
}

/**
 * 解析 EXTH 记录，返回 `[201 封面偏移, 202 缩略图偏移]`（没出现的是 -1）。
 *
 * 步长：资料只写了 L 含类型与长度这 8 字节，没写数据的补齐算不算进 L。实测三本真实电子书（2026-12-05）
 * L **就是步长**，所以调用方先试 `padTo4 = false`；`padTo4 = true`（L 不含补齐、存储里有补齐）只是容错，
 * 目前没有真实样本是这种写法。真实写法下两种走法结果相同（L 已是 4 的倍数），不会互相误判。
 * 判据：走完记录数之后必须**恰好停在 EXTH 头的末尾**——资料写明头部长度「not including the final padding」，
 * 所以允许再超出 0~3 字节；对不上就换另一种。两种都走不通 ⇒ null（调用方按「没有声明」处理）。
 */
function readExthOffsets(rec0: Uint8Array, exthStart: number, exthLen: number, exthCount: number,
  padTo4: boolean): number[] | null {
  const exthEnd: number = exthStart + exthLen;
  let cover: number = -1;
  let thumb: number = -1;
  let p: number = exthStart + 12;
  for (let i = 0; i < exthCount; i++) {
    if (p + 8 > exthEnd) {
      return null;
    }
    const type: number = be32(rec0, p);
    const len: number = be32(rec0, p + 4);
    if (len < 8 || p + len > exthEnd) {
      return null;
    }
    if (len >= 12) {
      const value: number = be32(rec0, p + 8);
      if (type === EXTH_COVER_OFFSET) {
        cover = value;
      } else if (type === EXTH_THUMB_OFFSET) {
        thumb = value;
      }
    }
    const step: number = padTo4 ? ((len + 3) & ~3) : len;
    if (step <= 0) {
      return null;
    }
    p += step;
  }
  // 走过头 ⇒ 约定不对；落在末尾（允许 0~3 字节整体填充）⇒ 这一次解析可信
  return (p >= exthEnd && p <= exthEnd + 3) ? [cover, thumb] : null;
}

/**
 * 校验一条记录确实是图片，并裁掉末尾多余的字节。
 * MOBI 最后一条记录的长度只能算到文件尾，后面可能跟着「trailing entries」；
 * 图片必有结尾标记（JPEG FFD9 / PNG IEND+CRC / GIF 3B），按它裁。
 * @returns 裁好的图片字节；开头不是已知图片、或找不到结尾标记 ⇒ null
 */
export function trimImageRecord(data: Uint8Array): Uint8Array | null {
  const kind: string = imageKindOf(data);
  if (kind === '') {
    return null;
  }
  if (kind === 'bmp') {
    // BMP 没有结尾标记：只有不是最后一条记录（长度由下一条记录的偏移决定）时才能信任 —— 由调用方保证
    return data;
  }
  if (kind === 'webp') {
    // RIFF 头：偏移 8 是 4 字节小端的「除前 8 字节外的总长」
    const riffLen: number = new DataView(data.buffer, data.byteOffset, data.byteLength).getUint32(8, true);
    const total: number = riffLen + 8;
    if (riffLen < 4 || total > data.length || total < 12) {
      return null;
    }
    return data.subarray(0, total);
  }
  if (kind === 'jpeg') {
    const at: number = lastIndexOf(data, [0xFF, 0xD9]);
    return at < 0 ? null : data.subarray(0, at + 2);
  }
  if (kind === 'png') {
    // IEND（4 字节）+ CRC（4 字节）
    const at: number = lastIndexOf(data, [0x49, 0x45, 0x4E, 0x44]);
    return (at < 0 || at + 8 > data.length) ? null : data.subarray(0, at + 8);
  }
  const at: number = lastIndexOf(data, [0x3B]);
  return at < 0 ? null : data.subarray(0, at + 1);
}

/**
 * 提取 MOBI / AZW / AZW3 的封面字节。任何一步对不上返回 null。
 * @param maxBytes 封面大小上限
 */
export function extractMobiCover(src: ByteSource, maxBytes: number): Uint8Array | null {
  const size: number = src.size();
  if (size < PDB_HEADER_BYTES + 32) {
    return null;
  }
  const head: Uint8Array = src.read(0, PDB_HEADER_BYTES);
  if (head.length !== PDB_HEADER_BYTES) {
    return null;
  }
  // 「identified as Creator ID of MOBI and a Type of BOOK」
  if (asciiAt(head, 60, 4) !== 'BOOK' || asciiAt(head, 64, 4) !== 'MOBI') {
    return null;
  }
  const count: number = be16(head, 76);
  if (count < 2 || count > 65535) {
    return null;
  }
  const listLen: number = count * PDB_RECORD_ENTRY_BYTES;
  const list: Uint8Array = src.read(PDB_HEADER_BYTES, listLen);
  if (list.length !== listLen) {
    return null;
  }
  const offsets: number[] = [];
  for (let i = 0; i < count; i++) {
    const off: number = be32(list, i * PDB_RECORD_ENTRY_BYTES);
    // 记录偏移必须递增、且落在文件内（记录表之后、文件尾之前）
    if (off < PDB_HEADER_BYTES + listLen || off >= size || (i > 0 && off < offsets[i - 1])) {
      return null;
    }
    offsets.push(off);
  }

  // ── 第 0 条记录：PalmDOC 头 + MOBI 头 +（可选）EXTH 头 ────────────────────────
  const rec0Len: number = offsets[1] - offsets[0];
  if (rec0Len < 32 || rec0Len > 16 * 1024 * 1024) {
    return null;
  }
  const rec0: Uint8Array = src.read(offsets[0], rec0Len);
  if (rec0.length !== rec0Len) {
    return null;
  }
  const compression: number = be16(rec0, 0);
  if (compression !== 1 && compression !== 2 && compression !== 17480) {
    return null;
  }
  // 加密的书不取封面
  if (be16(rec0, 12) !== 0) {
    return null;
  }
  if (asciiAt(rec0, 16, 4) !== 'MOBI') {
    return null;
  }
  const mobiLen: number = be32(rec0, 20);
  if (mobiLen < 24 || 16 + mobiLen > rec0Len) {
    return null;
  }
  let firstImage: number = -1;
  if (mobiLen >= MOBI_MIN_FOR_FIRST_IMAGE) {
    const fi: number = be32(rec0, 0x6C);
    firstImage = (fi === NOT_AVAILABLE || fi > count) ? -1 : fi;
  }

  // ── EXTH：找 201（封面）/ 202（缩略图） ──────────────────────────────────────
  let coverOffset: number = -1;
  let thumbOffset: number = -1;
  if (mobiLen >= MOBI_MIN_FOR_EXTH_FLAG && (be32(rec0, 0x80) & 0x40) !== 0) {
    const exthStart: number = 16 + mobiLen;
    if (exthStart + 12 > rec0Len || asciiAt(rec0, exthStart, 4) !== 'EXTH') {
      return null;
    }
    const exthLen: number = be32(rec0, exthStart + 4);
    const exthCount: number = be32(rec0, exthStart + 8);
    if (exthLen < 12 || exthCount > MAX_EXTH_RECORDS || exthStart + exthLen > rec0Len) {
      return null;
    }
    // 先按实测的真实写法走（长度即步长），走不通再试容错写法；都不行 ⇒ 当作没有声明，退到保守兜底
    const pair: number[] | null = readExthOffsets(rec0, exthStart, exthLen, exthCount, false)
      ?? readExthOffsets(rec0, exthStart, exthLen, exthCount, true);
    if (pair !== null) {
      coverOffset = pair[0];
      thumbOffset = pair[1];
    }
  }

  /** 读一条记录的开头，判断是不是图片 */
  const recordIsImage = (idx: number): boolean => {
    const off: number = offsets[idx];
    const h: Uint8Array = src.read(off, 12);
    return h.length === 12 && imageKindOf(h) !== '';
  };
  /** 读第 idx 条记录（长度到下一条记录的偏移；最后一条到文件尾） */
  const recordBytes = (idx: number): Uint8Array | null => {
    const off: number = offsets[idx];
    const end: number = idx + 1 < count ? offsets[idx + 1] : size;
    const len: number = end - off;
    if (len <= 0 || len > maxBytes) {
      return null;
    }
    const d: Uint8Array = src.read(off, len);
    return d.length === len ? d : null;
  };

  let coverRecord: number = -1;
  if (coverOffset >= 0 && coverOffset !== NOT_AVAILABLE && firstImage >= 0) {
    // 官方口径：first image 记录号 + coveroffset
    coverRecord = firstImage + coverOffset;
  } else if (thumbOffset >= 0 && thumbOffset !== NOT_AVAILABLE && firstImage >= 0) {
    coverRecord = firstImage + thumbOffset;
  } else if (firstImage >= 0) {
    // 没有声明：从第一张图起数连续的图片记录，只有一张才用它
    let images: number = 0;
    for (let i = firstImage; i < count && images <= 1; i++) {
      if (!recordIsImage(i)) {
        break;
      }
      images++;
    }
    if (images === 1) {
      coverRecord = firstImage;
    }
  }
  if (coverRecord < 0 || coverRecord >= count) {
    return null;
  }
  const data: Uint8Array | null = recordBytes(coverRecord);
  if (data === null) {
    return null;
  }
  // BMP 没有结尾标记：若它是最后一条记录（长度只能算到文件尾），无法确认边界 ⇒ 不要
  if (imageKindOf(data) === 'bmp' && coverRecord + 1 >= count) {
    return null;
  }
  return trimImageRecord(data);
}
