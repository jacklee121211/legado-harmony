/**
 * ══════════════════════════════════════════════════════════════════════════════
 * 「公告」正文分段 —— 让图片能**穿插在文字中间**（2026-11-11 新增）
 * ══════════════════════════════════════════════════════════════════════════════
 *
 * ── 为什么需要它 ──────────────────────────────────────────────────────────────
 * 旧实现（`gonggaopage.ets` 2026-11-10 及以前）：正文一整段 `Text(item.body)`，
 * 配图统一 `ForEach(item.images)` **吊在正文末尾** —— 用户要求「不让图片一定在最底部，
 * 可以穿插在文字中间」⇒ 正文必须能分段渲染：文本块 / 图片块交替。
 *
 * ── 约定（唯一一套，工具与 App 共用）──────────────────────────────────────────
 * `body` 里**单独占一行**（两端可有空格）的 `[img:相对路径]` 视为一个图片块：
 *
 *     ```
 *     这是第一段文字。
 *
 *     [img:gonggao/1.png]
 *
 *     这是第二段文字。
 *     ```
 *
 *   · 路径 = `resources/rawfile/` 下的相对路径（不带前缀），如 `gonggao/1.png`；
 *   · **只有独占一行才算图片块**：写在句子中间不解析（避免误伤正文里的方括号）；
 *   · 一行里找不到闭合 `]` / 冒号后为空 ⇒ 当普通文字；
 *   · 其余行按原顺序拼回文本块（保留空行与原换行），文本块之间不会丢行。
 *
 * ── 为什么用"动态 `$rawfile`" ─────────────────────────────────────────────────
 * SDK 声明（`sdk/default/openharmony/ets/component/common.d.ts`，原文）：
 *     `declare function $rawfile(value: string): Resource;`（@since 7）
 *   ⇒ 参数就是运行期 string，可以传变量；工程既有先例：
 *   `common/share/ShareGuideTip.ets:38`（模板串拼路径）、
 *   `common/utils/CoverSource.ets:151`（数组下标取路径）、
 *   `common/utils/ReaderTexture.ets:185`（`r = $rawfile(file)`）。
 * ⚠️ 代价：动态路径**不参与编译期 rawfile 存在性检查**（`CoverSource.ets:94-99` 原文记过
 *    「IDE 的资源检查只对 `$rawfile('静态字面量')` 做比对」）⇒ 所以「图片在不在」
 *    必须由**工具侧体检**兜（`tools/version-manager` 保存前校验），这里不再重复。
 *
 * ── 兼容 ──────────────────────────────────────────────────────────────────────
 * 旧数据 `images: [...]` 仍由 `gonggaopage.ets` 在正文之后照旧渲染（追加在末尾）；
 * 新内容优先用正文占位符。工具里可一键把旧数组「转成正文内嵌」。
 */
export interface GonggaoBlock {
  /** 'text' = 文本块；'image' = 图片块 */
  kind: string;
  /** kind='text' 时的正文（保留 `\n`） */
  text: string;
  /** kind='image' 时 rawfile 相对路径（如 `gonggao/1.png`） */
  path: string;
}

const TOKEN_HEAD: string = '[img:';

/** 把一行解析成图片路径；不是合法占位符返回空串 */
function imageTokenPath(line: string): string {
  const t: string = line.trim();
  if (t.length <= TOKEN_HEAD.length + 1) {
    return '';
  }
  if (!t.startsWith(TOKEN_HEAD) || !t.endsWith(']')) {
    return '';
  }
  const path: string = t.slice(TOKEN_HEAD.length, t.length - 1).trim();
  return path;
}

/**
 * 正文 → 块数组（文本块 / 图片块交替）。
 * 纯函数、无副作用；空 body 返回空数组。
 */
export function splitGonggaoBody(body: string): GonggaoBlock[] {
  const out: GonggaoBlock[] = [];
  if (body.length === 0) {
    return out;
  }
  const lines: string[] = body.split('\n');
  let buf: string = '';
  let hasBuf: boolean = false;
  for (let i = 0; i < lines.length; i++) {
    const path: string = imageTokenPath(lines[i]);
    if (path.length > 0) {
      if (hasBuf && buf.length > 0) {
        out.push({ kind: 'text', text: buf, path: '' });
      }
      buf = '';
      hasBuf = false;
      out.push({ kind: 'image', text: '', path: path });
      continue;
    }
    buf = hasBuf ? (buf + '\n' + lines[i]) : lines[i];
    hasBuf = true;
  }
  if (hasBuf && buf.length > 0) {
    out.push({ kind: 'text', text: buf, path: '' });
  }
  return out;
}

/** 正文里引用了哪些 rawfile 图片（工具侧体检/清理用；App 侧一般用不到） */
export function gonggaoBodyImagePaths(body: string): string[] {
  const out: string[] = [];
  const blocks: GonggaoBlock[] = splitGonggaoBody(body);
  for (let i = 0; i < blocks.length; i++) {
    if (blocks[i].kind === 'image' && blocks[i].path.length > 0) {
      out.push(blocks[i].path);
    }
  }
  return out;
}
