@echo off
setlocal DisableDelayedExpansion
set "PATH=%SystemRoot%\System32;%SystemRoot%;%SystemRoot%\System32\Wbem;%SystemRoot%\System32\WindowsPowerShell\v1.0"
set "PATHEXT=.COM;.EXE;.BAT;.CMD;.VBS;.VBE;.JS;.JSE;.WSF;.WSH;.MSC"
chcp 65001 >nul

rem ============================================================================
rem  Zako Virtual Mouse Driver - Installation Script
rem  UMDF 2.x HID Minidriver for hardware-level virtual mouse
rem ============================================================================

rem Runtime driver payload is kept outside CPack's managed install tree so
rem it survives an application uninstall when the user retains the driver.
set "PAYLOAD_ROOT=%ProgramData%\LizardByte\Sunshine\ZakoVirtualMouse"
set "DRIVER_DIR=%~dp0driver"
if not exist "%DRIVER_DIR%\ZakoVirtualMouse.inf" (
    rem Fall back to the persistent payload only for older/source-tree installations.
    set "DRIVER_DIR=%PAYLOAD_ROOT%\payload"
    if not exist "%DRIVER_DIR%\ZakoVirtualMouse.inf" set "DRIVER_DIR=%~dp0"
)

rem Get sunshine root directory
for %%I in ("%~dp0..\..") do set "ROOT_DIR=%%~fI"

set "DIST_DIR=%PAYLOAD_ROOT%\payload"
set "STAGING_DIR=%PAYLOAD_ROOT%\payload.staging"
set "BACKUP_DIR=%PAYLOAD_ROOT%\payload.backup"
set "HAD_OLD_PAYLOAD=0"
set "OLD_DEVICE_REMOVED=0"
set "ROLLBACK_PACKAGE_CLEAN=0"
if exist "%BACKUP_DIR%" (
    echo ERROR: A previous Virtual Mouse payload backup already exists:
    echo        %BACKUP_DIR%
    echo        Inspect or recover it before retrying; refusing to overwrite it.
    exit /b 57
)

rem Migrate payloads created by earlier Sunshine builds into persistent storage.
rem Do this before touching the active driver so rollback data remains available.
if not exist "%DIST_DIR%\ZakoVirtualMouse.inf" if exist "%ROOT_DIR%\tools\vmouse\ZakoVirtualMouse.inf" (
    if not exist "%PAYLOAD_ROOT%" mkdir "%PAYLOAD_ROOT%"
    move "%ROOT_DIR%\tools\vmouse" "%DIST_DIR%" >nul
    if errorlevel 1 (
        echo ERROR: Could not migrate the previous Zako payload into ProgramData.
        echo        Existing driver and payload were left unchanged.
        exit /b 54
    )
)
rem The legacy tools\vmouse migration above places the active payload in DIST_DIR.
rem Use that copy when no bundled scripts\vmouse\driver directory exists.
if not exist "%DRIVER_DIR%\ZakoVirtualMouse.inf" if exist "%DIST_DIR%\ZakoVirtualMouse.inf" set "DRIVER_DIR=%DIST_DIR%"
set "NEFCON=%ROOT_DIR%\tools\nefconw.exe"

rem Fall back to the persistent copy only for older installations.
if not exist "%NEFCON%" set "NEFCON=%PAYLOAD_ROOT%\nefconw.exe"
if not exist "%NEFCON%" set "NEFCON=%ROOT_DIR%\tools\vdd\nefconw.exe"
if not exist "%NEFCON%" (
    echo ERROR: nefconw.exe not found.
    echo        Expected at: %ROOT_DIR%\tools\nefconw.exe
    exit /b 1
)

rem Use the bundled nefcon executable for checks. Copy it to persistent storage
rem only after the Windows Test Signing prerequisite has been verified.

rem Enable delayed expansion only after resolving paths, so literal ! characters
rem in the Sunshine install directory are preserved during path discovery.
setlocal EnableDelayedExpansion

