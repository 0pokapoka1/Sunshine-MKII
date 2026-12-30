@echo off
setlocal DisableDelayedExpansion
set "PATH=%SystemRoot%\System32;%SystemRoot%;%SystemRoot%\System32\Wbem;%SystemRoot%\System32\WindowsPowerShell\v1.0"
set "NO_RESTART=0"
if /I "%~1"=="/NoRestart" set "NO_RESTART=1"
set "PATHEXT=.COM;.EXE;.BAT;.CMD;.VBS;.VBE;.JS;.JSE;.WSF;.WSH;.MSC"
chcp 65001 >nul

rem ============================================================================
rem  Zako Virtual Mouse Driver - Uninstallation Script
rem ============================================================================

rem Get sunshine root directory
for %%I in ("%~dp0..\..") do set "ROOT_DIR=%%~fI"

rem The runtime payload lives outside the CPack-managed installation tree.
rem This preserves the signed driver files and nefcon when the user keeps the driver.
set "PAYLOAD_ROOT=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse"
set "PERSISTENT_STAGING_DIR=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse.staging"
set "PERSISTENT_BACKUP_DIR=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse.backup"
set "DIST_DIR=%PAYLOAD_ROOT%\payload"
set "STAGING_DIR=%PAYLOAD_ROOT%\payload.staging"
set "BACKUP_DIR=%PAYLOAD_ROOT%\payload.backup"
set "NEFCON=%PAYLOAD_ROOT%\nefconw.exe"

rem Support payloads created by older/source-tree builds.
if not exist "%DIST_DIR%\ZakoVirtualMouse.inf" set "DIST_DIR=%ROOT_DIR%\tools\vmouse"
if not exist "%NEFCON%" set "NEFCON=%ROOT_DIR%\tools\nefconw.exe"
if not exist "%NEFCON%" set "NEFCON=%ROOT_DIR%\tools\vdd\nefconw.exe"

rem Enable delayed expansion only after resolving paths, so literal ! characters
rem in the Sunshine install directory are preserved during path discovery.
setlocal EnableDelayedExpansion

rem Stop both current and legacy Sunshine services before touching HID.
rem sc stop is non-blocking; each service must reach STOPPED before cleanup.
echo Stopping Sunshine services to release HID device handles...
set "SERVICE_WAS_RUNNING=0"
set "LEGACY_SERVICE_WAS_RUNNING=0"
call :stop_service_if_running SunshineService SERVICE_WAS_RUNNING
if errorlevel 1 (
    echo ERROR: SunshineService did not reach STOPPED state; refusing to remove the driver.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)
call :stop_service_if_running sunshinesvc LEGACY_SERVICE_WAS_RUNNING
if errorlevel 1 (
    echo ERROR: Legacy sunshinesvc did not reach STOPPED state; refusing to remove the driver.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)

if not exist "!NEFCON!" goto skip_nefcon_uninstall

echo Removing all Virtual Mouse devices via nefcon...
set "NEFCON_REMOVED=0"
set "NEFCON_ITERS=0"
set "NEFCON_MAX_ITERS=20"
set "NEFCON_REMOVE_LOG=!temp!\sunshine-vmouse-uninstall-nefcon-remove.log"
call :count_vmouse_devices REMAINING_BEFORE
if errorlevel 1 (
    echo ERROR: Could not enumerate existing Zako devices; refusing driver removal.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)
echo Found !REMAINING_BEFORE! existing Virtual Mouse device node^(s^).
:uninstall_remove_loop
if !REMAINING_BEFORE! LEQ 0 goto after_remove_loop
if !NEFCON_ITERS! GEQ !NEFCON_MAX_ITERS! (
    echo WARN: Reached max remove iterations !NEFCON_MAX_ITERS!; stopping nefcon cleanup.
    goto after_remove_loop
)
set /a NEFCON_ITERS+=1
"!NEFCON!" --remove-device-node --hardware-id Root\ZakoVirtualMouse --class-guid 745a17a0-74d3-11d0-b6fe-00a0c90f57da > "!NEFCON_REMOVE_LOG!" 2>&1
set "NEFCON_REMOVE_RC=!ERRORLEVEL!"
for %%I in ("!NEFCON_REMOVE_LOG!") do if %%~zI GTR 0 type "!NEFCON_REMOVE_LOG!"
call :count_vmouse_devices REMAINING_AFTER
if errorlevel 1 (
    echo ERROR: Could not verify Zako device removal; retaining the driver package.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)
