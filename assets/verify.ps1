<#
.SYNOPSIS
  安装后自检：确认离线插件已正确落到 profile 里、依赖能解析、驱动能跑。

.DESCRIPTION
  只读检查，不修改任何文件。任一项失败时退出码为 1。

  检查哪些插件由 payload\plugins 决定，与 install.ps1 保持同一口径。

.PARAMETER DshHome
  DSH 主目录，默认取环境变量 DSH_HOME，没有则为 %USERPROFILE%\.dsh。

.PARAMETER Profile
  目标 profile，默认 desktop。

.EXAMPLE
  .\verify.ps1
#>
[CmdletBinding()]
param(
  [string]$DshHome = $(if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }),
  [string]$Profile = 'desktop'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# StrictMode 下访问不存在的属性会抛异常，统一用这个判断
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

function Get-PropNames($obj, [string]$name) {
  if (-not (Test-Prop $obj $name)) { return @() }
  $value = $obj.$name
  if ($null -eq $value) { return @() }
  return @($value.PSObject.Properties.Name)
}

$script:Pass = 0
$script:Fail = 0
$script:Skip = 0

function Write-Title([string]$text) {
  Write-Host ''
  Write-Host ('=' * 68) -ForegroundColor DarkCyan
  Write-Host " $text" -ForegroundColor Cyan
  Write-Host ('=' * 68) -ForegroundColor DarkCyan
}
function Check-Ok([string]$what, [string]$detail = '') {
  $script:Pass++
  if ($detail) { Write-Host ("  [PASS] {0}  {1}" -f $what, $detail) -ForegroundColor Green }
  else { Write-Host ("  [PASS] " + $what) -ForegroundColor Green }
}
function Check-Fail([string]$what, [string]$detail = '') {
  $script:Fail++
  if ($detail) { Write-Host ("  [FAIL] {0}  {1}" -f $what, $detail) -ForegroundColor Red }
  else { Write-Host ("  [FAIL] " + $what) -ForegroundColor Red }
}
function Check-Skip([string]$what, [string]$detail = '') {
  $script:Skip++
  Write-Host ("  [SKIP] {0}  {1}" -f $what, $detail) -ForegroundColor Yellow
}

function Find-Node([string]$dshHome) {
  $candidates = @(
    (Join-Path $dshHome 'dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe'),
    (Join-Path $dshHome 'dsh-runtimes\dsh-primary-runtime\dependencies\node\node.exe')
  )
  foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
  $cmd = Get-Command node -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}

function Read-JsonFile([string]$path) {
  return (Get-Content -Raw -Encoding UTF8 $path) | ConvertFrom-Json
}

# 客户端渲染端的包（@deepseek-ai/dsh-client-*）打在 app.asar 内置的 dsh 运行时里，
# 不在 profiles\node_modules。插件声明的 client 注入项少一个，右侧栏 UI 就不出现，
# 而插件本身加载不报错——这是最隐蔽的失败，必须单独查。
function Find-AppAsar {
  $cands = New-Object System.Collections.Generic.List[string]
  if ($env:LOCALAPPDATA) { [void]$cands.Add((Join-Path $env:LOCALAPPDATA 'Programs\DeepSeekHarness\resources\app.asar')) }
  foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
    if ($base) { [void]$cands.Add((Join-Path $base 'DeepSeekHarness\resources\app.asar')) }
  }
  # 注册表卸载项：DeepSeek Harness 装到非默认盘时只能靠这个找到
  $uninstallKeys = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  foreach ($k in $uninstallKeys) {
    try {
      foreach ($item in @(Get-ItemProperty $k -ErrorAction SilentlyContinue)) {
        if ([string]$item.DisplayName -notmatch 'DeepSeek') { continue }
        $loc = [string]$item.InstallLocation
        if (-not $loc -and $item.DisplayIcon) {
          $exe = ([string]$item.DisplayIcon) -replace '^"([^"]+)".*$', '$1' -replace ',\d+$', ''
          if ($exe) { $loc = Split-Path $exe -Parent }
        }
        if ($loc -and (Test-Path -LiteralPath $loc)) {
          [void]$cands.Add((Join-Path $loc 'resources\app.asar'))
        }
      }
    } catch { }
  }
  # 正在运行的客户端：<安装目录>\DeepSeekHarness.exe → ..\resources\app.asar
  try {
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
      if ($p.ProcessName -notlike '*DeepSeek*') { continue }
      $exe = $null
      try { $exe = $p.Path } catch { }
      if (-not $exe) { continue }
      [void]$cands.Add((Join-Path (Split-Path (Split-Path $exe -Parent) -Parent) 'resources\app.asar'))
    }
  } catch { }
  foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
  return $null
}

