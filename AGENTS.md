# 本项目工作规则（喵阅 Miaoyue / com.jk.reader / Edge TTS 听书）

> 这些是**硬门槛**，不是建议。违反 → 该条结论无效，必须重做。

## -1. 命名口径（2026-11-13 用户当面纠正，最高优先）

**产品名 = 喵阅**（bundleName `com.jk.reader`）。"legado / 开源阅读"是上游历史，**与本产品无关**，
不得在回答、文档、注释、提交信息里把本项目称作 legado。

为什么模型以前总叫错 —— 工程里有 **5 处 legado 历史痕迹**，都是工具链/路径，**不是产品名**：

| # | 位置 | 现状 | 性质 |
|---|---|---|---|
| 1 | 工程目录 | `D:\Arkts\3.8.11\legado-harmonydsh` | 本地目录名（历史） |
| 2 | git remote | `github.com/jacklee121211/legado-harmony.git` | 上游仓库名（历史） |
| 3 | `oh-package.json5` | `"name": "legado"` | 历史包名（**待用户决定是否改**） |
| 4 | CMake 构建产物目录 | `entry/.cxx/default/Legado/…` | DevEco 构建风味名（历史） |
| 5 | 自动生成文件 | `compile_commands.json` 里全是上述路径 | 自动生成，改了也会再生 |

⇒ 判断"这是什么产品"的**唯一依据**：`AppScope/app.json5` 的 `bundleName`（`com.jk.reader`）与
`label`（`$string:app_name` = 喵阅）。看到 legado 一律当**路径历史**，不要复述成产品名。

配套仓库：字体库 `jacklee1202/openfonts`；**主题库 `jacklee1202/openskins`**（App 内代码 `SkinCatalog.OWNER/REPO`）。

## 0. 最高优先级：禁止经验主义

任何关于 **HarmonyOS / ArkTS / ArkUI / ReaderKit / 系统行为 / API 版本 / 字体 / 排版 / 权限 / 音频 / 性能**
的技术结论，在写进回答之前**必须先取证**，并在回答里**贴出证据原文**。只承认三类证据：

1. **SDK 声明**：SDK 目录下 `*.d.ts` / `*.d.ets` 的原文（含 `@since` / `@deprecated` / `@useinstead`），
   或 MCP 工具 `hover` / `definition` / `references` 的返回。
2. **官方文档**：`devecocli docs read <documentId>` 的原文（写出 documentId）。
3. **真机日志**：`日志.md` 中的具体行（原样引用，不转述）。

**没有上述证据的技术判断，只能写成「【待验证】」，并立即去查。**
禁止用「应该是 / 一般来说 / 我记得 / 通常 / 按经验 / 大概率」下结论。

> **用户追加的铁律（2026-10-01）**：本环境具备 deveco CLI 全量接入 MCP 与鸿蒙官方 skills
> （文档直查、知识检索、DFX 分析等）。**一切以官方权威为主、一切要有据可循**：能用 MCP/CLI
> 直查官方文档或 SDK 声明的，必须直查，禁止凭记忆或经验作答；工程规范类结论以
> `docs/标准-弹窗与按钮统一规范.md` 与项目 skills 为准。

## 1. 工具调用义务（按问题类型，先查后答）

| 问题类型 | 必须先做 |
|---|---|
| 某 API 用法/签名/参数 | MCP `hover` + `definition`（工程内），或直接读 SDK `.d.ts` |
| 「改这里会影响哪里」 | MCP `references`（拿全部调用点） |
| API 版本 / 废弃 / 兼容性 | `devecocli check compat versions` + `check compat --source-version … --target-version …` |
| 改了代码 | MCP `check`（**绝对路径**）+ `devecocli build --modules entry` |
| 系统行为 / 字体 / 排版 / 音频异常 | **先读 `日志.md`**，用日志数字定位，再决定改什么 |
| 涉及 ReaderKit | 先读官方 `开发指南/Reader_Kit_阅读服务/...`（`devecocli docs`），按其契约实现 |
| **UI 布局/样式异常**（底色不对、内容被裁、遮挡、底部不贯通） | `devecocli ui layout --format json` dump **真机节点树**，把「正常页 vs 异常页」里**同一个元素**的 `bounds` 并列对比；再用 `devecocli ui screenshot` 同分辨率截图逐行采样颜色。可疑项做**单变量 A/B**：只注释掉那一行 → 重装 → 再截图。2026-10-11 就是这样定死「书架底部那条横条」的，全过程见 `docs/底部手势区贯通-排查记录.md` |

## 2. 冲突时的判定顺序（反直觉必须交叉验证）

当直觉 / 静态检查 / 官方文档 / 实测互相矛盾时，**必须贴出双方原文**，并按此排序判定：

```
真机实测 > 官方 SDK 声明(d.ts) > 官方文档 > 静态检查(lint/MCP) > 直觉
```

已知的反例（务必记住）：`NativeDecoder` 的 `await` 被 lint 报 `await-thenable`，但 NAPI 侧
`napi_create_promise` 确实返回 Promise → **lint 误报，实测优先**。

## 3. 不可本地验证的改动（音频 / 编解码 / 系统行为）

- **默认保留旧路径**，新路径做成可一键回退（常量或开关）；
- 回答里必须写清「如何回退」+「回退后要验证什么」；
- 严禁把未经真机验证的新路径设为默认值。

## 4. 连续失败熔断

同一个问题**凭经验改两次仍失败** → 第三次动手之前**必须先新增证据**（日志行 / 官方文档 / SDK 声明），
否则停下来把问题抛给用户，不允许继续试错。

## 5. 输出契约