if !REMAINING_AFTER! LSS !REMAINING_BEFORE! (
    set /a REMOVED_NOW=REMAINING_BEFORE-REMAINING_AFTER
    set /a NEFCON_REMOVED+=REMOVED_NOW
    echo Removed !REMOVED_NOW! device node^(s^), !REMAINING_AFTER! remaining...
    set "REMAINING_BEFORE=!REMAINING_AFTER!"
    timeout /t 1 /nobreak >nul
    goto uninstall_remove_loop
)
if !NEFCON_REMOVE_RC! GEQ 1 (
    echo WARN: nefcon returned !NEFCON_REMOVE_RC! with !REMAINING_AFTER! device node^(s^) still present; falling back to pnputil cleanup.
) else (
    echo WARN: nefcon did not reduce the remaining device count; falling back to pnputil cleanup.
)
set "REMAINING_BEFORE=!REMAINING_AFTER!"
:after_remove_loop
if exist "!NEFCON_REMOVE_LOG!" del /f /q "!NEFCON_REMOVE_LOG!" >nul 2>&1
echo Removed !NEFCON_REMOVED! device node(s) via nefcon.

echo Uninstalling Virtual Mouse driver...
"!NEFCON!" --uninstall-driver --inf-path "!DIST_DIR!\ZakoVirtualMouse.inf"
:skip_nefcon_uninstall

rem Fallback: use pnputil to remove any remaining device instances
rem This catches ghost devices that nefcon may fail to handle
echo Checking for remaining Virtual Mouse devices...
set "PNPUTIL_REMOVED=0"
for /f "tokens=*" %%d in ('powershell -NoProfile -Command ^
    "Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data -contains 'Root\ZakoVirtualMouse') } | ForEach-Object { $_.InstanceId }"') do (
    echo Removing remaining device: %%d
    pnputil /remove-device "%%d" >nul 2>&1
    set /a PNPUTIL_REMOVED+=1
)
call :count_vmouse_devices REMAINING_AFTER_PNPUTIL
if errorlevel 1 (
    echo ERROR: Could not verify remaining Zako devices; retaining the driver package and payload.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)
if !PNPUTIL_REMOVED! GTR 0 (
    echo Removed !PNPUTIL_REMOVED! remaining device^(s^) via pnputil.
) else (
    echo No remaining devices found.
)
set "UNINSTALL_RESULT=0"
if !REMAINING_AFTER_PNPUTIL! GTR 0 (
    echo ERROR: !REMAINING_AFTER_PNPUTIL! device node^(s^) still remain after pnputil cleanup.
    echo Keeping the driver package and payload so cleanup can be retried safely.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)

rem Clean up driver package from DriverStore (locale-independent)
powershell -NoProfile -Command "$ErrorActionPreference = 'Stop'; $failed = $false; $packages = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); foreach ($package in $packages) { Write-Host ('Removing driver package: ' + $package.Name); & pnputil.exe /delete-driver $package.Name /force; $rc = $LASTEXITCODE; if ($rc -ne 0) { Write-Error ('pnputil failed for ' + $package.Name + ' with exit code ' + $rc); $failed = $true; break } }; $remaining = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); if ($remaining.Count -gt 0) { Write-Error ('DriverStore still contains ' + $remaining.Count + ' Zako package(s).'); $failed = $true }; if ($failed) { exit 1 }"
if errorlevel 1 (
    echo ERROR: Zako driver package cleanup could not be verified.
    echo Keeping the driver payload so cleanup can be retried safely.
    set "UNINSTALL_RESULT=1"
    goto :restart_service
)

rem Keep the machine-wide signing certificate in place. It may already have been
rem trusted before this installation or be shared by other Zako driver packages.
rem Removing it here could break another installed driver signed by the same cert.
echo Retaining the Zako test-signing certificate in LocalMachine trust stores.

rem Remove payload, any interrupted staging directory, and preserved backup
rem only after device and DriverStore cleanup have been verified.
for %%D in ("!DIST_DIR!" "!STAGING_DIR!" "!BACKUP_DIR!" "!PERSISTENT_STAGING_DIR!" "!PERSISTENT_BACKUP_DIR!") do (
    if exist "%%~D" (
        rmdir /S /Q "%%~D"
        if exist "%%~D" (
            echo ERROR: Could not remove Virtual Mouse files: %%~D
            echo        Driver cleanup succeeded, but file cleanup needs attention.
            set "UNINSTALL_RESULT=2"
        )
    )
)
if "!UNINSTALL_RESULT!"=="0" if exist "!PAYLOAD_ROOT!" (
    rmdir /S /Q "!PAYLOAD_ROOT!"
    if exist "!PAYLOAD_ROOT!" (
        echo ERROR: Could not remove persistent Zako payload directory: !PAYLOAD_ROOT!
        set "UNINSTALL_RESULT=2"
    )
)

