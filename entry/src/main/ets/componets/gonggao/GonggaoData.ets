/**
 * ══════════════════════════════════════════════════════════════════════════════
 * 「公告」模块 · 内容真源 —— **改公告只改这一个文件**
 * ══════════════════════════════════════════════════════════════════════════════
 *
 * 模块目录（`entry/src/main/ets/componets/gonggao/`，三个文件各管一件事）：
 *   · `GonggaoData.ets`  ← 本文件：标题 / 正文 / 图片 / 按钮文字（**日常只改这里**）
 *   · `gonggaopage.ets`  ← 弹窗界面（排版、上下滚动、左右滑动）—— 一般不用动
 *   · `Gonggao.ets`      ← 什么时候弹 + 一键开关 —— 一般不用动
 *
 * ── 怎么加一条公告 ───────────────────────────────────────────────────────────
 * 在下面的 `GONGGAO_ITEMS` 数组里加一个 `{ ... }`：**一行 = 一页**，左右滑动切换。
 * 四个字段**全部必填**（没有内容就写空串 / 空数组，不要删字段）：
 *   · title  ：小标题，空串 `''` = 不显示
 *   · date   ：灰色小字（日期 / 版本号之类），空串 `''` = 不显示
 *   · body   ：正文，长文自动换行、上下滚动；换行写 `\n`
 *   · images ：配图数组，空数组 `[]` = 不显示
 *
 * ── 怎么放图片 ───────────────────────────────────────────────────────────────
 *   ① 推荐：图片放进 `entry/src/main/resources/rawfile/gonggao/`（目录可自建），
 *      然后写 `images: [$rawfile('gonggao/1.png')]`
 *   ② 或使用工程里已有的 media 资源：`images: [$r('app.media.icon')]`
 *   显示规则：宽度自动撑满弹窗内容区、高度按原图比例，圆角 12；多张按顺序纵向排列。
 *   ⚠️ `$rawfile('...')` 里的路径**写错会直接编译报错**（资源不存在），这比运行时空白好排查。
 *
 * ── 图片穿插在文字中间（2026-11-11 新增，用户要求）────────────────────────
 *   `images` 数组永远画在正文**之后**（旧行为）。要让图片出现在段落之间，就在 `body` 里
 *   **单独占一行**写占位符（两端可有空格）：
 *
 *       '第一段文字\n' +
 *       '\n' +
 *       '[img:gonggao/1.png]\n' +
 *       '\n' +
 *       '第二段文字'
 *
 *   规则（实现见同目录 `GonggaoContent.ets` 文件头）：
 *     · 只有**独占一行**才当图片块，写在句子中间不解析（避免误伤正文方括号）；
 *     · 路径是 `resources/rawfile/` 下的相对路径，不带 `$rawfile(` 也不带引号；
 *     · 其余行按原顺序拼回文本块，空行保留 ⇒ 排版是「文字 / 图片 / 文字」交替；
 *     · 动态 `$rawfile(路径)` 依据：SDK `component/common.d.ts`
 *       `declare function $rawfile(value: string): Resource;`（参数是运行期 string）；
 *     · 代价：动态路径**不参与编译期 rawfile 检查** ⇒ 图片是否存在由版本管理器
 *       保存前的体检兜底（`tools/version-manager`）。
 *   ⚠️ 用占位符后，同一张图就**不要**再写进 `images` 数组，否则会出现两张。
 *
 * ── 什么时候弹（判定全在 `Gonggao.ets`，这里是结论）──────────────────────────
 *   · 数据里的 `GONGGAO_SET_VERSION` 必须等于安装包的 `versionName`，否则**本版不弹**
 *     （= 「本版没配公告」；日志会写 `version mismatch`，不再静默）；
 *   · `GONGGAO_SET_ENABLED = false` ⇒ **本版关闭公告**（内容保留，下个版本能直接复用）；
 *   · 新装后第一次进入  → 弹；
 *   · 版本号（`AppScope/app.json5` 的 versionName）变了之后的第一次进入 → 弹；
 *   · **同一个版本号内只弹一次**，之后不再出现（即：只改文案、没升版本号 ⇒ 老用户看不到；
 *     调试请把 `Gonggao.IGNORE_FLAG_FOR_DEBUG` 临时置 `true`，或调 `Gonggao.debugReset()`）。
 *   · 把 `GONGGAO_ITEMS` 清成空数组 `[]` ⇒ 判定层直接判定"没内容"，永不弹（兜底口径，保留）。
 *
 * ── ⚠️ 生成块（2026-11-11 起）：**这一段由 `tools/version-manager`（127.0.0.1:8791）写** ──
 *   `// ==GENERATED-BEGIN==` 与 `// ==GENERATED-END==` 之间的三行数据可以整段替换；
 *   生成块**以外**的（本文件头的说明、`GonggaoItem` 类型、三个全局常量）是手写区，
 *   工具只做"块内替换"，不会覆盖手写区。改公告优先用那个页面；
 *   手改也可以，只要保持三个导出名不变（`GONGGAO_SET_VERSION` / `GONGGAO_SET_ENABLED` / `GONGGAO_ITEMS`）。
 *   设计口径见 `docs/公告-版本管理器融合-设计-2026-11-11.md`。
 */
