@echo off
setlocal

set "SCRIPT_PATH=%~dp0migrate-config.ps1"
if not exist "%SCRIPT_PATH%" (
    echo ERROR: Required configuration migration script is missing: "%SCRIPT_PATH%"
    exit /b 1
)

if /I "%~1"=="finalize" (
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -Finalize
) else (
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%"
)

exit /b %ERRORLEVEL%
