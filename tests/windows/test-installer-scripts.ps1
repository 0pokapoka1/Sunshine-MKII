$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("SunshineInstallerTests-" + [guid]::NewGuid().ToString("N"))
$registrySubKey = "Software\LizardByte\SunshineInstallerTests\" + [guid]::NewGuid().ToString("N")
$registryPath = "HKCU:\" + $registrySubKey
$registryKey = $null

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Invoke-PowerShellScript {
    param([string]$Path, [string[]]$Arguments)
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $Path @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Script failed ($LASTEXITCODE): $Path" }
}

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

    # Parameter defaults must not evaluate PSScriptRoot before script execution.
    $miscScripts = Join-Path $repoRoot "src_assets\windows\misc"
    foreach ($candidate in Get-ChildItem -LiteralPath $miscScripts -Filter "*.ps1" -Recurse) {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($candidate.FullName, [ref]$tokens, [ref]$parseErrors)
        Assert-True ($parseErrors.Count -eq 0) "PowerShell parse failed: $($candidate.FullName)"
        if ($ast.ParamBlock) {
            foreach ($parameter in $ast.ParamBlock.Parameters) {
                if ($parameter.DefaultValue -and $parameter.DefaultValue.Extent.Text -match '\$PSScriptRoot') {
                    throw "Unsafe PSScriptRoot evaluation in a parameter default: $($candidate.FullName)"
                }
            }
        }
    }

    # CPack serializes NSIS commands into CPackConfig.cmake. Keep Windows paths
    # slash-normalized so CMake does not parse a backslash-S sequence as an invalid escape.
    $nsisPackaging = Get-Content -LiteralPath (Join-Path $repoRoot "cmake\packaging\windows_nsis.cmake") -Raw
    Assert-True ($nsisPackaging.Contains('$WINDIR/Sysnative/WindowsPowerShell/v1.0/powershell.exe')) "NSIS PowerShell executable path is not CPack-safe."
    Assert-True ($nsisPackaging.Contains("CPACK_NSIS_INSTALLER_MUI_ICON_CODE") -and $nsisPackaging.Contains("MUI_PAGE_CUSTOMFUNCTION_PRE PreWelcomePage") -and $nsisPackaging.Contains("SOFTWARE\\\\AlkaidLab\\\\Sunshine") -and $nsisPackaging.Contains("InstallDir")) "NSIS installer does not reuse the existing Foundation Sunshine install directory."
    Assert-True ($nsisPackaging.Contains('IfFileExists ''$0\\\\sunshine.exe''') -and $nsisPackaging.Contains('IfFileExists ''$0\\\\tools\\\\sunshinesvc.exe''') -and -not $nsisPackaging.Contains('IfFileExists ''$0\\\\*.*''')) "NSIS must verify a real Foundation executable before reusing a registry install path."
    Assert-True ($nsisPackaging.Contains('StrCmp "$INSTDIR" "@CPACK_NSIS_INSTALL_ROOT@\\\\@CPACK_PACKAGE_INSTALL_DIRECTORY@" 0 SkipFoundationPathRead') -and -not $nsisPackaging.Contains('StrCmp $IS_DEFAULT_INSTALLDIR')) "NSIS Foundation path detection runs before CPack initializes its default-install-directory flag."
    Assert-True ($nsisPackaging.IndexOf("SetRegView 32") -gt $nsisPackaging.IndexOf('ReadRegStr $0 HKLM')) "NSIS does not restore CPack's default registry view after reading the Foundation install path."
    Assert-True ($nsisPackaging.Contains('$INSTDIR/scripts/sunshine-setup.ps1')) "NSIS setup script path is not CPack-safe."
    Assert-True ($nsisPackaging -notmatch '\\Sysnative') "NSIS packaging contains a backslash-based Sysnative path."
    # CPack parses the serialized config a second time; preserve escaped quotes
    # so the generated project.nsi receives actual NSIS quotes, not semicolons.
    Assert-True ($nsisPackaging.Contains('StrCmp $R4 \\\"0\\\" install_done')) "NSIS comparison quotes are not escaped through CPack serialization."
    Assert-True ($nsisPackaging.Contains('-File \\\"$INSTDIR/scripts/sunshine-setup.ps1\\\"')) "NSIS PowerShell script path quotes are not escaped through CPack serialization."
    Assert-True ($nsisPackaging.Contains('MessageBox MB_ICONSTOP \\\"Sunshine setup failed')) "NSIS message quotes are not escaped through CPack serialization."
    foreach ($vmouseScript in @("install-vmouse.bat", "uninstall-vmouse.bat")) {
        $vmouseContent = Get-Content -LiteralPath (Join-Path $repoRoot ("src_assets\windows\misc\vmouse\" + $vmouseScript)) -Raw
        Assert-True ($vmouseContent -notmatch "ApolloService|Apollo") "Zako driver script still contains an Apollo-specific dependency: $vmouseScript"
    }
    # Guard the Zako preservation contract across both Windows installers.
    $wixInstaller = Get-Content -LiteralPath (Join-Path $repoRoot "cmake\packaging\wix_resources\sunshine-installer.wxs") -Raw
    $windowsPackaging = Get-Content -LiteralPath (Join-Path $repoRoot "cmake\packaging\windows.cmake") -Raw
    $windowsCi = Get-Content -LiteralPath (Join-Path $repoRoot ".github\workflows\ci-windows.yml") -Raw
    Assert-True (-not $windowsPackaging.Contains("sunshine-update.ps1")) "MK2 package still ships the upstream installer that would replace the Zako-integrated build."
    Assert-True ($windowsCi.Contains('-DSUNSHINE_DEFAULT_UPDATE_COMMAND=')) "Windows builds do not disable the upstream-only installer command."
    Assert-True ($windowsCi.Contains('if [[ "${MATRIX_MSYSTEM}" == "ucrt64" ]]') -and $windowsCi.Contains('mingw-w64-${TOOLCHAIN}-libatomic')) "UCRT64 Windows CI does not install the MinGW atomic linker library."
    Assert-True ($wixInstaller.Contains('<SetProperty Id="REINSTALLMODE"') -and $wixInstaller.Contains('Value="amus"') -and $wixInstaller.Contains('Condition="WIX_UPGRADE_DETECTED AND NOT Installed"')) "WiX major upgrades no longer preserve the upstream reinstall mode."
    Assert-True ($wixInstaller.Contains('Id="FOUNDATION_INSTALL_ROOT"') -and $wixInstaller.Contains('Id="FOUNDATION_INSTALL_ROOT_32" Secure="yes"') -and $wixInstaller.Contains('SOFTWARE\AlkaidLab\Sunshine') -and $wixInstaller.Contains('Name="InstallDir"') -and $wixInstaller.Contains('Type="directory"') -and $wixInstaller.Contains('VerifyFoundationInstallRoot') -and $wixInstaller.Contains('Id="INSTALL_ROOT"') -and $wixInstaller.Contains('Sequence="first"') -and $wixInstaller.Contains('NOT WIX_UPGRADE_DETECTED')) "WiX MSI does not reuse the existing Foundation Sunshine install directory on first migration."
    Assert-True ($wixInstaller.Contains('Id="FOUNDATION_INSTALL_ROOT_32" Secure="yes"') -and $wixInstaller.Contains('Bitness="always32"') -and $wixInstaller.Contains('Value="[FOUNDATION_INSTALL_ROOT_32]"') -and $wixInstaller.Contains('NOT FOUNDATION_INSTALL_ROOT AND FOUNDATION_INSTALL_ROOT_32')) "WiX MSI does not fall back to the legacy 32-bit Foundation install-directory registry view."
    Assert-True ($wixInstaller.Contains('Action="SetFoundationInstallRoot64"') -and $wixInstaller.Contains('Action="SetFoundationInstallRoot32"')) "WiX Foundation install-root setters must have distinct custom-action IDs."
    Assert-True ($wixInstaller.Contains('Id="FoundationSunshineServiceControl"') -and $wixInstaller.Contains('FOUNDATION_SUNSHINE_SERVICE') -and $wixInstaller.Contains('Name="SunshineService"') -and $wixInstaller.Contains('Stop="install"') -and $wixInstaller.Contains('Wait="yes"')) "WiX MSI does not stop an existing Foundation SunshineService before replacing files."
    Assert-True ($wixInstaller.Contains('Id="FOUNDATION_SUNSHINE_SERVICE" Secure="yes"') -and $wixInstaller.Contains('Id="FOUNDATION_LEGACY_SERVICE" Secure="yes"') -and $wixInstaller.Contains('Id="FOUNDATION_INNO_UNINSTALL" Secure="yes"') -and $wixInstaller.Contains('Id="FOUNDATION_NSIS_UNINSTALL" Secure="yes"') -and $wixInstaller.Contains('Id="FOUNDATION_NSIS_UNINSTALL_32" Secure="yes"')) "Foundation detection properties are not secure across MSI elevation."
    Assert-True ($wixInstaller.Contains('Id="FoundationLegacyServiceControl"') -and $wixInstaller.Contains('FOUNDATION_LEGACY_SERVICE') -and $wixInstaller.Contains('Name="sunshinesvc"')) "WiX MSI does not conditionally stop an existing legacy Sunshine service."
    Assert-True ($wixInstaller.Contains('Condition="FOUNDATION_SUNSHINE_SERVICE AND NOT WIX_UPGRADE_DETECTED AND NOT Installed"') -and $wixInstaller.Contains('Condition="FOUNDATION_LEGACY_SERVICE AND NOT WIX_UPGRADE_DETECTED AND NOT Installed"') -and $wixInstaller.Contains('Condition="(FOUNDATION_INSTALL_ROOT OR FOUNDATION_INSTALL_ROOT_32 OR FOUNDATION_SUNSHINE_SERVICE OR FOUNDATION_LEGACY_SERVICE) AND NOT WIX_UPGRADE_DETECTED AND NOT Installed"')) "WiX migration actions do not activate when Foundation is detected through the service registry."
    Assert-True ($wixInstaller.Contains('Id="FoundationUninstallerFilesCleanup"') -and $wixInstaller.Contains('Name="Uninstall.exe"') -and $wixInstaller.Contains('Name="unins000.exe"') -and $wixInstaller.Contains('Name="unins000.dat"')) "WiX MSI does not clean the known Foundation NSIS/Inno uninstaller files."
    Assert-True ($wixInstaller.Contains('Id="FoundationInnoUninstallRegistryCleanup"') -and $wixInstaller.Contains('{B16E5C0D-7B8A-4E3B-9F1A-2D4C6E8F0A1B}_is1') -and $wixInstaller.Contains('RemoveFoundationInnoUninstallEntry')) "WiX MSI does not remove the Foundation Inno Setup uninstall registration."
    Assert-True ($wixInstaller.Contains('Id="FoundationNsisUninstallRegistryCleanup"') -and $wixInstaller.Contains('RemoveFoundationNsisUninstallEntry') -and $wixInstaller.Contains('WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Sunshine')) "WiX MSI does not remove stale Foundation NSIS uninstall registrations."
    Assert-True ($wixInstaller.Contains('Condition="FOUNDATION_INNO_UNINSTALL AND (FOUNDATION_INSTALL_ROOT OR FOUNDATION_INSTALL_ROOT_32 OR FOUNDATION_SUNSHINE_SERVICE OR FOUNDATION_LEGACY_SERVICE) AND NOT WIX_UPGRADE_DETECTED AND NOT Installed"') -and $wixInstaller.Contains('Condition="(FOUNDATION_NSIS_UNINSTALL OR FOUNDATION_NSIS_UNINSTALL_32) AND (FOUNDATION_INSTALL_ROOT OR FOUNDATION_INSTALL_ROOT_32 OR FOUNDATION_SUNSHINE_SERVICE OR FOUNDATION_LEGACY_SERVICE) AND NOT WIX_UPGRADE_DETECTED AND NOT Installed"')) "Foundation uninstaller registry cleanup is not gated by the matching detected installer and install root."
    Assert-True ($wixInstaller.Contains('Id="ValidateFoundationSunshineServiceRoot"') -and $wixInstaller.Contains('Id="ValidateFoundationLegacyServiceRoot"') -and $wixInstaller.Contains('TrimEnd') -and $wixInstaller.Contains('tools\sunshinesvc.exe') -and $wixInstaller.Contains('After="RejectFoundationInstallPathChange"')) "WiX MSI does not validate the selected directory against each registered Foundation service path."
    Assert-True ($wixInstaller.Contains('Target="sunshine-gui.exe"') -and $wixInstaller.Contains('Target="sunshine.exe"') -and $wixInstaller.Contains('ElevatedCloseMessage="yes"') -and $wixInstaller.Contains('TerminateProcess="0"')) "WiX MSI does not close Foundation Sunshine processes before replacing files."
    [xml]$wixDocument = $wixInstaller
    $serviceRootActions = $wixDocument.SelectNodes("//*[local-name()='CustomAction' and starts-with(@Id, 'ValidateFoundation')]")
    Assert-True ($serviceRootActions.Count -eq 2) "WiX service-path validation actions are missing."
    foreach ($action in $serviceRootActions) {
        Assert-True ($action.GetAttribute("ExeCommand").Length -le 255) "WiX service-path custom action exceeds the MSI CustomAction Target length limit."
    }
    Assert-True ($wixInstaller.Contains('RejectFoundationInstallPathChange') -and $wixInstaller.Contains('Before="StopServices"') -and $wixInstaller.Contains('INSTALL_ROOT &lt;&gt; FOUNDATION_INSTALL_ROOT')) "WiX MSI does not reject a different install path before stopping services or changing files."
    Assert-True ($wixInstaller.Contains('NOT FOUNDATION_INSTALL_ROOT AND FOUNDATION_INSTALL_ROOT_32 AND NOT FOUNDATION_SUNSHINE_SERVICE') -and $wixInstaller.Contains('INSTALL_ROOT &lt;&gt; FOUNDATION_INSTALL_ROOT_32')) "WiX MSI does not guard the 32-bit Foundation install-directory fallback."
    $windowsPackaging = Get-Content -LiteralPath (Join-Path $repoRoot "cmake\packaging\windows.cmake") -Raw
    $vmouseInstall = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\vmouse\install-vmouse.bat") -Raw
    # The hosted Windows Server 2022 runner is below Zako's supported build.
    # Keep the unsupported-OS and Test Signing guards ahead of any HID mutation.
    $minimumBuildCheckIndex = $vmouseInstall.IndexOf('if %WINDOWS_BUILD% LSS 22000')
    $unsupportedBuildExitIndex = $vmouseInstall.IndexOf('exit /b 50', $minimumBuildCheckIndex)
    $serviceStopIndex = $vmouseInstall.IndexOf('echo Stopping Sunshine services to release HID device handles...')
    $driverMutationIndex = $vmouseInstall.IndexOf('echo Cleaning up existing Virtual Mouse driver...')
    Assert-True ($vmouseInstall.Contains('CurrentBuildNumber') -and $minimumBuildCheckIndex -ge 0 -and $unsupportedBuildExitIndex -gt $minimumBuildCheckIndex) "Zako install does not reject unsupported Windows builds."
    Assert-True ($serviceStopIndex -gt $unsupportedBuildExitIndex -and $driverMutationIndex -gt $unsupportedBuildExitIndex) "Unsupported Windows builds can reach service shutdown or HID driver mutation."
    Assert-True ($driverMutationIndex -gt $serviceStopIndex) "Zako driver cleanup can run before Sunshine services are confirmed stopped."
    $testSigningCheckIndex = $vmouseInstall.IndexOf('if "!TESTSIGNING_ENABLED!" NEQ "1"')
    $testSigningExitIndex = $vmouseInstall.IndexOf('exit /b 49', $testSigningCheckIndex)
    $persistentNefconCopyIndex = $vmouseInstall.IndexOf('copy /Y "!NEFCON!"')
    Assert-True ($testSigningCheckIndex -gt $unsupportedBuildExitIndex -and $testSigningExitIndex -gt $testSigningCheckIndex -and $persistentNefconCopyIndex -gt $testSigningExitIndex) "Zako install can stage persistent driver tools before Test Signing is verified."
    Assert-True ($vmouseInstall -notmatch '(?i)\bbcdedit(?:\.exe)?\s+/set\b') "Zako install must never change BCD or Test Signing settings automatically."
    $vmouseUninstall = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\vmouse\uninstall-vmouse.bat") -Raw
    $serviceInstallWrapper = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\service\install-service.bat") -Raw
    $serviceUninstallWrapper = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\service\uninstall-service.bat") -Raw
    $migrationWrapper = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\migration\migrate-config.bat") -Raw
    $pathWrapper = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\path\update-path.bat") -Raw
    $firewallCleanupWrapper = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\firewall\delete-firewall-rule.bat") -Raw
    Assert-True ($serviceInstallWrapper.Contains("install-service.ps1") -and $serviceInstallWrapper.Contains("-Finalize")) "Service install wrapper does not delegate install and finalize operations to the transactional PowerShell script."
    Assert-True ($serviceUninstallWrapper.Contains("uninstall-service.ps1")) "Service uninstall wrapper does not delegate to the transactional PowerShell script."
    Assert-True ($migrationWrapper.Contains("migrate-config.ps1") -and $migrationWrapper.Contains("-Finalize")) "Configuration migration wrapper does not delegate prepare/finalize operations to PowerShell."
    Assert-True ($pathWrapper.Contains("update-path.ps1") -and $pathWrapper.Contains("-Action")) "PATH wrapper does not delegate add/remove operations to PowerShell."
    Assert-True ($firewallCleanupWrapper.Contains("delete-firewall-rule.ps1")) "Firewall cleanup wrapper does not delegate to PowerShell."
    Assert-True ($nsisPackaging.Contains("vmouse_uninstall_upgrade:") -and $nsisPackaging.Contains("-PreserveVmouseDriver")) "NSIS upgrade does not preserve the Zako driver."
    Assert-True ($nsisPackaging.Contains("vmouse_uninstall_full:")) "NSIS full-uninstall path is missing."
    Assert-True ($nsisPackaging.Contains('StrCpy $R5 0') -and $nsisPackaging.Contains('StrCpy $R5 1') -and $nsisPackaging.Contains('StrCmp $R5 1 vmouse_uninstall_skip_config_prompt')) "NSIS upgrade does not reliably skip the destructive config-removal prompt."
    Assert-True ($nsisPackaging.Contains("vmouse_uninstall_skip_config_prompt:") -and $nsisPackaging.Contains("Major upgrades must retain config, credentials, covers, and pairing data.")) "NSIS upgrade config-preservation branch is missing."
    Assert-True ($wixInstaller.Contains('Id="CA_SunshineUninstallUpgrade"') -and $wixInstaller.Contains("-PreserveVmouseDriver")) "WiX major upgrade does not preserve the Zako driver."
    Assert-True ($wixInstaller.Contains('Id="CA_SunshineUninstall"') -and $wixInstaller.Contains('Before="RemoveFiles"')) "WiX full-uninstall cleanup is not scheduled before file removal."
    Assert-True ($wixInstaller.Contains("UPGRADINGPRODUCTCODE")) "WiX does not distinguish major upgrade from full uninstall."
    Assert-True ($windowsPackaging.Contains('if(CMAKE_SYSTEM_PROCESSOR MATCHES "AMD64")') -and $windowsPackaging.Contains('include(${CMAKE_MODULE_PATH}/packaging/zako_vmouse.cmake)')) "Zako package is not restricted to AMD64."
    Assert-True ($vmouseInstall.Contains("DEVPKEY_Device_DriverVersion") -and $vmouseInstall.Contains("The bundled Virtual Mouse driver version is already active; skipping the reinstall.")) "Zako install does not verify and preserve an already-current device."
    $sameDriverSkipIndex = $vmouseInstall.IndexOf("The bundled Virtual Mouse driver version is already active; skipping the reinstall.")
    $serviceStopIndex = $vmouseInstall.IndexOf("Stopping Sunshine services to release HID device handles...")
    Assert-True ($sameDriverSkipIndex -ge 0 -and $serviceStopIndex -gt $sameDriverSkipIndex) "An already-current Zako driver can be re-enumerated before the skip path."
    Assert-True ($vmouseUninstall.Contains("Retaining the Zako test-signing certificate")) "Full uninstall may remove a machine-wide certificate shared by other drivers."
    foreach ($serviceName in @("SunshineService", "sunshinesvc")) {
        $installStopCall = "call :stop_service_if_running $serviceName"
        $uninstallStopCall = "call :stop_service_if_running $serviceName"
        Assert-True ($vmouseInstall.Contains($installStopCall)) "Zako driver replacement does not stop and verify $serviceName before HID changes."
        Assert-True ($vmouseUninstall.Contains($uninstallStopCall)) "Zako driver removal does not stop and verify $serviceName before HID changes."
    }
    $installLegacyStopIndex = $vmouseInstall.IndexOf("call :stop_service_if_running sunshinesvc LEGACY_SERVICE_WAS_RUNNING")
    $installDriverMutationIndex = $vmouseInstall.IndexOf("echo Cleaning up existing Virtual Mouse driver...")
    $uninstallLegacyStopIndex = $vmouseUninstall.IndexOf("call :stop_service_if_running sunshinesvc LEGACY_SERVICE_WAS_RUNNING")
    $uninstallDriverMutationIndex = $vmouseUninstall.IndexOf("echo Removing all Virtual Mouse devices via nefcon...")
    Assert-True ($installLegacyStopIndex -ge 0 -and $installDriverMutationIndex -gt $installLegacyStopIndex) "Driver replacement can mutate HID before the legacy Sunshine service is stopped."
    Assert-True ($uninstallLegacyStopIndex -ge 0 -and $uninstallDriverMutationIndex -gt $uninstallLegacyStopIndex) "Driver removal can mutate HID before the legacy Sunshine service is stopped."
    Assert-True ($vmouseInstall.Contains('if "!LEGACY_SERVICE_WAS_RUNNING!"=="1"')) "Driver replacement does not restore the legacy service if it was running."
    Assert-True ($vmouseUninstall.Contains('if "!NO_RESTART!"=="0" if "!LEGACY_SERVICE_WAS_RUNNING!"=="1"')) "Standalone driver cleanup does not restore the legacy service if it was running."
    Assert-True ($vmouseInstall.Contains('if "!SERVICE_QUERY_ERROR!"=="1060" exit /b 0') -and $vmouseInstall.Contains('Could not query service %~1')) "Driver replacement treats an uncertain service-query failure as if the service were absent."
    Assert-True ($vmouseUninstall.Contains('if "!SERVICE_QUERY_ERROR!"=="1060" exit /b 0') -and $vmouseUninstall.Contains('Could not query service %~1')) "Driver removal treats an uncertain service-query failure as if the service were absent."
    foreach ($vmouseScript in @($vmouseInstall, $vmouseUninstall)) {
        Assert-True ($vmouseScript.Contains('^(sc.exe exit code !SERVICE_QUERY_ERROR!^)') -and $vmouseScript.Contains('before restart ^(sc.exe exit code !SERVICE_QUERY_ERROR!^)')) "Service-query error messages contain unescaped parentheses inside a batch IF block."
    }
    Assert-True ($vmouseInstall.Contains("call :start_service_if_running SunshineService") -and $vmouseInstall.Contains("call :start_service_if_running sunshinesvc")) "Driver replacement does not verify that previously running services restart."
    Assert-True ($vmouseUninstall.Contains("call :start_service_if_running SunshineService") -and $vmouseUninstall.Contains("call :start_service_if_running sunshinesvc")) "Standalone driver cleanup does not verify that previously running services restart."
    # Guard the failed-replacement rollback contract, not just its service ordering.
    $stageCopyIndex = $vmouseInstall.IndexOf('copy /Y "!DRIVER_DIR!\*.*" "!STAGING_DIR!"')
    $stageVerifyIndex = $vmouseInstall.IndexOf('if not exist "!STAGING_DIR!\%%F"')
    $backupPayloadIndex = $vmouseInstall.IndexOf('move "!DIST_DIR!" "!BACKUP_DIR!"')
    $activatePayloadIndex = $vmouseInstall.IndexOf('move "!STAGING_DIR!" "!DIST_DIR!"')
    $rollbackCallIndex = $vmouseInstall.IndexOf('if not "!INSTALL_RESULT!"=="0" call :restore_previous_payload')
    $restorePayloadIndex = $vmouseInstall.IndexOf(':restore_previous_payload')
    $restoreDriverIndex = $vmouseInstall.IndexOf(':restore_previous_driver')
    Assert-True ($stageCopyIndex -ge 0 -and $stageVerifyIndex -gt $stageCopyIndex -and $backupPayloadIndex -gt $stageVerifyIndex -and $activatePayloadIndex -gt $backupPayloadIndex) "Zako replacement must stage and verify the complete new payload before backing up and activating it."
    Assert-True ($rollbackCallIndex -ge 0 -and $restorePayloadIndex -gt $rollbackCallIndex -and $vmouseInstall.Contains('move "!BACKUP_DIR!" "!DIST_DIR!"')) "A failed Zako replacement must restore the previous driver payload."
    Assert-True ($vmouseInstall.Contains('if "!OLD_DEVICE_REMOVED!"=="1"') -and $vmouseInstall.Contains('call :restore_previous_driver') -and $vmouseInstall.Contains('if not "!ROLLBACK_PACKAGE_CLEAN!"=="1"')) "Zako rollback must reinstall the previous driver only after its device and DriverStore state are safe."
    $driverStoreRecoveryIndex = $vmouseInstall.IndexOf('Checking whether the previous package is still safe to restore...')
    Assert-True ($driverStoreRecoveryIndex -ge 0 -and $vmouseInstall.Contains('VMOUSE_PREVIOUS_INF=!BACKUP_DIR!\ZakoVirtualMouse.inf') -and $vmouseInstall.Contains('Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256') -and $vmouseInstall.Contains('Previous DriverStore package state verified safe for rollback.') -and $vmouseInstall.Contains('Remaining DriverStore packages do not match the previous payload; automatic driver rollback is unsafe.')) "A failed DriverStore cleanup must verify that any remaining package exactly matches the previous INF before allowing rollback."
    Assert-True ($restoreDriverIndex -gt $restorePayloadIndex -and $vmouseInstall.Contains('Get-PnpDeviceProperty -InstanceId $d[0].InstanceId -KeyName ''DEVPKEY_Device_DriverVersion''') -and $vmouseInstall.Contains('$d.Count -ne 1 -or $d[0].Status -ne ''OK''') -and $vmouseInstall.Contains('[version]$have -ne $want')) "Zako rollback must verify exactly one healthy device using the previous INF driver version."
    Assert-True ($vmouseInstall.Contains('Zako rollback was incomplete; returning a dedicated rollback error.') -and $vmouseInstall.Contains('set "INSTALL_RESULT=59"') -and $vmouseInstall.Contains('The backup remains at: !BACKUP_DIR!')) "Incomplete Zako rollback must return an error and retain recoverable backup data."

    $setupScript = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\sunshine-setup.ps1") -Raw
    $elevationPreserveIndex = $setupScript.IndexOf('if ($PreserveVmouseDriver)')
    $elevationLaunchIndex = $setupScript.IndexOf('Start-Process (Join-Path $PSHOME "powershell.exe")')
    Assert-True ($elevationPreserveIndex -ge 0 -and $elevationLaunchIndex -gt $elevationPreserveIndex -and $setupScript.Substring($elevationPreserveIndex, $elevationLaunchIndex - $elevationPreserveIndex).Contains('$arguments += " -PreserveVmouseDriver"')) "Administrator elevation drops the Zako-preservation switch during an NSIS upgrade."
    Assert-True ($setupScript.Contains('$script:SetupFailures.Add($failure)')) "Failed Zako cleanup is not propagated as an uninstall failure."
    Assert-True ($setupScript.Contains('aborting uninstall so the cleanup script and recovery payload remain available.')) "Failed Zako cleanup does not preserve the recovery path."
    Assert-True ($setupScript.Contains('Sunshine service and application files will be retained so driver cleanup can be retried.')) "Failed Zako cleanup does not preserve the Sunshine service and application."
    $zakoFailureIndex = $setupScript.IndexOf('$script:SetupFailures.Add($failure)')
    $zakoAbortIndex = -1
    $serviceRemovalIndex = -1
    if ($zakoFailureIndex -ge 0) {
        $zakoAbortIndex = $setupScript.IndexOf('            exit 1', $zakoFailureIndex)
        $serviceRemovalIndex = $setupScript.IndexOf('# 3. Uninstall service', $zakoFailureIndex)
    }
    Assert-True ($zakoFailureIndex -ge 0 -and $zakoAbortIndex -gt $zakoFailureIndex -and $serviceRemovalIndex -gt $zakoAbortIndex) "Failed Zako cleanup does not abort before Sunshine service removal."
    $firewallRemovalIndex = $setupScript.IndexOf("# 2. Delete firewall rules")
    Assert-True ($zakoFailureIndex -ge 0 -and $zakoAbortIndex -gt $zakoFailureIndex -and $firewallRemovalIndex -gt $zakoAbortIndex -and $serviceRemovalIndex -gt $firewallRemovalIndex) "Failed Zako cleanup must abort before firewall, service, NVIDIA, or PATH cleanup."
    # Service migration must retain the legacy registration until the new service is verified.
    $serviceInstallScript = Get-Content -LiteralPath (Join-Path $repoRoot "src_assets\windows\misc\service\install-service.ps1") -Raw
    Assert-True ($serviceInstallScript.Contains('Found = $false') -and $serviceInstallScript.Contains('Unsupported previous service start type') -and $serviceInstallScript.Contains('$previousConfiguration.StartCode') -and $serviceInstallScript.Contains('$legacyConfiguration.StartCode')) "Service installation does not preserve the existing startup mode when WiX has stopped the Foundation service."
    Assert-True ($serviceInstallScript.Contains('DelayedAutoStart') -and $serviceInstallScript.Contains('Get-ItemProperty -LiteralPath $serviceRegistryPath')) "Service installation does not preserve the Foundation delayed-auto startup setting."
    $legacyStopIndex = $serviceInstallScript.IndexOf('Stop-ServiceOnly -Name $legacyName')
    $newServiceVerifyIndex = $serviceInstallScript.IndexOf('if (-not [string]::Equals($configuration.BinaryPath, $serviceBin')
    $legacyDeleteIndex = $serviceInstallScript.IndexOf('Stop-AndRemoveService -Name $legacyName')
    $legacyRollbackIndex = $serviceInstallScript.IndexOf('If the replacement failed before commit')
    Assert-True ($legacyStopIndex -ge 0 -and $newServiceVerifyIndex -gt $legacyStopIndex -and $legacyDeleteIndex -gt $newServiceVerifyIndex -and $legacyRollbackIndex -gt $legacyDeleteIndex) "Legacy service must be stopped first, retained through replacement verification, and recoverable on failure."
    # PATH updater: exact-token matching, idempotence, removal, and registry type preservation.
    $pathInstallRoot = Join-Path $tempRoot "Sunshine Install"
    New-Item -ItemType Directory -Path $pathInstallRoot -Force | Out-Null
    $registryKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registrySubKey)
    $initialPath = "C:\Existing;" + $pathInstallRoot + "-Old;;"
    $registryKey.SetValue("Path", $initialPath, [Microsoft.Win32.RegistryValueKind]::ExpandString)
    $pathScript = Join-Path $repoRoot "src_assets\windows\misc\path\update-path.ps1"

    Invoke-PowerShellScript $pathScript @("-Action", "add", "-InstallRoot", $pathInstallRoot, "-RegistryPath", $registryPath)
    $afterAdd = $registryKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $parts = $afterAdd.Split([char[]]@(';'))
    Assert-True ($parts -contains $pathInstallRoot) "PATH did not gain the exact Sunshine root."
    Assert-True ($parts -contains (Join-Path $pathInstallRoot "tools")) "PATH did not gain the tools directory."
    Assert-True ($parts -contains ($pathInstallRoot + "-Old")) "PATH substring collision changed an unrelated entry."
    Assert-True (@($parts | Where-Object { $_ -eq "" }).Count -ge 2) "PATH empty tokens were not preserved."
    Assert-True ($registryKey.GetValueKind("Path") -eq [Microsoft.Win32.RegistryValueKind]::ExpandString) "PATH registry type changed."

    Invoke-PowerShellScript $pathScript @("-Action", "add", "-InstallRoot", $pathInstallRoot, "-RegistryPath", $registryPath)
    $afterSecondAdd = $registryKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    Assert-True ($afterSecondAdd -ceq $afterAdd) "PATH add operation is not idempotent."

    Invoke-PowerShellScript $pathScript @("-Action", "remove", "-InstallRoot", $pathInstallRoot, "-RegistryPath", $registryPath)
    $afterRemove = $registryKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    Assert-True ($afterRemove -ceq $initialPath) "PATH removal did not restore the original value exactly."
    Assert-True ($registryKey.GetValueKind("Path") -eq [Microsoft.Win32.RegistryValueKind]::ExpandString) "PATH registry type changed after removal."

    # A missing PATH value must fail without creating or overwriting one.
    $missingPathSubKey = $registrySubKey + "\MissingPathValue"
    $missingPathKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($missingPathSubKey)
    try {
        & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $pathScript -Action add -InstallRoot $pathInstallRoot -RegistryPath ("HKCU:\" + $missingPathSubKey)
        $missingPathExit = $LASTEXITCODE
        Assert-True ($missingPathExit -ne 0) "PATH updater accepted a missing registry value."
        Assert-True (-not ($missingPathKey.GetValueNames() -contains "Path")) "PATH updater created a partial value after read failure."
    } finally {
        $missingPathKey.Dispose()
    }

    # Verify the default root calculation matches CMake's flattened scripts install layout.
    $defaultLayoutRoot = Join-Path $tempRoot "Default Layout Install"
    $defaultScripts = Join-Path $defaultLayoutRoot "scripts"
    New-Item -ItemType Directory -Path $defaultScripts -Force | Out-Null
    Copy-Item -LiteralPath $pathScript -Destination (Join-Path $defaultScripts "update-path.ps1")
    Invoke-PowerShellScript (Join-Path $defaultScripts "update-path.ps1") @("-Action", "add", "-RegistryPath", $registryPath)
    $defaultPath = $registryKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    Assert-True ($defaultPath.Contains($defaultLayoutRoot)) "Default PATH install-root resolution is incorrect."
    Invoke-PowerShellScript (Join-Path $defaultScripts "update-path.ps1") @("-Action", "remove", "-RegistryPath", $registryPath)
    Assert-True (($registryKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)) -ceq $initialPath) "Default PATH removal did not restore the original value."

    # Migration: move and verify files, preserve conflicts and unrelated root files, and be repeatable.
    $migrationRoot = Join-Path $tempRoot "Migration Install"
    $configRoot = Join-Path $migrationRoot "config"
    New-Item -ItemType Directory -Path (Join-Path $migrationRoot "covers") -Force | Out-Null
    New-Item -ItemType Directory -Path $configRoot -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $migrationRoot "apps.json"), '{"image":"./covers/cover.png"}')
    [IO.File]::WriteAllText((Join-Path $migrationRoot "sunshine.conf"), "legacy-config")
    [IO.File]::WriteAllText((Join-Path $configRoot "sunshine.conf"), "current-config")
    [IO.File]::WriteAllText((Join-Path $migrationRoot "covers\cover.png"), "cover-data")
    New-Item -ItemType Directory -Path (Join-Path $migrationRoot "credentials") -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $migrationRoot "credentials\secret.json"), "secret-data")
    [IO.File]::WriteAllText((Join-Path $migrationRoot "keep.txt"), "keep-text")
    [IO.File]::WriteAllText((Join-Path $migrationRoot "keep.log"), "keep-log")
    $migrationScript = Join-Path $repoRoot "src_assets\windows\misc\migration\migrate-config.ps1"
    $processScript = Join-Path $repoRoot "src_assets\windows\misc\sunshine-setup-process.ps1"

    Invoke-PowerShellScript $migrationScript @("-InstallRoot", $migrationRoot)
    Assert-True (Test-Path (Join-Path $configRoot "apps.json")) "apps.json was not migrated."
    Assert-True ((Get-Content (Join-Path $configRoot "apps.json") -Raw).Contains("./config/covers/cover.png")) "Cover path was not updated after complete migration."
    Assert-True ((Get-Content (Join-Path $configRoot "sunshine.conf") -Raw) -eq "current-config") "Existing config was overwritten."
    Assert-True ((Get-Content (Join-Path $migrationRoot "sunshine.conf") -Raw) -eq "legacy-config") "Conflicting legacy config was deleted."
    Assert-True (Test-Path (Join-Path $configRoot "covers\cover.png")) "Cover image was not migrated."
    $credentialFile = Join-Path $configRoot "credentials\secret.json"
    Assert-True (Test-Path $credentialFile) "Credentials were not migrated."
    $credentialAcl = Get-Acl -LiteralPath $credentialFile
    $credentialSids = @($credentialAcl.Access | ForEach-Object { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value })
    Assert-True ($credentialSids -contains "S-1-5-18") "SYSTEM does not have an explicit credentials ACL."
    Assert-True ($credentialSids -contains "S-1-5-32-544") "Administrators do not have an explicit credentials ACL."
    Assert-True ($credentialSids -notcontains "S-1-5-32-545") "Users still have an explicit credentials ACL."
    Assert-True (Test-Path (Join-Path $migrationRoot "keep.txt")) "Unrelated TXT file was deleted."
    Assert-True (Test-Path (Join-Path $migrationRoot "keep.log")) "Unrelated LOG file was deleted."
    Assert-True (Test-Path (Join-Path $migrationRoot "apps.json")) "Legacy apps.json was deleted before install finalization."
    Assert-True (Test-Path (Join-Path $migrationRoot "covers")) "Legacy covers were deleted before install finalization."
    Invoke-PowerShellScript $migrationScript @("-InstallRoot", $migrationRoot, "-Finalize")
    Assert-True (-not (Test-Path (Join-Path $migrationRoot "apps.json"))) "Verified legacy apps.json was not cleaned after finalization."
    Assert-True (-not (Test-Path (Join-Path $migrationRoot "covers"))) "Verified legacy covers were not cleaned after finalization."
    Assert-True (Test-Path (Join-Path $migrationRoot "sunshine.conf")) "Conflicting legacy config was deleted during finalization."
    Assert-True (Test-Path (Join-Path $migrationRoot "keep.txt")) "Finalization deleted unrelated TXT data."
    Invoke-PowerShellScript $migrationScript @("-InstallRoot", $migrationRoot)

    # Required batch scripts must propagate child exit codes, including paths with spaces.
    function Write-LogMessage {
        param([string]$Message, [string]$Level, [string]$Color)
        $null = $Message, $Level, $Color
    }
    $script:SetupFailures = [System.Collections.Generic.List[string]]::new()
    . $processScript
    $batchDir = Join-Path $tempRoot "Batch Script Test"
    New-Item -ItemType Directory -Path $batchDir -Force | Out-Null
    $failingBatch = Join-Path $batchDir "returns-23.bat"
    [IO.File]::WriteAllText($failingBatch, "@echo off" + [Environment]::NewLine + "exit /b 23" + [Environment]::NewLine)
    $successfulBatch = Join-Path $batchDir "returns-0.bat"
    [IO.File]::WriteAllText($successfulBatch, "@echo off" + [Environment]::NewLine + "exit /b 0" + [Environment]::NewLine)
    $failedMessage = ""
    try { Invoke-RequiredScript -ScriptPath $failingBatch } catch { $failedMessage = $_.Exception.Message }
    Assert-True ($failedMessage -match "exit code 23") "Required batch wrapper did not propagate its exit code."
    Assert-True ($script:SetupFailures.Count -eq 1) "Required batch failure was not recorded."
    $successResult = Invoke-RequiredScript -ScriptPath $successfulBatch
    Assert-True ($successResult -eq 0) "Successful required batch script returned an error."
    $missingFailed = $false
    try { Invoke-RequiredScript -ScriptPath (Join-Path $batchDir "missing.bat") } catch { $missingFailed = $true }
    Assert-True $missingFailed "Missing required batch script was not rejected."
    Assert-True ($script:SetupFailures.Count -eq 2) "Missing required script failure was not recorded."

    # Saved service startup state is retained until setup finalization, then matching copies are cleaned.
    $serviceProgramData = Join-Path $tempRoot "Service ProgramData"
    $serviceLocalData = Join-Path $tempRoot "Service LocalData"
    $serviceStateName = "LizardByte\Sunshine\service_start_type.txt"
    $programState = Join-Path $serviceProgramData $serviceStateName
    $localState = Join-Path $serviceLocalData $serviceStateName
    New-Item -ItemType Directory -Path (Split-Path -Parent $programState) -Force | Out-Null
    New-Item -ItemType Directory -Path (Split-Path -Parent $localState) -Force | Out-Null
    [IO.File]::WriteAllText($programState, "3")
    [IO.File]::WriteAllText($localState, "3")
    $previousProgramData = $env:ProgramData
    $previousLocalAppData = $env:LOCALAPPDATA
    try {
        $env:ProgramData = $serviceProgramData
        $env:LOCALAPPDATA = $serviceLocalData
        $serviceInstallerWrapper = Join-Path $repoRoot "src_assets\windows\misc\service\install-service.bat"
        $serviceFinalizeResult = Invoke-RequiredScript -ScriptPath $serviceInstallerWrapper -Arguments "finalize"
        Assert-True ($serviceFinalizeResult -eq 0) "Service-state finalization wrapper returned an error."
        Assert-True (-not (Test-Path $programState)) "ProgramData service state was not finalized."
        Assert-True (-not (Test-Path $localState)) "Legacy LocalAppData service state was not finalized."
    } finally {
        $env:ProgramData = $previousProgramData
        $env:LOCALAPPDATA = $previousLocalAppData
    }

    $defaultMigrationRoot = Join-Path $tempRoot "Default Migration Install"
    $defaultMigrationScripts = Join-Path $defaultMigrationRoot "scripts"
    New-Item -ItemType Directory -Path $defaultMigrationScripts -Force | Out-Null
    Copy-Item -LiteralPath $migrationScript -Destination (Join-Path $defaultMigrationScripts "migrate-config.ps1")
    [IO.File]::WriteAllText((Join-Path $defaultMigrationRoot "sunshine.conf"), "default-root-config")
    Invoke-PowerShellScript (Join-Path $defaultMigrationScripts "migrate-config.ps1") @()
    Assert-True ((Get-Content (Join-Path $defaultMigrationRoot "config\sunshine.conf") -Raw) -eq "default-root-config") "Default migration install-root resolution is incorrect."

    # Service script default-root resolution is exercised from the flattened install layout.
    $defaultServiceRoot = Join-Path $tempRoot "Default Service Install"
    $defaultServiceScripts = Join-Path $defaultServiceRoot "scripts"
    New-Item -ItemType Directory -Path $defaultServiceScripts -Force | Out-Null
    $serviceInstallerScript = Join-Path $repoRoot "src_assets\windows\misc\service\install-service.ps1"
    Copy-Item -LiteralPath $serviceInstallerScript -Destination (Join-Path $defaultServiceScripts "install-service.ps1")
    $serviceProgramData = Join-Path $tempRoot "Default Service ProgramData"
    $serviceLocalData = Join-Path $tempRoot "Default Service LocalData"
    $serviceStateName = "LizardByte\Sunshine\service_start_type.txt"
    $defaultProgramState = Join-Path $serviceProgramData $serviceStateName
    $defaultLocalState = Join-Path $serviceLocalData $serviceStateName
    New-Item -ItemType Directory -Path (Split-Path -Parent $defaultProgramState) -Force | Out-Null
    New-Item -ItemType Directory -Path (Split-Path -Parent $defaultLocalState) -Force | Out-Null
    [IO.File]::WriteAllText($defaultProgramState, "3")
    [IO.File]::WriteAllText($defaultLocalState, "3")
    $previousProgramData = $env:ProgramData
    $previousLocalAppData = $env:LOCALAPPDATA
    try {
        $env:ProgramData = $serviceProgramData
        $env:LOCALAPPDATA = $serviceLocalData
        Invoke-PowerShellScript (Join-Path $defaultServiceScripts "install-service.ps1") @("-Finalize")
    } finally {
        $env:ProgramData = $previousProgramData
        $env:LOCALAPPDATA = $previousLocalAppData
    }
    Assert-True (-not (Test-Path $defaultProgramState)) "Default-layout service finalization did not clean ProgramData state."
    Assert-True (-not (Test-Path $defaultLocalState)) "Default-layout service finalization did not clean legacy LocalAppData state."

    # A conflicting cover must remain at the legacy path and prevent unsafe path rewriting.
    $conflictRoot = Join-Path $tempRoot "Conflict Install"
    $conflictConfig = Join-Path $conflictRoot "config"
    New-Item -ItemType Directory -Path (Join-Path $conflictRoot "covers") -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $conflictConfig "covers") -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $conflictRoot "apps.json"), '{"image":"./covers/conflict.png"}')
    [IO.File]::WriteAllText((Join-Path $conflictRoot "covers\conflict.png"), "legacy")
    [IO.File]::WriteAllText((Join-Path $conflictConfig "covers\conflict.png"), "current")
    Invoke-PowerShellScript $migrationScript @("-InstallRoot", $conflictRoot)
    Assert-True (Test-Path (Join-Path $conflictRoot "covers\conflict.png")) "Conflicting legacy cover was deleted."
    Assert-True ((Get-Content (Join-Path $conflictConfig "apps.json") -Raw).Contains("./covers/conflict.png")) "Cover path changed despite an unresolved conflict."
    Invoke-PowerShellScript $migrationScript @("-InstallRoot", $conflictRoot, "-Finalize")
    Assert-True (Test-Path (Join-Path $conflictRoot "covers\conflict.png")) "Finalization deleted a conflicting legacy cover."

    Write-Output "Windows installer script tests passed."
} finally {
    if ($registryKey) { $registryKey.Dispose() }
    if (Test-Path -LiteralPath ("Registry::HKEY_CURRENT_USER\" + $registrySubKey)) {
        Remove-Item -LiteralPath ("Registry::HKEY_CURRENT_USER\" + $registrySubKey) -Recurse -Force
    }
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}
