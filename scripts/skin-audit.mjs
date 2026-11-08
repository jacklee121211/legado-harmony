/**
 * skin-audit.mjs —— 皮肤系统自检（图片皮肤包 manifest / 素材完整性 / 画布比例）
 * ============================================================================
 * 检查对象：`entry/src/main/resources/rawfile/skins/`（index.json + 各纹样包）。
 *
 * 校验内容（对应规范 `docs/主题皮肤系统-设计规范与交接-2026-11-06.md` §4 皮肤包格式）：
 *   1. index.json 不存在 ⇒ 输出「无图片皮肤包」并以 0 退出（纯 code 皮肤属正常形态）；
 *   2. packs 数组每个 id 必须存在 `<id>/manifest.json`（缺 = FAIL）；
 *      skins/ 下存在但 index 未列出的包目录（WARN）；
 *   3. manifest：formatVersion===1、id 与目录名一致、name 非空（缺 = FAIL）；
 *   4. elements / dark 数组逐项：key/type/asset 非空；type ∈ {code,image,svg,symbol-ttf}；
 *      image/svg 的 asset 文件必须存在（相对 manifest 所在目录解析）；
 *      合法 key 清单之外的 key = WARN（对齐 SkinCore.SkinElementKey 常用六键，
 *      证据：entry/src/main/ets/common/theme/SkinCore.ets L29-L67）；
 *   5. 素材画布比例：手工解析 PNG 头（IHDR 宽高在 16..24 字节，大端），与目标比例比对
 *      （±2% 容差）：band → 10:3；text.frame → 3:4；infobar.bg → 1200:56；infobar.lean → 5:1。
 *      code 类型无 asset，跳过（证据：SkinStore.ets builtinCodePack L556-L579，code 槽位无 asset）。
 *
 * 判定口径：FAIL = 会直接导致运行期崩/渲染不出来；WARN = 不致命但需人工过目。
 * 退出码：0 = 无 FAIL（可有 WARN）；1 = 有 FAIL。
 *
 * 用法（Node ≥18，零依赖，任意 cwd 均可）：
 *   node scripts/skin-audit.mjs
 */
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { join, dirname, resolve, extname } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const ROOT = resolve(here, '..')
const SKINS_DIR = join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'skins')
const INDEX_JSON = join(SKINS_DIR, 'index.json')

// ── 口径常量（与 SkinCore.ets 对齐）──────────────────────────────────────────
/** SkinAssetType（SkinCore.ets L14-L23）：code / image / svg / symbol-ttf */
const VALID_TYPES = ['code', 'image', 'svg', 'symbol-ttf']
/** 五元素合法 key 清单（任务口径，对齐 SkinElementKey 常用六键，SkinCore.ets L29-L47） */
const KNOWN_KEYS = new Set([
  'reader.band.top',
  'reader.band.bottom',
  'reader.text.frame',
  'reader.infobar.bg.top',
  'reader.infobar.bg.bottom',
  'reader.infobar.lean'
])
/** 画布比例目标（按 key 依序匹配，先命中先用） */
const RATIO_RULES = [
  { match: (k) => k.includes('band'), target: [10, 3], label: '10:3' },
  { match: (k) => k === 'reader.text.frame', target: [3, 4], label: '3:4' },
  { match: (k) => k.startsWith('reader.infobar.bg'), target: [1200, 56], label: '1200:56' },
  { match: (k) => k === 'reader.infobar.lean', target: [5, 1], label: '5:1' }
]
const RATIO_TOLERANCE = 0.02 // ±2%

// ── 输出与计数 ────────────────────────────────────────────────────────────────
let nPass = 0
let nWarn = 0
let nFail = 0
let nSkip = 0

function pass(tag, detail) {
  nPass++
  console.log(`PASS  ${tag}${detail ? ' — ' + detail : ''}`)
}
function warn(tag, detail) {
  nWarn++
  console.log(`WARN  ${tag}${detail ? ' — ' + detail : ''}`)
}
function fail(tag, detail) {
  nFail++
  process.exitCode = 1
  console.log(`FAIL  ${tag}${detail ? ' — ' + detail : ''}`)
}
function skip(tag, detail) {
  nSkip++
  console.log(`SKIP  ${tag}${detail ? ' — ' + detail : ''}`)
}

// ── PNG 头解析（手工，零依赖）───────────────────────────────────────────────
// PNG 签名 8 字节 + IHDR 块：4 字节长度 + 'IHDR'(8..12) + 宽(16..20) + 高(20..24)，均大端。
const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

/** 返回 {w,h}；非 PNG / 头不合法返回 null */
function pngSize(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 24) return null
  if (!buf.subarray(0, 8).equals(PNG_SIG)) return null
  return { w: buf.readUInt32BE(16), h: buf.readUInt32BE(20) }
}

