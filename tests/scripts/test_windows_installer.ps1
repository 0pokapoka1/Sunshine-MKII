<#
.SYNOPSIS
    Verify Sunshine setup transitions on a disposable AMD64 GitHub-hosted runner.
#>
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_ARCH -ne 'X64') {
    throw 'This test installs and removes Sunshine on a disposable x64 runner.'
}

$installer = '.\Sunshine-Windows-installer.exe'
$installed = "$env:ProgramFiles\Sunshine\sunshine.exe"
$version = (Get-Item $installer).VersionInfo.FileVersionRaw


function Invoke-Setup {
    param([string]$File, [string[]]$Arguments, [string]$Log, [int]$ExpectedExitCode = 0)

    $process = Start-Process -FilePath $File -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode -ne $ExpectedExitCode) {
        Get-Content -Path $Log -Tail 100 -ErrorAction SilentlyContinue
        throw "$File returned $($process.ExitCode), expected $ExpectedExitCode"
    }
}

function Get-SunshineRegistration {
    $uninstall = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
    Get-ItemProperty "HKLM:\SOFTWARE\$uninstall", "HKLM:\SOFTWARE\WOW6432Node\$uninstall" |
        Where-Object { $_.DisplayName -eq 'Sunshine' -and $_.SystemComponent -ne 1 }
}

function Get-MsiProductVersion {
    param([string]$Path)

    $installer = $null
    $database = $null
    $view = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase((Resolve-Path -LiteralPath $Path).Path, 0)
        $view = $database.OpenView("SELECT ``Value`` FROM ``Property`` WHERE ``Property``='ProductVersion'")
        $view.Execute()
        $record = $view.Fetch()
        if (-not $record) {
            throw "MSI has no ProductVersion property: $Path"
        }
        return $record.StringData(1)
    } finally {
        if ($view) {
            $view.Close()
            [Runtime.InteropServices.Marshal]::FinalReleaseComObject($view) | Out-Null
        }
        if ($database) {
            [Runtime.InteropServices.Marshal]::FinalReleaseComObject($database) | Out-Null
        }
        if ($installer) {
            [Runtime.InteropServices.Marshal]::FinalReleaseComObject($installer) | Out-Null
        }
    }
}

function Assert-MsiProductVersion {
    param([string]$Path)

    $productVersion = Get-MsiProductVersion -Path $Path
    $parts = $productVersion.Split('.')
    if ($parts.Count -ne 3) {
        throw "MSI ProductVersion must contain exactly three numeric fields: '$productVersion' in $Path"
    }
    foreach ($part in $parts) {
        if ($part -notmatch '^[0-9]+$') {
            throw "MSI ProductVersion must contain exactly three numeric fields: '$productVersion' in $Path"
        }
    }

    $major = [int]$parts[0]
    $minor = [int]$parts[1]
    $build = [int]$parts[2]
    if ($major -gt 255 -or $minor -gt 255 -or $build -gt 65535) {
        throw "MSI ProductVersion exceeds Windows Installer limits: '$productVersion' in $Path"
    }
    return $productVersion
}
function Assert-SunshineInstalled {
    param([version]$ExpectedVersion)

    $entries = @(Get-SunshineRegistration)
    if ($entries.Count -ne 1 -or $entries[0].DisplayVersion -ne $ExpectedVersion.ToString()) {
        throw "Expected one visible Sunshine $ExpectedVersion registration, found $($entries.DisplayVersion)"
    }
    if ((Get-Item $installed).VersionInfo.FileVersionRaw -ne $ExpectedVersion) {
        throw "The installed sunshine.exe does not match $ExpectedVersion"
    }
}

function Get-SunshineSetupLogs {
    $logRoots = @(
        (Join-Path $env:TEMP 'Sunshine\logs\install'),
        (Join-Path $env:WINDIR 'Temp\Sunshine\logs\install')
    ) | Select-Object -Unique

    foreach ($logRoot in $logRoots) {
        Get-ChildItem -LiteralPath $logRoot -Filter '*.log' -File -ErrorAction SilentlyContinue
    }
}