- 每条技术结论后必须给出 `证据：<文件:行 | documentId | 日志行>`；
- 纯推测必须显式标注 `【推测】`；
- 改完代码必须给出：改动文件、验证命令、**命令返回原文**；
- 用户报告「好了/坏了」时，先看日志或截图，再说结论。

## 6. 提交规范（2026-10-05 立，**2026-11-30 重大变更**，多 agent 共用）

### 6.0 先记住这一条（2026-11-30 起）

> **提交备注与版本号彻底脱钩。agent 怎么提交都不会影响版本号与更新日志。**
>
> - **版本号 + 更新日志只由 `tools/version-manager` 控制**（双击 `打开版本管理器.cmd`）。
>   真源是 `tools/version-manager/data/version.json`，生成器是 `tools/version-manager/gen.mjs`。
> - **提交备注里写不写版本号、写几个「数字.数字.数字」都无所谓** —— 钩子不再解析提交备注。
> - **不要手改** `AppScope/app.json5` 与 `VersionLogData.ets`：它们是产物，
>   手改会被 `.githooks/pre-commit` 拦下（`gen.mjs --check` 不一致 ⇒ `exit 1`）。
> - **想发版**：打开版本管理器，改版本号 + 条目，点「保存并提交」。它会只提交这三个文件。
> - **不要 `git add -A` / `git commit -a`**（多 agent 共用工作区，会卷进别人半成品）。

### 6.1 为什么改（旧通路的缺陷，全部隔离实验实证）

旧实现是「提交备注首行写版本号 → `.githooks/post-commit` → `sync-version.ps1` →
写产物 → `git add` → `git commit --amend`」。实测缺陷：

| # | 缺陷 | 实测 |
|---|---|---|
| ① | 任何提交里出现 `数字.数字.数字` 就**整体重写**产物，`--no-verify` 挡不住（侵入点是 post-commit） | `fix(v3.2.2): …` ⇒ 更新日志 `version` 变 `V3.2.2 ): 视频倍速…`，条目 **80 → 0** |
| ② | 正文无空行时版本号从**正文**里抓（git 把整段并成一个 `%s`） | `version` 变 `V3.2.2 changed=false，` |
| ③ | cherry-pick / revert 也触发（旧钩子只挡 rebase / merge） | cherry-pick 一笔**更高版本**旧提交会**越过只升不降护栏**：V9.9.9 ⇒ `app.json5` 变 `9.9.9`。本仓库 HEAD 历史里确实有 `V10.0.3` |
| ④ | `post-commit` 的 amend 把**别人暂存的文件**卷进本次提交 | 暂存区有别人半成品 ⇒ 一起进了 HEAD |
| ⑤ | `checkout` 旧产物后 amend 可能失败，留下已暂存未提交的产物 | HEAD 是旧版本、工作区是另一个 ⇒ 即 §10.6 记的"护栏卡住"那个坑 |
| ⑥ | 真实历史里已多轮污染 | V3.2.2 一个版本：`74 → 107 → 118 → 136 → 142` → 人工修回 **80** → 又被污染 → 再修回 80 |

⇒ 结论：**生成逻辑不能挂在 git 上**。已迁出，旧生成器留档在
`tools/version-manager/legacy/sync-version.ps1`（**不要挂回任何钩子**）。

### 6.2 新机制

```
tools/version-manager/data/version.json          ← 唯一真源（入库）
        ↓ node tools/version-manager/gen.mjs --write
AppScope/app.json5                               ← 产物①（versionName / versionCode）
entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets  ← 产物②（更新日志）
```

- **versionCode 公式沿用 `major*1000000 + minor*1000 + patch`**（2026-11-05 换轨，
  `3.0.13→3000013`、`3.1.0→3001000`、`3.2.2→3002002`）。旧公式
  `1000+major*100+minor*10+patch` 在 minor 进位时会**倒退**（3.1.0 只能算出 1310 < 3.0.13 的 1313）
  ⇒ 护栏拒写、即便强写系统与 AppGallery 也按降级拒收。**公式只在 `gen.mjs` 里有一份**。
- `.githooks/pre-commit` = **看门人**：本次提交若含两个产物且 `gen.mjs --check` 不通过 ⇒ `exit 1`。
  修复二选一：`node tools/version-manager/gen.mjs --write`，或用版本管理器保存一次。
- `.githooks/post-commit` = **什么都不做**（保留只为老 clone 不报错 + 留迁移说明）。
- 新机器 / 新 clone：`pwsh -File scripts/setup-git-hooks.ps1`（建立 hooksPath + 跑一次产物自检）。
  **不再需要回填历史** —— 版本数据跟着仓库走。

### 6.3 平台与产物层面的硬约定

- 两个产物必须 **UTF-8 无 BOM / CRLF / 末尾格式固定**（`app.json5` 是 `}\r\n`；
  `VersionLogData.ets` 是 `]\r\n\r\n`）。`gen.mjs` 已钉死，别"美化"排版 —— 会产生假 diff。
- `app.json5` 由 `gen.mjs` 里的**固定模板**渲染（只有两个值来自真源）。
  **增删 `app.json5` 的字段必须同步改模板**，否则下一次保存会把字段吞掉。
- `GONGGAO_SET_VERSION`（`GonggaoData.ets`）需与 `app.json5` 的 `versionName` 逐字相同，
  否则本版公告不弹。工具**只提示、不自动改**（2026-11-30 裁定：公告与版本相互独立）。

### 6.4 条目写作口径（未变，仍强制）

