param(
    [Parameter(Mandatory=$true)]
    [ValidateSet("add", "remove")]
    [string]$Action,
    [string]$InstallRoot = (Split-Path -Parent $PSScriptRoot),
    [string]$RegistryPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment"
)

$ErrorActionPreference = "Stop"
try {
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $RegistryPath)) {
        throw "PATH registry key does not exist: $RegistryPath"
    }

    $key = Get-Item -LiteralPath $RegistryPath -ErrorAction Stop
    $value = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    if ($null -eq $value -or $value -isnot [string]) {
        throw "The PATH registry value is missing or is not a string. No changes were made."
    }
    $kind = $key.GetValueKind("Path")
    if ($kind -notin @([Microsoft.Win32.RegistryValueKind]::String, [Microsoft.Win32.RegistryValueKind]::ExpandString)) {
        throw "Unsupported PATH registry value type: $kind. No changes were made."
    }

    $managed = @($InstallRoot, (Join-Path $InstallRoot "tools"))
    $parts = @($value -split ';' | ForEach-Object { $_.Trim() })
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
                if ($part -and (& $normalize $part) -eq $normalized) { $exists = $true; break }
            }
            if (-not $exists) { $parts += $directory }
        }
    } else {
        $managedNormalized = @($managed | ForEach-Object { & $normalize $_ })
        $parts = @($parts | Where-Object {
            if (-not $_) { return $false }
            $normalized = & $normalize $_
            return $managedNormalized -notcontains $normalized
        })
    }

    $newValue = ($parts | Where-Object { $_ -ne "" }) -join ';'
    if ($newValue -ne $value) {
        Set-ItemProperty -LiteralPath $RegistryPath -Name Path -Value $newValue -ErrorAction Stop
        $verify = (Get-Item -LiteralPath $RegistryPath).GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($verify -cne $newValue) {
            throw "PATH verification failed after registry write."
        }
        if ((Get-Item -LiteralPath $RegistryPath).GetValueKind("Path") -ne $kind) {
            throw "PATH registry value type changed unexpectedly."
        }
    }
    Write-Output "System PATH $Action operation completed."
    exit 0
} catch {
    Write-Error "System PATH was not safely updated: $($_.Exception.Message)"
    exit 1
}
