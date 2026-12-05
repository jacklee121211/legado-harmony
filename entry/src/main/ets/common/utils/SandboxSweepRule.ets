/**
 * 沙箱「死文件」判定规则 —— **纯计算**（2026-12-05，用户设计：每天第一次回到前台时清一次死文件）。
 *
 * 不依赖任何平台模块 ⇒ 可在电脑上用脚本直接测试
 * （`scripts/tests/sandbox-sweep-rule.test.mjs`，把本文件复制成 .mts 交给 Node 跑）。
 * 设备侧的调度、读库、列目录、删文件见 `SandboxSweeper.ets`。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 一、什么叫「死文件」
 * ════════════════════════════════════════════════════════════════════════════
 * 位于 App 沙箱 `files/` **根目录**（书文件）或 `files/covers/`（书籍自带封面）下的普通文件，
 * 扩展名属于书籍 / 封面类型，且文件名**与书架上任何一本书的任何文件名都对不上**。
 * 典型来源：2026-12-05 之前「删除书籍」不删沙箱里的书文件，留下的大量孤儿。
 *
 * ════════════════════════════════════════════════════════════════════════════
 * 二、判定口径：**拿不准就不删**（这是删用户文件的逻辑，每一条都偏保守）
 * ════════════════════════════════════════════════════════════════════════════
 *   · 只看 `files/` 根目录与 `files/covers/` 两处；子目录（normalized/ split/ media_cache/ …）一律不看；
 *   · 只认扩展名白名单（书文件 / 图片），其它文件一律不看；隐藏文件（`.` 开头）不看；
 *   · 文件名命中**任何一行**的 书名 / 书文件名 / 自带封面文件名 / 自定义封面文件名 ⇒ 保留；
 *   · `custom_` 开头的一律保留 —— 那是用户自选的图片；**分组封面也用它，但不记录在书籍表里**
 *     （`coverInfoDialog` → `importPickedImage`），只按书籍表判「没人引用」会误删；
 *   · 最近修改过的（导入 / 换封面进行中）⇒ 保留；
 *   · 书架上一本书都没有 ⇒ 整个清理跳过（无法区分「全删了」和「库没读到」）。
 */

/** 一行书架数据（只取判定需要的四列） */
export interface SweepRow {
  /** 书名 */
  name: string;
  /** 书文件路径（`bookUrl`，可能是沙箱路径或 `file://` URI） */
  url: string;
  /** 自带封面路径（`builtinCoverUrl`，可空） */
  builtinCover: string;
  /** 自定义封面（`customCoverUrl`，可空；可能是 `default://` 协议或沙箱 URI） */
  customCover: string;
}

/** 目录里的一项 */
export interface SweepEntry {
  /** 文件名（不含目录） */
  name: string;
  /** 是否目录 */
  isDir: boolean;
  /** 最后修改时刻（ms） */
  mtimeMs: number;
}

/** 书籍文件扩展名（小写） */
const BOOK_EXTS: string[] = ['.txt', '.epub', '.mobi', '.azw', '.azw3', '.pdf', '.docx'];
/** 封面文件扩展名（小写） */
const COVER_EXTS: string[] = ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp'];

function extOf(name: string): string {
  const i: number = name.lastIndexOf('.');
  return i < 0 ? '' : name.substring(i).toLowerCase();
}

/** 路径或 URI 的最后一段；解一次百分号编码（解不出用原文） */
export function baseNameOf(path: string): string {
  if (path === undefined || path === null) {
    return '';
  }
  const raw: string = path.substring(path.lastIndexOf('/') + 1);
  if (raw.indexOf('%') < 0) {
    return raw;
  }
  try {
    return decodeURIComponent(raw);
  } catch (e) {
    return raw;
  }
}

/** 由全部书架行生成「必须保留的文件名」集合 */
export function keptFileNames(rows: SweepRow[]): Set<string> {
  const keep: Set<string> = new Set<string>();
  for (const r of rows) {
    if (r.name.length > 0) {
      keep.add(r.name);
    }
    const u: string = baseNameOf(r.url);
    if (u.length > 0) {
      keep.add(u);
    }
    const b: string = baseNameOf(r.builtinCover);
    if (b.length > 0) {
      keep.add(b);
    }
    const c: string = baseNameOf(r.customCover);
    if (c.length > 0) {
      keep.add(c);
    }
  }
  return keep;
}

/**
 * 判断一个目录项是不是死文件。
 *
 * @param keep        `keptFileNames(rows)` 的结果
 * @param rowCount    书架行数；`<= 0` 时恒返回 false（见文件头）
 * @param nowMs       当前时刻（ms）
 * @param freshMs     最近这段时间内改过的文件视为「进行中」，不删
 * @returns true = 是死文件，可以删
 */
export function isDeadFile(entry: SweepEntry, keep: Set<string>, rowCount: number,
  nowMs: number, freshMs: number): boolean {
  // 库里一本书都没有：无法区分「全删了」和「库没读到」⇒ 什么都不删
  if (rowCount <= 0) {
    return false;
  }
  if (entry.isDir) {
    return false;
  }
  const ext: string = extOf(entry.name);
  if (BOOK_EXTS.indexOf(ext) < 0 && COVER_EXTS.indexOf(ext) < 0) {
    return false;
  }
  if (entry.name.length === 0 || entry.name.startsWith('.')) {
    return false;
  }
  // 用户自选图片（含分组封面，不在书籍表里）⇒ 一律保留
  if (entry.name.startsWith('custom_')) {
    return false;
  }
  if (keep.has(entry.name)) {
    return false;
  }
  // 修改时刻读不出来 ⇒ 保留（不能证明它不是进行中的文件）
  if (!Number.isFinite(entry.mtimeMs) || entry.mtimeMs <= 0) {
    return false;
  }
  // 刚改过的（导入 / 换封面进行中，或系统时钟被拨回）⇒ 保留
  if (nowMs - entry.mtimeMs < freshMs) {
    return false;
  }
  return true;
}
