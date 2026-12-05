// 沙箱死文件判定规则（entry/src/main/ets/common/utils/SandboxSweepRule.ets）的纯逻辑测试。
// 用法：node scripts/tests/sandbox-sweep-rule.test.mjs
// 与 epub-cover.test.mjs 同一套办法：把 .ets 复制成 .mts 交给 Node 直接跑（测的就是上线的那份）。
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '..', '..');
const srcEts = path.join(repo, 'entry', 'src', 'main', 'ets', 'common', 'utils', 'SandboxSweepRule.ets');
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sweep-rule-test-'));
const mtsPath = path.join(tmpDir, 'SandboxSweepRule.mts');
fs.copyFileSync(srcEts, mtsPath);
const { isDeadFile, keptFileNames, baseNameOf } = await import(pathToFileURL(mtsPath).href);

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

const NOW = Date.now();
const DAY = 24 * 3600 * 1000;
const FRESH = 10 * 60 * 1000;
const row = (name, url = '', builtinCover = '', customCover = '') => ({ name, url, builtinCover, customCover });
const file = (name, ageMs = DAY, isDir = false) => ({ name, isDir, mtimeMs: NOW - ageMs });

// ── 场景：书架上有 3 本书 ───────────────────────────────────────────────────
const rows = [
  row('神墓.txt', '/data/storage/el2/base/haps/entry/files/神墓.txt'),
  row('神墓 (2).epub', '/data/storage/el2/base/haps/entry/files/神墓 (2).epub', '/data/storage/el2/base/haps/entry/files/covers/神墓_(2).epub.1a2b3c4d.png'),
  row('我的书.epub', 'file://com.jk.reader/data/storage/el2/base/haps/entry/files/%E6%88%91%E7%9A%84%E4%B9%A6.epub',
    '/x/files/covers/我的书.epub.9f9f9f9f.png', 'file://com.jk.reader/data/storage/el2/base/haps/entry/files/covers/custom_1733.jpg')
];
const keep = keptFileNames(rows);
const dead = (entry, rowCount = rows.length) => isDeadFile(entry, keep, rowCount, NOW, FRESH);

check('在架的书文件 ⇒ 保留', dead(file('神墓.txt')) === false);
check('在架的书文件（名字带 (2)）⇒ 保留', dead(file('神墓 (2).epub')) === false);
check('在架的书文件（bookUrl 是百分号编码的 URI）⇒ 保留', dead(file('我的书.epub')) === false);
check('在架的自带封面（内容指纹命名）⇒ 保留', dead(file('神墓_(2).epub.1a2b3c4d.png')) === false);
check('在架的 PDF/DOCX 式封面名 ⇒ 保留', dead(file('我的书.epub.9f9f9f9f.png')) === false);
check('在架的自定义封面 ⇒ 保留', dead(file('custom_1733.jpg')) === false);
check('分组封面（custom_ 开头、不在书籍表里）⇒ 保留', dead(file('custom_20241205.jpg')) === false);

check('已删书留下的孤儿书文件 ⇒ 死文件', dead(file('ImportTestA.epub')) === true);
check('已删书留下的孤儿 TXT ⇒ 死文件', dead(file(' defaults.txt'.trim())) === true);
check('已删书留下的旧式封面（按书名命名）⇒ 死文件', dead(file('ImportTestA.epub.png')) === true);
check('已删书留下的内容指纹封面 ⇒ 死文件', dead(file('ImportTestA_(3).epub.5a56578c.png')) === true);

check('子目录 ⇒ 不看', dead(file('normalized', DAY, true)) === false);
check('非白名单扩展名 ⇒ 不看', dead(file('persistent_storage')) === false);
check('非白名单扩展名（json）⇒ 不看', dead(file('神墓_catalog.json')) === false);
check('隐藏文件 ⇒ 不看', dead(file('.hidden.epub')) === false);
check('空文件名 ⇒ 不看', dead(file('')) === false);
check('刚才改过的（导入进行中）⇒ 保留', dead(file('刚导入.epub', 30 * 1000)) === false);
check('修改时刻读不出来 ⇒ 保留', dead({ name: 'x.epub', isDir: false, mtimeMs: NaN }) === false);
check('修改时刻为 0 ⇒ 保留', dead({ name: 'x.epub', isDir: false, mtimeMs: 0 }) === false);
check('系统时钟被拨回（文件「来自未来」）⇒ 保留', dead(file('x.epub', -DAY)) === false);
check('书架为空 / 库没读到（行数 0）⇒ 一个都不删', isDeadFile(file('ImportTestA.epub'), new Set(), 0, NOW, FRESH) === false);
check('书架行数 < 0 ⇒ 一个都不删', isDeadFile(file('ImportTestA.epub'), new Set(), -1, NOW, FRESH) === false);
check('baseNameOf：普通路径', baseNameOf('/a/b/c.epub') === 'c.epub');
check('baseNameOf：百分号编码', baseNameOf('file://x/data/%E6%88%91.epub') === '我.epub');
check('baseNameOf：解不出的编码用原文', baseNameOf('file://x/%E6%88%91.epub'.replace('E6%88%91', 'E6%88')) === '%E6%88.epub');
check('baseNameOf：空值', baseNameOf(undefined) === '' && baseNameOf(null) === '' && baseNameOf('') === '');

fs.rmSync(tmpDir, { recursive: true, force: true });
console.log(`\n合计 ${pass + fail} 项：通过 ${pass}，失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
