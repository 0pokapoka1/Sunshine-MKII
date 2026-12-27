@echo off
setlocal

set "SCRIPT_PATH=%~dp0update-path.ps1"
if not exist "%SCRIPT_PATH%" (
    echo ERROR: Required PATH updater is missing: "%SCRIPT_PATH%"
    exit /b 1
)
if "%~1"=="" (
    echo ERROR: PATH action must be add or remove.
    exit /b 2
)

"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -Action "%~1"
exit /b %ERRORLEVEL%
