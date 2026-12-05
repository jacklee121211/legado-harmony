// EPUB 封面提取（entry/src/main/ets/common/format/EpubZipCover.ets）的纯逻辑测试。
// 用法：node scripts/tests/epub-cover.test.mjs
//
// 被测文件是 .ets，但它是**纯计算**（不依赖任何平台模块），语法同时在 TypeScript 子集内
// ⇒ 复制成 .ts 交给 Node 直接跑（Node ≥ 22.6 自带类型擦除），保证「测的就是上线的那份」。
// 本脚本自己拼 ZIP（store / deflate / UTF-8 名 / 注释 / ZIP64），不依赖第三方库。
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '..', '..');
const srcEts = path.join(repo, 'entry', 'src', 'main', 'ets', 'common', 'format', 'EpubZipCover.ets');
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'epub-cover-test-'));
// .mts = 明确的 ESM（.ts 在「上级有 package.json 但没写 type:module」的目录里会被当成 CommonJS）
const tsPath = path.join(tmpDir, 'EpubZipCover.mts');
fs.copyFileSync(srcEts, tsPath);
const mod = await import(pathToFileURL(tsPath).href);
const { extractEpubCover, listZipEntries, readZipEntry, inflateRaw, crc32 } = mod;

// ── 断言 ──────────────────────────────────────────────────────────────────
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

// ── 内存字节源 ─────────────────────────────────────────────────────────────
function memSource(buf) {
  return {
    size: () => buf.length,
    read: (offset, length) => buf.subarray(offset, offset + length)
  };
}

// ── 极简 ZIP 写入（仅测试用）────────────────────────────────────────────────
function zip(entries, opts = {}) {
  const locals = [];
  const centrals = [];
  let offset = 0;
  for (const e of entries) {
    const name = Buffer.from(e.name, 'utf8');
    const raw = Buffer.isBuffer(e.data) ? e.data : Buffer.from(e.data, 'utf8');
    const method = e.method === undefined ? 8 : e.method;
    let comp = raw;
    if (method === 8) {
      comp = zlib.deflateRawSync(raw, { level: e.level === undefined ? 6 : e.level });
    }
    const crcv = zlib.crc32(raw);
    const flags = e.utf8 === false ? 0 : 0x0800;
    const lh = Buffer.alloc(30);
    lh.writeUInt32LE(0x04034b50, 0); lh.writeUInt16LE(20, 4); lh.writeUInt16LE(flags, 6);
    lh.writeUInt16LE(method, 8); lh.writeUInt16LE(0, 10); lh.writeUInt16LE(0x21, 12);
    lh.writeUInt32LE(crcv, 14); lh.writeUInt32LE(comp.length, 18); lh.writeUInt32LE(raw.length, 22);
    lh.writeUInt16LE(name.length, 26); lh.writeUInt16LE(0, 28);
    locals.push(lh, name, comp);
    const cd = Buffer.alloc(46);
    cd.writeUInt32LE(0x02014b50, 0); cd.writeUInt16LE(20, 4); cd.writeUInt16LE(20, 6);
    cd.writeUInt16LE(flags, 8); cd.writeUInt16LE(method, 10); cd.writeUInt16LE(0, 12);
    cd.writeUInt16LE(0x21, 14); cd.writeUInt32LE(crcv, 16); cd.writeUInt32LE(comp.length, 20);
    cd.writeUInt32LE(raw.length, 24); cd.writeUInt16LE(name.length, 28); cd.writeUInt16LE(0, 30);
    cd.writeUInt16LE(0, 32); cd.writeUInt16LE(0, 34); cd.writeUInt16LE(0, 36);
    cd.writeUInt16LE(0, 38); cd.writeUInt32LE(offset, 42);
    centrals.push(cd, name);
    offset += 30 + name.length + comp.length;
  }
  const cdBuf = Buffer.concat(centrals);
  const cdOffset = offset;
  let pre = Buffer.alloc(0);
  if (opts.zip64) {
    const z64 = Buffer.alloc(56);
    z64.writeUInt32LE(0x06064b50, 0); z64.writeBigUInt64LE(44n, 4); z64.writeUInt16LE(45, 12);
    z64.writeUInt16LE(45, 14); z64.writeUInt32LE(0, 16); z64.writeUInt32LE(0, 20);
    z64.writeBigUInt64LE(BigInt(entries.length), 24); z64.writeBigUInt64LE(BigInt(entries.length), 32);
    z64.writeBigUInt64LE(BigInt(cdBuf.length), 40); z64.writeBigUInt64LE(BigInt(cdOffset), 48);
    const loc = Buffer.alloc(20);
    loc.writeUInt32LE(0x07064b50, 0); loc.writeUInt32LE(0, 4); loc.writeBigUInt64LE(BigInt(cdOffset + cdBuf.length), 8);
    loc.writeUInt32LE(1, 16);
    pre = Buffer.concat([z64, loc]);
  }
  const comment = Buffer.from(opts.comment === undefined ? '' : opts.comment, 'utf8');
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(opts.zip64 ? 0xFFFF : entries.length, 8);
  eocd.writeUInt16LE(opts.zip64 ? 0xFFFF : entries.length, 10);
  eocd.writeUInt32LE(opts.zip64 ? 0xFFFFFFFF : cdBuf.length, 12);
  eocd.writeUInt32LE(opts.zip64 ? 0xFFFFFFFF : cdOffset, 16);
  eocd.writeUInt16LE(comment.length, 20);
  return Buffer.concat([...locals, cdBuf, pre, eocd, comment]);
}

