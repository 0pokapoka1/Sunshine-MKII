param(
    [Parameter(Mandatory=$true)]
    [ValidateSet("add", "remove")]
    [string]$Action,
    [string]$InstallRoot,
    [string]$RegistryPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment"
)

$ErrorActionPreference = "Stop"
try {
    if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
        $scriptFile = $MyInvocation.MyCommand.Path
        if ([string]::IsNullOrWhiteSpace($scriptFile)) { throw "Cannot determine the installer script path for the default install root." }
        $InstallRoot = Split-Path -Parent (Split-Path -Parent $scriptFile)
    }
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    if ($RegistryPath -match '^HKLM:\\(.+)$') {
        $hive = [Microsoft.Win32.RegistryHive]::LocalMachine
        $subKeyPath = $Matches[1]
    } elseif ($RegistryPath -match '^HKCU:\\(.+)$') {
        $hive = [Microsoft.Win32.RegistryHive]::CurrentUser
        $subKeyPath = $Matches[1]
    } else {
        throw "RegistryPath must use HKLM:\ or HKCU:\."
    }

    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, [Microsoft.Win32.RegistryView]::Default)
    try {
        $key = $baseKey.OpenSubKey($subKeyPath, $true)
        if ($null -eq $key) { throw "PATH registry key does not exist: $RegistryPath" }
        try {
            $value = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($null -eq $value -or $value -isnot [string]) {
                throw "The PATH registry value is missing or is not a string. No changes were made."
            }
            $kind = $key.GetValueKind("Path")
            if ($kind -notin @([Microsoft.Win32.RegistryValueKind]::String, [Microsoft.Win32.RegistryValueKind]::ExpandString)) {
                throw "Unsupported PATH registry value type: $kind. No changes were made."
            }

            $managed = @($InstallRoot, (Join-Path $InstallRoot "tools"))
            $parts = $value.Split([char[]]@(';'))
            $normalize = {
                param([string]$entry)
                $candidate = [Environment]::ExpandEnvironmentVariables($entry.Trim().Trim('"'))
                try { [System.IO.Path]::GetFullPath($candidate).TrimEnd('\').ToLowerInvariant() }
                catch { $candidate.TrimEnd('\').ToLowerInvariant() }
            }

            if ($Action -eq "add") {
                foreach ($directory in $managed) {
                    $normalized = & $normalize $directory
                    $exists = $false
                    foreach ($part in $parts) {
                        if (-not [string]::IsNullOrWhiteSpace($part) -and (& $normalize $part) -eq $normalized) {
                            $exists = $true
                            break
                        }
                    }
                    if (-not $exists) { $parts += $directory }
                }
            } else {
                $managedNormalized = @($managed | ForEach-Object { & $normalize $_ })
                $parts = @($parts | Where-Object {
                    if ([string]::IsNullOrWhiteSpace($_)) { return $true }
                    $normalized = & $normalize $_
                    return ($managedNormalized -notcontains $normalized)
                })
            }

            $newValue = $parts -join ';'
            if ($newValue -cne $value) {
                $currentBeforeWrite = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if ($currentBeforeWrite -cne $value) {
                    throw "PATH changed concurrently; refusing to overwrite the newer value."
                }
                try {
                    $key.SetValue("Path", $newValue, $kind)
                    $key.Flush()
                    $verify = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    if ($verify -cne $newValue) { throw "PATH verification failed after registry write." }
                    if ($key.GetValueKind("Path") -ne $kind) { throw "PATH registry value type changed unexpectedly." }
                } catch {
                    $writeFailure = $_.Exception.Message
                    try {
                        $currentAfterFailure = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                        if ($currentAfterFailure -ceq $newValue) {
                            $key.SetValue("Path", $value, $kind)
                            $key.Flush()
                            $restored = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                            if ($restored -cne $value) { throw "Rollback verification failed." }
                        } elseif ($currentAfterFailure -cne $value) {
                            throw "PATH was changed by another process; the external value was preserved."
                        }
                    } catch {
                        throw "PATH update failed ($writeFailure); rollback could not be confirmed: $($_.Exception.Message)"
                    }
                    throw "PATH update failed; the original value was preserved: $writeFailure"
                }
            }
        } finally {
            $key.Dispose()
        }
    } finally {
        $baseKey.Dispose()
    }

    Write-Output "System PATH $Action operation completed."
    exit 0
} catch {
    Write-Error "System PATH was not safely updated: $($_.Exception.Message)"
    exit 1
}
