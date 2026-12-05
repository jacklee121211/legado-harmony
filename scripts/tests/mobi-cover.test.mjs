// MOBI / AZW / AZW3 封面提取（entry/src/main/ets/common/format/MobiCover.ets）的纯逻辑测试。
// 用法：node scripts/tests/mobi-cover.test.mjs
//
// 测试里的 mobi 文件是按公开格式资料**现场拼**出来的（不依赖第三方库）：
//   Palm 数据库头 78 字节（偏移 60 type / 64 creator / 76 记录数）+ 记录表（每条 8 字节）
//   第 0 条记录 = PalmDOC 头 16 字节 + MOBI 头（0x6C 第一张图记录号、0x80 EXTH 位域）+ EXTH 头
//   依据：https://wiki.mobileread.com/wiki/MOBI 、https://wiki.mobileread.com/wiki/PDB
//   夹具的字段偏移与 EXTH 写法，2026-12-05 用三本真实电子书（2 本 azw3 + 1 本 mobi）的头部字节核对过。
// 被测文件复制成 .mts 交给 Node 直接跑（测的就是上线的那份）。
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '..', '..');
const fmt = path.join(repo, 'entry', 'src', 'main', 'ets', 'common', 'format');
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'mobi-cover-test-'));
fs.copyFileSync(path.join(fmt, 'EpubZipCover.ets'), path.join(tmpDir, 'EpubZipCover.mts'));
// ArkTS 源码里有 `import { ByteSource } from './EpubZipCover'` —— 那是一个**纯类型**导入；
// Node 擦掉类型后运行时并不存在这个导出 ⇒ 只在临时副本里删掉这一行，仓库里的源码不动。
const mobiSrc = fs.readFileSync(path.join(fmt, 'MobiCover.ets'), 'utf8')
  .replace(/^import \{ ByteSource \} from '\.\/EpubZipCover';\r?\n/m, '');
fs.writeFileSync(path.join(tmpDir, 'MobiCover.mts'), mobiSrc);
const { extractMobiCover, trimImageRecord } = await import(pathToFileURL(path.join(tmpDir, 'MobiCover.mts')).href);
const { crcHex, crc32 } = await import(pathToFileURL(path.join(tmpDir, 'EpubZipCover.mts')).href);

let pass = 0;
let fail = 0;
function check(name, ok, detail = '') {
  if (ok) {
    pass++;
    console.log(`PASS  ${name}`);
  } else {
    fail++;
    console.log(`FAIL  ${name}${detail ? '  — ' + detail : ''}`);
  }
}
function memSource(buf) {
  return { size: () => buf.length, read: (o, l) => buf.subarray(o, o + l) };
}
const MAX = 16 * 1024 * 1024;
const coverOf = (buf) => extractMobiCover(memSource(buf), MAX);
const eq = (a, b) => a !== null && Buffer.from(a).equals(b);

// ── 素材 ───────────────────────────────────────────────────────────────────
function pseudo(seed, size) {
  const b = Buffer.alloc(size);
  let x = (seed * 2654435761) >>> 0;
  for (let i = 0; i < size; i++) {
    x = (x * 1103515245 + 12345) >>> 0;
    b[i] = (x >>> 16) & 0xFE;      // 偶数字节：保证素材里不会偶然出现 FFD9 / 3B 等结尾标记
  }
  return b;
}
const jpeg = (seed, size) => Buffer.concat([Buffer.from([0xFF, 0xD8, 0xFF, 0xE0]), pseudo(seed, size), Buffer.from([0xFF, 0xD9])]);
const png = (seed, size) => Buffer.concat([Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), pseudo(seed, size),
  Buffer.from('IEND'), pseudo(seed + 1, 4)]);
const picA = jpeg(1, 9000);
const picB = jpeg(2, 1200);
const picC = png(3, 40000);

