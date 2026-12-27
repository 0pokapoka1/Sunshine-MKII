[Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    "PSUseShouldProcessForStateChangingFunctions",
    "",
    Justification = "This elevated installer performs service replacement as a verified transaction; WhatIf would leave the service and rollback state inconsistent."
)]
param(
    [string]$InstallRoot,
    [switch]$Finalize
)
$ErrorActionPreference = "Stop"
$serviceName = "SunshineService"
$legacyName = "sunshinesvc"
$serviceBin = $null
$stateDir = Join-Path $env:ProgramData "LizardByte\Sunshine"
$stateFile = Join-Path $stateDir "service_start_type.txt"
$previousConfiguration = $null
$legacyConfiguration = $null
$previousWasRunning = $false
$createdService = $false

function Invoke-Sc {
    param([string[]]$Arguments)
    & "$env:SystemRoot\System32\sc.exe" @Arguments
    if ($LASTEXITCODE -ne 0) { throw "sc.exe $($Arguments -join ' ') failed with exit code $LASTEXITCODE" }
}
function Get-ServiceState {
    param([string]$Name)
    $output = & "$env:SystemRoot\System32\sc.exe" query $Name 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    $match = [regex]::Match(($output -join [Environment]::NewLine), 'STATE\s*:\s*\d+\s+([A-Z_]+)')
    if (-not $match.Success) { throw "Could not determine the state of service $Name." }
    return $match.Groups[1].Value
}
function Stop-ServiceOnly {
    param([string]$Name)
    $state = Get-ServiceState $Name
    if ($null -eq $state -or $state -eq "STOPPED") { return }
    & "$env:SystemRoot\System32\sc.exe" stop $Name | Out-Null
    if ($LASTEXITCODE -ne 0 -and (Get-ServiceState $Name) -ne "STOPPED") {
        throw "Could not stop service $Name."
    }
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-ServiceState $Name) -ne "STOPPED") {
        if ((Get-Date) -ge $deadline) { throw "Timed out waiting for service $Name to stop." }
        Start-Sleep -Milliseconds 500
    }
}
function Stop-AndRemoveService {
    param([string]$Name)
    Stop-ServiceOnly -Name $Name
    if ($null -eq (Get-ServiceState $Name)) { return }
    Invoke-Sc @("delete", $Name)
    $deadline = (Get-Date).AddSeconds(30)
    while ($null -ne (Get-ServiceState $Name)) {
        if ((Get-Date) -ge $deadline) { throw "Timed out waiting for service $Name to be deleted." }
        Start-Sleep -Milliseconds 500
    }
}
function Get-ServiceConfiguration {
    param([string]$Name)
    $output = & "$env:SystemRoot\System32\sc.exe" qc $Name 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Could not query service configuration for $Name." }
    $text = $output -join [Environment]::NewLine
    $binaryMatch = [regex]::Match($text, 'BINARY_PATH_NAME\s*:\s*(.+)')
    $startMatch = [regex]::Match($text, 'START_TYPE\s*:\s*(\d+)')
    if (-not $binaryMatch.Success -or -not $startMatch.Success) {
        throw "Service configuration for $Name is incomplete."
    }
    $serviceRegistryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    $delayedStart = $false
    if (Test-Path -LiteralPath $serviceRegistryPath) {
        $delayedValue = (Get-ItemProperty -LiteralPath $serviceRegistryPath -Name DelayedAutoStart -ErrorAction SilentlyContinue).DelayedAutoStart
        $delayedStart = ([int]$delayedValue -eq 1)
    }
    return @{ BinaryPath = $binaryMatch.Groups[1].Value.Trim().Trim('"'); StartCode = $startMatch.Groups[1].Value; Text = $text; DelayedAutoStart = $delayedStart }
}
function Get-SavedStartType {
    $candidates = @(
        $stateFile,
        (Join-Path $env:LOCALAPPDATA "LizardByte\Sunshine\service_start_type.txt"),
        (Join-Path $env:SystemRoot "System32\config\systemprofile\AppData\Local\LizardByte\Sunshine\service_start_type.txt")
    ) | Select-Object -Unique
    $found = @()
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $saved = (Get-Content -LiteralPath $candidate -Raw).Trim()
            if ($saved -notin @("2-delayed", "2", "3", "4")) {
                throw "Invalid saved service start type in $candidate. The file was retained."
            }
            $found += @{ Value = $saved; Source = $candidate }
        }
    }
    if ($found.Count -eq 0) { return @{ Value = "demand"; Sources = @(); Found = $false } }
    $selected = $found[0]
    $conflicts = @($found | Where-Object { $_.Value -ne $selected.Value })
    if ($conflicts.Count -gt 0) {
        Write-Warning "Conflicting legacy service start-type files were found; using the highest-priority value '$($selected.Value)' and retaining all state files for recovery."
        return @{ Value = $selected.Value; Sources = @(); Found = $true }
    }
    $sources = @($found | ForEach-Object { $_.Source })
    return @{ Value = $selected.Value; Sources = $sources; Found = $true }
}

