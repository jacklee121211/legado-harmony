<#
  scripts/setup-git-hooks.ps1 —— 一次性启用仓库内版本化钩子（每个 clone 跑一次）
  ============================================================================
  ⚠️ 2026-11-30 改造后本脚本只做两件事（**不再生成任何产物**）：
    ① `git config core.hooksPath .githooks` —— 让 `.githooks/pre-commit` 生效
       （钩子随仓库提交，任何 agent/机器 clone 后跑一次就都有；
         不写进 core.hooksPath 的话 .githooks 只是普通目录，不会被执行）
    ② 给钩子打上可执行位（跨平台 clone 需要；Windows 上 git 不依赖权限位）

  它**曾经**还做第三件事：立刻跑一次 `scripts/sync-version.ps1` 用 HEAD 的提交信息
  回填版本号 + 更新日志。那条通路已于 2026-11-30 废弃 —— 版本与更新日志现在只由
  `tools/version-manager`（双击「打开版本管理器.cmd」）经 `gen.mjs` 生成并提交。
  旧生成器保留在 `tools/version-manager/legacy/sync-version.ps1`，只作历史留档与回退用。

  启用后 self-check：跑一次 `node tools/version-manager/gen.mjs --check`，
  确认两个产物与真源一致（不一致就打印修复指令，不自动改文件 —— 本脚本只读不写）。

  用法：pwsh -File scripts/setup-git-hooks.ps1
#>
$ErrorActionPreference = 'Stop'
$root = (git rev-parse --show-toplevel).Trim()
if (-not $root) { throw 'not a git repository' }

git -C $root config core.hooksPath .githooks
Write-Host "[setup-git-hooks] core.hooksPath = $(git -C $root config --get core.hooksPath)"

# 让钩子可执行（Windows 上 git 不依赖权限位，但跨平台 clone 需要）
foreach ($name in @('pre-commit', 'post-commit')) {
  $hook = Join-Path $root ".githooks/$name"
  if (Test-Path $hook) {
    git -C $root update-index --chmod=+x -- ".githooks/$name" 2>$null | Out-Null
    Write-Host "[setup-git-hooks] $name 就位：$hook"
  }
}

# 自检：产物是否仍与真源一致（只读，不改文件）
$gen = Join-Path $root 'tools/version-manager/gen.mjs'
if ((Test-Path $gen) -and (Get-Command node -ErrorAction SilentlyContinue)) {
  Write-Host '[setup-git-hooks] 自检：node tools/version-manager/gen.mjs --check'
  & node $gen --check
  if ($LASTEXITCODE -ne 0) {
    Write-Host '[setup-git-hooks] ⚠️ 产物与真源不一致 —— 用版本管理器保存一次，或跑 gen.mjs --write'
  }
} else {
  Write-Host '[setup-git-hooks] 跳过自检：找不到 node 或 tools/version-manager/gen.mjs'
}