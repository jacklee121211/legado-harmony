/**
 * 沙箱「死文件」清理 —— **每天第一次回到前台时跑一次**（2026-12-05，用户设计）。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、为什么要有它
 * ════════════════════════════════════════════════════════════════════════════
 * 2026-12-05 之前「删除书籍」不删沙箱里的书文件（该缺陷当天已修，见 `booksUtils.delBooksById`），
 * 老用户设备上留着大量打不开的孤儿文件；它们还会占住文件名，让同名书再导入只能叫 (2)、(3)。
 * 用户口径：不要一次性清理，要一个**常驻机制**，每天第一次启动时清一次死文件；
 * App 一直在后台、从不冷启动的情况 ⇒ 挂在「回到前台」上，不必等冷启动。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、什么时候跑（按真实时间，不走定时唤醒）
 * ════════════════════════════════════════════════════════════════════════════
 * `EntryAbility.onForeground` → `scheduleIfDue()`：
 *   · 本地日期与上次清理那天不同，**且**距上次清理 ≥ 12 小时 ⇒ 延迟 8 秒后跑一次
 *     （延迟是为了避开启动期的 IO；「≥ 12 小时」防系统时钟被拨回后一天内反复跑）；
 *   · 否则什么都不做（每次回前台只读两个 Preferences 键，开销可忽略）。
 * 进程被系统随时杀掉也没关系：状态落在 Preferences，下次回前台接着判。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 三、安全性（这是删用户文件的逻辑）
 * ════════════════════════════════════════════════════════════════════════════
 *   · 删什么完全由 `SandboxSweepRule.isDeadFile()` 决定（纯规则，电脑上有测试），
 *     只看 `files/` 根目录与 `files/covers/` 两处、只认扩展名白名单、`custom_` 不碰；
 *   · **库没就绪 / 读库失败 / 读库超时 ⇒ 一个文件都不删**，并把「今天已跑」的标记撤回
 *     （下次回前台再试）。⚠️ 这里必须自己判就绪：`DbUtil.querySqlForList` 用的是
 *     `this.rdbStore?.querySql(...)`，库未就绪时那个 Promise **既不成功也不失败**；
 *   · 书架上一本书都没有 ⇒ 不删（规则层保证）；
 *   · 有导入正在进行（`FileHandler.importing > 0`）⇒ 立即停手；
 *   · 每个文件删前再取一次当前时刻，10 分钟内改过的不删。
 *
 * 回退：`ENABLED` 改成 `false` ⇒ 不再调度（已删除的文件不可恢复）。
 * 回退后要验证：回前台日志里不再出现 `SandboxSweeper:`。
 */

import fs from '@ohos.file.fs'
import { common } from '@kit.AbilityKit'
import { AppUtil, PreferencesUtil } from '@pura/harmony-utils'
import DbUtil from './DbUtil'
import { ColumnInfo, ColumnType } from '../../database/types/ColumnInfo'
import { FileHandler } from './FileHandler'
import { SweepEntry, SweepRow, isDeadFile, keptFileNames } from './SandboxSweepRule'

/** 一行书架查询结果（只取四列；列可能为 NULL，运行期要兜空串） */
interface ShelfFileRow {
  bookName: string
  bookUrl: string
  builtinCoverUrl: string
  customCoverUrl: string
}

const ROW_COLUMNS: ColumnInfo[] = [
  { name: 'bookName', columnName: 'bookName', type: ColumnType.STRING },
  { name: 'bookUrl', columnName: 'bookUrl', type: ColumnType.STRING },
  { name: 'builtinCoverUrl', columnName: 'builtinCoverUrl', type: ColumnType.STRING },
  { name: 'customCoverUrl', columnName: 'customCoverUrl', type: ColumnType.STRING }
]

/** `fs.Stat.mtime` 是秒；若将来实现给的是毫秒（数值 > 1e12）也能兼容 */
function mtimeMsOf(st: fs.Stat): number {
  const v: number = st.mtime
  return v > 1e12 ? v : v * 1000
}

/** 本地日期键 `yyyy-mm-dd`（「每天一次」按本地日历日算，不按 UTC） */
export function dayKeyOf(ms: number): string {
  const d: Date = new Date(ms)
  const m: number = d.getMonth() + 1
  const day: number = d.getDate()
  const mm: string = m < 10 ? '0' + m : '' + m
  const dd: string = day < 10 ? '0' + day : '' + day
  return `${d.getFullYear()}-${mm}-${dd}`
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms)
  })
}

export class SandboxSweeper {
  /** **一键回退开关**：`false` = 不再调度清理 */
  static readonly ENABLED: boolean = true

  /** 上次清理的本地日期 / 时刻（Preferences 键） */
  static readonly PREF_DAY: string = 'sweepDeadFilesDayV1'
  static readonly PREF_AT: string = 'sweepDeadFilesAtV1'

  /** 两次清理的最短间隔（防系统时钟被拨回后一天内反复跑） */
  static readonly MIN_GAP_MS: number = 12 * 3600 * 1000
  /** 回到前台后延迟多久跑（避开启动期的 IO） */
  static readonly DELAY_MS: number = 8000
  /** 这段时间内改过的文件视为「进行中」，不删 */
  static readonly FRESH_MS: number = 10 * 60 * 1000
  /** 读库超时：超了就当作库不可用，一个文件都不删 */
  static readonly QUERY_TIMEOUT_MS: number = 5000

  /** 已安排了一次（未跑完前不重复安排） */
  private static scheduled: boolean = false