try {
    if ([string]::IsNullOrWhiteSpace($env:ProgramData)) { throw "ProgramData is not defined." }
    if ($Finalize) {
        $savedState = Get-SavedStartType
        foreach ($source in $savedState.Sources) {
            Remove-Item -LiteralPath $source -Force -ErrorAction Stop
        }
        Write-Output "Saved service startup state finalized."
        exit 0
    }
    if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
        $scriptFile = $MyInvocation.MyCommand.Path
        if ([string]::IsNullOrWhiteSpace($scriptFile)) { throw "Cannot determine the service script path for the default install root." }
        $InstallRoot = Split-Path -Parent (Split-Path -Parent $scriptFile)
    }
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
    $serviceBin = Join-Path $InstallRoot "tools\sunshinesvc.exe"
    if (-not (Test-Path -LiteralPath $serviceBin -PathType Leaf)) {
        throw "Required service executable is missing: $serviceBin"
    }
    if ([string]::IsNullOrWhiteSpace($env:ProgramData)) { throw "ProgramData is not defined." }
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null

    # Capture the existing service configuration before choosing its startup
    # mode. WiX stops the service transactionally before replacing locked files;
    # on first migration from Foundation there may be no saved-state file yet.
    $existing = Get-ServiceState $serviceName
    if ($null -ne $existing) {
        $previousConfiguration = Get-ServiceConfiguration -Name $serviceName
        $previousWasRunning = ($existing -eq "RUNNING")
    }
    $legacyInitialState = Get-ServiceState $legacyName
    if ($null -ne $legacyInitialState) {
        $legacyConfiguration = Get-ServiceConfiguration -Name $legacyName
    }

    $saved = Get-SavedStartType
    if ($saved.Found) {
        $savedStartType = $saved.Value
    } elseif ($null -ne $previousConfiguration) {
        $savedStartType = switch ($previousConfiguration.StartCode) {
            "2" { if ($previousConfiguration.DelayedAutoStart) { "2-delayed" } else { "2" } }
            "3" { "3" }
            "4" { "4" }
            default { throw "Unsupported previous service start type: $($previousConfiguration.StartCode)" }
        }
    } elseif ($null -ne $legacyConfiguration) {
        $savedStartType = switch ($legacyConfiguration.StartCode) {
            "2" { if ($legacyConfiguration.DelayedAutoStart) { "2-delayed" } else { "2" } }
            "3" { "3" }
            "4" { "4" }
            default { throw "Unsupported previous legacy service start type: $($legacyConfiguration.StartCode)" }
        }
    } else {
        $savedStartType = "3"
    }
    $startType = switch ($savedStartType) {
        "2-delayed" { "delayed-auto" }
        "2" { "auto" }
        "3" { "demand" }
        "4" { "disabled" }
        default { throw "Unsupported saved service start type: $savedStartType" }
    }

    # Keep the legacy service registration until the replacement has been
    # configured, started, and verified. Removing it first made a failed
    # upgrade capable of leaving the machine without its previous service.
    $legacyWasRunning = ($legacyInitialState -eq "RUNNING")
    if ($null -ne $legacyInitialState) {
        Stop-ServiceOnly -Name $legacyName
    }

    if ($null -ne $existing) {
        if ($existing -ne "STOPPED") {
            & "$env:SystemRoot\System32\sc.exe" stop $serviceName | Out-Null
            if ($LASTEXITCODE -ne 0 -and (Get-ServiceState $serviceName) -ne "STOPPED") {
                throw "Could not stop existing service $serviceName."
            }
            $deadline = (Get-Date).AddSeconds(30)
            while ((Get-ServiceState $serviceName) -ne "STOPPED") {
                if ((Get-Date) -ge $deadline) { throw "Timed out waiting for $serviceName to stop." }
                Start-Sleep -Milliseconds 500
            }
        }
        Invoke-Sc @("config", $serviceName, "binPath=", ('"' + $serviceBin + '"'), "start=", $startType)
    } else {
        Invoke-Sc @("create", $serviceName, "binPath=", ('"' + $serviceBin + '"'), "start=", $startType, "DisplayName=", "Sunshine Service")
        $createdService = $true
    }

    Invoke-Sc @("description", $serviceName, "Sunshine is a self-hosted game stream host for Moonlight.")
    $configuration = Get-ServiceConfiguration -Name $serviceName
    if (-not [string]::Equals($configuration.BinaryPath, $serviceBin, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Service binary path verification failed. Expected '$serviceBin', got '$($configuration.BinaryPath)'."
    }
    $expectedStartCode = switch ($startType) {
        { $_ -in @("auto", "delayed-auto") } { "2" }
        "demand" { "3" }
        "disabled" { "4" }
    }
    if ($configuration.StartCode -ne $expectedStartCode) {
        throw "Service start type verification failed. Expected code $expectedStartCode, got $($configuration.StartCode)."
    }
    if ($startType -eq "delayed-auto" -and $configuration.Text -notmatch '\(DELAYED\)') {
        throw "Delayed automatic service startup was not applied."
    }
    if ($startType -ne "disabled") {
        & "$env:SystemRoot\System32\sc.exe" start $serviceName | Out-Null
        if ($LASTEXITCODE -ne 0 -and (Get-ServiceState $serviceName) -ne "RUNNING") {
            throw "Could not start $serviceName."
        }
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-ServiceState $serviceName) -ne "RUNNING") {
            if ((Get-Date) -ge $deadline) { throw "Timed out waiting for $serviceName to start." }
            Start-Sleep -Milliseconds 500
        }
    }

    # The replacement is now verified and running (or intentionally disabled).
    # Remove the stopped legacy registration only as post-commit cleanup. A
    # cleanup failure is non-fatal: keep the legacy service stopped and retain
    # the working replacement rather than rolling back a successful install.
    if ($null -ne $legacyInitialState) {
        try {
            Stop-AndRemoveService -Name $legacyName
        } catch {
            Write-Warning "The replacement service is ready, but legacy service cleanup was incomplete: $($_.Exception.Message). The legacy service was left stopped for manual cleanup."
        }
    }

    if ($startType -eq "disabled") { Write-Output "$serviceName installed; its disabled startup state was preserved." } else { Write-Output "$serviceName installed and running." }
    exit 0
} catch {
    $failureMessage = $_.Exception.Message

    if ($createdService) {
        try {
            Stop-AndRemoveService -Name $serviceName
        } catch {
            Write-Warning "The newly created service could not be rolled back cleanly: $($_.Exception.Message)"
        }
    } elseif ($null -ne $previousConfiguration) {
        try {
            $currentState = Get-ServiceState $serviceName
            if ($null -eq $currentState) { throw "The previous SunshineService disappeared during installation." }
            if ($currentState -ne "STOPPED") {
                & "$env:SystemRoot\System32\sc.exe" stop $serviceName | Out-Null
                if ($LASTEXITCODE -ne 0 -and (Get-ServiceState $serviceName) -ne "STOPPED") {
                    throw "Could not stop the reconfigured service for rollback."
                }
                $deadline = (Get-Date).AddSeconds(30)
                while ((Get-ServiceState $serviceName) -ne "STOPPED") {
                    if ((Get-Date) -ge $deadline) { throw "Timed out stopping the reconfigured service for rollback." }
                    Start-Sleep -Milliseconds 500
                }
            }

            $restoreStartType = switch ($previousConfiguration.StartCode) {
                "0" { "boot" }
                "1" { "system" }
                "2" { if ($previousConfiguration.Text -match '\(DELAYED\)') { "delayed-auto" } else { "auto" } }
                "3" { "demand" }
                "4" { "disabled" }
                default { throw "Unsupported previous service start type: $($previousConfiguration.StartCode)" }
            }
            Invoke-Sc @("config", $serviceName, "binPath=", ('"' + $previousConfiguration.BinaryPath + '"'), "start=", $restoreStartType)
            $restoredConfiguration = Get-ServiceConfiguration -Name $serviceName
            if (-not [string]::Equals($restoredConfiguration.BinaryPath, $previousConfiguration.BinaryPath, [StringComparison]::OrdinalIgnoreCase) -or $restoredConfiguration.StartCode -ne $previousConfiguration.StartCode) {
                throw "Previous service configuration could not be verified after rollback."
            }
            if ($previousWasRunning) {
                & "$env:SystemRoot\System32\sc.exe" start $serviceName | Out-Null
                if ($LASTEXITCODE -ne 0 -and (Get-ServiceState $serviceName) -ne "RUNNING") {
                    throw "Could not restart the previous SunshineService after rollback."
                }
                $deadline = (Get-Date).AddSeconds(30)
                while ((Get-ServiceState $serviceName) -ne "RUNNING") {
                    if ((Get-Date) -ge $deadline) { throw "Timed out restarting the previous SunshineService after rollback." }
                    Start-Sleep -Milliseconds 500
                }
            }
        } catch {
            Write-Warning "The previous SunshineService configuration could not be fully restored: $($_.Exception.Message)"
        }
    }

    # If the replacement failed before commit, restore the legacy service's
    # previous running state. Its registration and start configuration were
    # deliberately retained above so this recovery remains possible.
    if ($legacyWasRunning) {
        try {
            $legacyState = Get-ServiceState $legacyName
            if ($null -ne $legacyState -and $legacyState -ne "RUNNING") {
                & "$env:SystemRoot\System32\sc.exe" start $legacyName | Out-Null
                if ($LASTEXITCODE -ne 0 -and (Get-ServiceState $legacyName) -ne "RUNNING") {
                    throw "Could not restart legacy service $legacyName."
                }
                $deadline = (Get-Date).AddSeconds(30)
                while ((Get-ServiceState $legacyName) -ne "RUNNING") {
                    if ((Get-Date) -ge $deadline) { throw "Timed out restarting legacy service $legacyName." }
                    Start-Sleep -Milliseconds 500
                }
            }
        } catch {
            Write-Warning "The legacy service could not be restored to its previous running state: $($_.Exception.Message)"
        }
    }

    Write-Error "Service installation failed: $failureMessage"
    exit 1
}
