param(
    [string]$InstallRoot = (Split-Path -Parent $PSScriptRoot)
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

$script:MigrationCleanup = [System.Collections.Generic.List[string]]::new()

function Move-FileSafely {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) { return }
    $sourceItem = Get-Item -LiteralPath $Source -Force
    if (($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        Write-Warning "Preserving legacy file reparse point without following it: $Source"
        return
    }
    if (Test-Path -LiteralPath $Destination) {
        $destinationItem = Get-Item -LiteralPath $Destination -Force
        if (($destinationItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-Warning "Preserving legacy file because destination is a reparse point: $Destination"
            return
        }
        if ((Get-FileHashValue $Source) -eq (Get-FileHashValue $Destination)) {
            $script:MigrationCleanup.Add($Source)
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
        $script:MigrationCleanup.Add($Source)
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}

function Merge-DirectorySafely {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) { return $true }

    $sourceRootItem = Get-Item -LiteralPath $Source -Force
    if (($sourceRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        Write-Warning "Preserving directory reparse point without following it: $Source"
        return $false
    }
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        Write-Warning "Preserving legacy directory because its destination is a file: $Destination"
        return $false
    }
    if (Test-Path -LiteralPath $Destination -PathType Container) {
        $destinationRootItem = Get-Item -LiteralPath $Destination -Force
        if (($destinationRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-Warning "Preserving legacy directory because destination root is a reparse point: $Destination"
            return $false
        }
    }
    $entries = @(Get-ChildItem -LiteralPath $Source -Force -Recurse)
    $files = @($entries | Where-Object { -not $_.PSIsContainer })

    # Preflight the entire tree before copying anything. If a name collision
    # or reparse point exists, retain the complete legacy tree and its paths.
    foreach ($entry in $entries) {
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-Warning "Preserving directory containing a reparse point: $($entry.FullName)"
            return $false
        }
    }
    foreach ($entry in $entries | Where-Object { $_.PSIsContainer }) {
        $relative = $entry.FullName.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $targetDirectory = Join-Path $Destination $relative
        if (Test-Path -LiteralPath $targetDirectory -PathType Leaf) {
            Write-Warning "Preserving complete legacy directory because a destination directory conflicts: $targetDirectory"
            return $false
        }
        if (Test-Path -LiteralPath $targetDirectory) {
            $targetItem = Get-Item -LiteralPath $targetDirectory -Force
            if (($targetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                Write-Warning "Preserving complete legacy directory because destination is a reparse point: $targetDirectory"
                return $false
            }
        }
    }
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $target = Join-Path $Destination $relative
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            $targetItem = Get-Item -LiteralPath $target -Force
            if (($targetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                Write-Warning "Preserving complete legacy directory because destination file is a reparse point: $target"
                return $false
            }
            if ((Get-FileHashValue $file.FullName) -ne (Get-FileHashValue $target)) {
                Write-Warning "Preserving complete legacy directory because a destination file conflicts: $($file.FullName)"
                return $false
            }
        } elseif (Test-Path -LiteralPath $target) {
            Write-Warning "Preserving complete legacy directory because a destination path is not a file: $target"
            return $false
        }
    }

    # Copy and verify every file while retaining every source file. Source
    # cleanup is deferred until all migration, path rewriting, and ACL work
    # has succeeded.
    if (-not (Test-Path -LiteralPath $Destination -PathType Container)) {
        New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    }
    foreach ($entry in $entries | Where-Object { $_.PSIsContainer }) {
        $relative = $entry.FullName.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $targetDirectory = Join-Path $Destination $relative
        if (-not (Test-Path -LiteralPath $targetDirectory)) {
            New-Item -ItemType Directory -Path $targetDirectory -Force | Out-Null
        }
    }
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $target = Join-Path $Destination $relative
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
            $targetDirectory = Split-Path -Parent $target
            if (-not (Test-Path -LiteralPath $targetDirectory)) {
                New-Item -ItemType Directory -Path $targetDirectory -Force | Out-Null
            }
            $temp = "$target.migrating-$([guid]::NewGuid().ToString('N'))"
            try {
                Copy-Item -LiteralPath $file.FullName -Destination $temp
                if ((Get-FileHashValue $file.FullName) -ne (Get-FileHashValue $temp)) {
                    throw "Copied file verification failed: $($file.FullName)"
                }
                Move-Item -LiteralPath $temp -Destination $target
            } finally {
                if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
            }
        }
        if ((Get-FileHashValue $file.FullName) -ne (Get-FileHashValue $target)) {
            throw "Destination verification failed: $target"
        }
    }

    $script:MigrationCleanup.Add($Source)
    return $true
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
        $rootItem = Get-Item -LiteralPath $Path -Force
        if (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Refusing to change credentials ACL through a reparse point: $Path"
        }
        $reparseEntries = @(Get-ChildItem -LiteralPath $Path -Force -Recurse | Where-Object {
            ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
        })
        if ($reparseEntries.Count -gt 0) {
            throw "Refusing to change credentials ACL because the directory contains reparse points: $Path"
        }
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

    # Delete only sources whose destination copies were fully verified. If
    # cleanup is blocked, leave the duplicate source in place for recovery.
    foreach ($sourcePath in ($script:MigrationCleanup | Select-Object -Unique)) {
        try {
            Remove-Item -LiteralPath $sourcePath -Force -Recurse -ErrorAction Stop
        } catch {
            Write-Warning "Verified destination is in place, but legacy source cleanup was deferred: $sourcePath ($($_.Exception.Message))"
        }
    }

    Write-Output "Configuration migration completed."
    exit 0
} catch {
    Write-Error "Configuration migration failed; source data was retained wherever verification or migration did not complete. $($_.Exception.Message)"
    exit 1
}