/** Palm 数据库（PDB）容器 */
function pdb(records, opts = {}) {
  const n = records.length;
  const listLen = n * 8;
  const head = Buffer.alloc(78);
  head.write('TestBook', 0, 'latin1');
  head.writeUInt32BE(opts.type ?? 0x424F4F4B, 60);       // 'BOOK'
  head.writeUInt32BE(opts.creator ?? 0x4D4F4249, 64);    // 'MOBI'
  head.writeUInt16BE(n, 76);
  const list = Buffer.alloc(listLen);
  let off = 78 + listLen + 2;
  records.forEach((r, i) => {
    list.writeUInt32BE(opts.scramble && i === 2 ? 5 : off, i * 8);
    list.writeUIntBE(i + 1, i * 8 + 5, 3);
    off += r.length;
  });
  return Buffer.concat([head, list, Buffer.alloc(2), ...records, opts.trailing ?? Buffer.alloc(0)]);
}

/** 第 0 条记录：PalmDOC 头 + MOBI 头 + EXTH（可选）+ 全名 */
function record0(opts = {}) {
  const palmdoc = Buffer.alloc(16);
  palmdoc.writeUInt16BE(opts.compression ?? 2, 0);
  palmdoc.writeUInt32BE(8192, 4);
  palmdoc.writeUInt16BE(2, 8);
  palmdoc.writeUInt16BE(4096, 10);
  palmdoc.writeUInt16BE(opts.encryption ?? 0, 12);
  // 头长度默认 232（老 mobi）；azw3 / KF8 常见 264（0x108）
  const mobiLen = opts.mobiLen ?? 0xE8;
  const mh = Buffer.alloc(mobiLen - 8);
  mh.writeUInt32BE(2, 0);                 // mobi type
  mh.writeUInt32BE(65001, 4);             // text encoding
  mh.writeUInt32BE(opts.version ?? 6, 12); // file version
  if (opts.firstImage !== undefined) {
    mh.writeUInt32BE(opts.firstImage, 0x6C - 24);
  } else {
    mh.writeUInt32BE(0xFFFFFFFF, 0x6C - 24);
  }
  const entries = opts.exth ?? [];
  // 真实样本（2026-12-05 实测三本真书）的 EXTH 位域是 0x50；解析器只看 0x40 这一位
  mh.writeUInt32BE(entries.length > 0 ? (opts.exthFlags ?? 0x40) : 0, 0x80 - 24);
  const exthParts = [];
  for (const [type, data] of entries) {
    const pad = (4 - (data.length % 4)) % 4;
    const e = Buffer.alloc(8 + data.length + pad);
    e.writeUInt32BE(type, 0);
    // 记录长度默认按真实文件的写法「含补齐」；exthLenExcludesPad = 另一种写法（不含补齐），只用来造容错样本
    e.writeUInt32BE(8 + data.length + (opts.exthLenExcludesPad ? 0 : pad), 4);
    data.copy(e, 8);
    exthParts.push(e);
  }
  const body = Buffer.concat(exthParts);
  const exthCount = opts.exthCount ?? entries.length;
  const exth = entries.length > 0
    ? Buffer.concat([Buffer.from('EXTH', 'latin1'), (() => { const b = Buffer.alloc(8); b.writeUInt32BE(12 + body.length, 0); b.writeUInt32BE(exthCount, 4); return b; })(), body])
    : Buffer.alloc(0);
  const title = Buffer.from('Test Book', 'latin1');
  mh.writeUInt32BE(16 + mobiLen + exth.length, 0x54 - 24);
  mh.writeUInt32BE(title.length, 0x58 - 24);
  return Buffer.concat([palmdoc, Buffer.from('MOBI', 'latin1'), (() => { const b = Buffer.alloc(4); b.writeUInt32BE(mobiLen, 0); return b; })(), mh, exth, title]);
}
const be32 = (v) => { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0, 0); return b; };
const text = (seed) => pseudo(seed, 3000);

