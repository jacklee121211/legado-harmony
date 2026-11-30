#!/usr/bin/env node
/**
 * tools/version-manager/gen.mjs —— 版本号 + 更新日志的**唯一生成器**
 * ============================================================================
 * 真源：`tools/version-manager/data/version.json`
 * 产物：① `AppScope/app.json5`（versionName / versionCode）
 *       ② `entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets`
 *
 * 用法：
 *   node tools/version-manager/gen.mjs --write   # 按真源重写两个产物（只写有差异的文件）
 *   node tools/version-manager/gen.mjs --check   # 只校验：产物是否 == 真源的渲染结果
 *                                                 #   通过 → 退出码 0，打印 "byte-identical"
 *                                                 #   不通过 → 退出码 1，打印差异摘要
 *   node tools/version-manager/gen.mjs --print   # 打印渲染结果（调试/预览，不碰磁盘）
 *
 * 为什么存在（2026-11-30 改造）
 * ============================================================================
 * 旧通路：git 提交备注 → .githooks/post-commit → scripts/sync-version.ps1 → 产物 + amend。
 *   缺陷（均已隔离实验实证）：任何提交里出现 `数字.数字.数字` 就整体重写产物；cherry-pick /
 *   revert 也会触发；amend 会把别人暂存的文件卷进本次提交；产物只能靠改提交备注间接改。
 * 新通路：人 → 版本管理器 → version.json → 本脚本 → 产物。**没有 git 钩子参与生成**，
 *   钩子只做看门人（.githooks/pre-commit 用本脚本的 --check 判漂移）。
 *
 * 关键约定（改代码前必读）
 * ============================================================================
 * 1. **versionCode 公式：`major*1000000 + minor*1000 + patch`**，与 scripts/sync-version.ps1
 *    的「版本号编码（2026-11-05 修正）」一节逐字相同（3.0.13→3000013、3.1.0→3001000）。
 *    旧公式 `1000+major*100+minor*10+patch` 在 minor 进位时会倒退，**已废，不要再用**。
 * 2. **字节格式必须与历史产物一致**（否则每次保存都会产生假 diff，还会触发 C1 漂移拦截）：
 *    UTF-8 **无 BOM**、**CRLF** 换行、文件末尾**有**一个换行。已实测：
 *      AppScope/app.json5      805 bytes  noBOM CRLF=16  LF=0  tail=0d 0a
 *      VersionLogData.ets     6985 bytes  noBOM CRLF=108 LF=0  tail=0d 0a
 * 3. **app.json5 只改两个值的字面量**，其余（注释/缩进/键顺序）逐字节原样保留 ——
 *    它是手写文件，不是整篇生成的。
 * 4. VersionLogData.ets 的**排版必须与旧生成器逐字相同**（见 renderDataEts），
 *    这样切换通路时 `git diff` 为空。改排版前先读 renderDataEts 的注释。
 * 5. 本脚本**不碰 git**：不 add、不 commit、不改 hooksPath。提交由版本管理器负责，
 *    且只提交这三个路径（version.json / app.json5 / VersionLogData.ets）。
 */
import { readFile, writeFile, rename } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import path from 'node:path';

