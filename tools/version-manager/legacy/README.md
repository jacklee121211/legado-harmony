# legacy —— 旧通路的化石，**不要用它生成产物**

## 这里是什么

`sync-version.ps1` 是 **2026-11-30 之前**的版本号 + 更新日志生成器。

它的旧通路是：

```
git 提交备注（首行任意位置出现 数字.数字.数字）
  → .githooks/post-commit
  → scripts/sync-version.ps1
  → 写 AppScope/app.json5 + VersionLogData.ets
  → git add + git commit --amend --no-verify --no-edit   （改写 HEAD hash）
```

## 为什么被废弃（隔离实验实测，2026-11-30，仓库外 temp 仓库逐字复刻）

| # | 缺陷 | 实测现象 |
|---|---|---|
| ① | 任何提交里出现 `数字.数字.数字` 就整体重写产物，`--no-verify` 挡不住 | `fix(v3.2.2): …` ⇒ `version` 字段变成 `V3.2.2 ): 视频倍速实际不生效`，条目 **80 → 0** |
| ② | 正文无空行时版本号从**正文**里抓 | git 把整段并成一个 `%s` ⇒ `version` 变成 `V3.2.2 changed=false，` |
| ③ | cherry-pick / revert 也会触发（旧钩子只挡 rebase / merge） | cherry-pick 一笔**更高版本**的旧提交会**越过只升不降护栏**：V9.9.9 ⇒ `app.json5` 变 `9.9.9 / 9009009`。本仓库 HEAD 历史里确实有 `V10.0.3` |
| ④ | `post-commit` 的 amend 把**别人暂存的文件**卷进本次提交 | 暂存区 `a-half.txt`（别人的半成品）+ `b.txt` ⇒ HEAD 里两个都在 |
| ⑤ | `checkout` 旧产物后 amend 可能失败，留下已暂存未提交的产物 | HEAD 里是旧版本、工作区是另一版本 ⇒ 就是 AGENTS §10.6 记的"护栏卡住"那个坑 |
| ⑥ | 真实历史里已发生多轮污染 | V3.2.2 一个版本：`74 → 107 → 118 → 136 → 142` → 人工修回 **80** → 又被污染 → 再修回 80 |

## 现在的正确做法

```
人 → tools/version-manager（双击「打开版本管理器.cmd」）
  → tools/version-manager/data/version.json      （唯一真源）
  → node tools/version-manager/gen.mjs --write   （渲染）
  → AppScope/app.json5 + VersionLogData.ets      （产物）
  → 工具自己提交（只提交这 3 个路径）
```

详见 `docs/版本与更新日志-新机制-2026-11-30.md`。

## 这个文件还能拿来干什么

**只作回退用**，且必须配合回退旧钩子一起（单独跑它只在当前工作区产生差异，不会自动提交）：

```powershell
# 1. 把旧钩子恢复回来（会重新启用 amend 行为，慎用）
git checkout <P4-commit-hash>~1 -- .githooks/post-commit .githooks/pre-commit
# 2. 恢复旧生成器到原位置
git checkout <P4-commit-hash>~1 -- scripts/sync-version.ps1
# 3. 手动跑一次，确认产物按旧口径重建
pwsh -File scripts/sync-version.ps1
```

⚠️ 回退后 `git commit` 会重新改写 HEAD hash，且上述缺陷全部回归。只在**临时排查**时做。

## 不要做

- ❌ 不要把它挂回任何钩子（`post-commit` / `commit-msg` 都不行）；
- ❌ 不要"顺手"跑它来改版本号 —— 请用版本管理器；
- ❌ 不要删它 —— 回退路径需要它，且它是上述 6 条缺陷的实证记录。