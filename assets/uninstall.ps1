<#
.SYNOPSIS
  卸载由 install.ps1 安装的 DeepSeek Harness 离线插件。

.DESCRIPTION
  从 profile 的 package.json 里移除依赖与 bundle 登记，并把插件目录改名归档（默认保留文件，
  加 -Purge 才真正删除）。可选用 -RemoveDrivers 一并卸载驱动与自启动登记。

  卸载哪些插件由 payload\plugins 决定（也可以用 -Plugin 只卸其中一部分）。

.PARAMETER DshHome
  DSH 主目录，默认取环境变量 DSH_HOME，没有则为 %USERPROFILE%\.dsh。

.PARAMETER Profile
  目标 profile，默认 desktop。

.PARAMETER Plugin
  只卸指定插件；不填或填 all 表示 payload 里的全部插件。

.PARAMETER Purge
  直接删除插件目录，而不是改名归档。

.PARAMETER RemoveDrivers
  同时注销驱动自启动并删除驱动目录。

.EXAMPLE
  .\uninstall.ps1
  卸掉 payload 里的全部插件，目录留作 .removed-<时间戳> 备份。
#>
[CmdletBinding()]
param(
  [string]$DshHome = $(if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }),
  [string]$Profile = 'desktop',
  [string[]]$Plugin = @(),
  [switch]$Purge,
  [Alias('RemoveCuaDriver')]
  [switch]$RemoveDrivers,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Test-Prop($obj, [string]$name) {
  if ($null -eq $obj) { return $false }
  if ($obj -is [System.Collections.IEnumerable] -and -not ($obj -is [pscustomobject])) { return $false }
  return ($obj.PSObject.Properties.Name -contains $name)
}

function Get-Prop($obj, [string]$name, $default = $null) {
  if (-not (Test-Prop $obj $name)) { return $default }
  $value = $obj.$name
  if ($null -eq $value) { return $default }
  return $value
}

function Write-Title([string]$text) {
  Write-Host ''
  Write-Host ('=' * 68) -ForegroundColor DarkCyan
  Write-Host " $text" -ForegroundColor Cyan
  Write-Host ('=' * 68) -ForegroundColor DarkCyan
}
function Write-Ok([string]$text) { Write-Host ("    OK   " + $text) -ForegroundColor Green }
function Write-Info([string]$text) { Write-Host ("    ..   " + $text) -ForegroundColor Gray }
function Write-Warn([string]$text) { Write-Host ("    WARN " + $text) -ForegroundColor Yellow }

function Read-JsonFile([string]$path) {
  return (Get-Content -Raw -Encoding UTF8 $path) | ConvertFrom-Json
}

function Get-PayloadPlugins([string]$root) {
  $list = @()
  if (-not (Test-Path -LiteralPath $root)) { return $list }
  foreach ($dir in Get-ChildItem -LiteralPath $root -Directory) {
    $pkgPath = Join-Path $dir.FullName 'package.json'
    if (-not (Test-Path -LiteralPath $pkgPath)) { continue }
    $pkg = Read-JsonFile $pkgPath
    $name = [string](Get-Prop $pkg 'name' '')
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $list += [pscustomobject]@{ Name = $name; Version = [string](Get-Prop $pkg 'version' ''); DirName = $dir.Name }
  }
  return $list
}

$pluginRoot = Join-Path (Join-Path $PSScriptRoot 'payload') 'plugins'
$driverRoot = Join-Path (Join-Path $PSScriptRoot 'payload') 'drivers'

$available = @(Get-PayloadPlugins $pluginRoot)
$wanted = @($Plugin | Where-Object { $_ -and $_.Trim() -ne '' })

if ($available.Count -eq 0) {
  # payload 被别人删了也别卡住：退化成按 profile 里已登记的条目清理
  Write-Warn ' 找不到 payload\plugins，只能按 -Plugin 指定的名字清理 profile 登记'
  $targets = @($wanted | Where-Object { $_ -ne 'all' })
} elseif ($wanted.Count -eq 0 -or ($wanted -contains 'all')) {
  $targets = @($available | ForEach-Object { $_.Name })
} else {
  $targets = @()
  $unknown = @()
  foreach ($w in $wanted) {
    $hit = @($available | Where-Object { $_.Name -eq $w -or $_.DirName -eq $w })
    if ($hit.Count -gt 0) { $targets += $hit[0].Name } else { $unknown += $w }
  }
  if ($unknown.Count -gt 0) {
    Write-Warn ("payload 里没有这些插件，仍会清理 profile 登记：{0}" -f ($unknown -join ', '))
    $targets += $unknown
  }
}
$targets = @($targets | Select-Object -Unique)

