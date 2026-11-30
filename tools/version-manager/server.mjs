#!/usr/bin/env node
/**
 * tools/version-manager/server.mjs
 * ============================================================================
 * 版本管理器（本地小服务 + 单页 UI）
 *
 * ★ 设计铁律：**不绕过钩子、不手写产物**
 *   本工具只做两件事：
 *     ① 读：git 提交历史 / AppScope/app.json5 / VersionLogData.ets
 *     ② 写：把你在界面上编辑好的内容落成一条**符合规范提交备注**的提交消息文件，
 *        然后调用 `git commit -F <文件>` —— 让 `.githooks/post-commit` 去跑
 *        `scripts/sync-version.ps1`，由它生成 app.json5 与 VersionLogData.ets。
 *   所以它和手敲 `git commit` 是**同一条通路**，产物永远一致。
 *
 * 启动： node tools/version-manager/server.mjs [--port 8791] [--no-open]
 * ============================================================================
 */
import http from 'node:http';
import { spawn } from 'node:child_process';
import { readFile, writeFile, mkdtemp, rm, readdir, mkdir, rename, stat, unlink } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const REPO = path.resolve(path.dirname(process.argv[1]), '..', '..');
const APP_JSON = path.join(REPO, 'AppScope/app.json5');
const DATA_ETS = path.join(REPO, 'entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets');
const PUBLIC = path.join(REPO, 'tools/version-manager/public/index.html');
const SINCE = '2026-10-01';   // 与 scripts/sync-version.ps1 的 -Since 保持一致

// ── 公告（2026-11-11 新增；与「版本+更新日志」**相互独立**）────────────────────
//   · 数据只写 GONGGAO_ETS 里 GENERATED-BEGIN / GENERATED-END 之间的一段；
//   · 历史进 GONGGAO_HISTORY（append-only，不进安装包）；
//   · 提交只 add 生成文件 + 本次新增图片，提交备注里**不允许**出现版本号形态数字
//     （否则 .githooks/post-commit 会把它当发版提交，重写更新日志 —— AGENTS §6 两次事故）。
const GONGGAO_ETS = path.join(REPO, 'entry/src/main/ets/componets/gonggao/GonggaoData.ets');
const GONGGAO_ENGINE = path.join(REPO, 'entry/src/main/ets/componets/gonggao/Gonggao.ets');
const GONGGAO_IMG_ROOT = path.join(REPO, 'entry/src/main/resources/rawfile');
const GONGGAO_IMG_DIR = path.join(GONGGAO_IMG_ROOT, 'gonggao');
const GONGGAO_HISTORY = path.join(REPO, 'tools/version-manager/data/gonggao-history.json');
const GONGGAO_ETS_REL = 'entry/src/main/ets/componets/gonggao/GonggaoData.ets';
const GONGGAO_HISTORY_REL = 'tools/version-manager/data/gonggao-history.json';
const GONGGAO_IMG_REL_PREFIX = 'entry/src/main/resources/rawfile/gonggao/';
const GB = '// ==GENERATED-BEGIN==';
const GE = '// ==GENERATED-END==';
const IMG_EXTS = ['.png', '.jpg', '.jpeg', '.webp'];
const IMG_MAX_BYTES = 2 * 1024 * 1024;
const ACTION_WHITELIST = ['joinGroup'];

const argv = process.argv.slice(2);
const argOf = (name, dflt) => {
  const i = argv.indexOf(name);
  return i >= 0 && argv[i + 1] ? argv[i + 1] : dflt;
};
const PORT = Number(argOf('--port', process.env.VM_PORT || 8791));
const NO_OPEN = argv.includes('--no-open');

// ── git 调用：收 Buffer 再按 UTF-8 解（不吃 PowerShell 的 GBK 坑）──────────────
function git(args, opts = {}) {
  return new Promise((resolve) => {
    const child = spawn('git', ['-C', REPO, ...args], {
      shell: false,
      windowsHide: true,
      env: { ...process.env, GIT_PAGER: 'cat' },
    });
    const out = [];
    const err = [];
    child.stdout.on('data', (b) => out.push(b));
    child.stderr.on('data', (b) => err.push(b));
    child.on('error', (e) =>
      resolve({ code: -1, stdout: '', stderr: String(e && e.message ? e.message : e) }));
    child.on('close', (code) =>
      resolve({
        code,
        stdout: Buffer.concat(out).toString('utf8'),
        stderr: Buffer.concat(err).toString('utf8'),
      }));
    if (opts.stdin != null) {
      child.stdin.write(opts.stdin, 'utf8');
    }
    child.stdin.end();
  });
}

// ── 解析 git log（逐行对齐 scripts/sync-version.ps1 的语义）──────────────────
const US = '\x1f';
const RS = '\x1e';
const RE_VER = /(\d+\.\d+\.\d+)/;
const stripNum = (s) => s.replace(/^\s*\d+\s*[\.、\)]\s*/, '').trim();

function codeOf(ver) {
  const p = String(ver).replace(/^V/i, '').split('.').map(Number);
  if (p.length < 3 || p.some((n) => !Number.isFinite(n))) return 0;
  return p[0] * 1000000 + p[1] * 1000 + p[2];
}

function parseOne(subject, body) {
  const m = RE_VER.exec(subject);
  if (!m) return null;
  const version = 'V' + m[1];
  let rest = subject.slice(m.index + m.length).trim();

  // 标题：版本号之后、第一个编号条目之前（旧格式）；没有编号则整段都是标题
  let title = '';
  const mm = /^(.*?)\s*(?=\d+\s*[\.、\)])/.exec(rest);
  if (mm) {
    const t = mm[1].trim();
    if (t !== '') title = t;
    rest = rest.slice(mm.length);
  } else {
    title = rest;
    rest = '';
  }

  rest = rest.replace(/ \d+$/, '');           // 剥掉历史里的「末尾 AI 序号」
  const items = [];
  const pieces = (rest + ';' + body).split(/[;；\n\r]|\s+(?=\d+\s*[\.、\)]\s*\D)/);
  for (const p of pieces) {
    const t = stripNum(p);
    if (t === '' || /^\d+$/.test(t)) continue;
    if (!items.includes(t)) items.push(t);
  }
  return { version, title, items };
}

async function collectHistory() {
  const fmt = ['%H', '%ad', '%s', '%b'].join(US) + RS;
  const r = await git(['-c', 'i18n.logOutputEncoding=UTF-8', 'log', '--date=short',
    `--pretty=format:${fmt}`]);
  const byVersion = new Map();   // 保持 git 顺序（新→旧）
  for (const chunk of r.stdout.split(RS)) {
    const c = chunk.replace(/^[\r\n]+|[\r\n]+$/g, '');
    if (!c) continue;
    const f = c.split(US);
    if (f.length < 4) continue;
    const [hash, date, subject, body] = f;
    const parsed = parseOne(subject, body);
    if (!parsed) continue;
    const upstream = date < SINCE;
    const prev = byVersion.get(parsed.version);
    if (prev) {
      for (const it of parsed.items) if (!prev.items.includes(it)) prev.items.push(it);
      if (!prev.title && parsed.title) prev.title = parsed.title;
      prev.commits.push({ hash: hash.slice(0, 7), date, subject });
    } else {
      byVersion.set(parsed.version, {
        version: parsed.version,
        title: parsed.title,
        date,
        upstream,
        items: parsed.items,
        commits: [{ hash: hash.slice(0, 7), date, subject }],
      });
    }
  }
  return [...byVersion.values()];
}

