<#
.SYNOPSIS
  在完全离线的 Windows 电脑上安装 DeepSeek Harness 插件包。

.DESCRIPTION
  本脚本只做纯本地文件操作：拷贝插件目录、改写 profile 的 package.json、安装本地驱动。
  全过程不调用 npm / pnpm，不访问网络。

  安装位置与 dsh 官方安装器保持一致：
    插件代码 -> <DSH_HOME>\profiles\<profile>\node_modules\<插件名>
    加载登记 -> <DSH_HOME>\profiles\<profile>\package.json 的 dsh.profile.bundles
    本地驱动 -> 由 payload\drivers\<驱动名>.json 里的 target 声明

  插件清单不写死：脚本扫描 payload\plugins 下每个目录，从 package.json 读包名与版本，
  所以同一个脚本可以装任意个插件。

.PARAMETER DshHome
  DSH 主目录，默认取环境变量 DSH_HOME，没有则为 %USERPROFILE%\.dsh。

.PARAMETER Profile
  目标 profile，桌面客户端用 desktop（默认），独立 dsh web 用 web。

.PARAMETER Plugin
  只装指定插件（可写多个，逗号分隔）；不填或填 all 表示装 payload 里的全部插件。

.PARAMETER SkipDrivers
  跳过驱动安装（只装插件本体）。

.PARAMETER NoDriverAutostart
  拷贝驱动但不登记登录自启动（需要时手动启动守护进程）。

.PARAMETER DryRun
  只打印将要做的操作，不写任何文件。

.EXAMPLE
  .\install.ps1
  把 payload 里的全部插件装进 desktop profile，并安装声明的驱动。

.EXAMPLE
  .\install.ps1 -Profile web -Plugin dsh-ag -SkipDrivers
  只给独立 dsh web 装 dsh-ag，不装驱动。
#>
[CmdletBinding()]
param(
  [string]$DshHome = $(if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }),
  [string]$Profile = 'desktop',
  [string[]]$Plugin = @(),
  [Alias('SkipCuaDriver')]
  [switch]$SkipDrivers,
  [switch]$NoDriverAutostart,
  [switch]$DryRun,
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:StepNo = 0
$script:Warnings = New-Object System.Collections.ArrayList

function Write-Title([string]$text) {
  Write-Host ''
  Write-Host ('=' * 68) -ForegroundColor DarkCyan
  Write-Host " $text" -ForegroundColor Cyan
  Write-Host ('=' * 68) -ForegroundColor DarkCyan
}

function Write-Step([string]$text) {
  $script:StepNo++
  Write-Host ("[{0}] {1}" -f $script:StepNo, $text) -ForegroundColor White
}

function Write-Ok([string]$text) { Write-Host ("    OK   " + $text) -ForegroundColor Green }
function Write-Info([string]$text) { Write-Host ("    ..   " + $text) -ForegroundColor Gray }

function Write-Warn([string]$text) {
  Write-Host ("    WARN " + $text) -ForegroundColor Yellow
  [void]$script:Warnings.Add($text)
}

function Write-Fail([string]$text) { Write-Host ("    FAIL " + $text) -ForegroundColor Red }

# ---------------------------------------------------------------- 基础工具

# StrictMode 2.0 下访问不存在的属性会抛异常，统一用这两个函数取值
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

function Read-JsonFile([string]$path) {
  return (Get-Content -Raw -Encoding UTF8 $path) | ConvertFrom-Json
}

function Invoke-Robocopy([string]$source, [string]$dest) {
  # robocopy 的返回码 0-7 表示成功（0 无变化，1 有拷贝），>=8 才是错误
  $null = New-Item -ItemType Directory -Force -Path $dest
  & robocopy $source $dest /E /NFL /NDL /NJH /NJS /NP /R:2 /W:1 | Out-Null
  $code = $LASTEXITCODE
  if ($code -ge 8) { throw "robocopy 失败（退出码 $code）：$source -> $dest" }
}

function Save-JsonFile($json, [string]$path) {
  $text = ($json | ConvertTo-Json -Depth 40)
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($path, $text + [Environment]::NewLine, $utf8NoBom)
}

function Expand-TargetPath([string]$raw) {
  return [Environment]::ExpandEnvironmentVariables($raw)
}

