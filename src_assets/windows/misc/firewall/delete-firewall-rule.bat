@echo off
setlocal
set "SCRIPT=%~dp0delete-firewall-rule.ps1"
set "POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%SCRIPT%" (
    echo ERROR: Missing required script: "%SCRIPT%"
    exit /b 1
)
if not exist "%POWERSHELL%" (
    echo ERROR: Windows PowerShell was not found: "%POWERSHELL%"
    exit /b 1
)
"%POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b %ERRORLEVEL%
