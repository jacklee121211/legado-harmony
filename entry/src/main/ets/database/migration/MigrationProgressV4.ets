/**
 * **v4 · 进度真源迁移**（2026-12-01 进度系统重构，步骤 5）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、迁移什么（老用户零丢失的唯一保障）
 * ════════════════════════════════════════════════════════════════════════════
 * 重构前，「精确阅读位置」**只存在 Preferences** 的 `BookCurrentData_<书名>`
 * （值 = 整个 `Books` 对象，其中 `localBookDurChapterPos` 是 ReaderKit 的 `PageDataInfo`）。
 * RDB `books` 表里**没有**任何精确位置（`durChapterIndex` 只是目录号，粒度到章）。
 *
 * 重构后：`ProgressStore` 以 RDB `books.localSpine / localDomPos` 为权威真源。
 * ⇒ 老用户升级上来时，这两列是 `-1 / NULL`，若不做迁移，**所有老书的进度会丢**
 *   （只剩章号 ≈ 回到该章开头）—— 这正是"不能影响已有用户"的硬要求。
 *
 * 本步骤把 `BookCurrentData_<书名>.localBookDurChapterPos` 搬进这两列。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、为什么不枚举 Preferences 的全部键
 * ════════════════════════════════════════════════════════════════════════════
 * `PreferencesUtil` 只暴露了 `getSync`/`hasSync`/`deleteSync` 这类**按键**的 API，
 * `getPreferencesSync()` 是 `private`（见 `PreferencesUtil.ets:50`）。
 * 想枚举全键就得绕到 SDK 的 `getAllSync()`（`@ohos.data.preferences.d.ts:719`），
 * 那需要自己持有 Preferences 实例 —— 为一件事引一套并发的实例管理，**复杂度不划算**。
 *
 * ⇒ 改为**以 `books` 表为驱动**：表里有哪本书，就去读它对应的那个键。
 *   这天然覆盖"所有在书架里的书"，且**不会漏也不会计多** ——
 *   因为进度只对"书架上真实存在的书"有意义（删书时 `BookRename.purge` 已清掉键）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 三、幂等与安全（三条硬保证）
 * ════════════════════════════════════════════════════════════════════════════
 * ① **只迁 `localSpine IS NULL 或 < 0` 的行**（用 `WHERE` 过滤）⇒ 重复执行零副作用、
 *    且**绝不覆盖**重构后新写的正确值。
 * ② **不删 Preferences**（用户决策 Q1=A）⇒ 回退到旧版本 App 仍能读进度。
 * ③ **逐书 try/catch**：单本解析失败只跳过它（记日志），不影响其它书，也不让整步失败。
 *    只有"连 `books` 表都查不出来"这种致命情况才抛错 ⇒ 版本不推进、下次启动重试。
 *
 * 回退：删掉 `MigrationSteps.ts` 里 `toVersion: 4` 那一项，
 *      并把 `CURRENT_SCHEMA_VERSION` 改回 3（版本不前推，本步骤不会执行）。
 */
import DbUtil from '../../common/utils/DbUtil'
import { ColumnInfo, ColumnType } from '../types/ColumnInfo'
import { PreferencesUtil } from '@pura/harmony-utils'
import { parseDomPos } from '../../common/reader/ReaderProgressIo'
import { MIGRATION_TAG } from './SchemaVersion'

/** 一行待迁移的书（只取迁移所需三列） */
interface MigrateRow {
  bookName: string
  localSpine: number
  /** RDB 读出来的 NULL 可能是 0/undefined，统一按"是否 <0"判断，见 SQL 的 WHERE */
  localDomPos: number
}

/** 迁移用的列描述：`localSpine` / `localDomPos` 都是数字/文本，但这里只关心"是否为 NULL" */
const MIGRATE_COLUMNS: ColumnInfo[] = [
  { name: 'bookName', columnName: 'bookName', type: ColumnType.STRING },
  { name: 'localSpine', columnName: 'localSpine', type: ColumnType.LONG }
]

/** v4 迁移统计（只用于日志可观测性） */
interface MigrateStat {
  total: number
  migrated: number
  skippedNoPref: number
  skippedBadPref: number
  skippedNoPos: number
}

/**
 * 从一条 `BookCurrentData_<书名>` 里解析出 `(spine, domPos)`。
 *
 * ⚠️ 这里的取数口径必须与**重构前阅读页的写入**严格一致（否则迁出来的是错的）：
 *   · 重构前写入点：`ReaderPage3.persistScrollProgress` / `pageShow`
 *     `PreferencesUtil.putSync('BookCurrentData_' + name, this.bookData)`
 *   · 值形状：整个 `Books` 对象，其中 `localBookDurChapterPos` 是 `readerCore.PageDataInfo`
 *     带 `resourceIndex: number` 与 `startDomPos: string`
 *
 * 返回 null 表示"这本书在 Preferences 里没有可用的精确位置"（新书/从未读过/字段缺失）。
 */
