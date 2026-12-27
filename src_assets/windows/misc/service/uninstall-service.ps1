$ErrorActionPreference = "Stop"
$stateDir = Join-Path $env:ProgramData "LizardByte\Sunshine"
$stateFile = Join-Path $stateDir "service_start_type.txt"

function Get-ServiceState {
    param([string]$Name)
    $output = & "$env:SystemRoot\System32\sc.exe" query $Name 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    $match = [regex]::Match(($output -join [Environment]::NewLine), 'STATE\s*:\s*\d+\s+([A-Z_]+)')
    if (-not $match.Success) { throw "Could not determine the state of service $Name." }
    return $match.Groups[1].Value
}
function Save-ServiceStartType {
    $output = & "$env:SystemRoot\System32\sc.exe" qc SunshineService 2>&1
    if ($LASTEXITCODE -ne 0) { return }
    $text = $output -join [Environment]::NewLine
    $match = [regex]::Match($text, 'START_TYPE\s*:\s*(\d+)')
    if (-not $match.Success) { throw "Could not read SunshineService start type; refusing to overwrite saved settings." }
    $value = $match.Groups[1].Value
    if ($value -eq "2" -and $text -match '\(DELAYED\)') { $value = "2-delayed" }
    if ($value -notin @("2-delayed", "2", "3", "4")) { throw "Unsupported SunshineService start type: $value" }

    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
    $temp = "$stateFile.tmp-$([guid]::NewGuid().ToString('N'))"
    try {
        [System.IO.File]::WriteAllText($temp, $value, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temp -Destination $stateFile -Force
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}
function Stop-AndRemoveService {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Name)
    if (-not $PSCmdlet.ShouldProcess($Name, "Stop and remove Sunshine service")) {
        return
    }
    $state = Get-ServiceState $Name
    if ($null -eq $state) { return }
    if ($state -ne "STOPPED") {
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
    & "$env:SystemRoot\System32\sc.exe" delete $Name | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not delete service $Name (exit code $LASTEXITCODE)." }
    $deadline = (Get-Date).AddSeconds(30)
    while ($null -ne (Get-ServiceState $Name)) {
        if ((Get-Date) -ge $deadline) { throw "Timed out waiting for service $Name to be deleted." }
        Start-Sleep -Milliseconds 500
    }
}

try {
    if ([string]::IsNullOrWhiteSpace($env:ProgramData)) { throw "ProgramData is not defined." }
    Save-ServiceStartType
    Stop-AndRemoveService -Name "sunshinesvc"
    Stop-AndRemoveService -Name "SunshineService"
    Write-Output "Sunshine services removed."
    exit 0
} catch {
    Write-Error "Service uninstallation failed: $($_.Exception.Message)"
    exit 1
}