# 扫描 payload\plugins：每个子目录只要带 package.json 就是一个插件
function Get-PayloadPlugins([string]$root) {
  $list = @()
  if (-not (Test-Path -LiteralPath $root)) { return $list }
  foreach ($dir in Get-ChildItem -LiteralPath $root -Directory) {
    $pkgPath = Join-Path $dir.FullName 'package.json'
    if (-not (Test-Path -LiteralPath $pkgPath)) { continue }
    try {
      $pkg = Read-JsonFile $pkgPath
    } catch {
      throw "插件清单无法解析：$pkgPath（$($_.Exception.Message)）"
    }
    $name = [string](Get-Prop $pkg 'name' '')
    if ([string]::IsNullOrWhiteSpace($name)) {
      throw "插件目录缺少 package.json 的 name 字段：$($dir.FullName)"
    }
    $list += [pscustomobject]@{
      Name    = $name
      Version = [string](Get-Prop $pkg 'version' '0.0.0')
      Dir     = $dir.FullName
      DirName = $dir.Name
    }
  }
  return $list
}

# 扫描 payload\drivers\*.json：一个驱动 = 一个目录 + 一个同名描述文件
function Get-DriverSpecs([string]$root) {
  $list = @()
  if (-not (Test-Path -LiteralPath $root)) { return $list }
  foreach ($file in Get-ChildItem -LiteralPath $root -Filter '*.json' -File) {
    $spec = Read-JsonFile $file.FullName
    $id = [string](Get-Prop $spec 'id' $file.BaseName)
    $dir = Join-Path $root $file.BaseName
    $list += [pscustomobject]@{
      Id      = $id
      DirName = $file.BaseName
      Dir     = $dir
      Exists  = (Test-Path -LiteralPath $dir)
      Spec    = $spec
    }
  }
  return $list
}

# 把插件登记进 profile 的 package.json：
#   dependencies.<name>          —— 让插件出现在宿主的插件列表里
#   dsh.profile.bundles[]        —— 让加载器在启动时真正加载这个 bundle
function Register-ProfilePlugin([string]$profileDir, [string]$name, [string]$version) {
  $manifestPath = Join-Path $profileDir 'package.json'
  if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "目标 profile 里没有 package.json：$manifestPath"
  }

  $json = Read-JsonFile $manifestPath

  if (-not (Test-Prop $json 'dependencies')) {
    $json | Add-Member -NotePropertyName 'dependencies' -NotePropertyValue ([pscustomobject]@{}) -Force
  }
  $json.dependencies | Add-Member -NotePropertyName $name -NotePropertyValue $version -Force

  if (-not (Test-Prop $json 'dsh')) {
    $json | Add-Member -NotePropertyName 'dsh' -NotePropertyValue ([pscustomobject]@{}) -Force
  }
  if (-not (Test-Prop $json.dsh 'profile')) {
    $json.dsh | Add-Member -NotePropertyName 'profile' -NotePropertyValue ([pscustomobject]@{}) -Force
  }
  if (-not (Test-Prop $json.dsh.profile 'bundles')) {
    $json.dsh.profile | Add-Member -NotePropertyName 'bundles' -NotePropertyValue @() -Force
  }

  $bundles = @($json.dsh.profile.bundles)
  if ($bundles -contains $name) {
    Write-Info "bundles 里已有 $name，不重复登记"
  } else {
    $bundles += $name
    $json.dsh.profile.bundles = $bundles
    Write-Info "bundles 追加 $name"
  }

  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  Copy-Item -LiteralPath $manifestPath -Destination "$manifestPath.bak.$stamp" -Force
  Save-JsonFile $json $manifestPath
  Write-Ok "已写回 profile 清单（备份：package.json.bak.$stamp）"
}

# ---------------------------------------------------------------- 主流程

Write-Title 'DeepSeek Harness 离线插件安装'

$payloadRoot = Join-Path $PSScriptRoot 'payload'
$pluginRoot = Join-Path $payloadRoot 'plugins'
$driverRoot = Join-Path $payloadRoot 'drivers'
$notesRoot = Join-Path $payloadRoot 'notes'

if (-not (Test-Path -LiteralPath $pluginRoot)) {
  Write-Fail "找不到 payload\plugins，脚本必须和 payload 目录放在一起解压使用。"
  exit 1
}

$available = @(Get-PayloadPlugins $pluginRoot)
if ($available.Count -eq 0) {
  Write-Fail "payload\plugins 下没有任何可用插件（每个子目录需要一个 package.json）。"
  exit 1
}