function epub(files, opts = {}) {
  return zip([{ name: 'mimetype', data: 'application/epub+zip', method: 0 }, ...files], opts);
}

function container(opfPath) {
  return `<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">` +
    `<rootfiles><rootfile full-path="${opfPath}" media-type="application/oebps-package+xml"/></rootfiles></container>`;
}

/** 确定性伪随机字节（覆盖 / 图片内容用） */
function img(seed, size) {
  const b = Buffer.alloc(size);
  let x = (seed * 2654435761) >>> 0;
  for (let i = 0; i < size; i++) {
    x = (x * 1103515245 + 12345) >>> 0;
    b[i] = (x >>> 16) & 0xFF;
  }
  return b;
}

const MAX = 16 * 1024 * 1024;
const cover = (buf, name = '封面提取') => extractEpubCover(memSource(buf), MAX);

// ══════════════════════════════════════════════════════════════════════════
// 1. DEFLATE 解压：各种大小 / 压缩级别 / 数据形态，与 Node 自带 zlib 逐字节一致
// ══════════════════════════════════════════════════════════════════════════
{
  const sizes = [0, 1, 10, 300, 5000, 40000, 300000];
  const levels = [0, 1, 6, 9];
  let ok = 0;
  let total = 0;
  let firstBad = '';
  for (const size of sizes) {
    const random = img(7, size);
    const repetitive = Buffer.alloc(size);
    for (let i = 0; i < size; i++) repetitive[i] = (i * 7) % 13;
    const text = Buffer.from('天地玄黄，宇宙洪荒。日月盈昃，辰宿列张。'.repeat(Math.ceil(size / 40))).subarray(0, size);
    for (const data of [random, repetitive, text]) {
      for (const level of levels) {
        total++;
        const comp = zlib.deflateRawSync(data, { level });
        const out = inflateRaw(comp, data.length);
        if (out !== null && Buffer.from(out).equals(data)) {
          ok++;
        } else if (firstBad === '') {
          firstBad = `size=${size} level=${level}`;
        }
      }
    }
  }
  check(`DEFLATE 解压 × ${total} 种组合`, ok === total, `ok=${ok} firstBad=${firstBad}`);
  check('DEFLATE 输入截断 ⇒ null', inflateRaw(zlib.deflateRawSync(img(3, 5000)).subarray(0, 40), 5000) === null);
  check('DEFLATE 长度对不上 ⇒ null', inflateRaw(zlib.deflateRawSync(img(3, 5000)), 4000) === null);
}