rem ----------------------------------------------------------------------------
rem  Zako Virtual Mouse v1.3.2 requires Windows 11 build 22000 or newer.
rem  Check this before stopping services or removing an existing driver.
rem ----------------------------------------------------------------------------
set "WINDOWS_BUILD="
for /f "tokens=3" %%B in ('reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentBuildNumber 2^>nul') do set "WINDOWS_BUILD=%%B"
if not defined WINDOWS_BUILD (
    echo ERROR: Unable to determine the Windows build; refusing driver installation.
    exit /b 51
)
if %WINDOWS_BUILD% LSS 22000 (
    echo ERROR: Zako Virtual Mouse v1.3.2 requires Windows 11 build 22000 or newer.
    echo        Detected Windows build: %WINDOWS_BUILD%.
    echo        Existing driver and device state were left unchanged.
    exit /b 50
)

rem Verify the complete signed driver payload before touching any
rem previously installed device or package.
for %%F in (ZakoVirtualMouse.inf ZakoVirtualMouse.cat ZakoVirtualMouse.cer ZakoVirtualMouse.dll) do (
    if not exist "!DRIVER_DIR!\%%F" (
        echo ERROR: Required driver payload file is missing: !DRIVER_DIR!\%%F
        exit /b 53
    )
)

rem ----------------------------------------------------------------------------
rem  Sanity check: refuse to install an unstamped INF (UmdfLibraryVersion still
rem  contains the literal "$UMDFVERSION$" placeholder). WUDF coinstaller will
rem  fail with error 87 (ERROR_INVALID_PARAMETER) at DIF_INSTALLDEVICE in that
rem  case, leaving an orphan ROOT\HIDCLASS node and a broken DriverStore entry.
rem ----------------------------------------------------------------------------
findstr /C:"$UMDFVERSION$" "!DRIVER_DIR!\ZakoVirtualMouse.inf" >nul 2>&1
if not errorlevel 1 (
    echo ERROR: Bundled ZakoVirtualMouse.inf is not stamped ^(UmdfLibraryVersion=$UMDFVERSION$^).
    echo        This package will fail to install with error 87.
    echo        Rebuild the driver via stampinf or replace with a stamped package.
    echo        Source: !DRIVER_DIR!\ZakoVirtualMouse.inf
    exit /b 87
)

rem ----------------------------------------------------------------------------
rem  Same driver already active: leave it alone. A reinstall removes the device
rem  node and re-enumerates the HID mouse for nothing. Same = exactly one
rem  Root\ZakoVirtualMouse device, status OK, and its DEVPKEY_Device_DriverVersion
rem  equal to the DriverVer of the bundled INF (installer-ms-inf-driverver-20261109,
rem  installer-ms-devpkey-driverversion-20261109). Exit 2 = same, skip.
rem ----------------------------------------------------------------------------
set "VMOUSE_BUNDLED_INF=!DRIVER_DIR!\ZakoVirtualMouse.inf"
set "VMOUSE_DIST_INF=!DIST_DIR!\ZakoVirtualMouse.inf"
set "VMOUSE_DIST_DIR=!DIST_DIR!"
set "VMOUSE_BUNDLED_DIR=!DRIVER_DIR!"
powershell -NoProfile -Command "try { foreach ($f in @('ZakoVirtualMouse.inf','ZakoVirtualMouse.cat','ZakoVirtualMouse.cer','ZakoVirtualMouse.dll')) { $old = Join-Path $env:VMOUSE_DIST_DIR $f; $new = Join-Path $env:VMOUSE_BUNDLED_DIR $f; if (-not (Test-Path -LiteralPath $old) -or -not (Test-Path -LiteralPath $new)) { exit 1 }; if ((Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $new -Algorithm SHA256).Hash) { exit 1 } }; $l = Select-String -LiteralPath $env:VMOUSE_BUNDLED_INF -Pattern '^\s*DriverVer\s*=' | Select-Object -First 1; if (-not $l) { exit 1 }; $want = [version](($l.Line -split ',')[-1].Trim()); $d = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data -contains 'Root\ZakoVirtualMouse') }); if ($d.Count -ne 1 -or $d[0].Status -ne 'OK') { exit 1 }; $have = (Get-PnpDeviceProperty -InstanceId $d[0].InstanceId -KeyName 'DEVPKEY_Device_DriverVersion' -ErrorAction Stop).Data; Write-Output ('Installed Virtual Mouse driver ' + $have + ', bundled ' + $want); if ([version]$have -eq $want) { exit 2 } else { exit 1 } } catch { exit 1 }"
if %ERRORLEVEL% EQU 2 (
    echo The bundled Virtual Mouse driver version is already active; skipping the reinstall.
    exit /b 0
)

