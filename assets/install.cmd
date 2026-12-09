@echo off
rem ============================================================
rem  DeepSeek Harness offline plugin installer - double click me
rem  Arguments are passed through to install.ps1, e.g.
rem    install.cmd -Plugin dsh-ag -SkipDrivers
rem ============================================================
setlocal
chcp 65001 >nul

set "PS=powershell"
where pwsh >nul 2>nul && set "PS=pwsh"

%PS% -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
set "CODE=%ERRORLEVEL%"

echo.
if not "%CODE%"=="0" (
  echo [FAILED] exit code %CODE%
) else (
  echo [DONE] Fully quit and restart DeepSeek Harness.
)

if /i not "%~1"=="/nopause" pause
exit /b %CODE%
