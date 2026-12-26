@echo off
setlocal
set "SCRIPT=%~dp0update-path.ps1"
if not exist "%SCRIPT%" (
    echo ERROR: Missing PATH script: "%SCRIPT%"
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Action "%~1"
exit /b %ERRORLEVEL%