rem Zako Virtual Mouse v1.3.2 ships with a test-signing certificate, not a
rem Microsoft production signature. Never change BCD or Secure Boot settings here.
set "TESTSIGNING_ENABLED=0"
for /f "tokens=1,2" %%A in ('bcdedit /enum {current} 2^>nul ^| findstr /i "testsigning"') do (
    if /I "%%B"=="Yes" set "TESTSIGNING_ENABLED=1"
)
if "!TESTSIGNING_ENABLED!" NEQ "1" (
    echo ERROR: The bundled Zako driver is test-signed and Windows Test Signing is not enabled.
    echo        Enable Test Signing manually and restart Windows before installing this driver.
    echo        If Secure Boot is enabled, Windows blocks this setting; disable Secure Boot in UEFI first.
    echo        BitLocker may need to be suspended before changing firmware boot settings.
    echo        This installer will not change BCD, Secure Boot, or boot security settings.
    exit /b 49
)

rem Preserve nefcon outside the application tree only when driver installation is permitted.
if not exist "!PAYLOAD_ROOT!\" mkdir "!PAYLOAD_ROOT!" >nul 2>&1
if not exist "!PAYLOAD_ROOT!\" (
    echo ERROR: Could not create the persistent Zako payload directory.
    exit /b 54
)
if /I not "!NEFCON!"=="!PAYLOAD_ROOT!\nefconw.exe" (
    copy /Y "!NEFCON!" "!PAYLOAD_ROOT!\nefconw.exe" >nul
    if errorlevel 1 (
        echo ERROR: Could not preserve nefconw.exe in persistent storage.
        exit /b 54
    )
)
set "NEFCON=!PAYLOAD_ROOT!\nefconw.exe"
if not exist "!NEFCON!" (
    echo ERROR: Persistent nefconw.exe could not be verified.
    exit /b 54
)

rem Skip expensive PnP and DriverStore cleanup on a clean installation.
set "VMOUSE_CLEANUP_REQUIRED=0"
if exist "!DIST_DIR!\ZakoVirtualMouse.inf" set "VMOUSE_CLEANUP_REQUIRED=1"
call :count_vmouse_devices EXISTING_VIRTUAL_MOUSE_DEVICES
if errorlevel 1 (
    echo ERROR: Could not reliably enumerate existing Zako devices; refusing installation.
    set "INSTALL_RESULT=55"
    goto :restart_service
)
if !EXISTING_VIRTUAL_MOUSE_DEVICES! GTR 0 set "VMOUSE_CLEANUP_REQUIRED=1"

rem A live Zako device must have its previous complete payload available so
rem a failed replacement can restore the exact prior INF and signed files.
if !EXISTING_VIRTUAL_MOUSE_DEVICES! GTR 0 (
    for %%F in (ZakoVirtualMouse.inf ZakoVirtualMouse.cat ZakoVirtualMouse.cer ZakoVirtualMouse.dll) do (
        if not exist "!DIST_DIR!\%%F" (
            echo ERROR: An existing Zako device is active, but its previous payload is incomplete.
            echo        Refusing replacement because a safe rollback cannot be guaranteed.
            echo        Missing: !DIST_DIR!\%%F
            exit /b 58
        )
    )
)