function Assert-ZakoFallback {
    param([string[]]$PreviousLogPaths)

    $logs = @(Get-SunshineSetupLogs |
        Where-Object { $_.FullName -notin $PreviousLogPaths } |
        Sort-Object FullName -Descending)
    if ($logs.Count -eq 0) {
        throw 'The installer did not create a new Sunshine setup log in either runner-user or LocalSystem TEMP.'
    }

    $expected = 'Zako driver installation failed (exit code 50); Sunshine will retain its existing mouse fallback.'
    foreach ($log in $logs) {
        if ((Get-Content -LiteralPath $log.FullName -Raw).Contains($expected)) {
            return
        }
    }
    throw "The expected unsupported-Windows Zako fallback was not recorded in any new setup log: $($logs.FullName -join ', ')"
}

$amd64MsiVersion = Assert-MsiProductVersion -Path 'packages\Sunshine-Windows-AMD64-installer.msi'
$arm64MsiVersion = Assert-MsiProductVersion -Path 'packages\Sunshine-Windows-ARM64-installer.msi'
if ($amd64MsiVersion -ne $arm64MsiVersion) {
    throw "AMD64 and ARM64 MSI ProductVersion values differ: $amd64MsiVersion vs $arm64MsiVersion"
}
# Use the same released AMD64 package first as a standalone MSI and then inside a newer bundle.
$url = 'https://github.com/SunshineStream/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-installer.msi'
Invoke-WebRequest -Uri $url -OutFile release.msi
if ((Get-FileHash release.msi).Hash -ne '1D7FED8BEECD5889DC7FF14CF9F42D6D38F37C3066C13C6C2A5F4E91847E0CCF') {
    throw 'Unexpected release MSI hash'
}
$legacyMsiVersion = Get-MsiProductVersion -Path 'release.msi'
if ($legacyMsiVersion -ne '2026.914.233613') {
    throw "Unexpected legacy MSI ProductVersion: $legacyMsiVersion"
}
[xml]$bundle = Get-Content packages/sunshine-bundle.wxs -Raw
$bundle.Wix.Bundle.Version = '2026.914.2336.13'
$amd64 = $bundle.Wix.Bundle.Chain.MsiPackage | Where-Object Id -eq 'SunshineAMD64'
$amd64.SourceFile = 'release.msi'
$bundle.Save("$PWD\release.wxs")
.\.wix\wix.exe build -arch x86 -ext WixToolset.Bal.wixext -b cmake-build-setup/Release release.wxs -o release.exe
if ($LASTEXITCODE) { exit $LASTEXITCODE }

