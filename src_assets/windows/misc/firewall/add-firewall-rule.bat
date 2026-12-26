@echo off
setlocal
set "SCRIPT=%~dp0add-firewall-rule.ps1"
if not exist "%SCRIPT%" (
    echo ERROR: Missing firewall setup script: "%SCRIPT%"
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b %ERRORLEVEL%