rem Stage and verify the complete new payload before replacing the active copy.
rem Keep a backup until driver installation and device verification succeed.
if exist "!STAGING_DIR!" rmdir /s /q "!STAGING_DIR!"
if exist "!STAGING_DIR!" (
    echo ERROR: Could not clear an incomplete staging directory:
    echo        !STAGING_DIR!
    echo        Refusing to reuse an uncertain staging folder.
    exit /b 54
)
mkdir "!STAGING_DIR!"
if errorlevel 1 (
    echo ERROR: Could not create driver staging directory: !STAGING_DIR!
    exit /b 54
)
copy /Y "!DRIVER_DIR!\*.*" "!STAGING_DIR!" >nul
if errorlevel 1 (
    echo ERROR: Could not copy the complete driver payload to staging.
    rmdir /s /q "!STAGING_DIR!" >nul 2>&1
    exit /b 54
)
for %%F in (ZakoVirtualMouse.inf ZakoVirtualMouse.cat ZakoVirtualMouse.cer ZakoVirtualMouse.dll) do (
    if not exist "!STAGING_DIR!\%%F" (
        echo ERROR: Staged driver payload is incomplete: !STAGING_DIR!\%%F
        rmdir /s /q "!STAGING_DIR!" >nul 2>&1
        exit /b 54
    )
)
if exist "!DIST_DIR!" (
    move "!DIST_DIR!" "!BACKUP_DIR!" >nul
    if errorlevel 1 (
        echo ERROR: Could not preserve the existing driver payload.
        rmdir /s /q "!STAGING_DIR!" >nul 2>&1
        exit /b 54
    )
    set "HAD_OLD_PAYLOAD=1"
)
move "!STAGING_DIR!" "!DIST_DIR!" >nul
if errorlevel 1 (
    echo ERROR: Could not activate the staged driver payload.
    if "!HAD_OLD_PAYLOAD!"=="1" move "!BACKUP_DIR!" "!DIST_DIR!" >nul
    rmdir /s /q "!STAGING_DIR!" >nul 2>&1
    exit /b 54
)

set "SERVICE_WAS_RUNNING=0"
set "LEGACY_SERVICE_WAS_RUNNING=0"
if "!VMOUSE_CLEANUP_REQUIRED!"=="1" goto :cleanup_existing_vmouse
echo No existing Virtual Mouse device or payload found; skipping legacy cleanup.
goto :after_existing_vmouse_cleanup

rem ============================================================================
rem  Stop both current and legacy Sunshine services before touching HID.
rem ============================================================================

:cleanup_existing_vmouse
echo Stopping Sunshine services to release HID device handles...
call :stop_service_if_running SunshineService SERVICE_WAS_RUNNING
if errorlevel 1 (
    echo ERROR: SunshineService did not reach STOPPED state; refusing to modify the driver.
    set "INSTALL_RESULT=60"
    goto :restart_service
)
call :stop_service_if_running sunshinesvc LEGACY_SERVICE_WAS_RUNNING
if errorlevel 1 (
    echo ERROR: Legacy sunshinesvc did not reach STOPPED state; refusing to modify the driver.
    set "INSTALL_RESULT=60"
    goto :restart_service
)

rem ============================================================================
rem  Cleanup existing installation
rem ============================================================================

echo Cleaning up existing Virtual Mouse driver...

rem Remove ALL existing device nodes. Drive the loop by the actual remaining
rem PnP device count rather than nefcon's exit code, because some nefcon builds
rem print a delete error yet still return success.
set "CLEANUP_COUNT=0"
set "CLEANUP_ITERS=0"
set "CLEANUP_MAX=20"
set "NEFCON_REMOVE_LOG=!temp!\sunshine-vmouse-install-nefcon-remove.log"
call :count_vmouse_devices REMAINING_BEFORE
if errorlevel 1 (
    echo ERROR: Could not enumerate existing Zako devices; refusing driver cleanup.
    set "INSTALL_RESULT=55"
    goto :restart_service
)
echo Found !REMAINING_BEFORE! existing Virtual Mouse device node^(s^).
if !REMAINING_BEFORE! GTR 0 (
    rem From this point, device-node removal may be partial. Until the old
    rem DriverStore package is touched, it remains safe to recreate the old node.
    set "OLD_DEVICE_REMOVED=1"
    set "ROLLBACK_PACKAGE_CLEAN=1"
)
:remove_loop
if !REMAINING_BEFORE! LEQ 0 goto after_remove_loop
if !CLEANUP_ITERS! GEQ !CLEANUP_MAX! (
    echo WARN: Reached max remove iterations !CLEANUP_MAX!; stopping nefcon cleanup.
    goto after_remove_loop
)
set /a CLEANUP_ITERS+=1
"!NEFCON!" --remove-device-node --hardware-id Root\ZakoVirtualMouse --class-guid 745a17a0-74d3-11d0-b6fe-00a0c90f57da > "!NEFCON_REMOVE_LOG!" 2>&1
set "NEFCON_REMOVE_RC=!ERRORLEVEL!"
for %%I in ("!NEFCON_REMOVE_LOG!") do if %%~zI GTR 0 type "!NEFCON_REMOVE_LOG!"
call :count_vmouse_devices REMAINING_AFTER
if errorlevel 1 (
    echo ERROR: Could not verify Zako device removal; refusing DriverStore cleanup.
    set "INSTALL_RESULT=55"
    goto :restart_service
)
if !REMAINING_AFTER! LSS !REMAINING_BEFORE! (
    set /a REMOVED_NOW=REMAINING_BEFORE-REMAINING_AFTER
    set /a CLEANUP_COUNT+=REMOVED_NOW
    echo Removed !REMOVED_NOW! device node^(s^), !REMAINING_AFTER! remaining...
    set "REMAINING_BEFORE=!REMAINING_AFTER!"
    goto remove_loop
)
if !NEFCON_REMOVE_RC! GEQ 1 (
    echo WARN: nefcon returned !NEFCON_REMOVE_RC! with !REMAINING_AFTER! device node^(s^) still present; falling back to pnputil cleanup.
) else (
    echo WARN: nefcon did not reduce the remaining device count; falling back to pnputil cleanup.
)
set "REMAINING_BEFORE=!REMAINING_AFTER!"
:after_remove_loop
if exist "!NEFCON_REMOVE_LOG!" del /f /q "!NEFCON_REMOVE_LOG!" >nul 2>&1
echo Removed !CLEANUP_COUNT! device node(s) via nefcon.