foreach ($source in 'msi', 'exe') {
    if ($source -eq 'msi') {
        Invoke-Setup -File msiexec.exe -Arguments @('/i', 'release.msi', '/qn', '/norestart', '/l*v', 'msi.log') -Log 'msi.log'
    } else {
        Invoke-Setup -File .\release.exe -Arguments @('-quiet', '-norestart', '-log', 'release.log') -Log 'release.log'
        Assert-SunshineInstalled -ExpectedVersion $bundle.Wix.Bundle.Version
    }
    if ((Get-Item $installed).VersionInfo.FileVersionRaw -le $version) {
        throw 'The release executable must be newer than the PR build'
    }

    $previousSetupLogs = @(Get-SunshineSetupLogs | Select-Object -ExpandProperty FullName)
    Invoke-Setup -File $installer -Arguments @('-quiet', '-norestart', '-log', 'install.log') -Log 'install.log'
    Assert-SunshineInstalled -ExpectedVersion $version
    Assert-ZakoFallback -PreviousLogPaths $previousSetupLogs

    # A second setup must stop before detection, even when the same bundle is installed.
    $guardName = 'Global\SunshineSetup-863ACB3E-6886-44FD-81B7-CBEEDB93B3C1'
    $created = $false
    if ($source -eq 'exe') {
        # Simulate another account's guard. CreateMutexW requests full access to an existing mutex.
        $security = [Security.AccessControl.MutexSecurity]::new()
        $security.AddAccessRule([Security.AccessControl.MutexAccessRule]::new(
            [Security.Principal.WindowsIdentity]::GetCurrent().User, 'Synchronize', 'Allow'
        ))
        $guard = [Threading.MutexAcl]::Create($false, $guardName, [ref]$created, $security)
    } else {
        $guard = [Threading.Mutex]::new($false, $guardName, [ref]$created)
    }
    try {
        if (-not $created) {
            throw 'An existing setup mutex prevented the test from creating its guard'
        }
        Invoke-Setup -File $installer -Arguments @('-quiet', '-log', 'overlap.log') -Log 'overlap.log' -ExpectedExitCode 1618
        if (Select-String -Path overlap.log -SimpleMatch 'Detect begin') {
            throw 'The second setup reached detection'
        }
        # Burn can run detection again during elevated cleanup. i014 confirms the explicit opt-out.
        if (-not (Select-String -Path overlap.log -SimpleMatch 'i014:')) {
            throw 'The second setup did not skip automatic bundle cleanup'
        }
    } finally {
        $guard.Dispose()
    }
    Assert-SunshineInstalled -ExpectedVersion $version

    Invoke-Setup -File $installer -Arguments @('-quiet', '-uninstall', '-norestart', '-log', 'uninstall.log') -Log 'uninstall.log'
    if ((Test-Path $installed) -or (Get-SunshineRegistration)) {
        throw 'Uninstall left the Sunshine executable or a visible registration behind'
    }
}

# Simulate a Foundation Inno installation in a custom path. This exercises the
# first-migration path (no previous MSI product registration), including the
# legacy service, Inno/NSIS uninstall records, and user data preservation.
$foundationRoot = Join-Path $env:ProgramData 'Foundation Sunshine Migration Test'
$foundationTools = Join-Path $foundationRoot 'tools'
$foundationConfig = Join-Path $foundationRoot 'config'
$foundationCredentials = Join-Path $foundationConfig 'credentials'
$foundationCovers = Join-Path $foundationConfig 'covers'
$foundationRegistry = 'HKLM:\SOFTWARE\AlkaidLab\Sunshine'
$innoUninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{B16E5C0D-7B8A-4E3B-9F1A-2D4C6E8F0A1B}_is1'
$nsisUninstallKey64 = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Sunshine'
$nsisUninstallKey32 = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Sunshine'

if (Get-Service -Name SunshineService -ErrorAction SilentlyContinue) {
    throw 'A SunshineService remained after the release-to-PR uninstall tests.'
}
if (Test-Path -LiteralPath $foundationRegistry) {
    throw 'The Foundation install-directory registry key unexpectedly exists before migration testing.'
}