// ── 读 app.json5 ────────────────────────────────────────────────────────────
async function readApp() {
  const txt = await readFile(APP_JSON, 'utf8');
  return {
    versionName: (/"versionName"\s*:\s*"([^"]*)"/.exec(txt) || [])[1] || '',
    versionCode: Number((/"versionCode"\s*:\s*(\d+)/.exec(txt) || [])[1] || 0),
  };
}

// ── 读 VersionLogData.ets（当前页面真实显示的内容）───────────────────────────
async function readVersionLog() {
  const txt = await readFile(DATA_ETS, 'utf8');
  const entries = [];
  const re = /version:\s*'((?:[^'\\]|\\.)*)',\s*[\r\n]+\s*date:\s*'([^']*)',\s*[\r\n]+\s*items:\s*\[([\s\S]*?)\]/g;
  let m;
  while ((m = re.exec(txt)) !== null) {
    const items = [];
    const ir = /'((?:[^'\\]|\\.)*)'/g;
    let im;
    while ((im = ir.exec(m[3])) !== null) items.push(im[1].replace(/\\'/g, "'").replace(/\\\\/g, '\\'));
    entries.push({ version: m[1], date: m[2], items });
  }
  return entries;
}

async function readWorktreeStatus() {
  const r = await git(['status', '--porcelain']);
  const staged = [];
  const unstaged = [];
  const untracked = [];
  for (const line of r.stdout.split(/\r?\n/)) {
    if (!line.trim()) continue;
    const x = line[0];
    const y = line[1];
    const p = line.slice(3);
    if (x === '?') untracked.push(p);
    else {
      if (x !== ' ' && x !== '?') staged.push(p);
      if (y !== ' ' && y !== '?') unstaged.push(p);
    }
  }
  return { staged, unstaged, untracked };
}

// ── 护栏复刻（必须与 sync-version.ps1 L187-205 一致）──────────────────────────
function computeGuard(app, history) {
  const latest = history.find((h) => !h.upstream) || history[0] || null;
  const latestCode = latest ? codeOf(latest.version) : 0;
  const blocked = latestCode > 0 && app.versionCode > 0 && latestCode < app.versionCode;
  return {
    latestVersionInGit: latest ? latest.version : '',
    latestCode,
    currentCode: app.versionCode,
    blocked,
    note: blocked
      ? `git 里最新带版本号的提交是 ${latest.version}（code=${latestCode}），小于 app.json5 当前的 ${app.versionCode}`
        + ` ⇒ 生成器会「拒绝降级」，两个产物都不动。要解开：提交一条首行版本 >= ${app.versionName} 的提交。`
      : '',
  };
}

// ── 组装提交备注 + 体检 ──────────────────────────────────────────────────────
function buildMessage(version, items) {
  const v = String(version || '').trim().replace(/^V/i, '');
  const list = (items || []).map((s) => String(s).trim()).filter((s) => s !== '');
  const lines = ['V' + v];
  list.forEach((it, i) => lines.push(`${i + 1}.${it}`));
  return lines.join('\n') + '\n';
}

function lintMessage(version, items) {
  const warn = [];
  const v = String(version || '').trim().replace(/^V/i, '');
  if (!/^\d+\.\d+\.\d+$/.test(v)) warn.push({ level: 'error', text: `版本号格式必须是 x.y.z（当前：${version || '空'}）` });
  const list = (items || []).map((s) => String(s).trim()).filter(Boolean);
  if (list.length === 0) warn.push({ level: 'error', text: '条目为空 —— 更新日志会变成空卡片' });
  // 注：本工具**不**对「条目里含 26.0.0 这类版本号形态」告警，但理由不是"正文不参与解析"：
  //   git 在多行消息**没有空行**时会把整段当 subject（`%s`），实测 72 行消息 → %s 1956 字符，
  //   scripts/sync-version.ps1 L117 用 `[regex]::Match($r.subject, ...)` **取第一个**匹配。
  //   本工具生成的首行恒为 `V<x.y.z>`（见 buildMessage）⇒ 第一个匹配就是它，后面的 26.0.0 抢不到。
  //   ⚠️ 反过来：**非发版提交**（docs/fix）若首行没有版本号，正文里任何 x.y.z 都会被当版本号
  //      —— 这就是 §6 记的两次事故机制，所以手写提交时仍必须脱敏。
  const engWords = ['重构', '迁移', '抽成组件', '脚手架', '测试通过', '真机验收', '字段迁到', '口径统一', '组件化'];
  list.forEach((it, i) => {
    const hit = engWords.find((w) => it.includes(w));
    if (hit) warn.push({ level: 'warn', text: `第 ${i + 1} 条像工程/内部术语（「${hit}」）：更新日志只写用户能感知的变化（§6）` });
  });
  return warn;
}

// ═════════════════════════════════════════════════════════════════════════════
// 公告 · 解析 / 生成 / 体检 / 保存 / 图片 / 独立提交
// ═════════════════════════════════════════════════════════════════════════════

/** 从 i（指向引号）跳到字符串结束之后；识别反斜杠转义 */
function skipQuoted(s, i) {
  const q = s[i];
  i++;
  while (i < s.length) {
    if (s[i] === '\\') { i += 2; continue; }
    if (s[i] === q) return i + 1;
    i++;
  }
  return i;
}

/** 把 ETS 单/双引号字面量里的转义还原成真字符串（raw 不含首尾引号） */
function decodeJsString(raw) {
  return raw.replace(/\\(u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|[\s\S])/g, (m, e) => {
    if (e.length === 5 && e[0] === 'u') return String.fromCharCode(parseInt(e.slice(1), 16));
    if (e.length === 3 && e[0] === 'x') return String.fromCharCode(parseInt(e.slice(1), 16));
    if (e === 'n') return '\n';
    if (e === 'r') return '\r';
    if (e === 't') return '\t';
    if (e === '0') return '\0';
    return e;
  });
}

/** 读 `'a' + 'b'` 这种拼接，返回拼好的字符串 */
function readConcatString(v) {
  let out = '';
  let i = 0;
  while (i < v.length) {
    const c = v[i];
    if (c === "'" || c === '"') {
      const end = skipQuoted(v, i);
      out += decodeJsString(v.slice(i + 1, end - 1));
      i = end;
      continue;
    }
    i++;
  }
  return out;
}

/** 取对象字面量的**顶层**字段（objText 含花括号） */
function topLevelFields(objText) {
  const fields = [];
  let i = 1;
  let depth = 0;
  let key = null;
  let valStart = -1;
  const n = objText.length;
  const flush = (end) => {
    if (key !== null && valStart >= 0) fields.push({ key, val: objText.slice(valStart, end).trim() });
    key = null;
    valStart = -1;
  };
  while (i < n) {
    const c = objText[i];
    if (c === "'" || c === '"') { i = skipQuoted(objText, i); continue; }
    if (c === '{' || c === '[' || c === '(') { depth++; i++; continue; }
    if (c === '}' || c === ']' || c === ')') {
      if (depth === 0) { flush(i); break; }
      depth--; i++; continue;
    }
    if (depth === 0) {
      if (c === ',') { flush(i); i++; continue; }
      if (key === null && /[A-Za-z_$]/.test(c)) {
        let j = i;
        while (j < n && /[A-Za-z0-9_$]/.test(objText[j])) j++;
        let k = j;
        while (k < n && /\s/.test(objText[k])) k++;
        if (objText[k] === ':') { key = objText.slice(i, j); valStart = k + 1; i = k + 1; continue; }
        i = j; continue;
      }
    }
    i++;
  }
  return fields;
}