rem Fallback: use pnputil to remove any remaining device instances
for /f "tokens=*" %%d in ('powershell -NoProfile -Command ^
    "Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data -contains 'Root\ZakoVirtualMouse') } | ForEach-Object { $_.InstanceId }"') do (
    echo Removing remaining device: %%d
    pnputil /remove-device "%%d" >nul 2>&1
)
call :wait_for_vmouse_removal 20
call :count_vmouse_devices REMAINING_AFTER_PNPUTIL
if errorlevel 1 (
    echo ERROR: Could not verify remaining Zako devices; refusing DriverStore cleanup.
    set "INSTALL_RESULT=55"
    goto :restart_service
)
if !REMAINING_AFTER_PNPUTIL! GTR 0 (
    echo ERROR: !REMAINING_AFTER_PNPUTIL! device node^(s^) remain; refusing to remove the existing driver package.
    set "INSTALL_RESULT=55"
    goto :restart_service
) else (
    echo All existing device nodes removed.
    if !EXISTING_VIRTUAL_MOUSE_DEVICES! GTR 0 set "OLD_DEVICE_REMOVED=1"
)

rem Uninstall previous driver. From here onward the old DriverStore
rem package may be partially removed, so rollback must wait for verified cleanup.
set "ROLLBACK_PACKAGE_CLEAN=0"
"!NEFCON!" --uninstall-driver --inf-path "!DIST_DIR!\ZakoVirtualMouse.inf"
if not errorlevel 1 (
    echo Successfully uninstalled previous driver
) else (
    echo No previous driver found, OK.
)

rem Clean up stale driver packages from DriverStore (locale-independent).
rem Do not continue with a new installation if any old package cannot be removed.
powershell -NoProfile -Command "$ErrorActionPreference = 'Stop'; $packages = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); foreach ($package in $packages) { Write-Host ('Removing stale driver package: ' + $package.Name); & pnputil /delete-driver $package.Name /force | Out-Null; if ($LASTEXITCODE -ne 0) { Write-Error ('pnputil failed to remove ' + $package.Name); exit $LASTEXITCODE } }; $remaining = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); if ($remaining.Count -gt 0) { Write-Error ('DriverStore still contains ' + $remaining.Count + ' stale Zako package(s).'); exit 1 }"
if errorlevel 1 (
    echo ERROR: Stale Zako driver packages could not be removed and verified.
    echo        Checking whether the previous package is still safe to restore...
    if "!OLD_DEVICE_REMOVED!"=="1" (
        set "VMOUSE_PREVIOUS_INF=!BACKUP_DIR!\ZakoVirtualMouse.inf"
        powershell -NoProfile -Command "try { $ErrorActionPreference = 'Stop'; $oldInf = $env:VMOUSE_PREVIOUS_INF; if (-not (Test-Path -LiteralPath $oldInf)) { exit 1 }; $oldHash = (Get-FileHash -LiteralPath $oldInf -Algorithm SHA256).Hash; $line = Select-String -LiteralPath $oldInf -Pattern '^\s*DriverVer\s*=' | Select-Object -First 1; if (-not $line) { exit 1 }; $want = [version](($line.Line -split ',')[-1].Trim()); $packages = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); foreach ($package in $packages) { $candidate = Select-String -LiteralPath $package.FullName -Pattern '^\s*DriverVer\s*=' | Select-Object -First 1; if (-not $candidate) { exit 1 }; $have = [version](($candidate.Line -split ',')[-1].Trim()); if ($have -ne $want -or (Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256).Hash -ne $oldHash) { exit 1 } }; exit 0 } catch { exit 1 }"
        if errorlevel 1 (
            echo ERROR: Remaining DriverStore packages do not match the previous payload; automatic driver rollback is unsafe.
        ) else (
            echo Previous DriverStore package state verified safe for rollback.
            set "ROLLBACK_PACKAGE_CLEAN=1"
        )
    )
    set "INSTALL_RESULT=56"
    goto :restart_service
) else (
    set "ROLLBACK_PACKAGE_CLEAN=1"
)