try {
    New-Item -ItemType Directory -Path $foundationTools, $foundationCredentials, $foundationCovers -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'sunshine.exe'), 'foundation-placeholder')
    [IO.File]::WriteAllText((Join-Path $foundationTools 'sunshinesvc.exe'), 'foundation-service-placeholder')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'unins000.exe'), 'inno-uninstaller')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'unins000.dat'), 'inno-uninstaller-data')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'unins000.msg'), 'inno-uninstaller-messages')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'Uninstall.exe'), 'legacy-nsis-uninstaller')

    $configFile = Join-Path $foundationConfig 'sunshine.conf'
    $credentialFixture = Join-Path $foundationCredentials 'migration-fixture.txt'
    $coverFixture = Join-Path $foundationCovers 'cover.png'
    [IO.File]::WriteAllText($configFile, "# Foundation migration fixture" + [Environment]::NewLine)
    [IO.File]::WriteAllText($credentialFixture, 'pairing-data-fixture')
    [IO.File]::WriteAllText($coverFixture, 'cover-data-fixture')
    $configHash = (Get-FileHash -LiteralPath $configFile -Algorithm SHA256).Hash
    $credentialHash = (Get-FileHash -LiteralPath $credentialFixture -Algorithm SHA256).Hash
    $coverHash = (Get-FileHash -LiteralPath $coverFixture -Algorithm SHA256).Hash

    New-Item -Path $foundationRegistry -Force | Out-Null
    New-ItemProperty -Path $foundationRegistry -Name InstallDir -Value $foundationRoot -PropertyType String -Force | Out-Null

    foreach ($key in @($innoUninstallKey, $nsisUninstallKey64, $nsisUninstallKey32)) {
        New-Item -Path $key -Force | Out-Null
        New-ItemProperty -Path $key -Name DisplayName -Value 'Sunshine' -PropertyType String -Force | Out-Null
    }
    New-ItemProperty -Path $innoUninstallKey -Name UninstallString -Value ('"' + (Join-Path $foundationRoot 'unins000.exe') + '"') -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $nsisUninstallKey64 -Name UninstallString -Value ('"' + (Join-Path $foundationRoot 'Uninstall.exe') + '"') -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $nsisUninstallKey32 -Name UninstallString -Value ('"' + (Join-Path $foundationRoot 'Uninstall.exe') + '"') -PropertyType String -Force | Out-Null

    New-Service -Name SunshineService -BinaryPathName ('"' + (Join-Path $foundationTools 'sunshinesvc.exe') + '"') -StartupType Automatic -DisplayName 'Sunshine Service' | Out-Null

    Invoke-Setup -File $installer -Arguments @('-quiet', '-norestart', '-log', 'foundation-migration.log') -Log 'foundation-migration.log'

    $entries = @(Get-SunshineRegistration)
    if ($entries.Count -ne 1 -or $entries[0].DisplayVersion -ne $version.ToString()) {
        throw "Foundation migration left duplicate or missing Sunshine registrations: $($entries.DisplayVersion)"
    }
    $migratedExe = Join-Path $foundationRoot 'sunshine.exe'
    if (-not (Test-Path -LiteralPath $migratedExe) -or (Get-Item $migratedExe).VersionInfo.FileVersionRaw -ne $version) {
        throw 'The unified installer did not upgrade in place to the registered Foundation directory.'
    }
    $service = Get-CimInstance Win32_Service -Filter "Name='SunshineService'"
    if (-not $service -or $service.PathName -notlike ('*' + $foundationTools + '\sunshinesvc.exe*') -or $service.StartMode -ne 'Auto') {
        throw "Foundation service migration did not preserve the install root/startup mode: $($service.PathName)"
    }
    if ((Get-Service -Name SunshineService).Status -ne 'Running') {
        throw 'SunshineService did not start after Foundation migration.'
    }

    foreach ($name in @('unins000.exe', 'unins000.dat', 'unins000.msg', 'Uninstall.exe')) {
        if (Test-Path -LiteralPath (Join-Path $foundationRoot $name)) {
            throw "Legacy uninstaller file was not removed: $name"
        }
    }
    foreach ($key in @($innoUninstallKey, $nsisUninstallKey64, $nsisUninstallKey32)) {
        if (Test-Path -LiteralPath $key) {
            throw "Legacy uninstall registry key was not removed: $key"
        }
    }
    $retainedInstallDir = (Get-ItemProperty -Path $foundationRegistry -Name InstallDir).InstallDir
    if ($retainedInstallDir -ne $foundationRoot) {
        throw 'The Foundation InstallDir migration hint was not retained.'
    }
    if ((Get-FileHash -LiteralPath $configFile -Algorithm SHA256).Hash -ne $configHash -or
        (Get-FileHash -LiteralPath $credentialFixture -Algorithm SHA256).Hash -ne $credentialHash -or
        (Get-FileHash -LiteralPath $coverFixture -Algorithm SHA256).Hash -ne $coverHash) {
        throw 'Foundation config, credentials, or cover data changed during migration.'
    }

    Invoke-Setup -File $installer -Arguments @('-quiet', '-uninstall', '-norestart', '-log', 'foundation-uninstall.log') -Log 'foundation-uninstall.log'
    if (Get-SunshineRegistration) {
        throw 'Foundation migration test uninstall left a visible Sunshine registration.'
    }
    if (Get-Service -Name SunshineService -ErrorAction SilentlyContinue) {
        throw 'Foundation migration test uninstall left SunshineService registered.'
    }
} finally {
    try {
        Invoke-Setup -File $installer -Arguments @('-quiet', '-uninstall', '-norestart', '-log', 'foundation-cleanup.log') -Log 'foundation-cleanup.log'
    } catch {
        Write-Warning "Best-effort Foundation migration test cleanup failed: $($_.Exception.Message)"
    }
    $remainingService = Get-Service -Name SunshineService -ErrorAction SilentlyContinue
    if ($remainingService) {
        if ($remainingService.Status -ne 'Stopped') {
            Stop-Service -Name SunshineService -Force -ErrorAction SilentlyContinue
        }
        & "$env:SystemRoot\System32\sc.exe" delete SunshineService | Out-Null
    }
    foreach ($key in @($innoUninstallKey, $nsisUninstallKey64, $nsisUninstallKey32, $foundationRegistry)) {
        Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $foundationRoot -Recurse -Force -ErrorAction SilentlyContinue
}
 }).Count -gt 0) {
        throw "MSI ProductVersion must contain exactly three numeric fields: '$productVersion' in $Path"
    }

    $major = [int]$parts[0]
    $minor = [int]$parts[1]
    $build = [int]$parts[2]
    if ($major -gt 255 -or $minor -gt 255 -or $build -gt 65535) {
        throw "MSI ProductVersion exceeds Windows Installer limits: '$productVersion' in $Path"
    }
    return $productVersion
}