# asar 索引是 16 字节头之后的 JSON（嵌套结构），只读索引做片段匹配，不解压包体。
# 包目录在 JSON 里长这样："dsh-client-ui-sidebar-right":{"files":{
function Test-AsarHasPackage([string]$asar, [string]$packageName) {
  $leaf = ($packageName -split '/')[-1]
  $needle = '"' + $leaf + '":{"files":'
  $fs = [System.IO.File]::OpenRead($asar)
  try {
    $fs.Position = 12
    $lenBuf = New-Object byte[] 4
    if ($fs.Read($lenBuf, 0, 4) -ne 4) { return $false }
    $jsonLen = [int][BitConverter]::ToUInt32($lenBuf, 0)
    if ($jsonLen -le 0 -or $jsonLen -gt 67108864) { return $false }
    $fs.Position = 16
    $buf = New-Object byte[] $jsonLen
    $total = 0
    while ($total -lt $jsonLen) {
      $read = $fs.Read($buf, $total, $jsonLen - $total)
      if ($read -le 0) { break }
      $total += $read
    }
    $idx = [System.Text.Encoding]::UTF8.GetString($buf, 0, $total)
    return $idx.Contains($needle)
  } finally {
    $fs.Dispose()
  }
}

Write-Title 'DeepSeek Harness 离线插件自检'
Write-Host "  DSH_HOME : $DshHome"
Write-Host "  Profile  : $Profile"

$payloadRoot = Join-Path $PSScriptRoot 'payload'
$pluginRoot = Join-Path $payloadRoot 'plugins'
$driverRoot = Join-Path $payloadRoot 'drivers'

$profileDir = Join-Path (Join-Path $DshHome 'profiles') $Profile
$profileNodeModules = Join-Path $profileDir 'node_modules'
$manifestPath = Join-Path $profileDir 'package.json'
# 宿主共享包层：profiles\node_modules（服务端包镜像）
$sharedNodeModules = Join-Path (Split-Path (Split-Path $profileNodeModules -Parent) -Parent) 'node_modules'

# ---- 0. 载荷里有哪些插件
Write-Title '0. 载荷清单'
$plugins = @()
if (-not (Test-Path -LiteralPath $pluginRoot)) {
  Check-Fail '找不到 payload\plugins' '自检脚本必须和 payload 目录一起用'
} else {
  foreach ($dir in Get-ChildItem -LiteralPath $pluginRoot -Directory) {
    $pkgPath = Join-Path $dir.FullName 'package.json'
    if (-not (Test-Path -LiteralPath $pkgPath)) { continue }
    $pkg = Read-JsonFile $pkgPath
    $name = [string](Get-Prop $pkg 'name' $dir.Name)
    $plugins += $name
  }
  if ($plugins.Count -gt 0) { Check-Ok 'payload 可读出插件清单' ($plugins -join ', ') }
  else { Check-Fail 'payload\plugins 下没有插件' $pluginRoot }
}

# ---- 1. profile 清单
Write-Title '1. Profile 清单登记'
$manifest = $null
if (Test-Path -LiteralPath $manifestPath) {
  try {
    $manifest = Read-JsonFile $manifestPath
    Check-Ok 'profile package.json 可解析' $manifestPath
  } catch {
    Check-Fail 'profile package.json 解析失败' $_.Exception.Message
  }
} else {
  Check-Fail '找不到 profile package.json' $manifestPath
}

$nodeExe = Find-Node $DshHome

