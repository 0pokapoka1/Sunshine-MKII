@echo off
setlocal
set "SCRIPT=%~dp0autostart-service.ps1"
if not exist "%SCRIPT%" (
    echo ERROR: Missing autostart script: "%SCRIPT%"
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b %ERRORLEVEL%
