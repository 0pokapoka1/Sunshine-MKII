@echo off
setlocal
set "SCRIPT=%~dp0uninstall-service.ps1"
if not exist "%SCRIPT%" (
    echo ERROR: Missing service uninstaller: "%SCRIPT%"
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b %ERRORLEVEL%