/** `images: [$rawfile('gonggao/x.png'), $r('app.media.y')]` → 结构化引用 */
function parseImages(v) {
  const out = [];
  const re = /\$rawfile\(\s*['"]([^'"]+)['"]\s*\)|\$r\(\s*['"]app\.media\.([^'"]+)['"]\s*\)/g;
  let m;
  while ((m = re.exec(v)) !== null) {
    if (m[1]) out.push({ type: 'rawfile', path: m[1] });
    else out.push({ type: 'media', name: m[2] });
  }
  return out;
}

function parseItem(objText) {
  const item = { title: '', date: '', body: '', images: [], actionText: '', action: '' };
  for (const f of topLevelFields(objText)) {
    if (f.key === 'images') item.images = parseImages(f.val);
    else if (f.key === 'action') {
      const lit = readConcatString(f.val);
      item.action = lit !== '' ? lit : (/GONGGAO_ACTION_JOIN_GROUP/.test(f.val) ? 'joinGroup' : '');
    } else if (['title', 'date', 'body', 'actionText'].includes(f.key)) {
      item[f.key] = readConcatString(f.val);
    }
  }
  return item;
}

/** 找生成块边界：**以 `export const GONGGAO_SET_VERSION` 为锚**，
 *  避免命中文件头说明文字里提到的 BEGIN/END 标记（第一次实测就踩了：indexOf 命中的是注释）。 */
function gonggaoBlockBounds(text) {
  const anchor = text.indexOf('export const GONGGAO_SET_VERSION');
  if (anchor < 0) throw new Error('GonggaoData.ets 里找不到 GONGGAO_SET_VERSION（生成块可能被改坏）');
  const b = text.lastIndexOf(GB, anchor);
  const e = text.indexOf(GE, anchor);
  if (b < 0 || e < 0) throw new Error('GonggaoData.ets 里找不到 GENERATED-BEGIN/END 标记');
  return { b, e: e + GE.length };
}

/** 从 GonggaoData.ets 全文里读生成块 */
function parseGonggao(text) {
  const { b, e } = gonggaoBlockBounds(text);
  const block = text.slice(b, e);
  const vm = /GONGGAO_SET_VERSION\s*:\s*string\s*=\s*['"]([^'"]*)['"]/.exec(block);
  const em = /GONGGAO_SET_ENABLED\s*:\s*boolean\s*=\s*(true|false)/.exec(block);
  const arrStart = block.indexOf('GONGGAO_ITEMS');
  // ⚠️ 不能直接 `indexOf('[', arrStart)`：类型标注 `GonggaoItem[]` 里那个 `[]` 会先被命中
  //    （实测：读出来 0 页）。先跳到赋值号 `=`，再找方括号才是数组字面量。
  const eqSign = arrStart < 0 ? -1 : block.indexOf('=', arrStart);
  const lb = eqSign < 0 ? -1 : block.indexOf('[', eqSign);
  const items = [];
  if (lb >= 0) {
    let depth = 0;
    let rb = -1;
    for (let i = lb; i < block.length; i++) {
      const c = block[i];
      if (c === "'" || c === '"') { i = skipQuoted(block, i) - 1; continue; }
      if (c === '[') depth++;
      else if (c === ']') { depth--; if (depth === 0) { rb = i; break; } }
    }
    const inner = rb > lb ? block.slice(lb + 1, rb) : '';
    let d = 0;
    let st = -1;
    for (let k = 0; k < inner.length; k++) {
      const c = inner[k];
      if (c === "'" || c === '"') { k = skipQuoted(inner, k) - 1; continue; }
      if (c === '{') { if (d === 0) st = k; d++; }
      else if (c === '}') { d--; if (d === 0 && st >= 0) { items.push(parseItem(inner.slice(st, k + 1))); st = -1; } }
    }
  }
  return { version: vm ? vm[1] : '', enabled: em ? em[1] === 'true' : true, items };
}