rem ============================================================================
rem  Install Certificate and Driver
rem ============================================================================

:after_existing_vmouse_cleanup
rem Install certificate to Trusted Root and Trusted Publisher stores
set "CERTIFICATE=!DIST_DIR!\ZakoVirtualMouse.cer"
set "INSTALL_RESULT=0"
if exist "!CERTIFICATE!" (
    echo Installing driver certificate...
    certutil -addstore -f root "!CERTIFICATE!"
    if errorlevel 1 (
        echo ERROR: Could not add the Zako certificate to Trusted Root.
        set "INSTALL_RESULT=53"
        goto :restart_service
    )
    certutil -addstore -f TrustedPublisher "!CERTIFICATE!"
    if errorlevel 1 (
        echo ERROR: Could not add the Zako certificate to Trusted Publishers.
        set "INSTALL_RESULT=53"
        goto :restart_service
    )
) else (
    echo ERROR: The Zako driver certificate is missing from the verified payload.
    set "INSTALL_RESULT=53"
    goto :restart_service
)

rem Create device node and install driver
echo Installing Virtual Mouse driver...
"!NEFCON!" --create-device-node --hardware-id Root\ZakoVirtualMouse --class-name HIDClass --class-guid 745a17a0-74d3-11d0-b6fe-00a0c90f57da
"!NEFCON!" --install-driver --inf-path "!DIST_DIR!\ZakoVirtualMouse.inf"
set "INSTALL_RESULT=!ERRORLEVEL!"
if not "!INSTALL_RESULT!"=="0" (
    echo nefcon install failed with error !INSTALL_RESULT!, trying pnputil fallback...
    pnputil /add-driver "!DIST_DIR!\ZakoVirtualMouse.inf" /install
    set "INSTALL_RESULT=!ERRORLEVEL!"
)

rem Do not trust nefcon/pnputil exit codes alone: pnputil can return success
rem after staging the package even when Windows finds no better matching driver.
rem Verify that exactly one matching device is present, healthy, and using the
rem DriverVer shipped in this installer before reporting success.
if "!INSTALL_RESULT!"=="0" (
    powershell -NoProfile -Command "try { $l = Select-String -LiteralPath $env:VMOUSE_BUNDLED_INF -Pattern '^\s*DriverVer\s*=' | Select-Object -First 1; if (-not $l) { exit 1 }; $want = [version](($l.Line -split ',')[-1].Trim()); $d = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data -contains 'Root\ZakoVirtualMouse') }); if ($d.Count -ne 1 -or $d[0].Status -ne 'OK') { exit 1 }; $have = (Get-PnpDeviceProperty -InstanceId $d[0].InstanceId -KeyName 'DEVPKEY_Device_DriverVersion' -ErrorAction Stop).Data; if ([version]$have -ne $want) { exit 1 }; exit 0 } catch { exit 1 }"
    if errorlevel 1 (
        echo ERROR: Driver package command completed, but the installed device could not be verified.
        set "INSTALL_RESULT=52"
    )
)