// ── 逐槽位校验 ────────────────────────────────────────────────────────────────
/**
 * 校验一个槽位数组（manifest 的 elements 或 dark）。
 * @param {string} packId 包 id（= 目录名）
 * @param {unknown} slots 槽位数组
 * @param {string} arrName 数组名（elements / dark）
 * @param {string} packDir manifest 所在目录（asset 相对它解析）
 */
function auditSlots(packId, slots, arrName, packDir) {
  if (!Array.isArray(slots)) {
    fail(`[${packId}] ${arrName}`, '存在但不是数组')
    return
  }
  if (slots.length === 0) {
    warn(`[${packId}] ${arrName}`, '数组为空（该包没有任何皮肤元素）')
    return
  }
  for (let i = 0; i < slots.length; i++) {
    const s = slots[i]
    const tag = `[${packId}] ${arrName}[${i}]`
    if (s === null || typeof s !== 'object' || Array.isArray(s)) {
      fail(tag, '不是对象')
      continue
    }
    const key = s.key
    const type = s.type
    const asset = s.asset

    // 1) key
    if (typeof key !== 'string' || key === '') {
      fail(`${tag} key`, '缺失或为空')
    } else if (!KNOWN_KEYS.has(key)) {
      warn(`${tag} key="${key}"`, '不在五元素合法 key 清单（皮肤可加载但渲染层不认识）')
    } else {
      pass(`${tag} key=${key}`)
    }

    // 2) type
    if (typeof type !== 'string' || type === '') {
      fail(`${tag} type`, '缺失或为空')
    } else if (!VALID_TYPES.includes(type)) {
      fail(`${tag} type="${type}"`, `不在合法通道 { ${VALID_TYPES.join(', ')} }`)
    } else {
      pass(`${tag} type=${type}`)
    }
    const typeOk = typeof type === 'string' && VALID_TYPES.includes(type)

    // 3) asset：code 通道零素材可省略（对齐 SkinStore.builtinCodePack）；其余通道必填
    const assetMissing = asset === undefined || asset === null
    const assetEmpty = typeof asset === 'string' && asset === ''
    if (typeOk && type === 'code') {
      if (!assetMissing && assetEmpty) {
        fail(`${tag} asset`, 'code 通道 asset 为空字符串（要么省略要么给有效值）')
      } else if (assetMissing) {
        skip(`${tag} asset`, 'code 通道零素材，跳过 asset/比例校验')
      } else {
        pass(`${tag} asset="${asset}"（code 通道，不做文件校验）`)
      }
      continue // code 无素材文件，比例校验无从谈起
    }
    if (assetMissing || assetEmpty) {
      fail(`${tag} asset`, `${type ?? '?'} 通道 asset 缺失或为空`)
      continue
    }
    if (typeof asset !== 'string') {
      fail(`${tag} asset`, '不是字符串')
      continue
    }
    pass(`${tag} asset="${asset}"`)

    // 4) 文件存在性：规范只强制 image/svg；symbol-ttf 缺文件降级为 WARN（运行期有回落）
    const assetPath = resolve(packDir, asset)
    const exists = existsSync(assetPath)
    if (type === 'image' || type === 'svg') {
      if (!exists) {
        fail(`${tag} asset 文件`, `${asset} 不存在（相对 manifest 目录解析）`)
        continue
      }
      pass(`${tag} asset 文件存在`)
    } else if (type === 'symbol-ttf') {
      if (!exists) warn(`${tag} asset 文件`, `${asset} 不存在（symbol-ttf 通道缺文件仅告警）`)
      else pass(`${tag} asset 文件存在`)
    }

    // 5) 画布比例：仅 PNG 可解析（svg / ttf 无 IHDR）
    if (!exists) continue
    if (extname(asset).toLowerCase() !== '.png') {
      skip(`${tag} 画布比例`, `${asset} 非 PNG，跳过（无 IHDR 可解析）`)
      continue
    }
    let buf
    try {
      buf = readFileSync(assetPath)
    } catch (e) {
      fail(`${tag} asset 读取`, String(e))
      continue
    }
    const size = pngSize(buf)
    if (!size) {
      fail(`${tag} PNG 头`, `${asset} 签名/IHDR 不合法（疑似改名或损坏文件）`)
      continue
    }
    pass(`${tag} PNG 尺寸 ${size.w}x${size.h}`)
    const rule = RATIO_RULES.find((r) => r.match(key))
    if (!rule) {
      skip(`${tag} 画布比例`, `key="${key}" 无比例口径，跳过`)
      continue
    }
    const actual = size.w / size.h
    const target = rule.target[0] / rule.target[1]
    const dev = target === 0 ? Infinity : Math.abs(actual - target) / target
    const devPct = (dev * 100).toFixed(2)
    if (dev <= RATIO_TOLERANCE) {
      pass(`${tag} 画布比例`, `${size.w}/${size.h}=${actual.toFixed(4)} 目标 ${rule.label}=${target.toFixed(4)}（偏差 ${devPct}% ≤ 2%）`)
    } else {
      warn(`${tag} 画布比例`, `${size.w}x${size.h} 实际 ${actual.toFixed(4)}，目标 ${rule.label}=${target.toFixed(4)}，偏差 ${devPct}% > 2%`)
    }
  }
}