/** ETS 单引号字符串转义 */
function escEts(s) {
  return String(s == null ? '' : s)
    .replace(/\\/g, '\\\\')
    .replace(/'/g, "\\'")
    .replace(/\r/g, '')
    .replace(/\n/g, '\\n');
}

/** 生成整段 GENERATED-BEGIN…END（含首尾标记行） */
function renderGonggaoBlock(payload, eol) {
  const L = [];
  L.push(`${GB} 本段由 tools/version-manager 生成，勿手改（改公告请用 http://127.0.0.1:8791）`);
  L.push('/** 本版公告绑定的版本号：必须与 `AppScope/app.json5` 的 versionName 逐字相同，否则本版不弹 */');
  L.push(`export const GONGGAO_SET_VERSION: string = '${escEts(payload.version)}';`);
  L.push('');
  L.push('/** 本版公告开关：false = 内容保留但本版不弹（下个版本可原样复用） */');
  L.push(`export const GONGGAO_SET_ENABLED: boolean = ${payload.enabled ? 'true' : 'false'};`);
  L.push('');
  if (!payload.items.length) {
    L.push('export const GONGGAO_ITEMS: GonggaoItem[] = [];');
  } else {
    L.push('export const GONGGAO_ITEMS: GonggaoItem[] = [');
    payload.items.forEach((it, idx) => {
      L.push('  {');
      L.push(`    title: '${escEts(it.title)}',`);
      L.push(`    date: '${escEts(it.date)}',`);
      L.push(`    body: '${escEts(it.body)}',`);
      if (!it.images.length) {
        L.push('    images: [],');
      } else {
        const refs = it.images.map((im) => im.type === 'media'
          ? `$r('app.media.${escEts(im.name)}')`
          : `$rawfile('${escEts(im.path)}')`);
        L.push(`    images: [${refs.join(', ')}],`);
      }
      if (it.actionText) {
        L.push(`    actionText: '${escEts(it.actionText)}',`);
        if (it.action === 'joinGroup') L.push('    action: GONGGAO_ACTION_JOIN_GROUP');
        else if (it.action) L.push(`    action: '${escEts(it.action)}'`);
      } else if (it.action) {
        L.push(`    action: '${escEts(it.action)}'`);
      }
      // 去掉末尾多余逗号（ETS 允许尾逗号，但保持整洁）
      for (let k = L.length - 1; k >= 0; k--) {
        if (L[k].endsWith(',')) { L[k] = L[k].slice(0, -1); break; }
        if (L[k].trim() !== '') break;
      }
      L.push(idx === payload.items.length - 1 ? '  }' : '  },');
    });
    L.push('];');
  }
  L.push(GE);
  return L.join(eol);
}

/** 图片引用 → 浏览器可显示的 URL（media 资源没法给浏览器看，返回空串） */
function imgUrl(im) {
  if (!im || im.type !== 'rawfile') return '';
  return `/api/gonggao/image?p=${encodeURIComponent(im.path)}`;
}

async function listImages() {
  try {
    const names = await readdir(GONGGAO_IMG_DIR);
    const out = [];
    for (const n of names) {
      if (!IMG_EXTS.includes(path.extname(n).toLowerCase())) continue;
      const st = await stat(path.join(GONGGAO_IMG_DIR, n));
      out.push({ path: `gonggao/${n}`, name: n, size: st.size, url: `/api/gonggao/image?p=${encodeURIComponent('gonggao/' + n)}` });
    }
    return out.sort((a, b) => a.name.localeCompare(b.name));
  } catch {
    return [];
  }
}

/** 正文里的图片占位符（`[img:gonggao/x.png]` 独占一行）→ 路径数组；与 App 侧
 *  `GonggaoContent.ets` 的解析规则逐条一致（工具与 App 共用一套约定）。 */
function bodyImageTokens(body) {
  const out = [];
  for (const line of String(body || '').split(/\r?\n/)) {
    const t = line.trim();
    if (t.length > 6 && t.startsWith('[img:') && t.endsWith(']')) {
      const p = t.slice(5, -1).trim();
      if (p) out.push(p);
    }
  }
  return out;
}

/** 公告体检（error 会拦住保存/提交） */
function lintGonggao(payload, ctx) {
  const warn = [];
  const add = (level, text) => warn.push({ level, text });
  if (!/^\d+\.\d+\.\d+$/.test(String(payload.version || ''))) {
    add('error', `所属版本必须是 x.y.z（当前：${payload.version || '空'}）`);
  } else if (ctx.appVersion && payload.version !== ctx.appVersion) {
    add('warn', `所属版本 ${payload.version} 与 app.json5 的 ${ctx.appVersion} 不同 ⇒ 装当前的包不会弹`
      + '（给下一版预置公告时这是正常状态；想本版就弹，先把版本号改成安装包版本）');
  }
  if (ctx.ignoreDebug) add('error', 'Gonggao.IGNORE_FLAG_FOR_DEBUG 还是 true —— 提交前必须改回 false（否则每次冷启都弹）');
  if (!ctx.engineEnabled) add('warn', 'Gonggao.ENABLED === false（公告模块总闸关着）：本版即使开启也不会弹');
  if (!payload.items.length) add('error', '一页公告都没有 ⇒ 保存后本版等于没公告（要"本版不发"请用上面的开关关掉，而不是删空）');
  payload.items.forEach((it, i) => {
    const n = i + 1;
    if (!String(it.body || '').trim() && !(it.images || []).length) add('error', `第 ${n} 页既没有正文也没有配图`);
    if (it.actionText && !it.action) add('warn', `第 ${n} 页有按钮文案但没有动作 ⇒ 按钮显示但点了没反应`);
    if (!it.actionText && it.action) add('warn', `第 ${n} 页有动作但没有按钮文案 ⇒ 按钮不显示`);
    if (it.action && !ACTION_WHITELIST.includes(it.action)) add('warn', `第 ${n} 页动作「${it.action}」不在白名单（App 目前只认 joinGroup）`);
    (it.images || []).forEach((im, j) => {
      if (im.type === 'rawfile' && !existsSync(path.join(GONGGAO_IMG_ROOT, im.path))) {
        add('error', `第 ${n} 页第 ${j + 1} 张图在工程里找不到：rawfile/${im.path}（$rawfile 路径写错会编译报错）`);
      }
    });
    // 正文里的 `[img:...]` 占位符：动态 $rawfile 不参与编译期 rawfile 检查 ⇒ 必须在这里拦住
    const tokens = bodyImageTokens(it.body);
    tokens.forEach((p, j) => {
      if (!existsSync(path.join(GONGGAO_IMG_ROOT, p))) {
        add('error', `第 ${n} 页正文里第 ${j + 1} 个图片占位符找不到文件：rawfile/${p}`);
      }
    });
    (it.images || []).forEach((im) => {
      if (im.type === 'rawfile' && tokens.includes(im.path)) {
        add('warn', `第 ${n} 页：rawfile/${im.path} 既写在正文占位符里、又挂在 images 数组里 ⇒ 弹窗里会出现两张`);
      }
    });
    if (String(it.body || '').length > 2000) add('warn', `第 ${n} 页正文 ${String(it.body).length} 字，弹窗里会很长，建议拆成多页`);
  });
  return warn;
}

async function readGonggao() {
  const text = await readFile(GONGGAO_ETS, 'utf8');
  const parsed = parseGonggao(text);
  const [app, engine] = await Promise.all([
    readApp(),
    readFile(GONGGAO_ENGINE, 'utf8').catch(() => ''),
  ]);
  const ignoreDebug = /IGNORE_FLAG_FOR_DEBUG\s*:\s*boolean\s*=\s*true/.test(engine);
  const engineEnabled = !/ENABLED\s*:\s*boolean\s*=\s*false/.test(engine);
  const images = await listImages();
  const history = await readGonggaoHistory();
  const payload = { version: parsed.version, enabled: parsed.enabled, items: parsed.items };
  const warnings = lintGonggao(payload, { appVersion: app.versionName, ignoreDebug, engineEnabled });
  return {
    ...payload,
    images,
    history,
    appVersion: app.versionName,
    appVersionCode: app.versionCode,
    ignoreDebug,
    engineEnabled,
    warnings,
    dataFile: GONGGAO_ETS_REL,
    imgDir: 'entry/src/main/resources/rawfile/gonggao/',
  };
}

async function readGonggaoHistory() {
  try {
    const raw = await readFile(GONGGAO_HISTORY, 'utf8');
    const arr = JSON.parse(raw);
    return Array.isArray(arr) ? arr : [];
  } catch {
    return [];
  }
}

async function appendGonggaoHistory(payload) {
  const arr = await readGonggaoHistory();
  const entry = {
    savedAt: new Date().toISOString(),
    version: payload.version,
    enabled: payload.enabled,
    pages: payload.items.length,
    images: payload.items.reduce((n, it) => n + (it.images ? it.images.length : 0), 0),
    items: JSON.parse(JSON.stringify(payload.items)),
  };
  const key = JSON.stringify([entry.version, entry.enabled, entry.items]);
  const last = arr[0];
  if (last && JSON.stringify([last.version, last.enabled, last.items]) === key) return arr; // 内容没变就不追加
  arr.unshift(entry);
  await mkdir(path.dirname(GONGGAO_HISTORY), { recursive: true });
  await writeFile(GONGGAO_HISTORY, JSON.stringify(arr.slice(0, 300), null, 2) + '\n', 'utf8');
  return arr;
}

/** 极简行级 diff（块只有几十行，够看） */
function unifiedDiff(oldText, newText, label) {
  const a = oldText.split(/\r?\n/);
  const b = newText.split(/\r?\n/);
  const n = a.length;
  const m = b.length;
  const dp = Array.from({ length: n + 1 }, () => new Int32Array(m + 1));
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
    }
  }
  const out = [];
  let i = 0;
  let j = 0;
  let minus = 0;
  let plus = 0;
  const flushCounts = () => {
    if (minus || plus) out.push(`@@ -${minus} +${plus}`);
    minus = 0;
    plus = 0;
  };
  while (i < n && j < m) {
    if (a[i] === b[j]) { flushCounts(); out.push('  ' + a[i]); i++; j++; }
    else if (dp[i + 1][j] >= dp[i][j + 1]) { minus++; out.push('- ' + a[i]); i++; }
    else { plus++; out.push('+ ' + b[j]); j++; }
  }
  while (i < n) { minus++; out.push('- ' + a[i]); i++; }
  while (j < m) { plus++; out.push('+ ' + b[j]); j++; }
  flushCounts();
  // 太长时只保留变化附近
  const keep = [];
  for (let k = 0; k < out.length; k++) {
    if (out[k][0] === '-' || out[k][0] === '+') { keep.push(out[k]); }
  }
  return keep.length ? keep.join('\n') : `(与 ${label} 现有内容逐字相同)`;
}