function readPosFromPref(bookName: string): number[] | null {
  let raw: Object | null = null
  try {
    raw = PreferencesUtil.getSync(`BookCurrentData_${bookName}`, '') as Object
  } catch (e) {
    return null
  }
  if (raw === null || raw === undefined || typeof raw !== 'object') {
    return null   // 没有这个键（getSync 返回默认 '' 是 string）⇒ 未读过
  }
  // 动态取字段：ArkTS 不允许任意下标，但这里对象来自平台反序列化，
  // 用类型断言到最小结构比强转成 Books 更安全（Books 有大量可选字段）。
  const obj = raw as Record<string, Object>
  const pd = obj['localBookDurChapterPos'] as Record<string, Object> | null
  if (pd === null || pd === undefined) {
    return null
  }
  const ri = pd['resourceIndex']
  const dp = pd['startDomPos']
  if (typeof ri !== 'number' || typeof dp !== 'string') {
    return null
  }
  const spine: number = Math.floor(ri as number)
  if (!Number.isFinite(spine) || spine < 0) {
    return null
  }
  const parsed: number[] = parseDomPos(dp as string)
  return [spine, parsed[0], parsed[1]]
}

/**
 * v4 执行体：把 Preferences 里的精确进度补进 RDB 的 `localSpine/localDomPos`。
 *
 * @throws 仅在"查询 books 表本身失败"时抛（让版本不推进、下次重试）；
 *         单本书的任何异常都内部吞掉并计入统计。
 */
export async function migrateProgressPrefsToRdb(): Promise<void> {
  const stat: MigrateStat = {
    total: 0, migrated: 0, skippedNoPref: 0, skippedBadPref: 0, skippedNoPos: 0
  }

  // 只选「还没有精确位置」的行：`localSpine IS NULL` 或 `< 0`（新列的默认值就是 -1）。
  // 这条 WHERE 同时就是**幂等闸门**：迁过的行 localSpine >= 0，永远不会被再次选中。
  const rows: MigrateRow[] = await DbUtil.querySqlForList<MigrateRow>(
    `SELECT bookName, localSpine FROM books WHERE localSpine IS NULL OR localSpine < 0`,
    MIGRATE_COLUMNS)

  stat.total = rows.length
  if (stat.total === 0) {
    console.info(`[${MIGRATION_TAG}] v4 无需迁移：所有书的 localSpine 均已有值`)
    return
  }
  console.info(`[${MIGRATION_TAG}] v4 待迁移 ${stat.total} 本（localSpine 为空/负）`)

  for (let i = 0; i < rows.length; i++) {
    const name: string = rows[i].bookName ?? ''
    if (name.length === 0) {
      stat.skippedBadPref++
      continue
    }
    let pos: number[] | null = null
    try {
      pos = readPosFromPref(name)
    } catch (e) {
      stat.skippedBadPref++
      console.warn(`[${MIGRATION_TAG}] v4 解析 Preferences 失败，跳过《${name}》`, JSON.stringify(e))
      continue
    }
    if (pos === null) {
      stat.skippedNoPos++
      continue
    }
    try {
      // ⚠️ `DbUtil.executeSql(sql)` 只接受一个参数（`DbUtil.ets:78`），不支持 bindArgs ⇒
      //   自行转义。书名里的单引号按 SQLite 约定写成两个单引号（与 `BooksDao.stampReadProgress`
      //   的 `chapterTitle.replace(/'/g, "''")` 同款处理）。
      const safeName: string = name.replace(/'/g, "''")
      const domPos: string =
        `${2 * Math.max(0, Math.floor(pos[1])) + 1}=0#${Math.max(0, Math.floor(pos[2]))};@;0`
      await DbUtil.executeSql(
        `UPDATE books SET localSpine = ${Math.floor(pos[0])}, localDomPos = '${domPos}'` +
        ` WHERE bookName = '${safeName}'`)
      stat.migrated++
    } catch (e) {
      stat.skippedBadPref++
      console.warn(`[${MIGRATION_TAG}] v4 写回 RDB 失败，跳过《${name}》`, JSON.stringify(e))
    }
  }

  console.info(`[${MIGRATION_TAG}] v4 完成：总 ${stat.total}，迁移 ${stat.migrated}，` +
    `无Preferences ${stat.skippedNoPos}，脏数据 ${stat.skippedBadPref}`)
}