if "!INSTALL_RESULT!"=="0" (
    echo Virtual Mouse driver installation completed and verified successfully!
    if "!HAD_OLD_PAYLOAD!"=="1" (
        rmdir /s /q "!BACKUP_DIR!"
        if exist "!BACKUP_DIR!" (
            echo WARN: The previous driver payload backup could not be removed:
            echo       !BACKUP_DIR!
            echo       Inspect it before the next driver update.
        )
    )
) else (
    echo Virtual Mouse driver installation failed with error !INSTALL_RESULT!
    echo Recent SetupAPI lines for ZakoVirtualMouse:
    powershell -NoProfile -Command "Select-String -Path ($env:SystemRoot + '\INF\setupapi.dev.log') -Pattern 'ZakoVirtualMouse','Root\\ZakoVirtualMouse','ROOT\\HIDCLASS' -CaseSensitive:$false -ErrorAction SilentlyContinue | Select-Object -Last 100 | ForEach-Object { $_.Line }"
    echo Rolling back: removing device node...
    "!NEFCON!" --remove-device-node --hardware-id Root\ZakoVirtualMouse --class-guid 745a17a0-74d3-11d0-b6fe-00a0c90f57da
    for /f "tokens=*" %%d in ('powershell -NoProfile -Command ^
        "Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data -contains 'Root\ZakoVirtualMouse') } | ForEach-Object { $_.InstanceId }"') do (
        echo Removing rollback device: %%d
        pnputil /remove-device "%%d" >nul 2>&1
    )
    call :wait_for_vmouse_removal 20
    call :count_vmouse_devices ROLLBACK_REMAINING_DEVICES
    if errorlevel 1 (
        echo WARN: Could not verify rollback device removal; leaving DriverStore packages untouched.
        set "ROLLBACK_REMAINING_DEVICES=-1"
    )
    set "ROLLBACK_PACKAGE_CLEAN=0"
    if "!ROLLBACK_REMAINING_DEVICES!"=="0" (
        rem The old package was already cleared before replacement. Remove the
        rem failed new package only after confirming no device node still uses it.
        powershell -NoProfile -Command "$ErrorActionPreference = 'Stop'; $failed = $false; $packages = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); foreach ($package in $packages) { Write-Host ('Removing failed driver package: ' + $package.Name); & pnputil.exe /delete-driver $package.Name /force; $rc = $LASTEXITCODE; if ($rc -ne 0) { Write-Error ('pnputil failed for ' + $package.Name + ' with exit code ' + $rc); $failed = $true; break } }; $remaining = @(Get-ChildItem ($env:SystemRoot + '\INF\oem*.inf') -ErrorAction Stop | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'ZakoVirtualMouse' -Quiet }); if ($remaining.Count -gt 0) { Write-Error ('DriverStore still contains ' + $remaining.Count + ' Zako package(s).'); $failed = $true }; if ($failed) { exit 1 }"
        if errorlevel 1 (
            echo WARN: Failed driver package remains in DriverStore; retain payload for a later cleanup attempt.
        ) else (
            set "ROLLBACK_PACKAGE_CLEAN=1"
        )
    ) else (
        if "!ROLLBACK_REMAINING_DEVICES!"=="-1" (
            echo WARN: Remaining Zako device count is unknown; leaving DriverStore package untouched.
        ) else (
            echo WARN: !ROLLBACK_REMAINING_DEVICES! device node^(s^) remain; leaving DriverStore package untouched to avoid removing an in-use driver.
        )
    )
)

:restart_service
rem Restore the previous payload on any failed replacement. Keep the backup
rem if restoration itself fails so it can be recovered manually.
if not "!INSTALL_RESULT!"=="0" call :restore_previous_payload

rem ============================================================================
rem  Restart only the services that were running before the driver operation.
rem ============================================================================

if "!SERVICE_WAS_RUNNING!"=="1" (
    echo Restarting SunshineService...
    call :start_service_if_running SunshineService
    if errorlevel 1 set "INSTALL_RESULT=61"
)
if "!LEGACY_SERVICE_WAS_RUNNING!"=="1" (
    echo Restarting legacy sunshinesvc...
    call :start_service_if_running sunshinesvc
    if errorlevel 1 set "INSTALL_RESULT=61"
)

exit /b !INSTALL_RESULT!

