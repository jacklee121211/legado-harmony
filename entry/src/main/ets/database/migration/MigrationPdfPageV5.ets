/**
 * **v5 · PDF 页码列回填**（2026-12-01 进度系统重构，步骤 6 / 用户决策 Q2=B）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、为什么需要这一步
 * ════════════════════════════════════════════════════════════════════════════
 * 重构前 PDF 把**页码写进 `durChapterIndex`**（`PdfViewerPage.ets:212` 老行号），
 * 与 TXT 的"目录号"共用同一列 —— 两种语义混在一列。
 * v5 新增 `books.pdfPage` 列作为 PDF 页码的**权威列**。
 *
 * 老库升级上来时 `pdfPage` 是默认 `-1`，而**真实页码还留在 `durChapterIndex`**。
 * 不迁移的话，`PdfViewerPage.open()` 虽然有 `durChapterIndex` 兜底（见那里的三元链），
 * 功能不会坏；但一旦用户翻一页，`saveProgress` 就会写 `pdfPage`，
 * 此后 `durChapterIndex` 与 `pdfPage` 会**长期并存两份页码**（口径分叉隐患）。
 * ⇒ 本步骤把老数据一次性对齐到新列，之后只看 `pdfPage`。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、如何识别"PDF 行"（这是本步骤唯一的判断点）
 * ════════════════════════════════════════════════════════════════════════════
 * 用 `bookUrl` 扩展名判定（与工程既有 `isPdfPath()` 同一口径）：
 *   `bookUrl` 以 `.pdf` 结尾（不区分大小写）。
 * ⚠️ 不用 `durChapterIndex > 0` 之类的启发式 —— TXT 的目录号也 >0，会误伤。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 三、幂等与安全
 * ════════════════════════════════════════════════════════════════════════════
 * ① 只处理 `pdfPage IS NULL OR pdfPage < 0` 的行 ⇒ 迁移过的行不再选中（重复执行零副作用）。
 * ② 只更新 `pdfPage` 一列，**不动** `durChapterIndex`（阅读统计百分比依赖它，见
 *    `PdfViewerPage.saveProgress` 的 Q2=B 注释）⇒ 迁移不会造成统计回归。
 * ③ 逐书 try/catch：单本失败只跳过并告警。
 *
 * 回退：删掉 `MigrationSteps.ets` 的 `toVersion: 5` 并把 `CURRENT_SCHEMA_VERSION` 改回 4。
 */
import DbUtil from '../../common/utils/DbUtil'
import { ColumnInfo, ColumnType } from '../types/ColumnInfo'
import { MIGRATION_TAG } from './SchemaVersion'

/** 待处理行：书名（日志用）+ bookUrl（判 PDF）+ 旧页码 + 新旧列状态 */
interface PdfRow {
  bookName: string
  bookUrl: string
  durChapterIndex: number
  pdfPage: number
}

const PDF_COLUMNS: ColumnInfo[] = [
  { name: 'bookName', columnName: 'bookName', type: ColumnType.STRING },
  { name: 'bookUrl', columnName: 'bookUrl', type: ColumnType.STRING },
  { name: 'durChapterIndex', columnName: 'durChapterIndex', type: ColumnType.LONG },
  { name: 'pdfPage', columnName: 'pdfPage', type: ColumnType.LONG }
]

/** 是否 PDF 文件（与工程既有 `isPdfPath()` 同口径：`bookUrl` 以 .pdf 结尾） */
function looksLikePdf(url: string): boolean {
  const u: string = (url ?? '').toLowerCase()
  return u.endsWith('.pdf')
}

/**
 * v5 执行体：把老 PDF 行的 `durChapterIndex`（当时存的页码）回填进 `pdfPage`。
 *
 * @throws 仅当"查询 books 表本身失败"时抛（版本不推进、下次重试）。
 */
export async function backfillPdfPage(): Promise<void> {
  // 只选 pdfPage 还没值的行（幂等闸门）。注意：不能用 `bookUrl LIKE '%.pdf'`，
  // 因为 bookUrl 可能是带查询串的 URI；这里取出来用 JS 判，口径与 isPdfPath 一致。
  const rows: PdfRow[] = await DbUtil.querySqlForList<PdfRow>(
    `SELECT bookName, bookUrl, durChapterIndex, pdfPage FROM books ` +
    `WHERE pdfPage IS NULL OR pdfPage < 0`,
    PDF_COLUMNS)

  if (rows.length === 0) {
    console.info(`[${MIGRATION_TAG}] v5 无需回填：所有行 pdfPage 均已有值`)
    return
  }

  let pdfCount = 0
  let done = 0
  for (let i = 0; i < rows.length; i++) {
    const r: PdfRow = rows[i]
    if (!looksLikePdf(r.bookUrl ?? '')) {
      continue   // 非 PDF：pdfPage 保持 -1 是正确状态，不必处理
    }
    pdfCount++
    const page: number = Math.floor(r.durChapterIndex ?? 0)
    if (!Number.isFinite(page) || page < 0) {
      continue
    }
    try {
      const safeName: string = (r.bookName ?? '').replace(/'/g, "''")
      // 只写 pdfPage 一列：不动 durChapterIndex（统计百分比仍依赖它）
      await DbUtil.executeSql(
        `UPDATE books SET pdfPage = ${page} WHERE bookName = '${safeName}'`)
      done++
    } catch (e) {
      console.warn(`[${MIGRATION_TAG}] v5 回填失败，跳过《${r.bookName}》`, JSON.stringify(e))
    }
  }

  console.info(`[${MIGRATION_TAG}] v5 完成：扫描 ${rows.length} 行，其中 PDF ${pdfCount} 本，回填 ${done} 本`)
}