  /** 是否到期：本地日期变了，且距上次 ≥ MIN_GAP_MS */
  static isDue(nowMs: number, lastDay: string, lastAt: number): boolean {
    if (nowMs - lastAt < SandboxSweeper.MIN_GAP_MS) {
      return false
    }
    return dayKeyOf(nowMs) !== lastDay
  }

  /** 回到前台时调用：到期则延迟安排一次清理（幂等） */
  static scheduleIfDue(): void {
    if (!SandboxSweeper.ENABLED) {
      return
    }
    try {
      const now: number = Date.now()
      const lastDay: string = PreferencesUtil.getSync(SandboxSweeper.PREF_DAY, '') as string
      const lastAt: number = PreferencesUtil.getSync(SandboxSweeper.PREF_AT, 0) as number
      if (!SandboxSweeper.isDue(now, lastDay, Number.isFinite(lastAt) ? lastAt : 0)) {
        return
      }
    } catch (e) {
      // 读不到状态 ⇒ 今天不跑（宁可不清，也不无依据地删文件）
      return
    }
    if (SandboxSweeper.scheduled) {
      return
    }
    SandboxSweeper.scheduled = true
    setTimeout((): void => {
      SandboxSweeper.scheduled = false
      SandboxSweeper.sweepNow().catch((e: Error): void => {
        console.error('SandboxSweeper: sweep threw: ' + (e instanceof Error ? e.message : String(e)))
      })
    }, SandboxSweeper.DELAY_MS)
  }

  /** 写回「上次清理」状态 */
  private static saveState(day: string, at: number): void {
    try {
      PreferencesUtil.putSync(SandboxSweeper.PREF_DAY, day)
      PreferencesUtil.putSync(SandboxSweeper.PREF_AT, at)
    } catch (e) {
      // 状态写不进去最多导致下次再跑一遍，不影响安全
    }
  }

  /**
   * 执行一次清理，返回删掉的文件数。
   * 先读全部书架行 → 生成「必须保留」的文件名集合 → 逐个目录项过规则 → 删。
   */
  static async sweepNow(): Promise<number> {
    const now: number = Date.now()
    let prevDay: string = ''
    let prevAt: number = 0
    try {
      prevDay = PreferencesUtil.getSync(SandboxSweeper.PREF_DAY, '') as string
      prevAt = PreferencesUtil.getSync(SandboxSweeper.PREF_AT, 0) as number
    } catch (e) {
      // 读不到旧状态就按「从未跑过」处理
    }
    // 先记「今天已跑」：中途被杀也不会在同一天里反复触发
    SandboxSweeper.saveState(dayKeyOf(now), now)
    // 读不到书架数据 ⇒ 撤回标记，一个文件都不删
    const abort = (why: string): number => {
      SandboxSweeper.saveState(prevDay, prevAt)
      console.warn('SandboxSweeper: aborted (' + why + '), nothing removed')
      return 0
    }
    if (DbUtil.rdbStore === undefined || DbUtil.rdbStore === null) {
      return abort('db not ready')
    }
    let raw: ShelfFileRow[] | null = null
    try {
      raw = await Promise.race([
        DbUtil.querySqlForList<ShelfFileRow>(
          'SELECT bookName, bookUrl, builtinCoverUrl, customCoverUrl FROM books', ROW_COLUMNS),
        sleep(SandboxSweeper.QUERY_TIMEOUT_MS).then((): ShelfFileRow[] | null => null)
      ])
    } catch (e) {
      return abort('query failed: ' + JSON.stringify(e))
    }
    if (raw === null) {
      return abort('query timeout')
    }
    const rows: SweepRow[] = []
    for (const r of raw) {
      const one: SweepRow = {
        name: (r.bookName ?? ''),
        url: (r.bookUrl ?? ''),
        builtinCover: (r.builtinCoverUrl ?? ''),
        customCover: (r.customCoverUrl ?? '')
      }
      rows.push(one)
    }
    if (rows.length === 0) {
      console.info('SandboxSweeper: shelf is empty, nothing to judge, skip')
      return 0
    }
    const keep: Set<string> = keptFileNames(rows)
    let dir: string = ''
    try {
      dir = (AppUtil.getContext() as common.Context).filesDir
    } catch (e) {
      return abort('filesDir unavailable')
    }
    const subdirs: string[] = ['', '/covers']
    let removed: number = 0
    for (const sub of subdirs) {
      let names: string[] = []
      try {
        names = fs.listFileSync(dir + sub)
      } catch (e) {
        continue   // 目录不存在 / 读不了 ⇒ 跳过这一处
      }
      for (const name of names) {
        // 有导入正在进行 ⇒ 立即停手（已删掉的都已是确认无主的死文件）
        if (FileHandler.importing > 0) {
          console.info('SandboxSweeper: import in progress, stop early (removed ' + removed + ')')
          return removed
        }
        const path: string = dir + sub + '/' + name
        let entry: SweepEntry
        try {
          const st: fs.Stat = fs.statSync(path)
          entry = { name: name, isDir: st.isDirectory(), mtimeMs: mtimeMsOf(st) }
        } catch (e) {
          continue   // 读不了状态 ⇒ 不碰
        }
        if (!isDeadFile(entry, keep, rows.length, Date.now(), SandboxSweeper.FRESH_MS)) {
          continue
        }
        try {
          fs.unlinkSync(path)
          removed++
          console.info('SandboxSweeper: removed dead file ' + path)
        } catch (e) {
          // 删不掉 ⇒ 留着，下次再说
        }
      }
    }
    console.info('SandboxSweeper: done, removed ' + removed + ' dead file(s)')
    return removed
  }
}

export default SandboxSweeper