// ── 主流程 ────────────────────────────────────────────────────────────────────
console.log(`[skin-audit] 仓库根：${ROOT}`)
console.log(`[skin-audit] 皮肤目录：${SKINS_DIR}`)

if (!existsSync(INDEX_JSON)) {
  console.log('[skin-audit] 无图片皮肤包（skins/index.json 不存在，纯 code 皮肤形态，属正常）')
  process.exitCode = 0
} else {
  let index
  try {
    index = JSON.parse(readFileSync(INDEX_JSON, 'utf8'))
  } catch (e) {
    fail('[index.json]', `解析失败：${e}`)
    index = null
  }
  const packs = index && index.packs
  if (index !== null && !Array.isArray(packs)) {
    fail('[index.json]', `packs 不是数组（实际 ${packs === undefined ? '缺失' : typeof packs}）`)
  }

  if (Array.isArray(packs)) {
    pass('[index.json]', `packs 列出 ${packs.length} 个包：${packs.join(', ')}`)
    const seen = new Set()
    for (const rawId of packs) {
      if (typeof rawId !== 'string' || rawId === '') {
        fail('[index.json]', `packs 含非字符串/空 id：${JSON.stringify(rawId)}`)
        continue
      }
      if (seen.has(rawId)) {
        warn('[index.json]', `packs 重复列出 "${rawId}"（只审计一次）`)
        continue
      }
      seen.add(rawId)
      const packDir = join(SKINS_DIR, rawId)
      const manifestPath = join(packDir, 'manifest.json')
      console.log(`\n── 包 ${rawId} ──────────────────────────────────`)
      if (!existsSync(manifestPath)) {
        fail(`[${rawId}] manifest.json`, `index 已列出但 ${manifestPath} 不存在`)
        continue
      }
      let m
      try {
        m = JSON.parse(readFileSync(manifestPath, 'utf8'))
      } catch (e) {
        fail(`[${rawId}] manifest.json`, `解析失败：${e}`)
        continue
      }
      // formatVersion
      if (m.formatVersion === 1) pass(`[${rawId}] formatVersion = 1`)
      else fail(`[${rawId}] formatVersion`, `期望 1，实际 ${JSON.stringify(m.formatVersion)}`)
      // id 与目录一致
      if (m.id === rawId) pass(`[${rawId}] id 与目录名一致`)
      else fail(`[${rawId}] id`, `manifest.id=${JSON.stringify(m.id)} ≠ 目录名 "${rawId}"`)
      // name
      if (typeof m.name === 'string' && m.name.trim() !== '') pass(`[${rawId}] name = "${m.name}"`)
      else fail(`[${rawId}] name`, '缺失或为空')
      // elements / dark
      if (m.elements === undefined) fail(`[${rawId}] elements`, '缺失（manifest 必须有 elements 数组）')
      else auditSlots(rawId, m.elements, 'elements', packDir)
      if (m.dark !== undefined) auditSlots(rawId, m.dark, 'dark', packDir)
    }

    // 反向：目录存在但 index 未列出
    console.log('\n── 反向核对（index 未列出的目录）──────────────')
    let unlisted = 0
    if (existsSync(SKINS_DIR)) {
      for (const e of readdirSync(SKINS_DIR, { withFileTypes: true })) {
        if (!e.isDirectory()) continue
        if (seen.has(e.name)) continue
        unlisted++
        const hasManifest = existsSync(join(SKINS_DIR, e.name, 'manifest.json'))
        warn(`skins/${e.name}/`, `目录存在但 index.json 未列出${hasManifest ? '（含 manifest.json，疑似漏登记）' : '（无 manifest.json）'}`)
      }
    }
    if (unlisted === 0) pass('反向核对', 'skins/ 下没有 index 未列出的子目录')
  }
}

// ── 汇总 ──────────────────────────────────────────────────────────────────────
console.log('\n══════════════ 汇总 ══════════════')
console.log(`PASS ${nPass} · WARN ${nWarn} · FAIL ${nFail}${nSkip > 0 ? ` · SKIP ${nSkip}（不计数）` : ''}`)
console.log(process.exitCode === 1 ? '结论：有 FAIL（退出码 1）' : '结论：无 FAIL（退出码 0）')
