@echo off
setlocal
set "SCRIPT=%~dp0migrate-config.ps1"
if not exist "%SCRIPT%" (
    echo ERROR: Missing migration script: "%SCRIPT%"
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b %ERRORLEVEL%
