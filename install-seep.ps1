#Requires -Version 5.1
<#
.SYNOPSIS
  Seep Reverse Lab 一键安装 + DSH 接线（Zpix426/dsh-purge fork 扩展）
.DESCRIPTION
  另一台电脑拉下本仓库后跑这一个脚本即可：
    1) git clone Seep-Reverse-Lab 到 -Root（默认 D:\seep，已存在则跳过）
    2) 建 .venv 并安装 mcp<2（服务端按 1.x API 编写，2.x 不兼容）
    3) 往 DSH profile 的 cordis.patch.yml 追加/替换标记块：
       - mcp-seep：38 个逆向 MCP 工具（模型侧名字 mcp__seep__*，含知识库检索）
       - skill-filesystem.customSkillDirs：挂 10 个技能（含 safe-skills）
    4) 跑静态冒烟检查
  MCP 字段在 DSH 0.2.1 / 0.2.2 一致（serverName / toolCallTimeoutMs），无需版本转换。
  装完重启 DSH 生效。-Uninstall 只移除接线块，不删仓库。
  上游仓库 GPL-3.0，本脚本只是安装器，不携带其内容。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install-seep.ps1
  powershell -ExecutionPolicy Bypass -File .\install-seep.ps1 -Root E:\seep -Profile all
  powershell -ExecutionPolicy Bypass -File .\install-seep.ps1 -Uninstall
#>
[CmdletBinding()]
param(
  [string]$Root = 'D:\seep',
  [ValidateSet('desktop', 'web', 'all')][string]$Profile = 'desktop',
  [string]$DshHome = (Join-Path $env:USERPROFILE '.dsh'),
  [string]$Python = 'python',
  [string]$PipIndex = 'https://pypi.tuna.tsinghua.edu.cn/simple',
  [switch]$SkipClone,
  [switch]$SkipVenv,
  [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
$BeginMark = '# >>> seep-lab (install-seep.ps1 managed) >>>'
$EndMark = '# <<< seep-lab <<<'

function Remove-SeepBlock([string]$text) {
  $pattern = '(?ms)\r?\n?' + [regex]::Escape($BeginMark) + '.*?' + [regex]::Escape($EndMark) + '\r?\n?'
  return [regex]::Replace($text, $pattern, "`n")
}
function Write-Utf8NoBom([string]$path, [string]$text) {
  [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding $false))
}
function Yq([string]$s) { "'" + $s.Replace("'", "''") + "'" }

$targets = if ($Profile -eq 'all') { @('desktop', 'web') } else { @($Profile) }

# ── 卸载：只移除接线块 ─────────────────────────────────────────────
if ($Uninstall) {
  foreach ($p in $targets) {
    $f = Join-Path $DshHome "profiles\$p\cordis.patch.yml"
    if (-not (Test-Path $f)) { Write-Host "[SKIP] $f 不存在"; continue }
    $t = [System.IO.File]::ReadAllText($f)
    if ($t.Contains($BeginMark)) {
      Copy-Item $f "$f.bak-seep" -Force
      Write-Utf8NoBom $f (Remove-SeepBlock $t)
      Write-Host "[OK] 已移除接线: $f"
    } else { Write-Host "[SKIP] 无接线块: $f" }
  }
  Write-Host '完成。重启 DSH 生效。仓库与 venv 保留，需要时手动删除。'
  return
}

# ── 1. 仓库 ────────────────────────────────────────────────────────
$server = Join-Path $Root 'Tool\mcp\seep_mcp_server.py'
if (-not (Test-Path $server)) {
  if ($SkipClone) { throw "$Root 没有 Seep 仓库且指定了 -SkipClone" }
  Write-Host "[..] clone Seep-Reverse-Lab -> $Root （约 312MB，走系统代理）"
  git clone --depth 1 https://github.com/angusdevgo/Seep-Reverse-Lab.git $Root
  if ($LASTEXITCODE -ne 0) { throw 'git clone 失败（检查网络/代理）' }
} else { Write-Host "[OK] 仓库已存在: $Root" }

# ── 2. Python 环境 ─────────────────────────────────────────────────
$venvPy = Join-Path $Root '.venv\Scripts\python.exe'
if (-not $SkipVenv) {
  if (-not (Test-Path $venvPy)) {
    Write-Host '[..] 创建 .venv'
    & $Python -m venv (Join-Path $Root '.venv')
    if ($LASTEXITCODE -ne 0) { throw 'venv 创建失败（需要 Python 3.10+）' }
  }
  Write-Host '[..] 安装 mcp<2'
  & $venvPy -m pip install 'mcp<2' -i $PipIndex --quiet
  if ($LASTEXITCODE -ne 0) { throw 'pip install 失败' }
}
if (-not (Test-Path $venvPy)) { throw "缺少 venv 解释器: $venvPy" }

# ── 3. 接线块 ──────────────────────────────────────────────────────
$mcpDir = Join-Path $Root 'Tool\mcp'
$skillDir = Join-Path $Root 'Tool\skill'
$safeDir = Join-Path $skillDir 'safe-skills'
$block = @"

$BeginMark
# Seep Reverse Lab：38 个逆向 MCP 工具 + 知识库 + 10 技能（仓库: $Root）
- insert:
    - id: mcp-seep
      name: '@deepseek-ai/dsh-mcp-client'
      config:
        transport: stdio
        serverName: seep
        command: $(Yq $venvPy)
        args:
          - $(Yq $server)
        env:
          PYTHONIOENCODING: utf-8
        cwd: $(Yq $mcpDir)
        toolCallTimeoutMs: 900000
        failOnStartupError: false
- id: skill-filesystem
  name: '@deepseek-ai/dsh-skill-filesystem'
  config:
    customSkillDirs:
      - $(Yq $skillDir)
      - $(Yq $safeDir)
$EndMark
"@

foreach ($p in $targets) {
  $profDir = Join-Path $DshHome "profiles\$p"
  $f = Join-Path $profDir 'cordis.patch.yml'
  if (-not (Test-Path $profDir)) { Write-Host "[SKIP] profile 不存在: $p"; continue }
  $t = if (Test-Path $f) { [System.IO.File]::ReadAllText($f) } else { '' }
  if ($t.Contains($BeginMark)) {
    Copy-Item $f "$f.bak-seep" -Force
    $t = Remove-SeepBlock $t
  }
  Write-Utf8NoBom $f ($t.TrimEnd() + "`n" + $block + "`n")
  Write-Host "[OK] 接线写入: $f"
}

# ── 4. 静态冒烟 ────────────────────────────────────────────────────
$smoke = Join-Path $mcpDir 'test_stdio_smoke.py'
if (Test-Path $smoke) {
  & $venvPy $smoke --quick
  if ($LASTEXITCODE -ne 0) { Write-Host '[!!] 冒烟检查未通过，接线仍已写入，请人工检查' }
}

Write-Host ''
Write-Host '═══ 完成 ═══'
Write-Host "重启 DSH 后：工具面板出现 mcp__seep__*（38 个），技能列表多出 softseep/apkseep/webseep/exe-reverse 等。"
Write-Host "知识库用法：模型自动调 seep_kb_search / seep_kb_read（294 篇笔记，查询时现读，git pull 更新不用重启）。"
Write-Host "更新仓库: git -C $Root pull --ff-only （MCP/插件代码变更需重启 DSH）"