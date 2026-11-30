# install-fork.ps1 — 在 DSH 桌面版（0.2.0 / 0.2.1 / 0.2.2）上安装 github:Zpix426/dsh-purge
#
# 用法（在目标机器上，PowerShell 里跑）：
#   .\install-fork.ps1            # 真装
#   .\install-fork.ps1 -DryRun    # 只看会做什么，不写文件
#
# 它做四件事：
#   1. 找到 DSH 安装目录与 profile 目录（不同版本结构不一样，自动探测）
#   2. 备份 profile 的 package.json，把 dsh-purge 依赖改成 fork 的 github 地址
#   3. 用机器上能用的 pnpm（PATH → DSH 自带 → npm 全局）跑 install
#   4. 验证装出来的版本

param(
  [string]$Spec = "github:Zpix426/dsh-purge",
  [switch]$DryRun
)

$ErrorActionPreference = "Stop"
function Say($m) { Write-Host $m }
function Ok($m)  { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn($m){ Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Die($m) { Write-Host "  [X]  $m" -ForegroundColor Red; exit 1 }

Say "`n=== 1. 找 DSH 安装目录 ==="
$dshRootCands = @(
  (Join-Path $env:LOCALAPPDATA "Programs\DeepSeek Harness"),
  (Join-Path $env:ProgramFiles "DeepSeek Harness"),
  (Join-Path ${env:ProgramFiles(x86)} "DeepSeek Harness")
) | Where-Object { $_ }
$dshRoot = $null
foreach ($c in $dshRootCands) {
  if (Test-Path (Join-Path $c "resources\app.asar")) { $dshRoot = $c; break }
}
if (-not $dshRoot) {
  Warn "没在默认路径找到 DSH，下面的探测可能不全（不影响装插件）"
} else {
  Ok "DSH: $dshRoot"
  $asarPkg = Join-Path $dshRoot "resources\app\package.json"
  if (Test-Path $asarPkg) {
    try { Ok ("DSH 版本: " + (Get-Content $asarPkg -Raw | ConvertFrom-Json).version) } catch { }
  }
}

Say "`n=== 2. 找 profile 目录 ==="
$dshHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE ".dsh" }
$profileDir = Join-Path $dshHome "profiles\desktop"
if (-not (Test-Path (Join-Path $profileDir "package.json"))) {
  $alt = Get-ChildItem (Join-Path $dshHome "profiles") -Directory -ErrorAction SilentlyContinue |
         Where-Object { Test-Path (Join-Path $_.FullName "package.json") }
  if ($alt.Count -eq 1) { $profileDir = $alt[0].FullName }
}
$pkgPath = Join-Path $profileDir "package.json"
if (-not (Test-Path $pkgPath)) { Die "找不到 profile 的 package.json。先启动一次 DSH 让它生成，或用 -ProfileDir 指定。" }
Ok "profile: $profileDir"

Say "`n=== 3. 备份并改依赖 ==="
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$bak = "$pkgPath.bak.$stamp"
$raw = Get-Content $pkgPath -Raw
$pkg = $raw | ConvertFrom-Json

if (-not $pkg.dependencies) {
  $pkg | Add-Member -NotePropertyName dependencies -NotePropertyValue ([pscustomobject]@{}) -Force
}
$old = $pkg.dependencies.'dsh-purge'
Say ("  当前 dsh-purge 依赖: " + $(if ($old) { $old } else { "(无)" }))
if ($old -eq $Spec) {
  Ok "依赖已经是目标值，跳过改写"
} else {
  if ($DryRun) { Say "  [DryRun] 会写成: dsh-purge = $Spec" }
  else {
    Copy-Item $pkgPath $bak -Force
    Ok "已备份: $bak"
    $pkg.dependencies | Add-Member -NotePropertyName 'dsh-purge' -NotePropertyValue $Spec -Force
    # bundles 里要有 dsh-purge，否则装了也不加载
    $bundles = @()
    if ($pkg.dsh -and $pkg.dsh.profile -and $pkg.dsh.profile.bundles) { $bundles = @($pkg.dsh.profile.bundles) }
    if ($bundles -notcontains "dsh-purge") {
      $bundles += "dsh-purge"
      if (-not $pkg.dsh) { $pkg | Add-Member -NotePropertyName dsh -NotePropertyValue ([pscustomobject]@{}) -Force }
      if (-not $pkg.dsh.profile) { $pkg.dsh | Add-Member -NotePropertyName profile -NotePropertyValue ([pscustomobject]@{}) -Force }
      $pkg.dsh.profile | Add-Member -NotePropertyName bundles -NotePropertyValue $bundles -Force
      Ok "已把 dsh-purge 加进 dsh.profile.bundles"
    }
    $json = $pkg | ConvertTo-Json -Depth 12
    # 无 BOM 写回：PS 5.1 的 Set-Content -Encoding utf8 会加 BOM
    [IO.File]::WriteAllText($pkgPath, $json, (New-Object Text.UTF8Encoding($false)))
    Ok "已写入依赖: $Spec"
  }
}

Say "`n=== 4. 找 pnpm ==="
$pnpmCmd = $null
if (Get-Command pnpm -ErrorAction SilentlyContinue) { $pnpmCmd = @("pnpm") ; Ok "PATH 里的 pnpm" }
if (-not $pnpmCmd -and $dshRoot) {
  $nodeExe = Join-Path $dshRoot "resources\runtime\primary-runtime\dependencies\node\bin\node.exe"
  $pnpmMjs = Join-Path $dshRoot "resources\runtime\primary-runtime\dependencies\pnpm\bin\pnpm.mjs"
  if ((Test-Path $nodeExe) -and (Test-Path $pnpmMjs)) {
    $pnpmCmd = @($nodeExe, $pnpmMjs)
    Ok "DSH 自带的 node + pnpm"
  }
}
if (-not $pnpmCmd) { Die "没有 pnpm。先装：npm i -g pnpm，再重跑。" }

if ($DryRun) { Say "`n[DryRun] 到此为止，没有写任何文件。"; exit 0 }

Say "`n=== 5. install ==="
Push-Location $profileDir
try {
  # 让 pnpm 能直接拉 github: 说明符，且不许卡在交互提示
  $env:GIT_TERMINAL_PROMPT = "0"
  if ($pnpmCmd.Count -eq 1) { & pnpm install } else { & $pnpmCmd[0] $pnpmCmd[1] install }
  if ($LASTEXITCODE -ne 0) { Die "pnpm install 失败（exit $LASTEXITCODE）。把上面的报错发出来。" }
} finally { Pop-Location }

Say "`n=== 6. 验证 ==="
$installed = Join-Path $profileDir "node_modules\dsh-purge\package.json"
if (-not (Test-Path $installed)) { Die "node_modules 里没有 dsh-purge，安装没落地。" }
$v = (Get-Content $installed -Raw | ConvertFrom-Json).version
Ok "已装 dsh-purge $v"
$yml = Join-Path $profileDir "node_modules\dsh-purge\cordis.patch.yml"
if (Test-Path $yml) {
  $hits = Select-String -Path $yml -Pattern 'personaSuffix'
  if ($hits) { Say ("  bundle personaSuffix -> " + $hits[0].Line.Trim()) }
}
Say "`n完成。重启 DSH 生效。"