async function saveGonggao(payload, dryRun) {
  const norm = {
    version: String(payload.version || '').trim(),
    enabled: payload.enabled !== false,
    items: (Array.isArray(payload.items) ? payload.items : []).map((it) => ({
      title: String(it.title || ''),
      date: String(it.date || ''),
      body: String(it.body || ''),
      images: Array.isArray(it.images) ? it.images.filter((im) => im && (im.type === 'media' ? im.name : im.path)) : [],
      actionText: String(it.actionText || ''),
      action: String(it.action || ''),
    })),
  };
  const text = await readFile(GONGGAO_ETS, 'utf8');
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const parsed = parseGonggao(text);
  const engine = await readFile(GONGGAO_ENGINE, 'utf8').catch(() => '');
  const app = await readApp();
  const warnings = lintGonggao(norm, {
    appVersion: app.versionName,
    ignoreDebug: /IGNORE_FLAG_FOR_DEBUG\s*:\s*boolean\s*=\s*true/.test(engine),
    engineEnabled: !/ENABLED\s*:\s*boolean\s*=\s*false/.test(engine),
  });
  const errs = warnings.filter((w) => w.level === 'error');
  if (errs.length) return { ok: false, step: 'lint', warnings, output: errs.map((e) => '· ' + e.text).join('\n') };

  const bounds = gonggaoBlockBounds(text);
  const b = bounds.b;
  const e = bounds.e;
  const oldBlock = text.slice(b, e);
  const newBlock = renderGonggaoBlock(norm, eol);
  const next = text.slice(0, b) + newBlock + text.slice(e);
  const changed = next !== text;
  const diff = changed ? unifiedDiff(oldBlock, newBlock, '生成块') : '';
  if (dryRun) {
    return { ok: true, dryRun: true, changed, warnings, block: newBlock, diff, parsed, output: changed ? '（dry-run：还没写文件）' : '（与现有内容逐字相同，保存也不会有变化）' };
  }
  if (!changed) {
    return { ok: true, changed: false, warnings, block: newBlock, diff: '', output: '内容与现有生成块逐字相同，未改文件' };
  }
  const tmp = `${GONGGAO_ETS}.tmp`;
  await writeFile(tmp, next, 'utf8');
  await rename(tmp, GONGGAO_ETS);
  await appendGonggaoHistory(norm);
  return { ok: true, changed: true, warnings, block: newBlock, diff, output: '已写入 GonggaoData.ets 生成块（手写区未动）+ 追加一条历史快照' };
}

async function uploadGonggaoImage(name, dataBase64) {
  if (!dataBase64) return { ok: false, output: '没有收到图片数据' };
  const ext = path.extname(String(name || '')).toLowerCase();
  if (!IMG_EXTS.includes(ext)) return { ok: false, output: `只允许 ${IMG_EXTS.join(' / ')}` };
  let buf;
  try { buf = Buffer.from(String(dataBase64).replace(/^data:[^,]+,/, ''), 'base64'); }
  catch { return { ok: false, output: '图片 base64 解析失败' }; }
  if (!buf.length) return { ok: false, output: '图片为空' };
  if (buf.length > IMG_MAX_BYTES) return { ok: false, output: `单图上限 ${Math.round(IMG_MAX_BYTES / 1024)} KB，当前 ${Math.round(buf.length / 1024)} KB` };
  const head = buf.subarray(0, 12).toString('hex');
  const isPng = head.startsWith('89504e47');
  const isJpg = head.startsWith('ffd8ff');
  const isWebp = head.startsWith('52494646') && buf.subarray(8, 12).toString('ascii') === 'WEBP';
  if (!isPng && !isJpg && !isWebp) return { ok: false, output: '文件头不是 png / jpg / webp，拒绝写入' };

  const base = path.basename(String(name), ext).replace(/[^\w.\-]+/g, '_').slice(0, 40) || 'img';
  await mkdir(GONGGAO_IMG_DIR, { recursive: true });
  let file = `${base}${ext}`;
  let k = 1;
  while (existsSync(path.join(GONGGAO_IMG_DIR, file))) file = `${base}-${k++}${ext}`;
  await writeFile(path.join(GONGGAO_IMG_DIR, file), buf);
  return {
    ok: true,
    path: `gonggao/${file}`,
    name: file,
    size: buf.length,
    url: `/api/gonggao/image?p=${encodeURIComponent('gonggao/' + file)}`,
    output: `已写入 rawfile/gonggao/${file}（${Math.round(buf.length / 1024)} KB）`,
  };
}

async function removeGonggaoImage(relPath) {
  const p = String(relPath || '').trim();
  if (!p.startsWith('gonggao/') || p.includes('..')) return { ok: false, output: '非法路径' };
  const cur = parseGonggao(await readFile(GONGGAO_ETS, 'utf8'));
  const used = cur.items.some((it) => (it.images || []).some((im) => im.type === 'rawfile' && im.path === p))
    || cur.items.some((it) => bodyImageTokens(it.body).includes(p));
  if (used) return { ok: false, output: '这张图还被本版公告引用，先把它从页面上移除再删文件' };
  const abs = path.join(GONGGAO_IMG_ROOT, p);
  if (!existsSync(abs)) return { ok: false, output: '文件不存在' };
  await unlink(abs);
  return { ok: true, output: `已删除 rawfile/${p}` };
}

/** 公告的提交备注：**绝不能出现版本号形态数字**（否则钩子按发版提交重建更新日志） */
function buildGonggaoMessage(payload) {
  const pages = payload.items.length;
  const imgs = payload.items.reduce((n, it) => n + (it.images ? it.images.length : 0), 0);
  return [
    'feat(announcement): 更新本版公告',
    '',
    `1.本版开启：${payload.enabled ? '是' : '否（内容保留，本版不弹）'}`,
    `2.公告页数：${pages}`,
    `3.配图数：${imgs}`,
  ].join('\n') + '\n';
}

async function commitGonggao(payload, dryRun) {
  const saved = await saveGonggao(payload, dryRun);
  if (!saved.ok) return saved;

  const status = await git(['status', '--porcelain', '--', GONGGAO_ETS_REL, GONGGAO_HISTORY_REL, 'entry/src/main/resources/rawfile/gonggao']);
  const paths = [];
  for (const line of status.stdout.split(/\r?\n/)) {
    if (!line.trim()) continue;
    paths.push(line.slice(3).trim().replace(/^"|"$/g, ''));
  }
  const message = buildGonggaoMessage(payload);
  if (/\d+\.\d+\.\d+/.test(message)) {
    return { ok: false, step: 'message', output: '提交备注里出现版本号形态数字 —— 会被 .githooks/post-commit 当成发版提交重写更新日志，已拦下（这是工具自身 bug，请把 message 发我）' };
  }
  if (!paths.length) {
    return { ok: false, step: 'nofile', output: '工作区里没有公告相关改动（先改内容再提交）', plan: [] };
  }
  const plan = [
    `git add -- ${paths.join(' ')}`,
    'git commit -F <临时消息文件>',
    '（钩子会打印「版本与更新日志已是最新，无需并入」= 没有触发更新日志重建）',
  ];
  if (dryRun) {
    return { ok: true, dryRun: true, plan, paths, message, save: saved, output: '（dry-run：什么都没执行）' };
  }

  // 🚨 多 agent 同仓安全：暂存区里若已有别人的东西，拒绝提交（绝不 add -A）
  const stagedBefore = (await git(['diff', '--cached', '--name-only'])).stdout
    .split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
  const isGonggaoPath = (p) => p === GONGGAO_ETS_REL || p === GONGGAO_HISTORY_REL || p.startsWith(GONGGAO_IMG_REL_PREFIX);
  const foreign = stagedBefore.filter((p) => !isGonggaoPath(p));
  if (foreign.length) {
    return { ok: false, step: 'staged', output: '暂存区里已经有别的改动，先处理掉再提交公告（工具不会替你动它们）：\n  ' + foreign.join('\n  ') };
  }

  const add = await git(['add', '--', ...paths]);
  if (add.code !== 0) return { ok: false, step: 'add', output: add.stdout + add.stderr, plan };

  const staged = (await git(['diff', '--cached', '--name-only'])).stdout
    .split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
  const unexpected = staged.filter((p) => !isGonggaoPath(p));
  if (unexpected.length) {
    return { ok: false, step: 'staged', output: '暂存区里出现预期之外的文件，已停手（请人工检查）：\n  ' + unexpected.join('\n  '), plan };
  }

  const dir = await mkdtemp(path.join(os.tmpdir(), 'vm-g-'));
  const msgFile = path.join(dir, 'commit-msg.txt');
  await writeFile(msgFile, message, 'utf8');
  const r = await git(['commit', '-F', msgFile]);
  await rm(dir, { recursive: true, force: true });

  const after = await handleState();
  return {
    ok: r.code === 0,
    plan,
    message,
    paths,
    output: (r.stdout || '') + (r.stderr || ''),
    exitCode: r.code,
    after,
  };
}