$wanted = @($Plugin | Where-Object { $_ -and $_.Trim() -ne '' })
if ($wanted.Count -eq 0 -or ($wanted -contains 'all')) {
  $targets = $available
} else {
  $targets = @()
  $unknown = @()
  foreach ($w in $wanted) {
    $hit = @($available | Where-Object { $_.Name -eq $w -or $_.DirName -eq $w })
    if ($hit.Count -gt 0) { $targets += $hit[0] } else { $unknown += $w }
  }
  if ($unknown.Count -gt 0) {
    Write-Fail ("payload 里没有这些插件：{0}" -f ($unknown -join ', '))
    Write-Info ("可用插件：{0}" -f (($available | ForEach-Object { $_.Name }) -join ', '))
    exit 1
  }
  $targets = @($targets | Sort-Object Name -Unique)
}

$profileDir = Join-Path (Join-Path $DshHome 'profiles') $Profile
$profileNodeModules = Join-Path $profileDir 'node_modules'
$targetNames = @($targets | ForEach-Object { $_.Name })

Write-Step "环境检查"
Write-Info "DSH_HOME   : $DshHome"
Write-Info "Profile    : $Profile"
Write-Info "目标目录   : $profileDir"
Write-Info "安装插件   : $($targetNames -join ', ')"
if ($DryRun) { Write-Warn "DryRun 模式：只显示操作，不落盘" }

if (-not (Test-Path -LiteralPath $DshHome)) {
  Write-Fail "DSH 主目录不存在：$DshHome；请先用 -DshHome 指定 DeepSeek Harness 的数据目录。"
  exit 1
}
if (-not (Test-Path -LiteralPath $profileDir)) {
  if ($Profile -eq 'web') {
    Write-Info "web profile 目录不存在，创建：$profileDir"
    if (-not $DryRun) {
      $null = New-Item -ItemType Directory -Force -Path $profileNodeModules
      $emptyManifest = [pscustomobject]@{
        name    = 'dsh-profile-web'
        private = $true
        dsh     = [pscustomobject]@{ profile = [pscustomobject]@{ bundles = @() } }
      }
      Save-JsonFile $emptyManifest (Join-Path $profileDir 'package.json')
    }
  } else {
    Write-Fail "profile 目录不存在：$profileDir；请确认 DeepSeek Harness 至少启动过一次，或用 -Profile 指定其它 profile。"
    exit 1
  }
}