// ══════════════════════════════════════════════════════════════════════════
{
  // ① EXTH 201 指向第二张图（第一张是插图）
  const buf = pdb([record0({ firstImage: 4, exth: [[100, Buffer.from('Author', 'latin1')], [201, be32(1)], [202, be32(1)]] }),
    text(10), text(11), text(12), picA, picB]);
  check('① EXTH 201 ⇒ 封面记录（封面是第二张图）', eq(coverOf(buf), picB));
}
{
  // ①' 201 是「不可用」哨兵，202 有效 ⇒ 缩略图记录
  const buf = pdb([record0({ firstImage: 4, exth: [[201, be32(0xFFFFFFFF)], [202, be32(1)]] }),
    text(10), text(11), text(12), picA, picB]);
  check("①' 201 不可用、202 有效 ⇒ 缩略图记录", eq(coverOf(buf), picB));
}
{
  // ①-b 容错写法：记录长度不含补齐（目前没有真实样本）⇒ 同样取到封面
  const buf = pdb([record0({ firstImage: 4, exthLenExcludesPad: true, exth: [[100, Buffer.from('Author', 'latin1')], [201, be32(1)]] }),
    text(10), text(11), text(12), picA, picB]);
  check('①-b EXTH 记录长度不含补齐（容错写法）⇒ 同样取到封面', eq(coverOf(buf), picB));
}
{
  // ①-c EXTH 是坏的（记录数与内容对不上，两种写法都走不通）⇒ 当作没有声明
  const bad = (tail) => pdb([record0({ firstImage: 4, exthCount: 9, exth: [[201, be32(1)]] }),
    text(10), text(11), text(12), ...tail]);
  check('①-c EXTH 坏 + 两张图 ⇒ 不猜（null）', coverOf(bad([picA, picB])) === null);
  check('①-c EXTH 坏 + 全书只有一张图 ⇒ 用它', eq(coverOf(bad([picC])), picC));
}
{
  // ⑥ 真实 azw3 样本同款结构（2026-12-05 实测）：头长 0x108、位域 0x50、HUFF/CDIC、
  //   封面夹在图片中间（后面还有别的图），且不是最后一条记录 ⇒ 长度由下一条记录的偏移决定
  const buf = pdb([record0({ compression: 17480, version: 8, mobiLen: 0x108, exthFlags: 0x50, firstImage: 4,
    exth: [[100, Buffer.from('Someone', 'latin1')], [201, be32(1)], [202, be32(2)], [204, be32(201)]] }),
    text(10), text(11), text(12), picA, picB, picC]);
  check('⑥ azw3 同款结构（头长 0x108 / 位域 0x50 / 封面在图片中间）⇒ 取到第二张图', eq(coverOf(buf), picB));
}
{
  // ② 没有 EXTH，全书只有一张图 ⇒ 用它
  const buf = pdb([record0({ firstImage: 3 }), text(10), text(11), picC]);
  check('② 无声明 + 全书只有一张图 ⇒ 用它（PNG，裁到 IEND+CRC）', eq(coverOf(buf), picC));
}
{
  // ②' 没有 EXTH，两张图 ⇒ 不猜
  const buf = pdb([record0({ firstImage: 3 }), text(10), text(11), picA, picB]);
  check("②' 无声明 + 两张图 ⇒ 不猜（null）", coverOf(buf) === null);
}
{
  // ③ 加密的书 ⇒ null
  const buf = pdb([record0({ encryption: 2, firstImage: 4, exth: [[201, be32(0)]] }), text(10), text(11), text(12), picA]);
  check('③ 加密 ⇒ null', coverOf(buf) === null);
}
{
  // ④ 封面是最后一条记录，后面跟着尾部垃圾 ⇒ 按结尾标记裁掉
  const trailing = Buffer.concat([Buffer.from('FLIS', 'latin1'), pseudo(99, 60), Buffer.from('FCIS', 'latin1'), pseudo(98, 40)]);
  const buf = pdb([record0({ firstImage: 4, exth: [[201, be32(0)]] }), text(10), text(11), text(12), picA], { trailing });
  check('④ 封面是最后一条记录 + 尾部垃圾字节 ⇒ 裁到 FFD9，内容不变', eq(coverOf(buf), picA));
}
{
  // ⑤ azw3 风格：HUFF/CDIC 压缩、头版本 8（正文不解压，只读头）
  const buf = pdb([record0({ compression: 17480, version: 8, firstImage: 4, exth: [[201, be32(0)], [503, Buffer.from('zh', 'latin1')]] }),
    text(10), text(11), text(12), picA, picB]);
  check('⑤ HUFF/CDIC + 版本 8（azw3 风格）⇒ 正常取到封面', eq(coverOf(buf), picA));
}
{
  // 「拿不准就不要」系列
  const good = pdb([record0({ firstImage: 4, exth: [[201, be32(0)]] }), text(10), text(11), text(12), picA]);
  check('基线：正常文件能取到', coverOf(good) !== null);
  check('创建者标识不是 MOBI ⇒ null', coverOf(pdb([record0({ firstImage: 3 }), text(10), text(11), picA], { creator: 0x52454164 })) === null);
  check('类型标识不是 BOOK ⇒ null', coverOf(pdb([record0({ firstImage: 3 }), text(10), text(11), picA], { type: 0x54455874 })) === null);
  check('记录偏移不是递增的 ⇒ null', coverOf(pdb([record0({ firstImage: 3 }), text(10), text(11), picA], { scramble: true })) === null);
  check('文件被截断 ⇒ null', coverOf(good.subarray(0, good.length - 7000)) === null);
  check('不是 PDB（太短）⇒ null', coverOf(Buffer.from('hello mobi this is not a pdb')) === null);
  const beyond = pdb([record0({ firstImage: 4, exth: [[201, be32(77)]] }), text(10), text(11), text(12), picA]);
  check('201 指到记录范围之外 ⇒ null', coverOf(beyond) === null);
  const noMarker = Buffer.concat([Buffer.from([0xFF, 0xD8, 0xFF, 0xE0]), pseudo(5, 500)]);
  const noEnd = pdb([record0({ firstImage: 4, exth: [[201, be32(0)]] }), text(10), text(11), text(12), noMarker]);
  check('封面记录没有图片结尾标记 ⇒ null', coverOf(noEnd) === null);
  const notImg = pdb([record0({ firstImage: 4, exth: [[201, be32(0)]] }), text(10), text(11), text(12), text(13)]);
  check('201 指向的记录不是图片 ⇒ null', coverOf(notImg) === null);
  check('封面超过大小上限 ⇒ null', extractMobiCover(memSource(good), 100) === null);
  const bmp = Buffer.concat([Buffer.from('BM', 'latin1'), pseudo(7, 300)]);
  check('BMP 作为最后一条记录（边界无法确认）⇒ null', coverOf(pdb([record0({ firstImage: 3 }), text(10), text(11), bmp])) === null);
  check('trimImageRecord：GIF 裁到 3B', eq(trimImageRecord(Buffer.concat([Buffer.from('GIF89a', 'latin1'), pseudo(8, 50), Buffer.from([0x3B]), pseudo(9, 20)])),
    Buffer.concat([Buffer.from('GIF89a', 'latin1'), pseudo(8, 50), Buffer.from([0x3B])])));
  check('trimImageRecord：开头不是图片 ⇒ null', trimImageRecord(Buffer.from('not an image at all')) === null);
  check('内容指纹稳定（同一张图两次一致）', crcHex(crc32(trimImageRecord(picA))) === crcHex(crc32(picA)));
}

fs.rmSync(tmpDir, { recursive: true, force: true });
console.log(`\n合计 ${pass + fail} 项：通过 ${pass}，失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