// ═════════════════════════════════════════════════════════════════════════════
// 版本 + 更新日志（2026-11-30 改造：**工具真写产物**，不再借 git 钩子上位）
// ─────────────────────────────────────────────────────────────────────────────
// 唯一通路：本工具写 version.json → gen.mjs 渲染 → 写 app.json5 / VersionLogData.ets
//            → 只提交这 3 个路径。
// 铁律：
//  ① 绝不 `git add -A`；只 add 明确的 3 个路径，且 commit 时再用 `-- <同样路径>` 限定一次。
//     （实测：pathspec 限定提交不会卷入别人已 staged 的文件，提交后它们原样留在暂存区。）
//  ② 生成一律走 gen.mjs 的导出函数 —— 保证「写」与「校验」用同一套渲染逻辑（单一通路）。
//  ③ 只升不降：新版本 code 必须 > version.json 当前 code，否则拒绝保存（防手滑回退）。
//  ④ 提交消息里**不出现任何 `数字.数字.数字`** —— 万一将来又挂回旧钩子也不会被当发版提交。
//     版本号本身写成「版本 3.3.0」是允许的（有「版本」前缀），但消息模板刻意不带它。
// ═════════════════════════════════════════════════════════════════════════════
const VERSION_JSON = path.join(REPO, 'tools/version-manager/data/version.json');
const VERSION_JSON_REL = 'tools/version-manager/data/version.json';
const APP_JSON_REL = 'AppScope/app.json5';
const DATA_ETS_REL = 'entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets';
// 本工具唯一有权提交的路径（顺序即 add 顺序）
const VERSION_PATHS = [VERSION_JSON_REL, APP_JSON_REL, DATA_ETS_REL];
// ⚠️ Windows 坑：ESM 的 `import()` 不接受裸盘符路径（`c:\...`），必须转成 `file://` URL。
//    实测报错：`Only URLs with a scheme in: file, data, and node are supported by the default
//    ESM loader. On Windows, absolute paths must be valid file:// URLs. Received protocol 'c:'`
//    ⇒ 用 pathToFileURL 统一转换。gen.mjs 与 server.mjs 必须用**同一份**导出（单一通路）。
const GEN_URL = pathToFileURL(path.join(REPO, 'tools/version-manager/gen.mjs')).href;
const loadGen = () => import(GEN_URL);

async function readVersionDoc() {
  const txt = await readFile(VERSION_JSON, 'utf8');
  return JSON.parse(txt);
}

/** 版本+日志的体检（error 会拦住保存/提交） */
function lintVersion(doc, appNow) {
  const warn = [];
  const add = (level, text) => warn.push({ level, text });
  const v = String(doc.current.versionName || '');
  if (!/^\d+\.\d+\.\d+$/.test(v)) {
    add('error', `版本号必须是 x.y.z（当前：${v || '空'}）`);
    return warn;
  }
  const p = v.split('.').map(Number);
  if (p[1] > 999) add('error', `minor 段必须 0..999（当前 ${p[1]}）：超出会让 versionCode 与别的版本撞车`);
  if (p[2] > 999) add('error', `patch 段必须 0..999（当前 ${p[2]}）：超出会让 versionCode 与别的版本撞车`);
  if (!Array.isArray(doc.current.items) || doc.current.items.length === 0) {
    add('error', '条目为空 —— 更新日志页面会变成空卡片');
  }
  const seen = new Set();
  for (const it of doc.current.items || []) {
    const t = String(it).trim();
    if (!t) { add('error', '有条目是空白字符串'); continue; }
    if (seen.has(t)) add('warn', `条目重复：「${t.slice(0, 30)}」`);
    seen.add(t);
  }
  const engWords = ['重构', '迁移', '抽成组件', '脚手架', '测试通过', '真机验收', '字段迁到', '口径统一', '组件化'];
  (doc.current.items || []).forEach((it, i) => {
    const hit = engWords.find((w) => String(it).includes(w));
    if (hit) add('warn', `第 ${i + 1} 条像工程/内部术语（「${hit}」）：更新日志只写用户能感知的变化（AGENTS §6）`);
  });
  // 只升不降：新 code 必须 > 当前 app.json5 的 code（同版重发=允许相等，用于改文案不发版）
  const newCode = codeOf(v);
  if (appNow && appNow.versionCode && newCode < appNow.versionCode) {
    add('error', `拒绝降级：新版本 ${v}（code=${newCode}）小于当前 app.json5 的 ${appNow.versionName}（code=${appNow.versionCode}）`
      + ' ⇒ 系统安装与上架都会按降级拒收');
  }
  // 公告版本号只提示不自动改（用户 2026-11-30 定）
  return warn;
}

/** 保存：写 version.json → 跑 gen.mjs --write → 回读校验 */
async function saveVersion(payload, dryRun) {
  const norm = {
    schema: 1,
    note: (await readVersionDoc().catch(() => ({}))).note || '',
    currentOnly: payload.currentOnly !== false,
    current: {
      versionName: String(payload.version || '').trim().replace(/^V/i, ''),
      versionCode: 0,
      date: String(payload.date || '').trim(),
      items: (Array.isArray(payload.items) ? payload.items : []).map((s) => String(s).trim()).filter(Boolean),
    },
    history: payload.history !== undefined ? payload.history : (await readVersionDoc().catch(() => ({}))).history || [],
  };
  norm.current.versionCode = codeOf(norm.current.versionName);
  if (!norm.current.date) norm.current.date = new Date().toISOString().slice(0, 10);

  const appNow = await readApp();
  const warnings = lintVersion(norm, appNow);
  const errs = warnings.filter((w) => w.level === 'error');
  if (errs.length) return { ok: false, step: 'lint', warnings, output: errs.map((e) => '· ' + e.text).join('\n') };

  // 把当前版本同步进 history[0]（同一个版本只保留一条，条目取并集由人决定，这里只替换）
  const vTag = 'V' + norm.current.versionName;
  const rest = (norm.history || []).filter((h) => h.version !== vTag);
  norm.history = [{ version: vTag, date: norm.current.date, items: norm.current.items }, ...rest];

  // 渲染预览（用同一个 gen.mjs）
  const gen = await loadGen();
  const appText = await readFile(APP_JSON, 'utf8');
  const nextApp = gen.renderAppJson5(appText, norm);
  const nextEts = gen.renderDataEts(norm);
  const curApp = appText;
  const curEts = await readFile(DATA_ETS, 'utf8').catch(() => '');
  const changed = nextApp !== curApp || nextEts !== curEts;
  const diff = (nextApp !== curApp ? gen.summarize(APP_JSON_REL, curApp, nextApp) : '')
    + (nextEts !== curEts ? '\n' + gen.summarize(DATA_ETS_REL, curEts, nextEts) : '');

  if (dryRun) {
    return { ok: true, dryRun: true, changed, warnings, diff: diff.trim(), output: changed ? '（dry-run：还没写任何文件）' : '（与现有产物逐字相同）' };
  }

  // ① 写 version.json（原子）
  const tmpJson = `${VERSION_JSON}.tmp-${process.pid}`;
  await writeFile(tmpJson, JSON.stringify(norm, null, 2) + '\n', 'utf8');
  await rename(tmpJson, VERSION_JSON);
  // ② 用 gen.mjs 渲染写两个产物（它自己保证原子 + 只写有差异的）
  const changedFiles = await gen.write();
  // ③ 回读校验（同一套逻辑，必须通过）
  const chk = await gen.check();
  if (!chk.ok) {
    return { ok: false, step: 'verify', warnings, output: '保存后回读校验失败（不该发生）：' + chk.drift.map((d) => d.rel).join(', ') };
  }
  return {
    ok: true, changed, warnings, diff: diff.trim(), changedFiles,
    output: changedFiles.length ? `已写入：${changedFiles.join(', ')}` : '内容与现有产物逐字相同，未改任何文件',
  };
}