function Assert-SunshineInstalled {
    param([version]$ExpectedVersion)

    $entries = @(Get-SunshineRegistration)
    if ($entries.Count -ne 1 -or $entries[0].DisplayVersion -ne $ExpectedVersion.ToString()) {
        throw "Expected one visible Sunshine $ExpectedVersion registration, found $($entries.DisplayVersion)"
    }
    if ((Get-Item $installed).VersionInfo.FileVersionRaw -ne $ExpectedVersion) {
        throw "The installed sunshine.exe does not match $ExpectedVersion"
    }
}

function Get-SunshineSetupLogs {
    $logRoots = @(
        (Join-Path $env:TEMP 'Sunshine\logs\install'),
        (Join-Path $env:WINDIR 'Temp\Sunshine\logs\install')
    ) | Select-Object -Unique

    foreach ($logRoot in $logRoots) {
        Get-ChildItem -LiteralPath $logRoot -Filter '*.log' -File -ErrorAction SilentlyContinue
    }
}

function Assert-ZakoFallback {
    param([string[]]$PreviousLogPaths)

    $logs = @(Get-SunshineSetupLogs |
        Where-Object { $_.FullName -notin $PreviousLogPaths } |
        Sort-Object FullName -Descending)
    if ($logs.Count -eq 0) {
        throw 'The installer did not create a new Sunshine setup log in either runner-user or LocalSystem TEMP.'
    }

    $expected = 'Zako driver installation failed (exit code 50); Sunshine will retain its existing mouse fallback.'
    foreach ($log in $logs) {
        if ((Get-Content -LiteralPath $log.FullName -Raw).Contains($expected)) {
            return
        }
    }
    throw "The expected unsupported-Windows Zako fallback was not recorded in any new setup log: $($logs.FullName -join ', ')"
}

