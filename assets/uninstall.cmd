@echo off
rem ============================================================
rem  DeepSeek Harness offline plugin uninstaller
rem ============================================================
setlocal
chcp 65001 >nul

set "PS=powershell"
where pwsh >nul 2>nul && set "PS=pwsh"

%PS% -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall.ps1" %*
set "CODE=%ERRORLEVEL%"

echo.
echo [DONE] Fully quit and restart DeepSeek Harness.
if /i not "%~1"=="/nopause" pause
exit /b %CODE%