- 🔥⚠️ **提交/发版时的条目 = 用户可见的更新日志，只写用户能感知的变化**：
  **工程类 / 重构类 / 测试类一律不写**——例如「13 个字段迁到模型」「删除迁移脚手架」「抽成组件」
  「真机验收通过」，用户看不懂也不关心。要写「用户会看到什么」：排版是否对齐、按钮是否可用、
  哪里不再溢出、哪里不再闪、哪里不再丢设置。
- ✅ **条目只写"用户能直接看到/摸到"的变化**；凡是解释内部机制的（折叠屏重排、控件底色实现、
  数据口径统一、迁移/组件化/测试）一律不写 —— 用户原话：「这些跟用户说不着」。
- 更新日志页面（我的 → 关于我们 → 更新日志）**不要手改**，用版本管理器改。
- 历史事故留档：`V3.0.13` 那笔只写了 8 条工程条目 ⇒ 旧脚本把上一版积累的 68 条用户条目
  整体覆盖（68 → 8 条黑话）。新机制下**同一版本再提交不会截断**（条目在真源里，不是从消息重算），
  但「把上一版条目当成本版条目」的错误仍然要靠人判断，别整篇照搬。

## 7. 阅读器：先读交接文档（2026-10-28 起）

**动阅读器 / 翻页 / 排版 / 听书之前，必须先读**：

- `docs/阅读器翻页自研-交接文档-2026-10-28.md` —— 当前架构、版式对齐参数、已否决方案、必须避开的 9 个坑、新方向（`drawPixelMapMesh`）
- `docs/最终方案-横滑仿真移植.md` —— **已废弃**（移植基座方案被实测否决），仅作历史记录
- `docs/主题皮肤系统-设计规范与交接-2026-11-06.md` —— 主题皮肤系统（区域/图标元素注册表、
  皮肤包格式、层序口径、三台真机逐像素实测基准与测量方法）。**动皮肤/主题/图标/标定测量之前必读**；
  口径变更先改该文档再改代码
- `docs/记录-听书换章断流与冻结-2026-11-24.md` —— **听书当前行为契约**：换章缺口为何曾经 7~13 秒、
  写看门狗怎么治"停了必须开屏"、5 个回退开关、以及**五条旧结论勘误**（WS 复用已结案不做 /
  Edge 参数外置方案已备、成本约半天 / TaskPool 从未评估）。**动 `tts/TtsEngine.ets` · `tts/PcmPlayer.ets` 之前必读**，
  别再把这些当成"新发现"重做一遍

**一句话**：仿真/横滑 = ReaderKit（Chromium）；上下/无动画 = 自研（ArkGraphics 2D）。
两者版式参数已逐像素对齐，断行差 ±1 字是物理极限。

---

## 8. 本工程已实测的坑（别再踩）

- **ReaderKit 内部是 web/CSS 排版引擎**；`fontName` / `fontPath` 只服务**自定义字体文件**，
  且**必须注册 `on('resourceRequest')`** 才会把字体交给引擎（只 `off` 不 `on` = 永远不生效）。
- `HarmonyOS Sans SC` 的真实族名是 **`鸿蒙黑体`**（`getFontByName` 实测）。
- 阅读器**可用页高**≠窗口高（实测 2150px vs 2848px）；沉浸层预算一律按**整屏**算。
- 沉浸层与普通模式**页边界同源**（都按 ReaderKit 每页行数，实测 12 行/页）；
  逐字位置因引擎不同可差 ±1 字 —— **物理极限，不必再追**。
- `HitTestMode.None` 只让**自身**退出命中测试，**子节点照样吃触摸** → 覆盖层必须放对 z 序或逐节点设 None。
- `readerSetting` 按书持久化：改默认值**必须同时迁移旧值**，否则老书不生效（实测：卸载重装才正常）。
- 详细背景：`docs/edge-tts-highlight.md`、`docs/audit-2026-09-19.md`。
- **`web/` 构建产物的占位符必须 `replaceAll` + 构建期断言**（2026-10-05 实测）：模板里任何一处
  多余的 `/*STYLES*/`（例如说明性 HTML 注释里又写了一遍）都会让 `String.replace` 只替换第一处
  ⇒ CSS/JS 被塞进注释、真正的 `<style>`/`<script>` 留空 ⇒ 页面**无样式无脚本**（表现为：工具栏
  在文档流里、标题停在"加载中…"、0%），而构建日志的字节数一切正常。`build.mjs` 现在会在占位符
  未替换时直接抛错。
- **改文件别用 PowerShell 拼字符串**：`Set-Content -Value ($a + $b)` 会把换行全丢掉（实测把
  1698 行的 `WifiBookServer.ets` 压成 1 行）。要么用编辑工具，要么 `-join "`r`n"` 显式拼接。
  抢救办法：`entry/build/.../cache/.../esmodule/debug/**/*.ts` 是**带类型与注释的完整转译源码**。
- **ArkTS 里"可选的函数形参"会把函数实参误判成 string**（2026-10-06 实测）：形如
  `f(a: number, onDone?: (c: X) => void, s?: string)` 的签名，调用 `f(c, 1, body, undefined, cb)`
  会被 `check` 报 `2345 Argument of type '() => void' is not assignable to parameter of type 'string'`
  （指向 `cb`，位置与实参都对不上）。改成**必填形参 + 显式空实现**（`noop`）即恢复正常。
  同类坑：`forEach` 闭包里给外层 `let x: T | null` 赋值，之后读 `x` 会被窄化成 `never`
  （报 `2339 Property 'sid' does not exist on type 'never'`）⇒ 用 `for` 循环 + 显式判空。
- **DevEco 开着时编辑工具可能偶发 `ReplaceFileW EIO (Win32 1175)`**（原子替换被占用）：
  文件**不会**被损坏，直接重试同一次编辑即可（实测两次都成功）。
