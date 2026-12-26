param(
    [string]$InstallRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)

$ErrorActionPreference = "Stop"
$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$ConfigDir = Join-Path $InstallRoot "config"

function Invoke-Icacls {
    param([string[]]$Arguments)
    & "$env:SystemRoot\System32\icacls.exe" @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "icacls failed with exit code $LASTEXITCODE: $($Arguments -join ' ')"
    }
}

function Get-FileHashValue {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Move-FileSafely {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) { return }
    if (Test-Path -LiteralPath $Destination) {
        if ((Get-FileHashValue $Source) -eq (Get-FileHashValue $Destination)) {
            Remove-Item -LiteralPath $Source -Force
        } else {
            Write-Warning "Preserving conflicting legacy file; destination was not overwritten: $Source"
        }
        return
    }

    $temp = "$Destination.migrating-$([guid]::NewGuid().ToString('N'))"
    try {
        Copy-Item -LiteralPath $Source -Destination $temp
        if ((Get-FileHashValue $Source) -ne (Get-FileHashValue $temp)) {
            throw "Copied file verification failed: $Source"
        }
        Move-Item -LiteralPath $temp -Destination $Destination
        if ((Get-FileHashValue $Source) -ne (Get-FileHashValue $Destination)) {
            throw "Destination verification failed: $Destination"
        }
        Remove-Item -LiteralPath $Source -Force
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}

function Merge-DirectorySafely {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) { return $true }
    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    }

    $complete = $true
    $entries = Get-ChildItem -LiteralPath $Source -Force -Recurse
    foreach ($entry in $entries) {
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-Warning "Preserving directory containing a reparse point: $($entry.FullName)"
            $complete = $false
            continue
        }
        $relative = $entry.FullName.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $target = Join-Path $Destination $relative
        if ($entry.PSIsContainer) {
            if (-not (Test-Path -LiteralPath $target)) {
                New-Item -ItemType Directory -Path $target -Force | Out-Null
            }
            continue
        }

        if (Test-Path -LiteralPath $target) {
            if ((Get-FileHashValue $entry.FullName) -eq (Get-FileHashValue $target)) {
                Remove-Item -LiteralPath $entry.FullName -Force
            } else {
                Write-Warning "Preserving conflicting legacy file: $($entry.FullName)"
                $complete = $false
            }
            continue
        }

        $targetDir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $targetDir)) {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        }
        $temp = "$target.migrating-$([guid]::NewGuid().ToString('N'))"
        try {
            Copy-Item -LiteralPath $entry.FullName -Destination $temp
            if ((Get-FileHashValue $entry.FullName) -ne (Get-FileHashValue $temp)) {
                throw "Copied file verification failed: $($entry.FullName)"
            }
            Move-Item -LiteralPath $temp -Destination $target
            if ((Get-FileHashValue $entry.FullName) -ne (Get-FileHashValue $target)) {
                throw "Destination verification failed: $target"
            }
            Remove-Item -LiteralPath $entry.FullName -Force
        } finally {
            if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
        }
    }

    if ($complete) {
        $remaining = Get-ChildItem -LiteralPath $Source -Force -Recurse
        if ($remaining.Count -eq 0) {
            Remove-Item -LiteralPath $Source -Force -Recurse
        } else {
            $complete = $false
        }
    }
    return $complete
}

try {
    if (-not (Test-Path -LiteralPath $InstallRoot -PathType Container)) {
        throw "Install root does not exist: $InstallRoot"
    }
    if (-not (Test-Path -LiteralPath $ConfigDir)) {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    }

    foreach ($name in @("apps.json", "sunshine.conf", "sunshine_state.json")) {
        Move-FileSafely -Source (Join-Path $InstallRoot $name) -Destination (Join-Path $ConfigDir $name)
    }

    $credentialsComplete = Merge-DirectorySafely -Source (Join-Path $InstallRoot "credentials") -Destination (Join-Path $ConfigDir "credentials")
    $coversComplete = Merge-DirectorySafely -Source (Join-Path $InstallRoot "covers") -Destination (Join-Path $ConfigDir "covers")

    $appsFile = Join-Path $ConfigDir "apps.json"
    if (Test-Path -LiteralPath $appsFile -PathType Leaf) {
        $original = [System.IO.File]::ReadAllText($appsFile)
        $updated = $original.Replace('./covers/', './config/covers/').Replace('.\/covers\/', './config/covers/')
        if ($coversComplete -and (Test-Path -LiteralPath (Join-Path $ConfigDir "covers") -PathType Container) -and $updated -ne $original) {
            $temp = "$appsFile.migrating-$([guid]::NewGuid().ToString('N'))"
            try {
                [System.IO.File]::WriteAllText($temp, $updated, (New-Object System.Text.UTF8Encoding($false)))
                [System.IO.File]::Replace($temp, $appsFile, $null)
            } finally {
                if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
            }
        }
    }

    function Set-CredentialsAcl {
        param([string]$Path)
        Invoke-Icacls @($Path, "/reset", "/T", "/C")
        Invoke-Icacls @($Path, "/inheritance:r", "/T", "/C")
        Invoke-Icacls @($Path, "/grant:r", "*S-1-5-18:(OI)(CI)(F)", "*S-1-5-32-544:(OI)(CI)(F)", "/T", "/C")
        Invoke-Icacls @($Path, "/remove:g", "*S-1-5-32-545", "/T", "/C")
    }

    $credentials = Join-Path $ConfigDir "credentials"
    if (Test-Path -LiteralPath $credentials -PathType Container) {
        Set-CredentialsAcl -Path $credentials
    }
    $legacyCredentials = Join-Path $InstallRoot "credentials"
    if (Test-Path -LiteralPath $legacyCredentials -PathType Container) {
        Set-CredentialsAcl -Path $legacyCredentials
    }

    Write-Output "Configuration migration completed."
    exit 0
} catch {
    Write-Error "Configuration migration failed; source data was retained wherever verification or migration did not complete. $($_.Exception.Message)"
    exit 1
}