if (-not (Test-Path -LiteralPath $profileNodeModules)) {
  if (-not $DryRun) { $null = New-Item -ItemType Directory -Force -Path $profileNodeModules }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$installedVersions = @{}

foreach ($item in $targets) {
  Write-Step "安装插件 $($item.Name)"
  Write-Info "版本 $($item.Version)"
  if ($item.DirName -ne $item.Name) {
    Write-Info "目录名 $($item.DirName) 与包名不同，按包名安装"
  }

  $sourceDir = $item.Dir
  $destDir = Join-Path $profileNodeModules $item.Name
  if ($DryRun) {
    Write-Info "[DryRun] robocopy $sourceDir -> $destDir"
    Write-Info "[DryRun] 登记 dependencies.$($item.Name) = $($item.Version) 并追加到 dsh.profile.bundles"
    $installedVersions[$item.Name] = $item.Version
    continue
  }

  if (Test-Path -LiteralPath $destDir) {
    $backupDir = "$destDir.bak.$stamp"
    Write-Warn "目标已存在，旧目录改名备份为 $(Split-Path -Leaf $backupDir)"
    Move-Item -LiteralPath $destDir -Destination $backupDir -Force
  }

  Invoke-Robocopy $sourceDir $destDir
  Write-Ok "已拷贝到 $destDir"

  Register-ProfilePlugin $profileDir $item.Name $item.Version
  $installedVersions[$item.Name] = $item.Version
}

# ---------------------------------------------------------------- 驱动

$drivers = @(Get-DriverSpecs $driverRoot)
$installedDrivers = @()

if ($SkipDrivers) {
  if ($drivers.Count -gt 0) {
    Write-Step "驱动安装已跳过（-SkipDrivers）"
    Write-Warn "依赖驱动的插件将无法工作，需要时去掉 -SkipDrivers 重跑。"
  }
} else {
  foreach ($d in $drivers) {
    $neededBy = @(Get-Prop $d.Spec 'neededBy' @())
    $needThis = ($neededBy.Count -eq 0) -or (@($neededBy | Where-Object { $targetNames -contains $_ }).Count -gt 0)
    if (-not $needThis) {
      Write-Info "驱动 $($d.Id) 只被 $($neededBy -join '/') 需要，本次跳过"
      continue
    }

    $title = [string](Get-Prop $d.Spec 'title' $d.Id)
    Write-Step "安装驱动 $($d.Id)（$title）"

    if (-not $d.Exists) {
      Write-Warn "载荷里缺少驱动目录：$($d.Dir)"
      continue
    }

    $targetRaw = [string](Get-Prop $d.Spec 'target' '')
    if ([string]::IsNullOrWhiteSpace($targetRaw)) {
      Write-Warn "驱动描述缺少 target 字段，跳过：payload\drivers\$($d.DirName).json"
      continue
    }
    $driverDst = Expand-TargetPath $targetRaw
    $exeName = [string](Get-Prop $d.Spec 'exe' '')
    $exePath = if ($exeName) { Join-Path $driverDst $exeName } else { $null }

    if ($DryRun) {
      Write-Info "[DryRun] robocopy $($d.Dir) -> $driverDst"
      if ($exePath -and -not $NoDriverAutostart) { Write-Info "[DryRun] 登记登录自启动并拉起守护进程" }
      continue
    }

    Invoke-Robocopy $d.Dir $driverDst
    Write-Ok "驱动已拷贝到 $driverDst"
    $installedDrivers += $d

    if ($exePath -and (Test-Path -LiteralPath $exePath)) {
      $versionArgs = @(Get-Prop $d.Spec 'versionArgs' @())
      if ($versionArgs.Count -gt 0) {
        $versionText = (& $exePath @versionArgs 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0) { Write-Ok "驱动可执行：$versionText" } else { Write-Warn "驱动版本自检失败：$versionText" }
      }

      $enableArgs = @(Get-Prop $d.Spec 'autostartEnableArgs' @())
      $kickArgs = @(Get-Prop $d.Spec 'autostartKickArgs' @())
      if ($NoDriverAutostart -or $enableArgs.Count -eq 0) {
        Write-Warn "按参数跳过登录自启动登记，使用前请手动启动：`"$exePath`""
      } else {
        & $exePath @enableArgs | Out-Null
        if ($LASTEXITCODE -eq 0) {
          if ($kickArgs.Count -gt 0) { & $exePath @kickArgs | Out-Null }
          Write-Ok "已登记当前用户登录自启动并立即启动守护进程"
        } else {
          Write-Warn "自启动登记返回 $LASTEXITCODE，可能被策略阻止；可手动执行 `"$exePath`""
        }
      }
    }
  }
}

# ---------------------------------------------------------------- 收尾

Write-Title '安装完成'
if ($DryRun) {
  Write-Host '  （DryRun，未写入任何文件）' -ForegroundColor Yellow
} else {
  foreach ($item in $targets) {
    Write-Host ("  插件  {0} {1}" -f $item.Name, $installedVersions[$item.Name]) -ForegroundColor Green
  }
  foreach ($d in $installedDrivers) {
    Write-Host ("  驱动  {0} -> {1}" -f $d.Id, (Expand-TargetPath ([string](Get-Prop $d.Spec 'target' '')))) -ForegroundColor Green
  }
}

# 每个插件可以在 payload\notes\<包名>.txt 里写自己的额外要求，安装时一并提示
$noteFiles = @()
foreach ($item in $targets) {
  $notePath = Join-Path $notesRoot ($item.Name + '.txt')
  if (Test-Path -LiteralPath $notePath) { $noteFiles += $notePath }
}

Write-Host ''
Write-Host '  接下来必须做的事：' -ForegroundColor White
Write-Host '  1) 完全退出 DeepSeek Harness（含托盘图标），再重新启动；'
Write-Host ("  2) 打开 设置 -> 插件，确认 {0} 已出现且处于启用状态；" -f ($targetNames -join ' / '))
Write-Host '  3) 运行 .\verify.ps1 可做一次安装后自检。'
Write-Host ''

if ($noteFiles.Count -gt 0) {
  foreach ($f in $noteFiles) {
    Write-Host ("  插件 {0} 的额外要求：" -f [System.IO.Path]::GetFileNameWithoutExtension($f)) -ForegroundColor Gray
    foreach ($line in Get-Content -LiteralPath $f -Encoding UTF8) {
      if ($line.Trim() -ne '') { Write-Host ("   " + $line) -ForegroundColor Gray }
    }
    Write-Host ''
  }
}

if ($script:Warnings.Count -gt 0) {
  Write-Host '  本次安装的提醒：' -ForegroundColor Yellow
  foreach ($w in $script:Warnings) { Write-Host ("   - " + $w) -ForegroundColor Yellow }
  Write-Host ''
}