- **底部"手势条那一行"有东西 / 内容画不到屏幕最底 = 两个独立元凶**（2026-10-11 真机 dump + 像素双证，
  详见 `docs/底部手势区贯通-排查记录.md`）：
  1. **HDS 悬浮页签自带的背板蒙层** `HdsTabsFloatingStyle.gradientMask` —— **不写就是官方默认**：
     浅色 `#CCF1F3F5`、深色 `#99000000`，高度 = 页签栏默认高 + 16vp，全宽铺在屏幕最底，画在**内容之上**
     ⇒ 压在主题色底（书架 `#ffece0`）上就是一条灰白"横条"，压在设置页灰底 `#F5F5F5` 上几乎同色
     ⇒ **同一层蒙层，只有书架显形**。官方写明「蒙层高度**不可设置为 0**」⇒ 唯一关法是
     `gradientMask: { maskColor: Color.Transparent }`（只传颜色、不传高度），见 `pages/Index.ets`
     的 `hdsFloatingStyle()`。
  2. **滚动容器盒子自己的底部 `margin`/`padding`** 会把内容截在屏幕底以上（`BookContent` 的 List 曾带
     `.margin({ bottom: 20 })`，2025-12-23 首次导入时的老代码）⇒ 最后一行书永远画不进那一条。
     悬浮 dock 时代**避让一律走 `contentEndOffset`**（只偏移内容末尾、不动盒子），盒子不要再留底部外边距。
  ⚠️ 曾一度误判成"`linearGradient` 0.2 之后重复着色"—— **错**：`repeating` 默认 `false`
  （官方 `…/视效与模糊/颜色渐变/ts-universal-attributes-gradient-color`），实测 y=660 以下恒为第二色。
- **组件换代（ArkUI 原生 → HDS）时必须逐条复查旧代码里"显式关掉的系统默认效果"**（2026-10-09
  `Tabs` → `HdsTabs` 时漏迁 `maskColor: Color.Transparent` ⇒ 底部蒙层静默回归，两天后才被用户发现）。
  老实现 `ImmersiveMaterialUtil.tabsFloatingStyle()` 关了什么（遮罩），新实现
  `Index.ets hdsFloatingStyle()` 就要一一对照；**字段改名 + 默认值变化**都要查 API 参考的"默认值"列，
  不要以为"没写=没效果"。
- **Web 服务产物新鲜度闸门**（2026-10-06 新增）：`node scripts/check-web-artifacts.mjs` 比对
  `web/src/*` 与 `rawfile/*_v3.html` 的 mtime，旧了就非零退出；`.githooks/pre-commit` 会在
  提交含 `web/` 改动时自动 `node web/build.mjs` 并 `git add` 产物。**没挂 hvigor hook**：
  工程内没有 `@ohos/hvigor`（`hvigorfile.ts` 是插件生成的一行），改构建入口风险高于收益。
- **分块上传协议端到端自检**：`node web/dev/server.mjs` 起 mock，再 `node scripts/probe-chunk-upload.mjs`
  （11 条断言，覆盖 init/落块/重试/**断点续传只补缺块**/done/100 MB 上限/扩展名白名单）。
- **`devecocli` 升级会静默打断 MCP**（2026-10-13 实测）：
  `devecocli` 就是 `mcp__deveco__*` 那 10 个工具的来源，配置在
  `~/.dsh/profiles/web-hmos/cordis.patch.yml` 的 `mcp-deveco` 行。**1.3.5 起包结构重构**
  —— `@deveco/deveco-cli` 变成薄壳，真正实现在 `@deveco/deveco-cli-common`，
  旧的 `<deveco-cli>\dist\cli.js` **已不存在**。
  ⚠️ 配置里 `failOnStartupError: false` ⇒ **MCP 起不来不报错，只是工具静默消失**；
  升级瞬间老进程仍持有已删除的文件，**表现是"还能用"，重启后才挂**。
  **升级 devecocli 后必须复查**：
  ```powershell
  Test-Path "$env:APPDATA\npm\node_modules\@deveco\deveco-cli\node_modules\@deveco\deveco-cli-common\dist\cli.js"
  ```
  完整流程见 `~/.dsh/AGENTS.md` 第 7 节。
- **符号名（sys.symbol / sys.color）必须查真源，不能猜**（2026-10-13 实证）：
  唯一可信源是 `sdk\default\openharmony\ets\build-tools\ets-loader\sysResource.js`（317 KB）。
  ⚠️ 同名文件 `sdk\default\hms\ets\sysResource.js` 只有 11 KB，**是索引不是全表**，
  查它会得出"符号不存在"的错误结论。技能侧已收录完整表：
  `hmos-arkui-develop-skill/references/quick-apis/17-resources.md`（1379 行，逐符号已实证）。
- **技能目录与 agent 生态**（2026-10-13 起）：DSH 与 zcode **共用**
  `C:\Users\Administrator\.zcode\skills`（当前 30 个技能）。官方技能市场用
  `devecocli skills list / find / add --path`；**合并必须差异化，禁止 `--force` 覆盖**
  —— 技能内含 100+ MB 平台二进制（`heap_cluster.exe` 等），官方 tar 包**不含**，
  删了技能直接失效。完整流程见 `~/.dsh/AGENTS.md` 第 6 节。