# Use the same released AMD64 package first as a standalone MSI and then inside a newer bundle.
$url = 'https://github.com/SunshineStream/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-installer.msi'
Invoke-WebRequest -Uri $url -OutFile release.msi
if ((Get-FileHash release.msi).Hash -ne '1D7FED8BEECD5889DC7FF14CF9F42D6D38F37C3066C13C6C2A5F4E91847E0CCF') {
    throw 'Unexpected release MSI hash'
}
[xml]$bundle = Get-Content packages/sunshine-bundle.wxs -Raw
$bundle.Wix.Bundle.Version = '2026.914.2336.13'
$amd64 = $bundle.Wix.Bundle.Chain.MsiPackage | Where-Object Id -eq 'SunshineAMD64'
$amd64.SourceFile = 'release.msi'
$bundle.Save("$PWD\release.wxs")
.\.wix\wix.exe build -arch x86 -ext WixToolset.Bal.wixext -b cmake-build-setup/Release release.wxs -o release.exe
if ($LASTEXITCODE) { exit $LASTEXITCODE }

foreach ($source in 'msi', 'exe') {
    if ($source -eq 'msi') {
        Invoke-Setup -File msiexec.exe -Arguments @('/i', 'release.msi', '/qn', '/norestart', '/l*v', 'msi.log') -Log 'msi.log'
    } else {
        Invoke-Setup -File .\release.exe -Arguments @('-quiet', '-norestart', '-log', 'release.log') -Log 'release.log'
        Assert-SunshineInstalled -ExpectedVersion $bundle.Wix.Bundle.Version
    }
    if ((Get-Item $installed).VersionInfo.FileVersionRaw -le $version) {
        throw 'The release executable must be newer than the PR build'
    }

    $previousSetupLogs = @(Get-SunshineSetupLogs | Select-Object -ExpandProperty FullName)
    Invoke-Setup -File $installer -Arguments @('-quiet', '-norestart', '-log', 'install.log') -Log 'install.log'
    Assert-SunshineInstalled -ExpectedVersion $version
    Assert-ZakoFallback -PreviousLogNames $previousSetupLogs

    # A second setup must stop before detection, even when the same bundle is installed.
    $guardName = 'Global\SunshineSetup-863ACB3E-6886-44FD-81B7-CBEEDB93B3C1'
    $created = $false
    if ($source -eq 'exe') {
        # Simulate another account's guard. CreateMutexW requests full access to an existing mutex.
        $security = [Security.AccessControl.MutexSecurity]::new()
        $security.AddAccessRule([Security.AccessControl.MutexAccessRule]::new(
            [Security.Principal.WindowsIdentity]::GetCurrent().User, 'Synchronize', 'Allow'
        ))
        $guard = [Threading.MutexAcl]::Create($false, $guardName, [ref]$created, $security)
    } else {
        $guard = [Threading.Mutex]::new($false, $guardName, [ref]$created)
    }
    try {
        if (-not $created) {
            throw 'An existing setup mutex prevented the test from creating its guard'
        }
        Invoke-Setup -File $installer -Arguments @('-quiet', '-log', 'overlap.log') -Log 'overlap.log' -ExpectedExitCode 1618
        if (Select-String -Path overlap.log -SimpleMatch 'Detect begin') {
            throw 'The second setup reached detection'
        }
        # Burn can run detection again during elevated cleanup. i014 confirms the explicit opt-out.
        if (-not (Select-String -Path overlap.log -SimpleMatch 'i014:')) {
            throw 'The second setup did not skip automatic bundle cleanup'
        }
    } finally {
        $guard.Dispose()
    }
    Assert-SunshineInstalled -ExpectedVersion $version

    Invoke-Setup -File $installer -Arguments @('-quiet', '-uninstall', '-norestart', '-log', 'uninstall.log') -Log 'uninstall.log'
    if ((Test-Path $installed) -or (Get-SunshineRegistration)) {
        throw 'Uninstall left the Sunshine executable or a visible registration behind'
    }
}

