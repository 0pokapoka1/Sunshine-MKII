$ErrorActionPreference = "Stop"
try {
    Get-Service -Name "SunshineService" -ErrorAction Stop | Out-Null
    & "$env:SystemRoot\System32\sc.exe" config SunshineService "start=" "auto" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "sc.exe config failed with exit code $LASTEXITCODE." }
    $query = & "$env:SystemRoot\System32\sc.exe" qc SunshineService 2>&1
    if ($LASTEXITCODE -ne 0 -or ($query -join [Environment]::NewLine) -notmatch 'START_TYPE\s*:\s*2\s+AUTO_START') {
        throw "Could not verify automatic startup configuration."
    }
    Write-Output "SunshineService automatic startup enabled."
    exit 0
} catch {
    Write-Error "Could not configure SunshineService automatic startup: $($_.Exception.Message)"
    exit 1
}