export interface GonggaoItem {
  /** 小标题（空串 = 不显示） */
  title: string;
  /** 灰色小字：日期 / 版本号等（空串 = 不显示） */
  date: string;
  /**
   * 正文：长文自动换行 + 上下滚动。
   * 换行用 `\n`；单独一行的 `[img:gonggao/x.png]` 会被渲染成图片块（图片可穿插在文字中间，
   * 见文件头「图片穿插在文字中间」与 `GonggaoContent.ets`）。
   */
  body: string;
  /** 配图：`$rawfile('gonggao/x.png')` 或 `$r('app.media.x')`；空数组 = 不显示 */
  images: ResourceStr[];
  /**
   * 【可选】页面底部那颗可点按钮的文案，如 `'点击加群'`。
   * **不写 = 没有按钮**（`undefined` 与空串等价）。
   */
  actionText?: string;
  /**
   * 【可选】点了那颗按钮做什么，取值见下面的 `GONGGAO_ACTION_*`。
   * 写了 `actionText` 却没写 `action`（或写了不认识的值）= 按钮显示但点了没反应。
   */
  action?: string;
}

/**
 * 公告里可点按钮**支持的动作用值**（写别的值 = 按钮照常显示但点了没反应）。
 *
 *   `GONGGAO_ACTION_JOIN_GROUP` = 复用工程既有的「加入 QQ 群」链路：
 *      QQ 直接进群资料页 → 打不开就开浏览器 → 再失败提示群号。
 *      实现在 `common/utils/QqGroup.ets`，与「我的 → 设置 → 加入Q群」是**同一个函数**
 *      （按项目铁律"同一语义只允许一处实现"，换通道只改那一处）。
 *
 * 以后要加新动作（例如"去评分""打开某页面"）：这里加一个常量 +
 * 在 `Index.openGonggaoDialog()` 的 `onAction` 里加一个分支即可，**界面文件不用动**。
 */
export const GONGGAO_ACTION_JOIN_GROUP: string = 'joinGroup';

/** 弹窗顶部标题（想叫「更新公告」「版本说明」改这里） */
export const GONGGAO_DIALOG_TITLE: string = '公告';

/** 底部按钮文案 */
export const GONGGAO_OK_TEXT: string = '我知道了';

/**
 * ★ 公告内容（改这里）★ 一个对象 = 一页；数组顺序 = 左右滑动顺序。
 *
 * 下面这条是**可直接替换的示例**（V3.2.1 实际公告）：演示长文 + 可点按钮；
 * 配图写法见文件头（`$rawfile('gonggao/x.png')` / `$r('app.media.x')`）。
 */

// ==GENERATED-BEGIN== 本段由 tools/version-manager 生成，勿手改（改公告请用 http://127.0.0.1:8791）
/** 本版公告绑定的版本号：必须与 `AppScope/app.json5` 的 versionName 逐字相同，否则本版不弹 */
export const GONGGAO_SET_VERSION: string = '3.2.1';

/** 本版公告开关：false = 内容保留但本版不弹（下个版本可原样复用） */
export const GONGGAO_SET_ENABLED: boolean = true;

export const GONGGAO_ITEMS: GonggaoItem[] = [
  {
    title: 'V3.2.1版本',
    date: '',
    body: '感谢您选择喵阅。\n\n1.新增无动画模式，设置内动画切换按钮从点击变成一字排布，更方便使用\n2.震动反馈、阅读器设置页滑块新增防误触锁定；亮度随系统/屏幕常亮增加确认\n3.修复横滑、仿真模式下点击书签可能不能瞬时到达问题\n4.完整的分组系统期待您的体验，优美的四宫格预览，最多十级子目录，新的批量管理系统，更多功能请自行探索\n5.全架构链路的重构，性能体验的提升\n6.永久会员价格已恢复为19.9元，此前以优惠价开通的用户权益不受影响\n',
    images: [],
    actionText: '点击加群',
    action: GONGGAO_ACTION_JOIN_GROUP
  }
];
// ==GENERATED-END==