:restore_previous_payload
set "RESTORE_RESULT=0"
if "!HAD_OLD_PAYLOAD!"=="1" (
    echo Restoring the previous Virtual Mouse payload...
    if exist "!DIST_DIR!" rmdir /s /q "!DIST_DIR!"
    if exist "!DIST_DIR!" (
        echo ERROR: Could not remove the failed replacement payload.
        echo        The previous payload backup remains at: !BACKUP_DIR!
        set "RESTORE_RESULT=1"
    ) else (
        move "!BACKUP_DIR!" "!DIST_DIR!" >nul
        if errorlevel 1 (
            echo ERROR: Could not restore the previous payload.
            echo        The backup remains at: !BACKUP_DIR!
            set "RESTORE_RESULT=1"
        ) else (
            echo Previous Virtual Mouse payload restored.
            if "!OLD_DEVICE_REMOVED!"=="1" (
                call :restore_previous_driver
                if errorlevel 1 set "RESTORE_RESULT=1"
            )
        )
    )
)
if not "!RESTORE_RESULT!"=="0" (
    echo ERROR: Zako rollback was incomplete; returning a dedicated rollback error.
    set "INSTALL_RESULT=59"
)
exit /b !RESTORE_RESULT!

:restore_previous_driver
rem Only reinstall the old package after the failed package has been removed
rem and DriverStore state is verified. Never let an uncertain newer package
rem win driver ranking during rollback.
if not "!ROLLBACK_PACKAGE_CLEAN!"=="1" (
    echo ERROR: DriverStore state is uncertain; old payload restored, but driver reinstall was skipped.
    exit /b 1
)
rem The previous device node and DriverStore package may have been removed
rem before the replacement failed. Recreate the old device node from the
rem restored payload, then verify its original DriverVer and healthy PnP state.
set "VMOUSE_ROLLBACK_INF=!DIST_DIR!\ZakoVirtualMouse.inf"
echo Restoring the previously installed Zako driver...
"!NEFCON!" --create-device-node --hardware-id Root\ZakoVirtualMouse --class-name HIDClass --class-guid 745a17a0-74d3-11d0-b6fe-00a0c90f57da --no-duplicates
"!NEFCON!" --install-driver --inf-path "!VMOUSE_ROLLBACK_INF!"
set "ROLLBACK_DRIVER_RC=!ERRORLEVEL!"
powershell -NoProfile -Command "try { $l = Select-String -LiteralPath $env:VMOUSE_ROLLBACK_INF -Pattern '^\s*DriverVer\s*=' | Select-Object -First 1; if (-not $l) { exit 1 }; $want = [version](($l.Line -split ',')[-1].Trim()); $d = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'ROOT\HIDCLASS\*' -and ((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data -contains 'Root\ZakoVirtualMouse') }); if ($d.Count -ne 1 -or $d[0].Status -ne 'OK') { exit 1 }; $have = (Get-PnpDeviceProperty -InstanceId $d[0].InstanceId -KeyName 'DEVPKEY_Device_DriverVersion' -ErrorAction Stop).Data; if ([version]$have -ne $want) { exit 1 }; exit 0 } catch { exit 1 }"
if errorlevel 1 (
    echo ERROR: Previous driver rollback could not be verified. nefcon exit code: !ROLLBACK_DRIVER_RC!.
    echo        The old payload remains restored at: !DIST_DIR!
    set "ROLLBACK_DRIVER_RESULT=1"
) else (
    echo Previous Zako driver and device restored and verified.
    set "ROLLBACK_DRIVER_RESULT=0"
)
exit /b !ROLLBACK_DRIVER_RESULT!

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

:wait_for_vmouse_removal
setlocal enabledelayedexpansion
set "MAX_POLLS=%~1"
for /l %%P in (1,1,!MAX_POLLS!) do (
    call :count_vmouse_devices REMAINING_VIRTUAL_MOUSE_DEVICES
    if errorlevel 1 (
        endlocal
        exit /b 1
    )
    if !REMAINING_VIRTUAL_MOUSE_DEVICES! LEQ 0 goto :vmouse_removed
    powershell -NoProfile -Command "Start-Sleep -Milliseconds 250"
)
endlocal & exit /b 1

:vmouse_removed
endlocal & exit /b 0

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