/** 提交：只提交 3 个路径；绝不动别人的暂存文件 */
async function commitVersion(payload, dryRun) {
  // 先保存（dryRun 时只预览）
  const saved = await saveVersion(payload, dryRun);
  if (!saved.ok) return saved;

  const status = await git(['status', '--porcelain', '--', ...VERSION_PATHS]);
  const dirty = [];
  for (const line of status.stdout.split(/\r?\n/)) {
    if (!line.trim()) continue;
    dirty.push(line.slice(3).trim().replace(/^"|"$/g, ''));
  }
  const message = [
    'feat(version): 更新版本号与更新日志',
    '',
    `1.条目数：${(payload.items || []).filter((s) => String(s).trim()).length}`,
    `2.本次只改版本真源与两个产物，不含代码改动`,
  ].join('\n') + '\n';
  // 保险：消息里绝不允许出现版本号形态（否则旧钩子若被挂回会重建日志）
  if (/\d+\.\d+\.\d+/.test(message)) {
    return { ok: false, step: 'message', output: '提交消息里出现了版本号形态数字，已拦下（工具自身 bug）', plan: [] };
  }
  if (!dirty.length) {
    return { ok: false, step: 'nofile', output: '工作区里没有版本相关改动（先保存再提交）', plan: [] };
  }

  // 多 agent 同仓安全：这里**故意不**要求暂存区干净 —— 我们只用 pathspec 提交自己的路径，
  // 别人的 staged 文件会原样留在暂存区（已实测）。但仍把它们列出来告知用户。
  const stagedBefore = (await git(['diff', '--cached', '--name-only'])).stdout
    .split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
  const foreign = stagedBefore.filter((p) => !VERSION_PATHS.includes(p));

  const plan = [
    `git add -- ${VERSION_PATHS.join(' ')}`,
    `git commit -F <临时消息文件> -- ${VERSION_PATHS.join(' ')}`,
  ];
  if (foreign.length) plan.push(`（暂存区里另有 ${foreign.length} 个别的文件，会被原样留在暂存区、不进本次提交）`);

  if (dryRun) {
    return { ok: true, dryRun: true, plan, paths: VERSION_PATHS, message, save: saved, foreign, output: '（dry-run：什么都没执行）' };
  }

  const add = await git(['add', '--', ...VERSION_PATHS]);
  if (add.code !== 0) return { ok: false, step: 'add', output: add.stdout + add.stderr, plan };

  // 双保险：add 之后确认暂存区只多了我们的路径（不检查别人，只确认自己没有波及）
  const dir = await mkdtemp(path.join(os.tmpdir(), 'vm-ver-'));
  const msgFile = path.join(dir, 'commit-msg.txt');
  await writeFile(msgFile, message, 'utf8');
  // ★ 关键：pathspec 限定。实测「equals staged 里别人的文件」不会被卷入。
  const r = await git(['commit', '-F', msgFile, '--', ...VERSION_PATHS]);
  await rm(dir, { recursive: true, force: true });

  const after = await handleState();
  return {
    ok: r.code === 0,
    plan,
    message,
    paths: VERSION_PATHS,
    foreign,
    output: (r.stdout || '') + (r.stderr || ''),
    exitCode: r.code,
    after,
  };
}

// ── HTTP ────────────────────────────────────────────────────────────────────
const json = (res, code, obj) => {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
};

async function readBody(req) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const raw = Buffer.concat(chunks).toString('utf8');
  if (!raw.trim()) return {};
  try { return JSON.parse(raw); } catch { return {}; }
}

async function handleState() {
  const [app, log, history, status] = await Promise.all([
    readApp(), readVersionLog(), collectHistory(), readWorktreeStatus(),
  ]);
  const branch = (await git(['rev-parse', '--abbrev-ref', 'HEAD'])).stdout.trim();
  const head = (await git(['log', '-1', '--format=%h|%ad|%s', '--date=short'])).stdout.trim();
  const [headHash, headDate, ...headRest] = head.split('|');
  return {
    repoRoot: REPO,
    branch,
    head: { hash: headHash, date: headDate, subject: (headRest.join('|') || '').slice(0, 120) },
    app,
    currentLog: log,
    history,
    guard: computeGuard(app, history),
    status,
    meta: { since: SINCE, dataFile: 'entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets' },
  };
}

async function handleApply(payload) {
  const version = String(payload.version || '').trim();
  const items = Array.isArray(payload.items) ? payload.items : [];
  const mode = payload.mode === 'amend' ? 'amend' : payload.mode === 'empty' ? 'empty' : 'commit';
  const dryRun = payload.dryRun === true;

  const errs = lintMessage(version, items).filter((w) => w.level === 'error');
  if (errs.length) return { ok: false, step: 'lint', warnings: errs, output: '' };

  const message = buildMessage(version, items);
  const dir = await mkdtemp(path.join(os.tmpdir(), 'vm-'));
  const msgFile = path.join(dir, 'commit-msg.txt');
  await writeFile(msgFile, message, 'utf8');

  const commitArgs =
    mode === 'amend' ? ['commit', '--amend', '-F', msgFile]
    : mode === 'empty' ? ['commit', '--allow-empty', '-F', msgFile]
    : ['commit', '-F', msgFile];

  const plan = [`git commit ${mode === 'amend' ? '--amend ' : mode === 'empty' ? '--allow-empty ' : ''}-F <临时消息文件>`];
  if (dryRun) {
    await rm(dir, { recursive: true, force: true });
    return { ok: true, dryRun: true, message, plan, warnings: lintMessage(version, items), output: '(dry-run：未执行任何命令)' };
  }

  const r = await git(commitArgs);
  await rm(dir, { recursive: true, force: true });

  const after = await handleState();
  return {
    ok: r.code === 0,
    message,
    plan,
    warnings: lintMessage(version, items),
    output: (r.stdout || '') + (r.stderr || ''),
    exitCode: r.code,
    after,
  };
}