- **一镜到底（LongTake）在非手机设备上必须整体禁用 —— 它会毒化阅读器渲染**（2026-10-23 真机实证）：
  1. **机制**：`CardLongTakeDelegate.build()` 把阅读页包进一层**写死尺寸的裁切盒**
     （`common/ezlt/CustomTransition/CardLongTakeDelegate.ets:160-215`）：
     `Stack{ Stack{ ReaderPage3 } .width(winWvp).height(winHvp).scale(...) }
     .width(bookW).height(bookH).clip(true)`。而 `winWvp/winHvp` 只在
     `sessions/LongTakeSession.ets:175-176` 初始化时算**一次**，`onSizeChange` 里只写
     `navDestSize`，**没有任何地方重算盒子尺寸** ⇒ 阅读页永远住在一个"不随窗口变化"的盒子里，
     只是转场结束后视觉上"铺满"了而已。
  2. **症状**：平板旋转 / 2in1 拖窗口后，`ReadPageComponent` 的排版尺寸与 XComponent
     surface 的分配尺寸分叉 ⇒ 内容被压进错尺寸的 surface。真机表现：
     「内容占左侧 **65.7%**（= 竖屏宽 1840 ÷ 横屏宽 2800）、右侧空白」、「整页被横向拉抻」。
  3. **修法（已落地）**：**设备级隔离**，不做运行时判断修补 ——
     `ezCustomTransition.isLongTakeEnabledDevice()` 与 `UiMotion.longTakeAllowed()`
     统一为 `deviceInfo.deviceType === 'phone'`；非手机在**生成入口**就返回 `undefined`
     （连封面快照都不截），`longTakeTransitionParam` 为空 ⇒ `Index.ets` 走 else 分支，
     `ReaderPage3` 直接挂在 `NavDestination` 下，中间盒 / `.clip()` / `.scale()` 全部不存在，
     `systemTransition` 自动回落到 `UiMotion.pageTransition(T_READER)`。
  4. **别再犯**：曾经出现过"只在横屏时禁用"（`isLandscapeWideDevice()`）与
     "2in1 + 横屏禁用"（旧 `longTakeAllowed()`）**两套并存且不等价**的判断，
     正是这类"按形态打补丁"造成了排查混乱。**形态/方向类问题一律回到设备级隔离**。
  ⚠️ **2026-11-28 修订（读这条时注意时序）**：上面第 1 点写的"没有任何地方重算盒子"
     是 2026-10-23 当时的事实；**2026-10-24 已补** `LongTakeSession.syncBoxToWindow()`
     （提交 1aabcf0 / V2.2.4B 起）：`onSizeChange → setNewSize → syncBoxToWindow()`
     会在"已落定阅读态"重算 `winWvp/winHvp` 并 `applyReadingFull()`，开关 =
     `UiMotion.LT_BOX_FOLLOW_WINDOW`（当前 true，随 3.2.2 上线）。
     ⇒ 折叠屏"进书后开合窗口"的盒子分叉已有跟随机制；但 xts 真机（3.2.2，2026-11-27
     日志）仍观察到展开后内容约 1/3 宽 —— 剩余嫌疑是 **ReaderKit 原生 surface 对
     窗口剧变/旋转的重分配**（平板旋转 65.7% 同款机理）或部署时序，待探针轮定位
     （`FoldForm.DIAG` 已加 display px/密度字段）。判定口径也演进到第三版
     （单屏档+窄竖窗保留、展开大屏全取消），见 `UiMotion.longTakeAllowed()` 头注释。
- **`ReaderSetting.viewPortWidth/Height` 不会自己跟着窗口走 —— 进书前必须主动校准**（2026-10-23 真机实证）：
  - 全工程只有两处赋值：`applyViewportNow()`（由 `@Watch('onViewportChanged')` 驱动）与
    `windowSizeCb`（由 `WindowAbility.onWindowSizeChange` 的 150ms 防抖驱动）。
    **两者都只在"窗口尺寸发生变化"时触发。**
  - ⇒ **非冷启动第二次进书**时窗口尺寸早已稳定（书架期间就转好了），`@Watch` 一次都不触发
    ⇒ `readerSetting.viewPort*` 停在上一次的旧值，`startPlay` 就带着旧视口排版。
    真机日志（`docs/日志.md` 21:10:04）：
    `startPlay: viewPort=1840 x 2800 , window=2800 x 1840`（视口是竖屏旧值、窗口是横屏新值），
    紧接着 `setPageConfig width is 817.77`（旧值）把前一次的 `1244.44`（正确值）覆盖回去。
  - ⇒ 修法：`ReaderPage3` 在 `startPlay` **之前**，用 AppStorage 的
    `windowWidth/windowHeight`（px，与 `ReaderSetting.viewPort*` 同单位）主动校正一次，
    并 `refreshScaledDensity()`。**不要指望监听能兜住"进书瞬间"这一帧。**
- **多端断点体系：`currentBreakpoint` 曾经是死代码，改布局前先确认它是活的**（2026-10-23）：
  `EntryAbility.updateBreakpoint()` 早已写好，但**全工程 0 处调用**、写入的
  `currentBreakpoint` 键也**0 处消费** ⇒ 任何 `@StorageProp('currentBreakpoint')` 都恒为默认值。
  现在已在 `onWindowStageCreate` 的 `getMainWindow` 回调里首次调用 + 注册
  `windowSizeChange` 持续维护（**不复用** `WindowAbility.onWindowSizeChange`：那是业务回调 +
  150ms 防抖，断点需要第一时间跟随）。
  ⚠️ 两个必须记住的细节：① **`xl` 档（≥1440vp）原来不存在**（最大只到 lg），
  导致"2in1 六列 / 1600vp 限宽"两条分支永远不命中，已补；
  ② 换算必须用**该窗口的** `UIContext.px2vp()`，不能用
  `display.getDefaultDisplaySync().densityPixels` —— 2in1 可拖到不同 DPI 显示器，
  默认屏密度 ≠ 窗口密度，会判错断点。
