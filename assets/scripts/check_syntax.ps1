# 语法自检：解析本包的 PowerShell 脚本，不执行。退出码 = 出错文件数。
$root = Split-Path -Parent $PSScriptRoot
$files = @(
  (Join-Path $root 'install.ps1'),
  (Join-Path $root 'uninstall.ps1'),
  (Join-Path $root 'verify.ps1'),
  (Join-Path $PSScriptRoot 'check_syntax.ps1')
)

$fail = 0
foreach ($f in $files) {
  $tokens = $null
  $errs = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$errs)
  if ($null -ne $errs -and $errs.Count -gt 0) {
    $fail++
    Write-Output "SYNTAX_ERROR $(Split-Path -Leaf $f)"
    foreach ($e in $errs) { Write-Output ("  line " + $e.Extent.StartLineNumber + ": " + $e.Message) }
  } else {
    Write-Output "SYNTAX_OK $(Split-Path -Leaf $f)"
  }
}
exit $fail