if "!UNINSTALL_RESULT!"=="0" (
    echo Virtual Mouse driver and retained payload files uninstalled.
) else (
    echo Virtual Mouse driver removed, but one or more payload folders remain.
)

:restart_service
rem Restart Sunshine service if it was running before and still exists.
rem The full Sunshine uninstaller passes /NoRestart because it removes the
rem service immediately after this script. Standalone use restarts a service
rem that was running before the driver reset.
if "!NO_RESTART!"=="0" if "!SERVICE_WAS_RUNNING!"=="1" (
    echo Restarting SunshineService...
    call :start_service_if_running SunshineService
    if errorlevel 1 set "UNINSTALL_RESULT=3"
)
if "!NO_RESTART!"=="0" if "!LEGACY_SERVICE_WAS_RUNNING!"=="1" (
    echo Restarting legacy sunshinesvc...
    call :start_service_if_running sunshinesvc
    if errorlevel 1 set "UNINSTALL_RESULT=3"
)

exit /b !UNINSTALL_RESULT!

:count_vmouse_devices
setlocal
set "COUNT="
set "COUNT_FILE=!temp!\sunshine-vmouse-count-%RANDOM%-%RANDOM%.tmp"
powershell -NoProfile -Command "try { $ErrorActionPreference = 'Stop'; $devices = @(Get-PnpDevice -ErrorAction Stop | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction Stop).Data -contains 'Root\ZakoVirtualMouse') }); [Console]::WriteLine($devices.Count); exit 0 } catch { exit 1 }" > "!COUNT_FILE!"
if errorlevel 1 (
    if exist "!COUNT_FILE!" del /f /q "!COUNT_FILE!" >nul 2>&1
    endlocal
    exit /b 1
)
set /p COUNT=<"!COUNT_FILE!"
del /f /q "!COUNT_FILE!" >nul 2>&1
if not defined COUNT (
    endlocal
    exit /b 1
)
for /f "delims=0123456789" %%A in ("%COUNT%") do (
    endlocal
    exit /b 1
)
endlocal & set "%~1=%COUNT%"
exit /b 0

:stop_service_if_running
rem %~1 is the service name; %~2 receives whether it was running.
sc query "%~1" >nul 2>&1
if errorlevel 1 (
    set "SERVICE_QUERY_ERROR=!ERRORLEVEL!"
    if "!SERVICE_QUERY_ERROR!"=="1060" exit /b 0
    echo ERROR: Could not query service %~1 ^(sc.exe exit code !SERVICE_QUERY_ERROR!^).
    exit /b 1
)
sc query "%~1" | find /I "STOPPED" >nul 2>&1
if errorlevel 1 (
    set "%~2=1"
    sc stop "%~1" >nul 2>&1
)
call :wait_for_sunshine_service_stop "%~1"
exit /b %ERRORLEVEL%

:start_service_if_running
rem A missing service is acceptable; query errors other than 1060 are not.
sc query "%~1" >nul 2>&1
if errorlevel 1 (
    set "SERVICE_QUERY_ERROR=!ERRORLEVEL!"
    if "!SERVICE_QUERY_ERROR!"=="1060" exit /b 0
    echo ERROR: Could not query service %~1 before restart ^(sc.exe exit code !SERVICE_QUERY_ERROR!^).
    exit /b 1
)
sc query "%~1" | find /I "RUNNING" >nul 2>&1
if not errorlevel 1 exit /b 0
sc start "%~1" >nul 2>&1
for /L %%I in (1,1,30) do (
    sc query "%~1" | find /I "RUNNING" >nul 2>&1
    if not errorlevel 1 exit /b 0
    timeout /t 1 /nobreak >nul 2>&1
)
sc query "%~1" | find /I "RUNNING" >nul 2>&1
if errorlevel 1 exit /b 1
exit /b 0

:wait_for_sunshine_service_stop
rem sc stop is asynchronous; do not touch HID until SCM confirms STOPPED.
for /L %%I in (1,1,30) do (
    sc query "%~1" | find /I "STOPPED" >nul 2>&1
    if not errorlevel 1 exit /b 0
    timeout /t 1 /nobreak >nul 2>&1
)
sc query "%~1" | find /I "STOPPED" >nul 2>&1
if errorlevel 1 exit /b 1
exit /b 0
