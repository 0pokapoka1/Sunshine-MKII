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

rem Do not remove a system-wide Zako driver while Apollo is still installed;
rem it may share the same device node and DriverStore package.
sc query ApolloService >nul 2>&1
if not errorlevel 1 (
    echo Another Apollo host service is installed; retaining the shared Zako driver.
    exit /b 0
)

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

rem Stop Sunshine service to release HID device handle.
rem sc stop is non-blocking. Wait for SCM to confirm STOPPED before touching
rem the driver; abort safely if the service does not stop within the timeout.
echo Stopping Sunshine service...
set "SERVICE_WAS_RUNNING=0"
sc query SunshineService >nul 2>&1
if not errorlevel 1 (
    rem Service exists; stop it if it is not already stopped.
    sc query SunshineService | find /I "STOPPED" >nul 2>&1
    if errorlevel 1 (
        set "SERVICE_WAS_RUNNING=1"
        sc stop SunshineService >nul 2>&1
    )
    rem Do not force-kill a PID from an SCM snapshot: it could be reused.
    rem The bounded STOPPED-state wait below fails safely if sc stop cannot finish.
    call :wait_for_sunshine_service_stop
    if errorlevel 1 (
        echo ERROR: Sunshine service did not reach STOPPED state; refusing to remove the driver.
        set "UNINSTALL_RESULT=1"
        goto :restart_service
    )
    echo Sunshine service stopped and verified.
) else (
    echo Sunshine service not installed, OK.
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

rem Remove only the exact Zako signing certificate installed by this package.
rem This runs after all Zako device nodes and DriverStore packages are gone;
rem unrelated certificates are never selected by subject or display name.
set "VMOUSE_CERT=!DIST_DIR!\ZakoVirtualMouse.cer"
if exist "!VMOUSE_CERT!" (
    set "VMOUSE_CERT_PATH=!VMOUSE_CERT!"
    powershell -NoProfile -Command "$ErrorActionPreference = 'Stop'; try { $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($env:VMOUSE_CERT_PATH); foreach ($storeName in @('Root','TrustedPublisher')) { $storePath = 'Cert:\LocalMachine\' + $storeName; $matches = @(Get-ChildItem -LiteralPath $storePath -ErrorAction Stop | Where-Object { $_.Thumbprint -eq $cert.Thumbprint }); foreach ($match in $matches) { Remove-Item -LiteralPath ($storePath + '\' + $match.Thumbprint) -Force -ErrorAction Stop } }; exit 0 } catch { Write-Error $_; exit 1 }"
    if errorlevel 1 (
        echo ERROR: Could not remove the exact Zako signing certificate from LocalMachine trust stores.
        echo        Driver cleanup succeeded, but certificate cleanup needs attention.
        set "UNINSTALL_RESULT=2"
        goto :restart_service
    )
)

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
    sc query SunshineService >nul 2>&1
    if not errorlevel 1 (
        echo Restarting Sunshine service...
        sc start SunshineService >nul 2>&1
    )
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

:wait_for_sunshine_service_stop
rem sc stop is asynchronous; do not touch the HID device until SCM confirms STOPPED.
for /L %%I in (1,1,30) do (
    sc query SunshineService | find /I "STOPPED" >nul 2>&1
    if not errorlevel 1 exit /b 0
    timeout /t 1 /nobreak >nul 2>&1
)
sc query SunshineService | find /I "STOPPED" >nul 2>&1
if errorlevel 1 exit /b 1
exit /b 0