# ---- 2. 每个插件
$index = 2
foreach ($name in $plugins) {
  Write-Title ("{0}. 插件 {1}" -f $index, $name)
  $index++

  $dir = Join-Path $profileNodeModules $name
  $pkgPath = Join-Path $dir 'package.json'

  if (-not (Test-Path -LiteralPath $pkgPath)) {
    Check-Fail "$name 未安装" $dir
    continue
  }
  $pkg = Read-JsonFile $pkgPath
  Check-Ok "$name 已就位" ("v" + [string](Get-Prop $pkg 'version' '?'))

  $hasBundle = (Test-Prop $pkg 'dsh') -and (Test-Prop $pkg.dsh 'bundle') -and (Test-Prop $pkg.dsh.bundle 'patch')
  if ($hasBundle) { Check-Ok "$name 声明了 bundle patch" ([string]$pkg.dsh.bundle.patch) }
  else { Check-Fail "$name 缺少 dsh.bundle.patch 声明" }

  if (Test-Path -LiteralPath (Join-Path $dir 'cordis.patch.yml')) { Check-Ok "$name cordis.patch.yml 存在" }
  else { Check-Fail "$name 缺少 cordis.patch.yml" }

  if ($null -ne $manifest) {
    $depOk = (Test-Prop $manifest 'dependencies') -and ($manifest.dependencies.PSObject.Properties.Name -contains $name)
    $bundleOk = (Test-Prop $manifest 'dsh') -and (Test-Prop $manifest.dsh 'profile') -and (Test-Prop $manifest.dsh.profile 'bundles') -and (@($manifest.dsh.profile.bundles) -contains $name)
    if ($depOk) { Check-Ok 'profile dependencies 已登记' $name } else { Check-Fail 'profile dependencies 缺少登记' $name }
    if ($bundleOk) { Check-Ok 'profile bundles 已启用' $name } else { Check-Fail 'profile bundles 未包含（启动时不会加载）' $name }
  }

  # 依赖解析：用 dsh 运行时的 node 在插件目录下做 import.meta.resolve
  if ($null -eq $nodeExe) {
    Check-Skip '依赖解析测试' '未找到 node'
  } else {
    $deps = Get-PropNames $pkg 'dependencies'
    $peerNames = Get-PropNames $pkg 'peerDependencies'

    # node 的 import.meta.resolve 以当前工作目录为基准，必须切到插件目录再解析
    Push-Location -LiteralPath $dir
    try {
      foreach ($d in $deps) {
        $script = "try{import.meta.resolve('$d');console.log('OK')}catch(e){console.log('FAIL '+e.code)}"
        $out = (& $nodeExe --input-type=module -e $script 2>&1 | Out-String).Trim()
        if ($out -like 'OK*') { Check-Ok "依赖可解析 $d" }
        else { Check-Fail "依赖无法解析 $d" $out }
      }
      foreach ($d in $peerNames) {
        $script = "try{import.meta.resolve('$d');console.log('OK')}catch(e){console.log('FAIL '+e.code)}"
        $out = (& $nodeExe --input-type=module -e $script 2>&1 | Out-String).Trim()
        if ($out -like 'OK*') { Check-Ok "宿主 peer 可解析 $d" }
        else { Check-Fail "宿主 peer 无法解析 $d" ("$out（宿主版本可能过旧）") }
      }
    } finally {
      Pop-Location
    }
  }

  # client 端注入项：缺一个，右侧栏 UI 就不出现，而插件本身加载不报错（最隐蔽的失败）
  $inject = @()
  if ((Test-Prop $pkg 'dsh') -and (Test-Prop $pkg.dsh 'client') -and (Test-Prop $pkg.dsh.client 'inject')) {
    $inject = @($pkg.dsh.client.inject)
  }
  if ($inject.Count -gt 0) {
    $asar = $null
    foreach ($m in $inject) {
      if (Test-Path -LiteralPath (Join-Path $sharedNodeModules $m)) {
        Check-Ok "client 注入项可解析 $m"
        continue
      }
      if ($null -eq $asar) { $asar = Find-AppAsar }
      if ($null -eq $asar) {
        Check-Skip "client 注入项 $m" '没找到客户端 app.asar，无法判断（只影响界面，不影响核心功能）'
        continue
      }
      if (Test-AsarHasPackage $asar $m) {
        Check-Ok "client 注入项由客户端内置提供 $m"
      } else {
        Check-Fail "client 注入项缺失 $m" ('客户端里没有这个包，界面不会出现；需升级 DeepSeek Harness')
      }
    }
  }

  # 内置二进制：npm 有时只建了个空目录，package.json 看着正常，离线机上却缺文件
  $nmDir = Join-Path $dir 'node_modules'
  if (Test-Path -LiteralPath $nmDir) {
    $pkgDirs = @()
    foreach ($d in Get-ChildItem -LiteralPath $nmDir -Directory -ErrorAction SilentlyContinue) {
      if ($d.Name.StartsWith('.')) { continue }
      if ($d.Name.StartsWith('@')) {
        foreach ($s in Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue) { $pkgDirs += $s }
      } else {
        $pkgDirs += $d
      }
    }
    foreach ($pd in $pkgDirs) {
      $pj = Join-Path $pd.FullName 'package.json'
      if (-not (Test-Path -LiteralPath $pj)) { continue }
      $dp = Read-JsonFile $pj
      $mainField = [string](Get-Prop $dp 'main' '')
      if ($mainField -like '*.node') {
        $bin = Join-Path $pd.FullName $mainField
        if (Test-Path -LiteralPath $bin) {
          $mb = [math]::Round((Get-Item -LiteralPath $bin).Length / 1MB, 1)
          Check-Ok "原生绑定就位 $([string](Get-Prop $dp 'name' $pd.Name))" ("$mb MB")
        } else {
          Check-Fail "原生绑定缺失 $([string](Get-Prop $dp 'name' $pd.Name))" $mainField
        }
      }
    }
  }
  foreach ($e in @(Get-ChildItem -LiteralPath $dir -Recurse -Filter '*.exe' -File -Depth 4 -ErrorAction SilentlyContinue)) {
    $mb = [math]::Round($e.Length / 1MB, 1)
    Check-Ok "内置可执行文件就位 $($e.Name)" ("$mb MB（只在用到时才运行）")
  }
}