$profileDir = Join-Path (Join-Path $DshHome 'profiles') $Profile
$profileNodeModules = Join-Path $profileDir 'node_modules'
$manifestPath = Join-Path $profileDir 'package.json'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

Write-Title 'DeepSeek Harness 离线插件卸载'
Write-Info "DSH_HOME : $DshHome"
Write-Info "Profile  : $Profile"
Write-Info "插件     : $($targets -join ', ')"
if ($DryRun) { Write-Warn 'DryRun：只显示操作，不改文件' }

if (-not (Test-Path -LiteralPath $manifestPath)) {
  Write-Warn "找不到 profile 清单：$manifestPath；跳过登记清理。"
} else {
  $json = Read-JsonFile $manifestPath

  foreach ($name in $targets) {
    if ((Test-Prop $json 'dependencies') -and ($json.dependencies.PSObject.Properties.Name -contains $name)) {
      $json.dependencies.PSObject.Properties.Remove($name)
      Write-Ok "已从 dependencies 移除 $name"
    }
    if ((Test-Prop $json 'dsh') -and (Test-Prop $json.dsh 'profile') -and (Test-Prop $json.dsh.profile 'bundles')) {
      $bundles = @(@($json.dsh.profile.bundles) | Where-Object { $_ -ne $name })
      $json.dsh.profile.bundles = $bundles
      Write-Ok "已从 dsh.profile.bundles 移除 $name"
    }
  }

  if ($DryRun) {
    Write-Warn 'DryRun：不写回清单'
  } else {
    Copy-Item -LiteralPath $manifestPath -Destination "$manifestPath.bak.$stamp" -Force
    $text = $json | ConvertTo-Json -Depth 40
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($manifestPath, $text + [Environment]::NewLine, $utf8NoBom)
    Write-Ok "清单已写回（备份：package.json.bak.$stamp）"
  }
}

foreach ($name in $targets) {
  $destDir = Join-Path $profileNodeModules $name
  if (-not (Test-Path -LiteralPath $destDir)) { Write-Info "$name 目录不存在，跳过"; continue }
  if ($DryRun) { Write-Info "[DryRun] 处理 $destDir"; continue }

  if ($Purge) {
    Remove-Item -LiteralPath $destDir -Recurse -Force
    Write-Ok "已删除 $destDir"
  } else {
    $backup = "$destDir.removed.$stamp"
    Move-Item -LiteralPath $destDir -Destination $backup -Force
    Write-Ok "已归档为 $(Split-Path -Leaf $backup)"
  }
}

if ($RemoveDrivers) {
  Write-Title '卸载驱动'
  $specs = @()
  if (Test-Path -LiteralPath $driverRoot) {
    foreach ($file in Get-ChildItem -LiteralPath $driverRoot -Filter '*.json' -File) {
      $spec = Read-JsonFile $file.FullName
      $specs += [pscustomobject]@{ Id = [string](Get-Prop $spec 'id' $file.BaseName); Spec = $spec }
    }
  }
  if ($specs.Count -eq 0) { Write-Info 'payload 里没有驱动描述，跳过' }

  foreach ($s in $specs) {
    $targetRaw = [string](Get-Prop $s.Spec 'target' '')
    if ([string]::IsNullOrWhiteSpace($targetRaw)) { continue }
    $driverDst = [Environment]::ExpandEnvironmentVariables($targetRaw)
    $exeName = [string](Get-Prop $s.Spec 'exe' '')
    $exe = if ($exeName) { Join-Path $driverDst $exeName } else { $null }

    if (-not (Test-Path -LiteralPath $driverDst)) { Write-Info "$($s.Id) 未安装，跳过"; continue }

    if ($DryRun) { Write-Info "[DryRun] 注销自启动 + 停止守护进程 + 删除 $driverDst"; continue }

    if ($exe -and (Test-Path -LiteralPath $exe)) {
      $disableArgs = @(Get-Prop $s.Spec 'autostartDisableArgs' @())
      $stopArgs = @(Get-Prop $s.Spec 'stopArgs' @())
      if ($disableArgs.Count -gt 0) { & $exe @disableArgs | Out-Null }
      if ($stopArgs.Count -gt 0) { & $exe @stopArgs | Out-Null }
      Write-Ok "已注销登录自启动并停止守护进程"
    }
    Remove-Item -LiteralPath $driverDst -Recurse -Force
    Write-Ok "已删除 $driverDst"
  }
}

Write-Host ''
Write-Host '  请完全退出并重新启动 DeepSeek Harness，使卸载生效。' -ForegroundColor White
Write-Host ''