- **`deviceTypes` 不写 `"2in1"` ⇒ HAP 根本装不到 2in1 上**（2026-10-23）：
  `entry/src/main/module.json5` 原本只有 `["phone","tablet"]`。这是**阻断性**配置，
  代码里再怎么按断点适配都没意义。多端适配第一件事先查这一项。
- **书架宫格列数是"写死 3 列"的历史遗留**（2026-10-23 已改）：
  旧实现 `BookContent.ets` 的 `.lanes(this.EXHIBIT === '宫格' ? 3 : 1)` 与
  `BookFolder.ets` 的 `GridRow({ columns: ... ? 3 : 1 })` **两处各写一遍**。
  现在统一走 `ShelfPrefs.effectiveColumns(用户值, 断点)`：
  自动档 **sm=3 / md=4 / lg=5 / xl=6**（按技能 `responsive_layout.md` 的
  「列数递增原则」以本项目 **3 列为基线**递增，不是通用表的 2/3/4 —— **手机必须保持 3 列，不得回归**）；
  手动档 = 设置页「布局 → 一行显示书籍数」滑块（**仅手机以外设备显示**，0 = 自动）。
  ⚠️ 加列数相关的 UI 时，`BookContent`（书籍）与 `BookFolder`（分组）**必须同源同一函数**，
  否则会出现"书籍变了、分组没变"的不一致。
- **「右滑把书划走」的元凶是 `CardLongTakeDelegate.ExitGestureStyle()`，不是系统侧滑、也不是 `onBackPressed`**
  （2026-10-26 第二次踩，走了两轮弯路才定案）：一镜到底转场的 delegate 根容器上挂着
  `PanGesture({ fingers: 1, direction: PanDirection.Right })`，`onActionStart` 里**直接
  `options?.pop()`** ⇒「从左往右划 = 回书架」是**我们自己的功能**。
  排查时只看日志 `PAN RACC, T: Stack` 就断言"系统侧滑返回"是**错的**：
  `T: Row` = 阅读页自己的横滑手势，`T: Stack` = **这个 delegate 的 Stack**
  （每次 pop 前都有 `EZLT probe geom` / `probe pop-start` 探针行可对照）。
  三个都管不到它：`priorityGesture`（在另一棵子树）、`NavDestination.onBackPressed`
  （它不走返回链，日志里不会有任何 `onBackPress` 行）、`Index.onBackPress`（同理）。
  **唯一可靠关法**：`fingers: 9` 让手势从源头不被识别 —— 必须**同时**用在 `fingers`
  （注册期）与 `isGestureDisabled()`（回调期），因为「`PanGesture` 一旦被识别就会吞掉本次触摸」。
  现有实现 `gestureFingers()`：PDF 放大态 或 `AppStorage('READER_READ_MODE')==='none'` ⇒ 9。
  ⚠️ 下次遇到「某个手势打不过别人的手势」，**先搜全工程谁挂了同方向的 PanGesture**，
  别默认是系统手势；工程内已有多处这类自绘手势（下拉书签、右滑返回、进度滑条）。
- **`new CustomDialogController({ builder: XxxDialog({…}) })` 绝不能放进普通类 / 静态方法**
  （2026-11-05 真机实证，公告模块）：整段搬进一个普通类的 `static create()` 后（想让两个入口共用
  options），真机表现是**弹窗从不出现、也不报错** —— `open()` 不抛、`onDidAppear` 永不触发、
  hilog 里**没有任何** `ModalPage` / `CustomDialog` 节点，只剩外层重试日志在循环：
  ```
  Gonggao: open (source=coldStart, attempt=0)
  Gonggao: not appeared within 2000ms (attempt=0), retry later
  ```
  把**同一份代码**放回 `@Component` struct 的方法里就立刻正常（同机 A/B 实测）。
  根因：结构体实例化必须在组件上下文里；放普通类里 ets 编译产物把它变成普通函数调用，builder 就空了。
  ⇒ 想复用弹窗配置，只能共享**与 builder 无关**的部分（尺寸常量 / 关闭口径 / 回调动作）；
     `builder: Xxx({…})` 一律写在各宿主的 struct 里。
- **AppGalleryKit 隐私签署状态：`getAppPrivacyResult()` 未签署时返回的是「空数组」不是「报错」**
  （2026-11-05 真机）：签署前设备日志 `[PrivacyManager] QueryPrivacyResult success, **no rows**`，
  签署后才出现 `[{"type":1,"result":1,…},{"type":2,…}]`。而"应用没接入隐私管理服务"才是**抛错误码
  `1006700003`**。⇒ 判定必须是：有 `PRIVACY_AGREEMENT` 项且 `result === FULL_MODE_AGREED` 才放行；
  **空数组 = 还没签（要等）**；只有 catch 到异常才当"没有这套服务"放行。
  踩错会怎样：公告会在系统隐私协议窗**下面**弹出来、用户看不见，随后被销毁（等于白弹一次）。

## 9. 截图/验证产物：一律放仓库外（2026-10-19 隐私事故后立的规矩）

- **禁止**把截图、`ui layout` dump、录屏等验证产物放进仓库：`screenshots/`、`verify/`、`.cache/`
  三条已写进 `.gitignore`，且 `.githooks/pre-commit` 会**硬拦**（命中即 `exit 1`，不进历史）。
- 统一写到**仓库外**：`D:\Arkts\3.8.11\_dsh_shots\<日期>-<主题>\*.png`，命令里别再把输出指向仓库内。
- 为什么这么严（真事）：2026-10-19 之前的 `screenshots/`、`verify/` 里有锁屏/桌面截图，
  **包含家人的照片**，随"全量提交"进了 GitHub 历史；最后只能用 `git filter-branch` 重写历史 +
  强推才清除 —— **所有 commit SHA 都变了**，别人得重新 clone。