# ---- 3. 驱动
$specs = @()
if (Test-Path -LiteralPath $driverRoot) {
  foreach ($file in Get-ChildItem -LiteralPath $driverRoot -Filter '*.json' -File) {
    $spec = Read-JsonFile $file.FullName
    $specs += [pscustomobject]@{ Id = [string](Get-Prop $spec 'id' $file.BaseName); Spec = $spec }
  }
}
if ($specs.Count -eq 0) {
  Write-Title ("{0}. 驱动" -f $index)
  Check-Skip 'payload 里没有驱动描述' '不需要驱动的插件可忽略'
} else {
  foreach ($s in $specs) {
    Write-Title ("{0}. 驱动 {1}" -f $index, $s.Id)
    $index++

    $targetRaw = [string](Get-Prop $s.Spec 'target' '')
    if ([string]::IsNullOrWhiteSpace($targetRaw)) { Check-Fail '驱动描述缺少 target 字段'; continue }
    $driverDst = [Environment]::ExpandEnvironmentVariables($targetRaw)
    $exeName = [string](Get-Prop $s.Spec 'exe' '')
    if ([string]::IsNullOrWhiteSpace($exeName)) { Check-Fail '驱动描述缺少 exe 字段'; continue }
    $driverExe = Join-Path $driverDst $exeName

    $neededBy = @(Get-Prop $s.Spec 'neededBy' @())
    $whoText = if ($neededBy.Count -gt 0) { '只影响 ' + ($neededBy -join '/') } else { '' }

    if (-not (Test-Path -LiteralPath $driverExe)) {
      Check-Skip "$($s.Id) 未安装" $whoText
      continue
    }

    $versionArgs = @(Get-Prop $s.Spec 'versionArgs' @())
    $versionMatch = [string](Get-Prop $s.Spec 'versionMatch' '')
    if ($versionArgs.Count -gt 0) {
      $versionText = (& $driverExe @versionArgs 2>&1 | Out-String).Trim()
      if ($versionMatch -eq '' -or $versionText -match [regex]::Escape($versionMatch)) {
        Check-Ok '驱动可执行' $versionText
      } else {
        Check-Fail '驱动无法执行' $versionText
      }
    }

    $listToolsArgs = @(Get-Prop $s.Spec 'listToolsArgs' @())
    $required = @(Get-Prop $s.Spec 'requiredTools' @())
    if ($listToolsArgs.Count -gt 0 -and $required.Count -gt 0) {
      $tools = (& $driverExe @listToolsArgs 2>&1 | Out-String)
      $missing = @()
      foreach ($t in $required) { if ($tools -notmatch ("(?m)^\s*" + [regex]::Escape($t) + ":")) { $missing += $t } }
      if ($missing.Count -eq 0) { Check-Ok '所需工具全部存在' ($required -join ',') }
      else { Check-Fail '驱动缺少工具' ($missing -join ', ') }
    }

    $statusArgs = @(Get-Prop $s.Spec 'statusArgs' @())
    $notRunningMatch = [string](Get-Prop $s.Spec 'notRunningMatch' '')
    if ($statusArgs.Count -gt 0) {
      $status = (& $driverExe @statusArgs 2>&1 | Out-String).Trim()
      if ($notRunningMatch -ne '' -and $status -match $notRunningMatch) {
        Check-Skip '守护进程当前未运行' '插件调用前需要启动守护进程或登录自启动'
      } else {
        Check-Ok '守护进程状态' (($status -split "`n") | Select-Object -First 1)
      }
    }
  }
}

# ---- 汇总
Write-Title '自检结果'
Write-Host ("  通过 {0} 项，失败 {1} 项，跳过 {2} 项" -f $script:Pass, $script:Fail, $script:Skip) -ForegroundColor White
if ($script:Fail -gt 0) {
  Write-Host ''
  Write-Host '  存在失败项：请重新运行 install.ps1，或查看 README 的“常见问题”。' -ForegroundColor Red
  exit 1
}
Write-Host ''
Write-Host '  全部关键检查通过。若刚安装完，请完全退出并重启 DeepSeek Harness。' -ForegroundColor Green
Write-Host ''