# Simulate a Foundation Inno installation in a custom path. This exercises the
# first-migration path (no previous MSI product registration), including the
# legacy service, Inno/NSIS uninstall records, and user data preservation.
$foundationRoot = Join-Path $env:ProgramData 'Foundation Sunshine Migration Test'
$foundationTools = Join-Path $foundationRoot 'tools'
$foundationConfig = Join-Path $foundationRoot 'config'
$foundationCredentials = Join-Path $foundationConfig 'credentials'
$foundationCovers = Join-Path $foundationConfig 'covers'
$foundationRegistry = 'HKLM:\SOFTWARE\AlkaidLab\Sunshine'
$innoUninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{B16E5C0D-7B8A-4E3B-9F1A-2D4C6E8F0A1B}_is1'
$nsisUninstallKey64 = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Sunshine'
$nsisUninstallKey32 = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Sunshine'

if (Get-Service -Name SunshineService -ErrorAction SilentlyContinue) {
    throw 'A SunshineService remained after the release-to-PR uninstall tests.'
}
if (Test-Path -LiteralPath $foundationRegistry) {
    throw 'The Foundation install-directory registry key unexpectedly exists before migration testing.'
}

try {
    New-Item -ItemType Directory -Path $foundationTools, $foundationCredentials, $foundationCovers -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'sunshine.exe'), 'foundation-placeholder')
    [IO.File]::WriteAllText((Join-Path $foundationTools 'sunshinesvc.exe'), 'foundation-service-placeholder')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'unins000.exe'), 'inno-uninstaller')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'unins000.dat'), 'inno-uninstaller-data')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'unins000.msg'), 'inno-uninstaller-messages')
    [IO.File]::WriteAllText((Join-Path $foundationRoot 'Uninstall.exe'), 'legacy-nsis-uninstaller')

    $configFile = Join-Path $foundationConfig 'sunshine.conf'
    $credentialFixture = Join-Path $foundationCredentials 'migration-fixture.txt'
    $coverFixture = Join-Path $foundationCovers 'cover.png'
    [IO.File]::WriteAllText($configFile, "# Foundation migration fixture" + [Environment]::NewLine)
    [IO.File]::WriteAllText($credentialFixture, 'pairing-data-fixture')
    [IO.File]::WriteAllText($coverFixture, 'cover-data-fixture')
    $configHash = (Get-FileHash -LiteralPath $configFile -Algorithm SHA256).Hash
    $credentialHash = (Get-FileHash -LiteralPath $credentialFixture -Algorithm SHA256).Hash
    $coverHash = (Get-FileHash -LiteralPath $coverFixture -Algorithm SHA256).Hash

    New-Item -Path $foundationRegistry -Force | Out-Null
    New-ItemProperty -Path $foundationRegistry -Name InstallDir -Value $foundationRoot -PropertyType String -Force | Out-Null

    foreach ($key in @($innoUninstallKey, $nsisUninstallKey64, $nsisUninstallKey32)) {
        New-Item -Path $key -Force | Out-Null
        New-ItemProperty -Path $key -Name DisplayName -Value 'Sunshine' -PropertyType String -Force | Out-Null
    }
    New-ItemProperty -Path $innoUninstallKey -Name UninstallString -Value ('"' + (Join-Path $foundationRoot 'unins000.exe') + '"') -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $nsisUninstallKey64 -Name UninstallString -Value ('"' + (Join-Path $foundationRoot 'Uninstall.exe') + '"') -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $nsisUninstallKey32 -Name UninstallString -Value ('"' + (Join-Path $foundationRoot 'Uninstall.exe') + '"') -PropertyType String -Force | Out-Null

    New-Service -Name SunshineService -BinaryPathName ('"' + (Join-Path $foundationTools 'sunshinesvc.exe') + '"') -StartupType Automatic -DisplayName 'Sunshine Service' | Out-Null

    Invoke-Setup -File $installer -Arguments @('-quiet', '-norestart', '-log', 'foundation-migration.log') -Log 'foundation-migration.log'

    $entries = @(Get-SunshineRegistration)
    if ($entries.Count -ne 1 -or $entries[0].DisplayVersion -ne $version.ToString()) {
        throw "Foundation migration left duplicate or missing Sunshine registrations: $($entries.DisplayVersion)"
    }
    $migratedExe = Join-Path $foundationRoot 'sunshine.exe'
    if (-not (Test-Path -LiteralPath $migratedExe) -or (Get-Item $migratedExe).VersionInfo.FileVersionRaw -ne $version) {
        throw 'The unified installer did not upgrade in place to the registered Foundation directory.'
    }
    $service = Get-CimInstance Win32_Service -Filter "Name='SunshineService'"
    if (-not $service -or $service.PathName -notlike ('*' + $foundationTools + '\sunshinesvc.exe*') -or $service.StartMode -ne 'Auto') {
        throw "Foundation service migration did not preserve the install root/startup mode: $($service.PathName)"
    }
    if ((Get-Service -Name SunshineService).Status -ne 'Running') {
        throw 'SunshineService did not start after Foundation migration.'
    }

    foreach ($name in @('unins000.exe', 'unins000.dat', 'unins000.msg', 'Uninstall.exe')) {
        if (Test-Path -LiteralPath (Join-Path $foundationRoot $name)) {
            throw "Legacy uninstaller file was not removed: $name"
        }
    }
    foreach ($key in @($innoUninstallKey, $nsisUninstallKey64, $nsisUninstallKey32)) {
        if (Test-Path -LiteralPath $key) {
            throw "Legacy uninstall registry key was not removed: $key"
        }
    }
    $retainedInstallDir = (Get-ItemProperty -Path $foundationRegistry -Name InstallDir).InstallDir
    if ($retainedInstallDir -ne $foundationRoot) {
        throw 'The Foundation InstallDir migration hint was not retained.'
    }
    if ((Get-FileHash -LiteralPath $configFile -Algorithm SHA256).Hash -ne $configHash -or
        (Get-FileHash -LiteralPath $credentialFixture -Algorithm SHA256).Hash -ne $credentialHash -or
        (Get-FileHash -LiteralPath $coverFixture -Algorithm SHA256).Hash -ne $coverHash) {
        throw 'Foundation config, credentials, or cover data changed during migration.'
    }

    Invoke-Setup -File $installer -Arguments @('-quiet', '-uninstall', '-norestart', '-log', 'foundation-uninstall.log') -Log 'foundation-uninstall.log'
    if (Get-SunshineRegistration) {
        throw 'Foundation migration test uninstall left a visible Sunshine registration.'
    }
    if (Get-Service -Name SunshineService -ErrorAction SilentlyContinue) {
        throw 'Foundation migration test uninstall left SunshineService registered.'
    }
} finally {
    try {
        Invoke-Setup -File $installer -Arguments @('-quiet', '-uninstall', '-norestart', '-log', 'foundation-cleanup.log') -Log 'foundation-cleanup.log'
    } catch {
        Write-Warning "Best-effort Foundation migration test cleanup failed: $($_.Exception.Message)"
    }
    $remainingService = Get-Service -Name SunshineService -ErrorAction SilentlyContinue
    if ($remainingService) {
        if ($remainingService.Status -ne 'Stopped') {
            Stop-Service -Name SunshineService -Force -ErrorAction SilentlyContinue
        }
        & "$env:SystemRoot\System32\sc.exe" delete SunshineService | Out-Null
    }
    foreach ($key in @($innoUninstallKey, $nsisUninstallKey64, $nsisUninstallKey32, $foundationRegistry)) {
        Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $foundationRoot -Recurse -Force -ErrorAction SilentlyContinue
}
