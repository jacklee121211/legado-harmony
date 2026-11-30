# 更新日志 · 版本管理器

**版本号 + 更新日志的唯一入口。** 双击 `打开版本管理器.cmd` → 浏览器打开 `http://127.0.0.1:8791`。

> ⚠️ 2026-11-30 起，**版本与更新日志不再由 git 钩子生成**。
> 以前是「提交备注首行写版本号 → 钩子重建产物」，那个通路的缺陷已全部实证并废弃，
> 详见 [legacy/README.md](legacy/README.md) 与 `docs/版本与更新日志-新机制-2026-11-30.md`。

---

## 唯一通路

```
人 → 本工具（界面）
  → tools/version-manager/data/version.json          ← 唯一真源（入库，跟仓库走）
  → tools/version-manager/gen.mjs                    ← 唯一生成器
  → AppScope/app.json5                               ← 产物① versionName / versionCode
  → entry/src/main/ets/pages/view/myCenter/about/VersionLogData.ets  ← 产物② 更新日志数据
  → 本工具提交（只提交这三个路径）
```

- **agent 怎么操作 git 都不影响版本与更新日志** —— 生成不再挂在任何钩子上。
- `.githooks/pre-commit` 只当**看门人**：本次提交若含两个产物且与真源不一致，**拒绝提交**并给出修复指令。
- 逃生口：`git commit --no-verify`（跳过闸门，产物可能与真源脱节，后果自负）。

## 怎么用

1. 双击 `打开版本管理器.cmd` → 页面自动打开（后台服务隐藏运行；再点只是重新打开页面）。
2. **「更新日志」页签**：改版本号、逐条编辑条目（增/删/上移/下移），可「载入页面现有」「载入 git 最新」。
3. 底部三个按钮：
   - `预览 diff（不写盘）` —— 只算差异，不碰文件；
   - `保存到文件` —— 写 `version.json` 并重建两个产物（原子替换 + 回读校验）；
   - `保存并提交` —— 保存后再提交，**只提交真源和两个产物这三条路径**。
4. **「公告」页签**：与版本/更新日志**完全独立**（独立数据、独立保存、独立提交），
   详见 `docs/公告-版本管理器融合-设计-2026-11-11.md`。

## 「保存并提交」到底提交了什么

```
git add    -- tools/version-manager/data/version.json  AppScope/app.json5  <VersionLogData.ets>
git commit -F <临时消息文件> -- <上述同样三个路径>
```

- **不用 `git add -A`**；
- 提交时再用 `-- <同样路径>` **限定一次**；
- 暂存区里**别人的文件原样保留**，不进本次提交（已实测）；
- 提交消息固定为 `feat(version): 更新版本号与更新日志`，**不含任何 `数字.数字.数字`**。

⚠️ **不提供"全提交"按钮**。要提交其他文件请自己 `git commit`，工具不代劳
（会把别人写了一半的文件带进历史的正是这类"顺手全提交"）。

## 它**不做**什么

- 不 `git push`、不 `rebase`、不改写历史（**旧的"改写上一笔"按钮已删除**）；
- 不碰远程；
- 不做任何 git 钩子里的生成动作；
- 只监听 `127.0.0.1`，只操作启动时所在的那个仓库。

## 体检会拦住什么

| 判据 | 结果 |
|---|---|
| 版本号不是 `x.y.z` | error，拒绝保存 |
| minor / patch 段 > 999（会与别的版本撞 `versionCode`） | error |
| 条目为空 | error |
| 新版本 `versionCode` **小于**当前 `app.json5`（降级） | error，拒绝保存 |
| 条目重复 / 像工程术语（重构、迁移、真机验收…） | warn（AGENTS §6：只写用户能感知的变化） |
| `app.json5` 与真源版本不一致 | warn + 顶部横幅 |

## 命令行（调试用）

```powershell
node tools/version-manager/server.mjs              # 启动器：探测/拉起服务并开浏览器
node tools/version-manager/server.mjs --serve      # 只跑服务
node tools/version-manager/gen.mjs --check         # 校验产物是否 == 真源（exit 0 = 一致）
node tools/version-manager/gen.mjs --write         # 按真源重建产物
node tools/version-manager/gen.mjs --print         # 只打印渲染结果
```

**产物被人手改过、提交被闸门拦住时**，正确的修法是：

```powershell
node tools/version-manager/gen.mjs --write    # 把产物覆盖回真源版本
```
或者直接双击 `打开版本管理器.cmd` 点一次「保存到文件」。

## 换机器 / 新 clone

```powershell
pwsh -File scripts/setup-git-hooks.ps1    # 建立 core.hooksPath=.githooks + 跑一次产物自检
```

**不再需要**跑任何"回填历史"的脚本 —— 版本数据已经在 `data/version.json` 里跟着仓库走。

## 如果要停掉后台服务

```powershell
netstat -ano | findstr LISTENING | findstr :879
taskkill /F /PID <上面最后一列的 PID>
```

## 文件清单

| 文件 | 作用 |
|---|---|
| `server.mjs` | HTTP 服务 + `/api/version*` + `/api/gonggao*` |
| `gen.mjs` | **唯一生成器**（`--write` / `--check` / `--print`） |
| `data/version.json` | **唯一真源**（current + 36 个历史版本快照） |
| `data/gonggao-history.json` | 公告历史快照（不进安装包） |
| `public/index.html` | 单页 UI（更新日志 / 公告 两个页签） |
| `legacy/` | 旧通路化石（**不要用**，仅留档与回退） |