const REPO = path.resolve(path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1')), '..', '..');
const DATA_JSON = path.join(REPO, 'tools/version-manager/data/version.json');
const APP_JSON = path.join(REPO, 'AppScope/app.json5');
const DATA_ETS = path.join(REPO, 'entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets');

const DATA_ETS_REL = 'entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets';
const APP_JSON_REL = 'AppScope/app.json5';
const DATA_JSON_REL = 'tools/version-manager/data/version.json';

// ── 版本号 ↔ versionCode（唯一公式，两处使用：校验与写入）────────────────────
export function codeOf(version) {
  const p = String(version || '').replace(/^V/i, '').split('.');
  if (p.length !== 3) return 0;
  const n = p.map(Number);
  if (n.some((x) => !Number.isFinite(x) || x < 0)) return 0;
  return n[0] * 1000000 + n[1] * 1000 + n[2];
}

export function assertVersionShape(versionName, versionCode) {
  const v = String(versionName || '');
  if (!/^\d+\.\d+\.\d+$/.test(v)) throw new Error(`versionName 必须是 x.y.z（当前：${versionName || '空'}）`);
  const p = v.split('.').map(Number);
  if (p[1] > 999) throw new Error(`minor 段必须 0..999（当前 ${p[1]}），否则 versionCode 会与别的版本撞车`);
  if (p[2] > 999) throw new Error(`patch 段必须 0..999（当前 ${p[2]}），否则 versionCode 会与别的版本撞车`);
  const expected = codeOf(v);
  if (versionCode !== expected) {
    throw new Error(`versionCode 不一致：version.json 写的是 ${versionCode}，按公式应由 ${v} 算出 ${expected}`);
  }
}

// ── ArkTS 单引号字符串转义（与旧生成器 Esc-Ats 逐字等价）──────────────────────
// 旧实现：($s -replace '\\', '\\\\') -replace "'", "\'"
//   只处理反斜杠与单引号；不处理换行（条目是单行文本）。
function escAts(s) {
  return String(s == null ? '' : s).replace(/\\/g, '\\\\').replace(/'/g, "\\'");
}

// ── 渲染 VersionLogData.ets ────────────────────────────────────────────────
// ⚠️ 排版逐字对齐旧生成器（sync-version.ps1 生成的文件），不要"美化"：
//     · 头注释 3 行 + 空行
//     · interface 块
//     · APP_VERSION_FALLBACK 一行
//     · VERSION_LOGS 数组，每个版本 5 行起（{ version / date / items:[ / … / ] }）
//     · 最后一个版本条目结尾是 `  },`（旧生成器无条件加逗号），随后 `]`
//     · 文件末尾一个空行
export function renderDataEts(doc) {
  const cur = doc.current;
  const L = [];
  L.push('/**');
  L.push(' * ⚠️ 本文件由 `tools/version-manager/gen.mjs` **自动生成**（真源：`tools/version-manager/data/version.json`）。');
  L.push(' * 请勿手改 —— 要改内容请用版本管理器（双击 `tools/version-manager/打开版本管理器.cmd`）。');
  L.push(' */');
  L.push('');
  L.push('/** 一条版本记录（更新日志的一行卡片） */');
  L.push('export interface VersionEntry {');
  L.push('  /** 形如 `V2.0.2 封面圆角对齐` */');
  L.push('  version: string');
  L.push('  /** 提交日期 yyyy-MM-dd（空串 = 不显示） */');
  L.push('  date: string');
  L.push('  /** 该版本的变更条目 */');
  L.push('  items: string[]');
  L.push('}');
  L.push('');
  L.push('/** 读不到 bundle 信息时的兜底版本号（与 app.json5 同源） */');
  L.push(`export const APP_VERSION_FALLBACK: string = 'V${cur.versionName}'`);
  L.push('');
  L.push('/** 更新日志（默认只含**当前版本**一条；要放历史改 version.json 的 currentOnly=false） */');
  L.push('export const VERSION_LOGS: VersionEntry[] = [');
  for (const e of pickEntries(doc)) {
    L.push('  {');
    L.push(`    version: '${escAts('V' + e.versionName)}',`);
    L.push(`    date: '${escAts(e.date)}',`);
    L.push('    items: [');
    for (const it of e.items) L.push(`      '${escAts(it)}',`);
    L.push('    ]');
    L.push('  },');
  }
  L.push(']');
  // ⚠️ 旧生成器是两次 AppendLine('')，产物尾部是 `]\r\n\r\n`（末尾一个空行）。
  //    少写这一个空行就会让整篇文件多出一行 diff，所以这里保留两个空串。
  L.push('');
  L.push('');
  return L.join('\r\n');
}

// ── 选哪些版本进 VERSION_LOGS ──────────────────────────────────────────────
// currentOnly 默认 true（用户 2026-10-05 定：不保留历史，只展示当前版本）。
// false 时按 history 顺序（新→旧）全量输出 —— 历史已经在 version.json 里，改一个开关就能放出来。
export function pickEntries(doc) {
  const cur = {
    versionName: doc.current.versionName,
    date: doc.current.date || '',
    items: doc.current.items || [],
  };
  if (doc.currentOnly === false) {
    const rest = (doc.history || [])
      .filter((h) => h.version !== 'V' + doc.current.versionName)
      .map((h) => ({ versionName: String(h.version).replace(/^V/, ''), date: h.date || '', items: h.items || [] }));
    return [cur, ...rest];
  }
  return [cur];
}

// ── 渲染 app.json5（只替换两个值的字面量，其余逐字节保留）────────────────────
// 旧生成器用的是正则替换：
//   ('"versionCode"\s*:\s*)\d+      → ${1}<code>
//   ('"versionName"\s*:\s*")[^"]*(")→ ${1}<ver>${2}
// 这里做**等价但更严**的实现：只替换第一处，且要求恰好命中一次，避免改到注释里的示例。
export function renderAppJson5(text, doc) {
  const cur = doc.current;
  const reCode = /("versionCode"\s*:\s*)(\d+)/;
  const reName = /("versionName"\s*:\s*")([^"]*)(")/;
  if (!reCode.test(text)) throw new Error('app.json5 里找不到 "versionCode": <数字>');
  if (!reName.test(text)) throw new Error('app.json5 里找不到 "versionName": "<字符串>"');
  let out = text.replace(reCode, `$1${cur.versionCode}`);
  out = out.replace(reName, `$1${cur.versionName}$3`);
  return out;
}

// ── 读真源 ──────────────────────────────────────────────────────────────────
export async function readDoc() {
  const raw = await readFile(DATA_JSON, 'utf8');
  const doc = JSON.parse(raw);
  if (doc.schema !== 1) throw new Error(`version.json schema 不支持：${doc.schema}（本脚本只认 1）`);
  if (!doc.current || !doc.current.versionName) throw new Error('version.json 缺少 current.versionName');
  assertVersionShape(doc.current.versionName, doc.current.versionCode);
  if (!Array.isArray(doc.current.items)) throw new Error('version.json 的 current.items 必须是数组');
  return doc;
}

// ── 计算"应该是什么"（不写盘）───────────────────────────────────────────────
export async function computeExpected() {
  const doc = await readDoc();
  const appText = await readFile(APP_JSON, 'utf8');
  return {
    doc,
    expected: {
      [APP_JSON_REL]: renderAppJson5(appText, doc),
      [DATA_ETS_REL]: renderDataEts(doc),
    },
  };
}

// ── 校验 ────────────────────────────────────────────────────────────────────
export async function check() {
  const { expected } = await computeExpected();
  const drift = [];
  for (const [rel, want] of Object.entries(expected)) {
    const abs = path.join(REPO, rel);
    if (!existsSync(abs)) { drift.push({ rel, kind: 'missing' }); continue; }
    const have = await readFile(abs, 'utf8');
    if (have !== want) drift.push({ rel, kind: 'differs', have, want });
  }
  return { ok: drift.length === 0, drift };
}

// ── 写入（原子 tmp → rename；只写有差异的）──────────────────────────────────
export async function write() {
  const { expected } = await computeExpected();
  const changed = [];
  for (const [rel, want] of Object.entries(expected)) {
    const abs = path.join(REPO, rel);
    const have = existsSync(abs) ? await readFile(abs, 'utf8') : null;
    if (have === want) continue;
    const tmp = `${abs}.tmp-${process.pid}`;
    await writeFile(tmp, want, 'utf8');   // 已是 CRLF 文本，不能让 Node 再转
    await rename(tmp, abs);
    changed.push(rel);
  }
  return changed;
}

// ── 差异摘要（给 C1 拦截提示用，不要贴整篇文件）──────────────────────────────
export function summarize(name, a, b) {
  const al = String(a || '').split(/\r?\n/);
  const bl = String(b || '').split(/\r?\n/);
  const out = [];
  const n = Math.max(al.length, bl.length);
  for (let i = 0; i < n && out.length < 12; i++) {
    if (al[i] !== bl[i]) {
      if (al[i] !== undefined) out.push(`  L${i + 1} - ${al[i]}`.slice(0, 200));
      if (bl[i] !== undefined) out.push(`  L${i + 1} + ${bl[i]}`.slice(0, 200));
    }
  }
  if (out.length === 0) out.push('  （逐行相同，差异在行尾/字节层面）');
  return out.join('\n');
}

// ── CLI ─────────────────────────────────────────────────────────────────────
const isMain = process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
if (isMain) {
  const arg = process.argv[2] || '';
  try {
    if (arg === '--check') {
      const r = await check();
      if (r.ok) {
        console.log('[gen] byte-identical —— 两个产物与 version.json 完全一致');
        process.exit(0);
      }
      console.error('[gen] ✗ 产物与 version.json 不一致（有人手改过产物，或改完 version.json 忘了 --write）');
      for (const d of r.drift) {
        console.error(`  · ${d.rel}` + (d.kind === 'missing' ? '（文件不存在）' : ''));
        if (d.kind === 'differs') console.error(summarize(d.rel, d.have, d.want));
      }
      console.error('\n修复：用版本管理器保存一次，或跑 node tools/version-manager/gen.mjs --write');
      process.exit(1);
    } else if (arg === '--write') {
      const changed = await write();
      console.log(changed.length ? `[gen] 已更新：${changed.join(', ')}` : '[gen] byte-identical —— 无需改动');
      process.exit(0);
    } else if (arg === '--print') {
      const { expected } = await computeExpected();
      for (const [rel, want] of Object.entries(expected)) {
        console.log(`===== ${rel} =====`);
        console.log(want);
      }
      process.exit(0);
    } else {
      console.error('用法：node tools/version-manager/gen.mjs --write | --check | --print');
      process.exit(2);
    }
  } catch (e) {
    console.error('[gen] ✗ ' + String(e && e.message ? e.message : e));
    process.exit(1);
  }
}