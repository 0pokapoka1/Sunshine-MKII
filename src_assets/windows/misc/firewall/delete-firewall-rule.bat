@echo off
setlocal

set "SCRIPT_PATH=%~dp0delete-firewall-rule.ps1"
if not exist "%SCRIPT_PATH%" (
    echo ERROR: Required firewall cleanup script is missing: "%SCRIPT_PATH%"
    exit /b 1
)

"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%"
exit /b %ERRORLEVEL%
