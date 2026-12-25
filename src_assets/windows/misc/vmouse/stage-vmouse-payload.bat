@echo off
setlocal

rem Stage the signed Zako package outside CPack's managed install tree.
rem CPack removes every file in its install manifest after extra uninstall
rem commands, so the persistent copy must live under ProgramData.
if not defined ProgramData (
    echo ERROR: ProgramData is not defined.
    exit /b 1
)

for %%I in ("%~dp0..\..") do set "ROOT_DIR=%%~fI"
set "SOURCE_DIR=%ROOT_DIR%\scripts\vmouse\driver"
set "SOURCE_NEFCON=%ROOT_DIR%\tools\nefconw.exe"
set "SOURCE_ZAKO_LICENSE=%ROOT_DIR%\licenses\zako-virtual-mouse\LICENSE"
set "SOURCE_NEFCON_LICENSE=%ROOT_DIR%\licenses\nefcon\LICENSE"
set "SOURCE_NOTICE=%ROOT_DIR%\licenses\ZakoVirtualMouse.md"
set "DATA_ROOT=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse"
set "STAGING_DIR=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse.staging"
set "BACKUP_DIR=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse.backup"

for %%F in (ZakoVirtualMouse.inf ZakoVirtualMouse.cat ZakoVirtualMouse.cer ZakoVirtualMouse.dll) do (
    if not exist "%SOURCE_DIR%\%%F" (
        echo ERROR: Packaged Zako file is missing: %SOURCE_DIR%\%%F
        exit /b 1
    )
)
if not exist "%SOURCE_NEFCON%" (
    echo ERROR: Packaged nefconw.exe is missing: %SOURCE_NEFCON%
    exit /b 1
)
for %%F in ("%SOURCE_ZAKO_LICENSE%" "%SOURCE_NEFCON_LICENSE%" "%SOURCE_NOTICE%") do (
    if not exist "%%~F" (
        echo ERROR: Required third-party license or notice is missing: %%~F
        exit /b 1
    )
)

rem A sibling backup can be the only recoverable copy after an interrupted
rem directory swap. Never delete it automatically; require inspection first.
if exist "%BACKUP_DIR%" (
    echo ERROR: A previous Zako payload backup needs inspection:
    echo        %BACKUP_DIR%
    echo        Preserve or recover it before retrying payload staging.
    exit /b 1
)

if exist "%STAGING_DIR%" rmdir /S /Q "%STAGING_DIR%"
if exist "%STAGING_DIR%" (
    echo ERROR: Could not clear the previous staging directory.
    exit /b 1
)
rem Preserve the existing persistent tree first. In particular, the active
rem rollback payload and any interrupted-update backups must survive an Sunshine
rem upgrade; only the driver source, nefcon binary, and license files are replaced.
if exist "%DATA_ROOT%\" (
    robocopy "%DATA_ROOT%" "%STAGING_DIR%" /E /COPY:DAT /DCOPY:DAT /R:1 /W:1 >nul
    if errorlevel 8 (
        echo ERROR: Could not preserve the existing persistent Zako payload.
        goto stage_failed
    )
)

rem Replace only the source driver and bundled license directories so files
rem removed by a newer upstream release do not linger. Keep payload/backup trees.
for %%D in ("%STAGING_DIR%\driver" "%STAGING_DIR%\licenses\zako-virtual-mouse" "%STAGING_DIR%\licenses\nefcon") do (
    if exist "%%~D" rmdir /S /Q "%%~D"
    if exist "%%~D" goto stage_failed
)
if not exist "%STAGING_DIR%\driver\" mkdir "%STAGING_DIR%\driver"
if errorlevel 1 goto stage_failed
if not exist "%STAGING_DIR%\licenses\zako-virtual-mouse\" mkdir "%STAGING_DIR%\licenses\zako-virtual-mouse"
if errorlevel 1 goto stage_failed
if not exist "%STAGING_DIR%\licenses\nefcon\" mkdir "%STAGING_DIR%\licenses\nefcon"
if errorlevel 1 goto stage_failed

copy /Y "%SOURCE_DIR%\ZakoVirtualMouse.inf" "%STAGING_DIR%\driver\ZakoVirtualMouse.inf" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_DIR%\ZakoVirtualMouse.cat" "%STAGING_DIR%\driver\ZakoVirtualMouse.cat" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_DIR%\ZakoVirtualMouse.cer" "%STAGING_DIR%\driver\ZakoVirtualMouse.cer" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_DIR%\ZakoVirtualMouse.dll" "%STAGING_DIR%\driver\ZakoVirtualMouse.dll" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_NEFCON%" "%STAGING_DIR%\nefconw.exe" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_ZAKO_LICENSE%" "%STAGING_DIR%\licenses\zako-virtual-mouse\LICENSE" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_NEFCON_LICENSE%" "%STAGING_DIR%\licenses\nefcon\LICENSE" >nul
if errorlevel 1 goto stage_failed
copy /Y "%SOURCE_NOTICE%" "%STAGING_DIR%\licenses\ZakoVirtualMouse.md" >nul
if errorlevel 1 goto stage_failed

for %%F in (ZakoVirtualMouse.inf ZakoVirtualMouse.cat ZakoVirtualMouse.cer ZakoVirtualMouse.dll) do (
    if not exist "%STAGING_DIR%\driver\%%F" goto stage_failed
)
if not exist "%STAGING_DIR%\nefconw.exe" goto stage_failed
if not exist "%STAGING_DIR%\licenses\zako-virtual-mouse\LICENSE" goto stage_failed
if not exist "%STAGING_DIR%\licenses\nefcon\LICENSE" goto stage_failed
if not exist "%STAGING_DIR%\licenses\ZakoVirtualMouse.md" goto stage_failed

if exist "%DATA_ROOT%" (
    move "%DATA_ROOT%" "%BACKUP_DIR%" >nul
    if errorlevel 1 goto stage_failed
)
move "%STAGING_DIR%" "%DATA_ROOT%" >nul
if errorlevel 1 (
    rem Remove any partial destination before restoring the previous payload.
    if exist "%DATA_ROOT%" rmdir /S /Q "%DATA_ROOT%"
    if exist "%DATA_ROOT%" (
        echo ERROR: New payload activation failed and the partial destination could not be removed.
        echo        Previous payload backup remains at: %BACKUP_DIR%
        goto stage_failed
    )
    if exist "%BACKUP_DIR%" (
        move "%BACKUP_DIR%" "%DATA_ROOT%" >nul
        if errorlevel 1 (
            echo ERROR: Could not restore the previous persistent Zako payload.
            echo        Recover it manually from: %BACKUP_DIR%
        )
    )
    goto stage_failed
)

if exist "%BACKUP_DIR%" rmdir /S /Q "%BACKUP_DIR%"
if exist "%BACKUP_DIR%" (
    echo ERROR: New Zako payload is active, but the previous backup could not be removed:
    echo        %BACKUP_DIR%
    echo        Inspect the backup before retrying Sunshine installation or upgrade.
    exit /b 1
)
echo Zako driver payload staged successfully in:
echo %DATA_ROOT%
exit /b 0

:stage_failed
if exist "%STAGING_DIR%" rmdir /S /Q "%STAGING_DIR%"
echo ERROR: Could not stage the Zako driver payload.
exit /b 1