- 确实要往仓库里放图（例如文档配图）：先**脱敏**（裁掉壁纸/通知/人名/头像），再放 `docs/` 等允许目录。

---

## 10. 排查协议：遇到问题的思维流程（2026-11-06 立）

> 立规由来：PuraX 折叠接续事故里，一方按"症状→改代码"走了十几笔补丁仍没修好，
> 另一方用"谁主动删了它"一条搜索就定位到 `AppRouter.pop()`。
> **差距不在模型和知识，在搜索策略。** 本节把策略固化成流程，不绑定任何具体 bug。
> 配套案例（怎么用这套流程排查）见 `docs/案例库-根因排查.md`。

### 10.1 铁律：症状不等于根因，改代码前必须先产出「假设表」

任何异常（画面不对 / 数据丢了 / 行为没生效 / 偶发失败）**禁止直接动手**。先填这张表，
**一行一个候选机制，每行必须带一条"一步证伪"的命令或观测**：

**默认第一实验（硬规定，2026-11-06 加）**：症状含「消失 / 退出 / 丢失 / 关闭 / 不见 / 被删」
任一词时，第一条输出必须是**全仓撤销动词 grep** 的结果 —— 不分模块、不看"是不是我负责的目录"：

```powershell
grep -rnE "pop\(|close\(|clear\(|destroy|remove|cancel|stop\(|reset|release|abort" entry/src/main/ets --include="*.ets"
```

理由：UI 框架里"被撤销"远多于"没建成"（框架自己到处 pop/close/destroy），而入口路径通常
**已经有日志**，所以"没建成"类往往一眼可见，"被撤销"类才需要主动去搜。这条是默认值，
不必每次靠判断。

| 层 | 典型机制 | 一步证伪 |
|---|---|---|
| **谁主动删了它**（actor-first） | pop / close / clear / release / destroy / stop / reset | `grep 'AppRouter\.pop\|\.close()\|clear()'` ＋ 日志搜 `isPopPage` / `destroy` |
| 生命周期 | 页面被销毁重建、`aboutToDisappear` 副作用 | 埋 Enter/Exit 探针，看同一页面出现几次 |
| 条件渲染 | `if (状态)` 在 build 根部换树 | 查 build 根部条件分支是否整块换子树 |
| 环境自变量 | 密度 / 窗口尺寸 / 断点 / 折叠态 / 字体缩放 / 深浅色 | `grep 'scaledDensity\|windowSizeChange\|foldStatus\|breakpoint'` |
| 时序 / 竞态 | 异步落盘、事件先后、去抖/冷却窗 | 两条时间线（用户操作 vs 系统事件）对齐看谁先到 |
| 数据 / 缓存 | 读到旧值、缓存未失效 | 查写入频率与读取时机，打出"读到的值" |

**每行必须带"已执行命令 + 原样返回"（硬条款，2026-11-06 加）**：

- 只写结论、不贴输出的行 = **无效行**，整张表作废重填；
- 必须**原样**粘贴，包括工具打印的无关噪音行。本仓库实测：`git log -S` 会插
  `… is not a Word Document.`（来源 `C:/Program Files/Git/etc/gitconfig` 的
  `diff.astextplain.textconv=astextplain`，仓库里有 `.doc` 二进制）；
- **禁止**用 `^[0-9a-f]{7}` 之类的正则过滤后再贴 —— **过滤即失真**。
  实证：同一条 `git log -S 'AppRouter.pop' --oneline` 全仓命中 **8 条**、
  限定 `-- ReaderPage3.ets` 命中 **3 条**，却被转写成"只动过两次"
  （详见留档 `docs/排查方法-交叉验收-2026-11-06.md` §1.2）。

**只有一行能解释全部观测（且其它行被显式排除）时才允许改代码。**

### 10.2 三条搜索原则（比"经验"管用）

1. **actor-first**：凡"东西消失了"（页面、数据、焦点、高亮、播放），
   先问**谁主动删了它**，再问"怎么让它回来"。顺序反了就会在下游打补丁。
2. **搜"系统会说的话"，不只搜"我期待的词"**：框架日志
   （`isPopPage` / `display mode changed` / `scaledDensity` / `destroyData`）
   往往直接暴露事件源；只搜自己埋的关键字 = 确认偏误。
3. **失败两次立刻改取证**（承接 §4 熔断）：第三次动手前必须新增一条
   **能"分裂假设"**的证据；拿不出就说明还没定位，不许再改。

### 10.3 历史考古：老代码里的"兜底"是头号嫌疑人

```powershell
git log -S 'AppRouter.pop' --oneline     # 谁引入的、为什么
git blame -L <起>,<止> <文件>            # 当时的提交说明
```
判断标准：**这段代码是为"当年某个环境"写的兜底 → 环境变了 → 它就是雷。**
（本项目实例：2in1 跨 DPI 的 `pop` 兜底，在折叠屏上变成"每次开合都退出阅读"。）

### 10.4 探针埋在哪：埋在"能分裂假设"的那一层

- 打**机制层**：路由操作、生命周期进出、环境回调、事件分发
- **不要**只在**症状层**（排版/渲染/列表）反复测量 —— 那是结果，不是原因
- 每条探针必须能回答一个是非问题；收尾必删

### 10.5 收工条件（Definition of Done）

必须能写出这三条，缺一条不算修好：