// ══════════════════════════════════════════════════════════════════════════
// 2. 选封面：EPUB 规范的各级声明
// ══════════════════════════════════════════════════════════════════════════
const picA = img(1, 9000);
const picB = img(2, 1200);
const picC = img(3, 40000);
const decoy = img(4, 700);
const head = '<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="x">';
const manifest = (items) => `<manifest>${items.join('')}</manifest>`;
const spine = (ids) => `<spine>${ids.map((i) => `<itemref idref="${i}"/>`).join('')}</spine>`;
const common = [
  { name: 'META-INF/container.xml', data: container('OEBPS/content.opf') },
  { name: 'OEBPS/text/ch1.xhtml', data: '<html><body><p>第一章</p></body></html>' },
];

{
  // ① EPUB2 <meta name="cover">，指向图片条目；OPF 在子目录；图片 deflate 9
  const opf = head + `<metadata><meta name="cover" content="cv-img"/></metadata>` + manifest([
    `<item id="cv-img" href="images/cover.jpg" media-type="image/jpeg"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`
  ]) + spine(['c1']) + '</package>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/images/cover.jpg', data: picA, level: 9 }]);
  const out = cover(buf);
  check('① EPUB2 meta cover → 图片条目', out !== null && Buffer.from(out).equals(picA));
}
{
  // ①' meta content 指向封面页（XHTML），再取页内第一张图（store 条目）
  const opf = head + `<metadata><meta name="cover" content="cv-page"/></metadata>` + manifest([
    `<item id="cv-page" href="text/cover.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="front" href="images/front.png" media-type="image/png"/>`
  ]) + spine(['cv-page', 'c1']) + '</package>';
  const page = '<html><body><img src="../images/front.png" alt="cover"/></body></html>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/text/cover.xhtml', data: page },
    { name: 'OEBPS/images/front.png', data: picB, method: 0 }]);
  const out = cover(buf);
  check("①' meta cover → 封面页 → 页内第一张图（store）", out !== null && Buffer.from(out).equals(picB));
}
{
  // ② EPUB3 properties="cover-image"
  const opf = '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="x">' +
    manifest([
      `<item id="logo" href="images/logo.png" media-type="image/png"/>`,
      `<item id="cv" href="covers/c001.jpg" media-type="image/jpeg" properties="cover-image"/>`,
      `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`
    ]) + spine(['c1']) + '</package>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/images/logo.png', data: decoy },
    { name: 'OEBPS/covers/c001.jpg', data: picC }]);
  const out = cover(buf);
  check('② EPUB3 properties="cover-image"（manifest 里它不是第一张图）', out !== null && Buffer.from(out).equals(picC));
}
{
  // ③ guide reference type="cover"
  const opf = head + manifest([
    `<item id="cvp" href="text/cover.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="front" href="images/front.png" media-type="image/png"/>`
  ]) + spine(['c1']) + '<guide><reference type="cover" title="Cover" href="text/cover.xhtml"/></guide></package>';
  const page = '<html><body><svg><image xlink:href="../images/front.png"/></svg></body></html>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/text/cover.xhtml', data: page },
    { name: 'OEBPS/images/front.png', data: picB }]);
  const out = cover(buf);
  check('③ guide type="cover" → 封面页（SVG image）', out !== null && Buffer.from(out).equals(picB));
}
{
  // ⑤ 没有任何声明：spine 第一项是「整页只有一张图」的封面页
  const opf = head + manifest([
    `<item id="cvp" href="text/cover.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="front" href="images/front.png" media-type="image/png"/>`
  ]) + spine(['cvp', 'c1']) + '</package>';
  const page = '<html><body><div><img src="../images/front.png" alt=""/></div></body></html>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/text/cover.xhtml', data: page },
    { name: 'OEBPS/images/front.png', data: picB }]);
  const out = cover(buf);
  check('⑤ 无声明：spine 第一项是封面页', out !== null && Buffer.from(out).equals(picB));
}
{
  // ⑤ 不应命中：spine 第一项是正文页（字很多）里夹了一张插图 ⇒ 不能把插图当封面
  const opf = head + manifest([
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="illus" href="images/illus.png" media-type="image/png"/>`
  ]) + spine(['c1']) + '</package>';
  const chapter = '<html><body>' + '<p>这是一段很长的正文，用来证明这一页不是封面页。</p>'.repeat(30) +
    '<img src="../images/illus.png"/></body></html>';
  const buf = epub([{ name: 'META-INF/container.xml', data: container('content.opf') },
    { name: 'content.opf', data: opf }, { name: 'text/ch1.xhtml', data: chapter }, { name: 'images/illus.png', data: decoy }]);
  const out = cover(buf);
  // 走到最后一级兜底「manifest 第一张图」，恰好是这张插图 —— 断言它不是因为「⑤ 命中」才被选中的
  check('⑤ 正文页里的插图不算封面页（只有兜底才会拿到它）', out !== null && Buffer.from(out).equals(decoy));
}
{
  // ③b EPUB3 landmarks：封面页在 nav 的 landmarks 里声明，不排在 spine 第一
  const opf = '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="x">' +
    manifest([
      `<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>`,
      `<item id="cvp" href="text/cover.xhtml" media-type="application/xhtml+xml"/>`,
      `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
      `<item id="front" href="images/front.png" media-type="image/png"/>`
    ]) + spine(['nav', 'c1']) + '</package>';
  const nav = '<nav epub:type="landmarks"><ol><li><a epub:type="toc" href="nav.xhtml"/></li>' +
    '<li><a href="text/cover.xhtml" epub:type="cover">封面</a></li></ol></nav>';
  const page = '<html><body><img src="../images/front.png" alt=""/></body></html>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/nav.xhtml', data: nav },
    { name: 'OEBPS/text/cover.xhtml', data: page }, { name: 'OEBPS/images/front.png', data: picB }]);
  const out = cover(buf);
  check('③b EPUB3 landmarks 声明的封面页（属性顺序无关、封面页不在 spine 里）', out !== null && Buffer.from(out).equals(picB));
}
{
  // ① meta 的 content 写成了 href 而不是 id
  const opf = head + `<metadata><meta content="images/cover.jpg" name="cover"/></metadata>` + manifest([
    `<item id="cv" href="images/cover.jpg" media-type="image/jpeg"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`
  ]) + spine(['c1']) + '</package>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/images/cover.jpg', data: picA }]);
  check('① meta content 写成 href、属性顺序颠倒', cover(buf) !== null && Buffer.from(cover(buf)).equals(picA));
}
{
  // ⑤ 扉页在第一、封面页在第二
  const opf = head + manifest([
    `<item id="title" href="text/title.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="cvp" href="text/cover.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="front" href="images/front.png" media-type="image/png"/>`
  ]) + spine(['title', 'cvp', 'c1']) + '</package>';
  const title = '<html><body><h1>书名</h1><p>作者</p></body></html>';
  const page = '<html><body><img src="../images/front.png" alt=""/></body></html>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/text/title.xhtml', data: title },
    { name: 'OEBPS/text/cover.xhtml', data: page }, { name: 'OEBPS/images/front.png', data: picB }]);
  const out = cover(buf);
  check('⑤ 扉页在第一、封面页在第二', out !== null && Buffer.from(out).equals(picB));
}
{
  // ⑥ 没有任何声明、多张图、封面既不在 spine 里也不叫 cover ⇒ 不猜（宁可没有封面）
  const opf = head + manifest([
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="illus" href="images/illus01.png" media-type="image/png"/>`,
    `<item id="map" href="images/map.png" media-type="image/png"/>`
  ]) + spine(['c1']) + '</package>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf },
    { name: 'OEBPS/images/illus01.png', data: decoy }, { name: 'OEBPS/images/map.png', data: picC }]);
  check('⑥ 无声明 + 多张图都认不出 ⇒ 不猜（返回 null，而不是取第一张）', cover(buf) === null);
}
{
  // ④ 文件名像封面；中文路径 + OPF 里是百分号编码 + ZIP 条目名不带 UTF-8 标志位
  const opf = head + manifest([
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`,
    `<item id="x" href="images/%E5%B0%81%E9%9D%A2.jpg" media-type="image/jpeg"/>`
  ]) + spine(['c1']) + '</package>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf },
    { name: 'OEBPS/images/封面.jpg', data: picA, utf8: false }], { comment: '这个 ZIP 带注释，EOCD 不在文件尾' });
  const out = cover(buf);
  check('④ 文件名像封面 + 百分号编码 + 中文条目名 + ZIP 带注释', out !== null && Buffer.from(out).equals(picA));
}
{
  // ZIP64 结构（小文件也可能被某些工具写成 ZIP64）
  const opf = head + `<metadata><meta name="cover" content="cv-img"/></metadata>` + manifest([
    `<item id="cv-img" href="cover.jpg" media-type="image/jpeg"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`
  ]) + spine(['c1']) + '</package>';
  const buf = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/cover.jpg', data: picA }], { zip64: true });
  const out = cover(buf);
  check('ZIP64 结构', out !== null && Buffer.from(out).equals(picA));
}

