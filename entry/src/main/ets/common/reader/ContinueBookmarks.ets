/**
 * 应用接续 · 书签**唯一出入口**（2026-11-09 新增）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 一、为什么书签能跨设备、而"页码"不能
 * ══════════════════════════════════════════════════════════════════════════
 * `bookmarks` 表（`AppDatabase/index.ets:442`）里真正定坐标的只有两列：
 *   · `chapterIndex` = **目录号**（`ReaderPage3.toggleBookmark()` 用 `catalogIndexForSpine()`
 *     反推，见 `ReaderPage3.ets:737`）；
 *   · `chapterPos`   = **页首块节点号**（`ReaderPage3.ets:752` 存的是 `r.startNode`）。
 * 两者都与「这台设备怎么排版」无关，而接续是把**书文件逐字节**带过去的（Asset 同步，
 * 见 `ContinueBridge` 头注释）⇒ 两端解析出的段落结构完全相同 ⇒ (章号, 节点号) 可移植。
 * ⚠️ 唯独**不**带：`time`（主键，本机单调时间戳）与 `content`（网页端 webKey，PC 已本地化）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 二、为什么不走 wantParam 的"逐字段"而走一段 JSON
 * ══════════════════════════════════════════════════════════════════════════
 * 官方约束：`wantParam` 总数据 **< 100KB**（`ContinueBridge` 头注释取证：
 * documentId `最佳实践/跨端迁移/应用接续概述/bpta-continue-cast`）。
 * 一条书签压成 4 个短字段约 60~90 字节 ⇒ 300 条约 20KB，留足余量给别的键；
 * 超过上限时**从尾部截断**（`BookmarkPorts.list()` 按时间倒序 ⇒ 截掉的是最旧的）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 三、对端怎么落库（为什么必须"按位置去重"）
 * ══════════════════════════════════════════════════════════════════════════
 * 目标设备可能**本来就有**这本书和它自己的书签 ⇒ 只补缺、不覆盖、不删除：
 *   `BookmarkPorts.isMarked(bookName, c, p)` 命中即跳过；否则 `add(..., dedupeAtPosition=true)`。
 * ⚠️ `bookName` 必须用**目标设备落库后的真实书名**（导入撞名会被 `FileHandler` 自动改成
 *    `名.txt (2)`）⇒ 调用方传入的是 `Books.bookName`，不是 payload 里的名字。
 *
 * 回退方式：本文件不被引用即无行为（`ReaderSession`/`Index` 各删一行调用）。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import BookmarkPorts from './BookmarkPorts';
import { BookmarkRow } from '../../database/dao/BookmarksDao';

const TAG: string = 'ContinueBm';
const DOMAIN: number = 0x0000;

/** 一条可迁移的书签（短字段名：wantParam 里逐字节都算体积） */
export interface ContinueBookmark {
  /** 章号（目录下标；PDF 书 = 页码） */
  c: number;
  /** 章内位置（页首块节点号；PDF 书 = 0） */
  p: number;
  /** 章节名（仅提示/校对；不参与去重） */
  n: string;
  /** 存书签时那一页首行前 10 个字符（用户口径原文，见 BookmarksDao 头注释） */
  t: string;
}

export class ContinueBookmarks {
  /** 单本最多迁移多少条（按时间倒序保留最新的） */
  static readonly MAX_ITEMS: number = 300;
  /** JSON 体积上限（wantParam 总上限 100KB，这里给自己留 24KB） */
  static readonly MAX_JSON: number = 24000;

  /**
   * 源端：把**本本书**的书签压成一段 JSON。
   * @param rows `BookmarkPorts.list()` 的返回（**全库**，本函数自己按书名筛）
   * @param bookName 当前书（本工程 bookName 含扩展名）
   * @returns 空串 = 没有可迁移的书签（调用方照常发其它字段）
   */
  static serialize(rows: BookmarkRow[], bookName: string): string {
    if (rows === undefined || rows === null || rows.length === 0 || bookName.length === 0) {
      return '';
    }
    const picked: ContinueBookmark[] = [];
    let json: string = '';
    for (let i = 0; i < rows.length; i++) {
      if (picked.length >= ContinueBookmarks.MAX_ITEMS) {
        break;
      }
      const r: BookmarkRow = rows[i];
      if (r === undefined || r === null || r.bookName !== bookName) {
        continue;
      }
      // `chapterIndex < 0`：电脑端写入的"坐标未知"行（`WifiBookServer` 统一写 -1），
      // 这种行在手机端只能按章标题兜底匹配，跨设备没有可靠坐标 ⇒ **不带**。
      if (!(r.chapterIndex >= 0) || !(r.chapterPos >= 0)) {
        continue;
      }
      const item: ContinueBookmark = {
        c: Math.floor(r.chapterIndex),
        p: Math.floor(r.chapterPos),
        n: r.chapterName ?? '',
        t: r.bookText ?? ''
      };
      picked.push(item);
      const cand: string = JSON.stringify(picked);
      if (cand.length > ContinueBookmarks.MAX_JSON) {
        picked.pop();
        break;
      }
      json = cand;
    }
    if (picked.length > 0) {
      hilog.info(DOMAIN, TAG, 'serialize: %{public}d items, %{public}d bytes, book=%{public}s',
        picked.length, json.length, bookName);
    }
    return json;
  }

  /**
   * 对端：把接续带来的书签**补**进目标机的 `bookmarks` 表。
   *
   * @param bookName 目标机**落库后的**书名（导入撞名会自动改名，必须用这个）
   * @param author 作者（表里 NOT NULL，跟目标机的 `Books.author` 走）
   * @param json `serialize()` 的产物
   * @returns 实际新增条数（0 = 全部已存在 / 无输入 / 解析失败）
   */
  static async apply(bookName: string, author: string, json: string): Promise<number> {
    if (json.length === 0 || bookName.length === 0) {
      return 0;
    }
    let list: ContinueBookmark[] = [];
    try {
      const parsed = JSON.parse(json) as ContinueBookmark[];
      if (parsed === undefined || parsed === null) {
        return 0;
      }
      list = parsed;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'apply: bad json (len=%{public}d)', json.length);
      return 0;
    }
    let added: number = 0;
    let existed: number = 0;
    let bad: number = 0;
    for (let i = 0; i < list.length; i++) {
      const b: ContinueBookmark = list[i];
      if (b === undefined || b === null || typeof b.c !== 'number' || typeof b.p !== 'number'
        || !(b.c >= 0) || !(b.p >= 0)) {
        bad++;
        continue;
      }
      const ci: number = Math.floor(b.c);
      const cp: number = Math.floor(b.p);
      try {
        const marked: boolean = await BookmarkPorts.isMarked(bookName, ci, cp);
        if (marked) {
          existed++;
          continue;
        }
        const ok: boolean = await BookmarkPorts.add(bookName, author, ci, cp,
          typeof b.n === 'string' ? b.n : '', typeof b.t === 'string' ? b.t : '', true);
        if (ok) {
          added++;
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'apply: item failed c=%{public}d p=%{public}d', ci, cp);
      }
    }
    hilog.info(DOMAIN, TAG,
      'apply: book=%{public}s total=%{public}d added=%{public}d existed=%{public}d bad=%{public}d',
      bookName, list.length, added, existed, bad);
    return added;
  }
}

export default ContinueBookmarks;