1. **根因一句话**：`<谁> 在 <什么条件> 下做了 <什么动作>，导致 <观测>`
2. **排除证据**：哪一条观测能让其它候选假设不成立
3. **可观测预测**（2026-11-06 加）：改完之后**哪条日志应该消失 / 哪条应该新出现**
   （或：哪个节点 `bounds` 应该变 / 哪一处像素颜色应该变）。
   预测必须落在**可观测面**——不许写"应该不会退出了"这种体感。
   **写不出预测 = 这是补丁不是修复，不许提交。**

「症状消失了」**不是**收工条件（打补丁也能让症状消失）。
本轮实例：`a56ed9e` 的预测是「折叠日志里 `isPopPage` 应该消失」（因的消失，不只是果的消失），
且修法保留 2in1 分支本身就是一条可测预测（2in1 跨 DPI 行为不变）。

### 10.6 与其它 agent 协作的固定动作

- 对方给结论时，第一件事是**交叉验收**：它的证据能否解释**全部**观测；
  能则采纳并复核行号，不能则指出缺哪条观测 —— 不重新猜一遍。
- 自己的修复若建立在别人的根因修复之上，**必须评估是否冗余**（单一通路原则），
  冗余修复要主动提出回退或合并。
- **引用他人结论里的行号时，必须同时贴该行原文片段** —— 行号会随重构漂移。
  实例：`docs/案例库-根因排查.md` 曾写 `ReaderPage3:5437`，现在那一行已是深色模式注释，
  密度回调实际在 `L5486–L5510`（守卫 `L5490`、折叠分支 `L5496`、`pop` 在 `L5505`）。
- 取舍分歧**并列留档**，不要合并成一份"看起来一致"的结论：
  采纳/反对都要带对方原文与我方证据。本轮留档：
  `docs/排查方法-交叉验收-2026-11-06.md`。
- 🔥 **提交前必须隔离工作区（2026-11-06 真撞车后加的硬条款）**：
  本机同时有多个 agent 在同一工作区写（DSH / zcode / deveco-code）。
  **`git add -A` / `git add .` / `git commit -a` 一律禁止**——它们会把别人**未提交的**改动
  一起卷进你的提交，改 hash、混责任、还可能把别人的半成品带进发版。
  固定动作：
  1. 提交前先 `git status --porcelain` **全看一遍**；
  2. **只 `git add <明确路径>`**，逐个列出来；
  3. 看到工作区里有不认识的改动 → **先问，不要提交**；
  4. 用完 `git add` 后、`git commit` 前，再跑一次 `git status` 确认暂存区里只有自己那几行。
  **实证（撞车记录）**：`ec5ad27`（zcode 的 "docs: 主题皮肤…" 提交）把两个**别人未提交的**
  改动一起带走了 —— 我的 `AGENTS.md` §10 全部改动（+53/-1）与用户手改的
  `AppScope/app.json5`（3.1.0→3.2.0）。内容没丢，但**版本号被提交进 HEAD、更新日志却还是旧版**
  ⇒ 生成器护栏从此一直「拒绝降级」，卡到下一次带新版号的提交为止。
  ✅ **2026-11-30 起这类事故在机制上不可能再发生**：版本与更新日志已不挂在 git 钩子上，
  也不从提交备注重算；`app.json5` / `VersionLogData.ets` 只由版本管理器生成，
  被别人"顺手带走"也只会带走一次产物快照，真源 `data/version.json` 不受影响，
  下一个人打开工具点一次「保存到文件」即按真源重建。
  （旧规矩「提交备注里不要写版本号形态」已作废 —— 钩子不再解析提交备注，见 §6。）

### 10.7 改码前必过的 6 道闸门（2026-11-06 加，把上面的原则变成可机械检查的动作）

> 设立理由：§10.1 的表格最容易被"填满套话"敷衍过去。命令输出造不了假，套话造得了。
> 六道闸门全部**可由第三人复核**（看输出即可判定过没过）。

| # | 闸门 | 机械判据（做不到就是没过） |
|---|---|---|
| **G1** | 动词 grep 前置 | 症状命中「消失/退出/丢失/关闭/不见/被删」→ 本轮**第一条输出**必须是 §10.1 那条全仓撤销动词 grep 的原样结果 |
| **G2** | 框架日志前置 | 下结论前引用 **≥1 条非自家 TAG** 的日志行（`isPopPage` / `display mode changed` / `scaledDensity` / `destroyData` / `LayoutChanged` 等）；**该类问题确实无框架日志通路**时须显式声明"无通路"并说明下一步怎么取证 —— 不许为过闸门编一条 |
| **G3** | 补丁计数器（承接 §4） | 同一症状**第 3 笔**改动前，先输出「自症状首次出现以来的提交数」+「自上一笔以来新增的证据」。数不出来就是还没定位 |
| **G4** | 预测门（落点是 §10.5 第 3 条） | fix 提交信息必须含：根因一句话 + **日志行原文** + 改完后哪条日志应消失/出现。（2026-11-30 起提交备注可自由写版本号形态数字，不再触发产物重建，见 §6） |
| **G5** | 成功样本门 | 报告含「偶发 / 有时 / 偶尔」时，回复**必须**有一行「成功那次的差异是什么」。答不出 → 去问用户，不许跳过、不许当"运气好"放过 |
| **G6** | 反仪式闸门 | 一张假设表**本轮内至少有一行被已执行的命令排除**；全表"成立"且没有任何命令返回 = **表无效，重填**。专治"为过闸门写套话" |

**模板/实例/反例**见 `docs/案例库-根因排查.md`（模板的"观测集"第 3 条 = G5，"假设表"的
"结果"列 = G6）；采纳/反对的理由与证据见 `docs/排查方法-交叉验收-2026-11-06.md`。