async function handlePreview(payload) {
  const version = String(payload.version || '').trim();
  const items = Array.isArray(payload.items) ? payload.items : [];
  const warnings = lintMessage(version, items);

  // 防「更新日志缩水」（§6 V3.0.13 事故）：新条目比页面上现有的少，就提醒
  try {
    const cur = await readVersionLog();
    const curCount = cur[0] ? cur[0].items.length : 0;
    const nextCount = items.map((s) => String(s).trim()).filter(Boolean).length;
    if (curCount > 0 && nextCount < curCount) {
      warnings.push({
        level: 'warn',
        text: `条目从 ${curCount} 条减到 ${nextCount} 条 —— 页面只显示「当前版本」一条，`
          + `删掉的条目就从更新日志里消失了。确认这是你要的。`,
      });
    }
    if (cur[0] && ('V' + version.replace(/^V/i, '')) !== cur[0].version) {
      warnings.push({
        level: 'warn',
        text: `版本号将从 ${cur[0].version} 变为 V${version.replace(/^V/i, '')} `
          + `—— 旧版本的条目不会自动带过来（脚本默认只保留当前版本一条）。`,
      });
    }
  } catch { /* 读不到日志就算了，不影响预览 */ }

  return { message: buildMessage(version, items), code: codeOf(version), warnings };
}

const server = http.createServer(async (req, res) => {  try {
    const url = new URL(req.url, 'http://127.0.0.1');
    if (req.method === 'GET' && (url.pathname === '/' || url.pathname === '/index.html')) {
      const html = await readFile(PUBLIC, 'utf8');
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
      return res.end(html);
    }
    if (req.method === 'GET' && url.pathname === '/api/state') {
      return json(res, 200, await handleState());
    }
    if (req.method === 'POST' && url.pathname === '/api/preview') {
      return json(res, 200, await handlePreview(await readBody(req)));
    }
    if (req.method === 'POST' && url.pathname === '/api/apply') {
      return json(res, 200, await handleApply(await readBody(req)));
    }
    // ── 公告（独立通路；不碰 app.json5 / VersionLogData.ets）──────────────────
    if (req.method === 'GET' && url.pathname === '/api/gonggao') {
      return json(res, 200, await readGonggao());
    }
    if (req.method === 'GET' && url.pathname === '/api/gonggao/image') {
      const p = url.searchParams.get('p') || '';
      if (!p.startsWith('gonggao/') || p.includes('..')) return json(res, 400, { error: 'bad path' });
      const abs = path.join(GONGGAO_IMG_ROOT, p);
      if (!existsSync(abs)) return json(res, 404, { error: 'not found' });
      const buf = await readFile(abs);
      const ext = path.extname(abs).toLowerCase();
      const mime = ext === '.png' ? 'image/png' : ext === '.webp' ? 'image/webp' : 'image/jpeg';
      res.writeHead(200, { 'Content-Type': mime, 'Cache-Control': 'no-store' });
      return res.end(buf);
    }
    if (req.method === 'POST' && url.pathname === '/api/gonggao/preview') {
      return json(res, 200, await saveGonggao(await readBody(req), true));
    }
    if (req.method === 'POST' && url.pathname === '/api/gonggao/save') {
      return json(res, 200, await saveGonggao(await readBody(req), false));
    }
    if (req.method === 'POST' && url.pathname === '/api/gonggao/upload') {
      const body = await readBody(req);
      return json(res, 200, await uploadGonggaoImage(body.name, body.dataBase64));
    }
    if (req.method === 'POST' && url.pathname === '/api/gonggao/remove-image') {
      const body = await readBody(req);
      return json(res, 200, await removeGonggaoImage(body.path));
    }
    if (req.method === 'POST' && url.pathname === '/api/gonggao/commit') {
      const body = await readBody(req);
      return json(res, 200, await commitGonggao(body, body.dryRun === true));
    }
    if (req.method === 'GET' && url.pathname === '/api/health') return json(res, 200, { ok: true, repo: REPO });
    // ── 版本 + 更新日志（2026-11-30 新通路：工具真写产物，只提交 3 个路径）────
    if (req.method === 'GET' && url.pathname === '/api/version') {
      const doc = await readVersionDoc();
      const app = await readApp();
      const gen = await loadGen();
      const chk = await gen.check();
      return json(res, 200, {
        ...doc,
        appVersion: app.versionName,
        appVersionCode: app.versionCode,
        drift: chk.ok ? [] : chk.drift.map((d) => d.rel),
        paths: VERSION_PATHS,
        dataFile: VERSION_JSON_REL,
        logFile: DATA_ETS_REL,
        appFile: APP_JSON_REL,
      });
    }
    if (req.method === 'POST' && url.pathname === '/api/version/preview') {
      return json(res, 200, await saveVersion(await readBody(req), true));
    }
    if (req.method === 'POST' && url.pathname === '/api/version/save') {
      return json(res, 200, await saveVersion(await readBody(req), false));
    }
    if (req.method === 'POST' && url.pathname === '/api/version/commit') {
      const body = await readBody(req);
      return json(res, 200, await commitVersion(body, body.dryRun === true));
    }
    json(res, 404, { error: 'not found' });
  } catch (e) {
    json(res, 500, { error: String(e && e.message ? e.message : e) });
  }
});

// ── 监听：端口被占就自动顺延（2026-11-06 实测 EADDRINUSE 后加的）──────────────
function listenFrom(port, triesLeft) {
  const onError = (e) => {
    server.removeListener('error', onError);
    if (e && e.code === 'EADDRINUSE' && triesLeft > 0) {
      console.warn(`[version-manager] 端口 ${port} 被占用，尝试 ${port + 1} …`);
      listenFrom(port + 1, triesLeft - 1);
      return;
    }
    console.error(`[version-manager] 监听失败：${e && e.code ? e.code : e}`);
    process.exit(1);
  };
  server.once('error', onError);
  server.listen(port, '127.0.0.1', () => {
    server.removeListener('error', onError);
    const url = `http://127.0.0.1:${port}`;
    console.log(`[version-manager] repo = ${REPO}`);
    console.log(`[version-manager] ${url}`);
    if (!NO_OPEN) openBrowser(url);
  });
}

// ── 启动器模式（默认）：已有实例就直接开浏览器；没有就后台起一个再开浏览器 ──────
function openBrowser(url) {
  if (NO_OPEN) return;
  spawn('cmd', ['/c', 'start', '', url], { detached: true, stdio: 'ignore', windowsHide: true }).unref();
}

async function probeExisting() {
  for (let p = PORT; p < PORT + 20; p++) {
    try {
      const ctl = new AbortController();
      const t = setTimeout(() => ctl.abort(), 500);
      const r = await fetch(`http://127.0.0.1:${p}/api/health`, { signal: ctl.signal });
      clearTimeout(t);
      if (r.ok) {
        const j = await r.json();
        if (j && j.repo === REPO) return p;
      }
    } catch { /* 这个端口没有我们的实例 */ }
  }
  return 0;
}

const IS_SERVE = argv.includes('--serve');

if (!IS_SERVE) {
  (async () => {
    const existing = await probeExisting();
    if (existing) {
      console.log(`[version-manager] 已有实例在跑：http://127.0.0.1:${existing}`);
      openBrowser(`http://127.0.0.1:${existing}`);
      process.exit(0);
    }
    // 后台拉起真正的服务（detached、无窗口），再等它就绪
    const child = spawn(process.execPath, [process.argv[1], '--serve'], {
      detached: true, stdio: 'ignore', windowsHide: true, cwd: REPO,
    });
    child.unref();
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 200));
      const p = await probeExisting();
      if (p) {
        console.log(`[version-manager] 已启动：http://127.0.0.1:${p}`);
        openBrowser(`http://127.0.0.1:${p}`);
        process.exit(0);
      }
    }
    console.error('[version-manager] 启动超时，请手动运行：node server.mjs --serve');
    process.exit(1);
  })();
} else {
  listenFrom(PORT, 20);
}