// ══════════════════════════════════════════════════════════════════════════
// 3. 「宁缺勿错」：任何对不上的情况都必须返回 null
// ══════════════════════════════════════════════════════════════════════════
{
  const opf = head + `<metadata><meta name="cover" content="cv-img"/></metadata>` + manifest([
    `<item id="cv-img" href="images/cover.jpg" media-type="image/jpeg"/>`,
    `<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>`
  ]) + spine(['c1']) + '</package>';
  const good = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/images/cover.jpg', data: picA }]);
  check('基线：正常文件能取到', cover(good) !== null);

  const bad = Buffer.from(good);
  const entries = listZipEntries(memSource(bad));
  const ce = entries.get('OEBPS/images/cover.jpg');
  bad[ce.offset + 30 + 'OEBPS/images/cover.jpg'.length + 5] ^= 0xFF;   // 改坏压缩数据里的一个字节
  check('压缩数据被改坏 ⇒ null', cover(bad) === null);

  check('文件被截断 ⇒ null', cover(good.subarray(0, good.length - 5)) === null);
  check('没有 container.xml ⇒ null', cover(zip([{ name: 'a', data: 'b' }])) === null);
  check('不是 ZIP ⇒ null', cover(Buffer.from('<html>not a zip</html>')) === null);

  const sizeTooSmall = Buffer.from(good);
  sizeTooSmall[entries.get('OEBPS/images/cover.jpg').offset + 22] ^= 0x01;   // 本地头里的 usize 改掉
  // 中央目录才是依据 ⇒ 仍应成功（说明读的是中央目录，不是本地头）
  check('本地头被改不影响（以中央目录为准）', cover(sizeTooSmall) !== null);

  check('封面超过大小上限 ⇒ null', extractEpubCover(memSource(good), 100) === null);

  const unsupported = epub([...common, { name: 'OEBPS/content.opf', data: opf }, { name: 'OEBPS/images/cover.jpg', data: picA }]);
  const ue = listZipEntries(memSource(unsupported));
  // mimetype + container.xml + ch1.xhtml + content.opf + cover.jpg
  check('中央目录条目数对得上', ue.size === 5, `size=${ue.size}`);
  // readZipEntry：不支持的压缩方式（12 = bzip2）
  const fake = { ...ue.get('OEBPS/images/cover.jpg'), method: 12 };
  check('不支持的压缩方式 ⇒ null', readZipEntry(memSource(unsupported), fake) === null);
}

// ══════════════════════════════════════════════════════════════════════════
// 4. CRC-32 / 指纹
// ══════════════════════════════════════════════════════════════════════════
{
  let ok = true;
  for (const b of [img(5, 1), img(6, 300), img(7, 70000)]) {
    if (crc32(b) !== zlib.crc32(b)) ok = false;
  }
  check('CRC-32 与标准实现一致', ok);
  check('内容指纹是 8 位十六进制', /^[0-9a-f]{8}$/.test(mod.crcHex(crc32(picA))));
}

fs.rmSync(tmpDir, { recursive: true, force: true });
console.log(`\n合计 ${pass + fail} 项：通过 ${pass}，失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
