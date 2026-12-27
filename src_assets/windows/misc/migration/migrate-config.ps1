param(
    [string]$InstallRoot,
    [switch]$Finalize
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
    $scriptFile = $MyInvocation.MyCommand.Path
    if ([string]::IsNullOrWhiteSpace($scriptFile)) { throw "Cannot determine the migration script path for the default install root." }
    $InstallRoot = Split-Path -Parent (Split-Path -Parent $scriptFile)
}
$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$ConfigDir = Join-Path $InstallRoot "config"

function Invoke-IcaclsCommand {
    param([string[]]$Arguments)
    & "$env:SystemRoot\System32\icacls.exe" @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "icacls failed with exit code ${LASTEXITCODE}: $($Arguments -join ' ')"
    }
}

function Get-FileHashValue {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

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
        if ((Get-FileHashValue $Source) -ne (Get-FileHashValue $Destination)) {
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

    return $true
}

function Test-DirectoryMatch {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) { return $true }
    if (-not (Test-Path -LiteralPath $Destination -PathType Container)) { return $false }

    $sourceRoot = Get-Item -LiteralPath $Source -Force
    $destinationRoot = Get-Item -LiteralPath $Destination -Force
    if (($sourceRoot.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    if (($destinationRoot.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }

    $entries = @(Get-ChildItem -LiteralPath $Source -Force -Recurse)
    foreach ($entry in $entries) {
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        $relative = $entry.FullName.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $target = Join-Path $Destination $relative
        if ($entry.PSIsContainer) {
            if (-not (Test-Path -LiteralPath $target -PathType Container)) { return $false }
            $targetItem = Get-Item -LiteralPath $target -Force
            if (($targetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        } else {
            if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { return $false }
            $targetItem = Get-Item -LiteralPath $target -Force
            if (($targetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            if ((Get-FileHashValue $entry.FullName) -ne (Get-FileHashValue $target)) { return $false }
        }
    }
    return $true
}

try {
    if (-not (Test-Path -LiteralPath $InstallRoot -PathType Container)) {
        throw "Install root does not exist: $InstallRoot"
    }
    if ($Finalize) {
        $coversSource = Join-Path $InstallRoot "covers"
        $coversDestination = Join-Path $ConfigDir "covers"
        $coversComplete = Test-DirectoryMatch -Source $coversSource -Destination $coversDestination

        $sourceApps = Join-Path $InstallRoot "apps.json"
        $destinationApps = Join-Path $ConfigDir "apps.json"
        if (Test-Path -LiteralPath $sourceApps -PathType Leaf) {
            $sourceAppsItem = Get-Item -LiteralPath $sourceApps -Force
            if (($sourceAppsItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                Write-Warning "Preserving legacy apps.json reparse point."
            } elseif (Test-Path -LiteralPath $destinationApps -PathType Leaf) {
                $destinationAppsItem = Get-Item -LiteralPath $destinationApps -Force
                if (($destinationAppsItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    Write-Warning "Preserving legacy apps.json because destination is a reparse point."
                } else {
                $sourceText = [System.IO.File]::ReadAllText($sourceApps)
                if ($coversComplete -and (Test-Path -LiteralPath $coversDestination -PathType Container)) {
                    $sourceText = $sourceText.Replace('./covers/', './config/covers/').Replace('.\/covers\/', './config/covers/')
                }
                $destinationText = [System.IO.File]::ReadAllText($destinationApps)
                if ($sourceText -ceq $destinationText) {
                    Remove-Item -LiteralPath $sourceApps -Force -ErrorAction Stop
                } else {
                    Write-Warning "Preserving legacy apps.json because it differs from the verified config copy."
                }
                }
            }
        }

        foreach ($name in @("sunshine.conf", "sunshine_state.json")) {
            $source = Join-Path $InstallRoot $name
            $destination = Join-Path $ConfigDir $name
            if ((Test-Path -LiteralPath $source -PathType Leaf) -and (Test-Path -LiteralPath $destination -PathType Leaf)) {
                $sourceItem = Get-Item -LiteralPath $source -Force
                $destinationItem = Get-Item -LiteralPath $destination -Force
                if ((($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) -or (($destinationItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    Write-Warning "Preserving legacy file because a source or destination is a reparse point: $source"
                } elseif ((Get-FileHashValue $source) -eq (Get-FileHashValue $destination)) {
                    Remove-Item -LiteralPath $source -Force -ErrorAction Stop
                } else {
                    Write-Warning "Preserving conflicting legacy file: $source"
                }
            }
        }

        foreach ($name in @("credentials", "covers")) {
            $source = Join-Path $InstallRoot $name
            $destination = Join-Path $ConfigDir $name
            if (Test-Path -LiteralPath $source -PathType Container) {
                if (Test-DirectoryMatch -Source $source -Destination $destination) {
                    Remove-Item -LiteralPath $source -Force -Recurse -ErrorAction Stop
                } else {
                    Write-Warning "Preserving legacy directory because it does not exactly match its verified config copy: $source"
                }
            }
        }
        Write-Output "Configuration migration finalized."
        exit 0
    }

    # The installer may invoke migration before the config directory exists.
    # Create and validate the destination root before moving any legacy files.
    if (Test-Path -LiteralPath $ConfigDir) {
        $configItem = Get-Item -LiteralPath $ConfigDir -Force
        if (-not $configItem.PSIsContainer) {
            throw "Configuration destination exists but is not a directory: $ConfigDir"
        }
        if (($configItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Refusing to migrate configuration through a reparse point: $ConfigDir"
        }
    } else {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    }

    foreach ($name in @("apps.json", "sunshine.conf", "sunshine_state.json")) {
        Move-FileSafely -Source (Join-Path $InstallRoot $name) -Destination (Join-Path $ConfigDir $name)
    }

    $null = Merge-DirectorySafely -Source (Join-Path $InstallRoot "credentials") -Destination (Join-Path $ConfigDir "credentials")
    $coversComplete = Merge-DirectorySafely -Source (Join-Path $InstallRoot "covers") -Destination (Join-Path $ConfigDir "covers")

    $appsFile = Join-Path $ConfigDir "apps.json"
    if (Test-Path -LiteralPath $appsFile -PathType Leaf) {
        $original = [System.IO.File]::ReadAllText($appsFile)
        $updated = $original.Replace('./covers/', './config/covers/').Replace('.\/covers\/', './config/covers/')
        if ($coversComplete -and (Test-Path -LiteralPath (Join-Path $ConfigDir "covers") -PathType Container) -and $updated -ne $original) {
            $temp = "$appsFile.migrating-$([guid]::NewGuid().ToString('N'))"
            try {
                [System.IO.File]::WriteAllText($temp, $updated, (New-Object System.Text.UTF8Encoding($false)))
                $backup = "$appsFile.backup-$([guid]::NewGuid().ToString('N'))"
                [System.IO.File]::Replace($temp, $appsFile, $backup)
                if (Test-Path -LiteralPath $backup) {
                    try { Remove-Item -LiteralPath $backup -Force -ErrorAction Stop }
                    catch { Write-Warning "Updated apps.json, but could not remove its temporary replacement backup: $backup" }
                }
            } finally {
                if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
            }
        }
    }

    function Set-CredentialsAcl {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Path)
        if (-not $PSCmdlet.ShouldProcess($Path, "Harden credentials ACL")) {
            return
        }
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
        Invoke-IcaclsCommand @($Path, "/reset", "/T", "/C")
        Invoke-IcaclsCommand @($Path, "/inheritance:r", "/T", "/C")
        Invoke-IcaclsCommand @($Path, "/grant:r", "*S-1-5-18:(OI)(CI)(F)", "*S-1-5-32-544:(OI)(CI)(F)", "/T", "/C")
    }

    $credentials = Join-Path $ConfigDir "credentials"
    if (Test-Path -LiteralPath $credentials -PathType Container) {
        Set-CredentialsAcl -Path $credentials
    }
    $legacyCredentials = Join-Path $InstallRoot "credentials"
    if (Test-Path -LiteralPath $legacyCredentials -PathType Container) {
        Set-CredentialsAcl -Path $legacyCredentials
    }

    Write-Output "Configuration migration prepared; legacy source data has been retained until installation finalization."
    exit 0
} catch {
    Write-Error "Configuration migration failed; source data was retained wherever verification or migration did not complete. $($_.Exception.Message)"
    exit 1
}
