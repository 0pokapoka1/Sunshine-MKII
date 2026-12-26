param(
    [string]$InstallRoot
)
$ErrorActionPreference = "Stop"
$managedNames = @("LizardByte.Sunshine.TCP", "LizardByte.Sunshine.UDP")
try {
    if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
        $scriptFile = $MyInvocation.MyCommand.Path
        if ([string]::IsNullOrWhiteSpace($scriptFile)) { throw "Cannot determine the firewall script path for the default install root." }
        $InstallRoot = Split-Path -Parent (Split-Path -Parent $scriptFile)
    }
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
    $exe = Join-Path $InstallRoot "sunshine.exe"
    foreach ($name in $managedNames) { Remove-NetFirewallRule -Name $name -ErrorAction SilentlyContinue }
    $legacy = Get-NetFirewallRule -DisplayName "Sunshine" -ErrorAction SilentlyContinue
    foreach ($rule in $legacy) {
        if ($rule.Name -in $managedNames) { continue }
        $filters = Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $rule -ErrorAction SilentlyContinue
        foreach ($filter in $filters) {
            if ($filter.Program -and [string]::Equals([Environment]::ExpandEnvironmentVariables($filter.Program), $exe, [StringComparison]::OrdinalIgnoreCase)) {
                Remove-NetFirewallRule -Name $rule.Name -ErrorAction Stop
                break
            }
        }
    }
    foreach ($name in $managedNames) {
        if (Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue) { throw "Firewall rule remains after removal: $name" }
    }
    Write-Output "Sunshine firewall rules removed."
    exit 0
} catch {
    Write-Error "Firewall cleanup failed: $($_.Exception.Message)"
    exit 1
}
