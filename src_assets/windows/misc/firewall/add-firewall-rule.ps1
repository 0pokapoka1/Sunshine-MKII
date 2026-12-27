param(
    [string]$InstallRoot
)
$ErrorActionPreference = "Stop"
$tcpName = "LizardByte.Sunshine.TCP"
$udpName = "LizardByte.Sunshine.UDP"
$created = @()
function Test-ManagedLegacyRule {
    param($Rule, [string]$Executable)
    $filters = Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $Rule -ErrorAction SilentlyContinue
    foreach ($filter in $filters) {
        if ($filter.Program -and [string]::Equals([Environment]::ExpandEnvironmentVariables($filter.Program), $Executable, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}
try {
    if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
        $scriptFile = $MyInvocation.MyCommand.Path
        if ([string]::IsNullOrWhiteSpace($scriptFile)) { throw "Cannot determine the firewall script path for the default install root." }
        $InstallRoot = Split-Path -Parent (Split-Path -Parent $scriptFile)
    }
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
    $exe = Join-Path $InstallRoot "sunshine.exe"
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Sunshine executable is missing: $exe" }
    foreach ($entry in @(@{ Name = $tcpName; Protocol = "TCP" }, @{ Name = $udpName; Protocol = "UDP" })) {
        $rule = Get-NetFirewallRule -Name $entry.Name -ErrorAction SilentlyContinue
        if ($rule) {
            $application = Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $rule -ErrorAction Stop
            $port = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule -ErrorAction Stop
            $valid = $rule.Enabled -eq "True" -and $rule.Direction -eq "Inbound" -and $rule.Action -eq "Allow" -and $port.Protocol -eq $entry.Protocol -and [string]::Equals($application.Program, $exe, [StringComparison]::OrdinalIgnoreCase)
            if (-not $valid) { throw "Existing rule $($entry.Name) has unexpected settings; it was left unchanged." }
        } else {
            New-NetFirewallRule -Name $entry.Name -DisplayName "Sunshine" -Direction Inbound -Action Allow -Protocol $entry.Protocol -Program $exe -Enabled True -Profile Any -ErrorAction Stop | Out-Null
            $created += $entry.Name
            $rule = Get-NetFirewallRule -Name $entry.Name -ErrorAction Stop
        }
        if ($rule.Enabled -ne "True" -or $rule.Direction -ne "Inbound" -or $rule.Action -ne "Allow") { throw "Firewall rule verification failed: $($entry.Name)" }
        $application = Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $rule -ErrorAction Stop
        if (-not [string]::Equals($application.Program, $exe, [StringComparison]::OrdinalIgnoreCase)) { throw "Firewall application verification failed: $($entry.Name)" }
        $port = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule -ErrorAction Stop
        if ($port.Protocol -ne $entry.Protocol) { throw "Firewall protocol verification failed: $($entry.Name)" }
    }
    $legacy = Get-NetFirewallRule -DisplayName "Sunshine" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin @($tcpName, $udpName) }
    foreach ($rule in $legacy) {
        if (Test-ManagedLegacyRule -Rule $rule -Executable $exe) {
            try { Remove-NetFirewallRule -Name $rule.Name -ErrorAction Stop }
            catch { Write-Warning "New rules are verified, but legacy rule cleanup failed for $($rule.Name): $($_.Exception.Message)" }
        }
    }
    Write-Output "Inbound TCP and UDP firewall rules installed and verified."
    exit 0
} catch {
    foreach ($name in $created) { Remove-NetFirewallRule -Name $name -ErrorAction SilentlyContinue }
    Write-Error "Firewall configuration failed: $($_.Exception.Message)"
    exit 1
}
