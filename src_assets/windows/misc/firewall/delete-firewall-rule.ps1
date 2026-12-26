param(
    [string]$InstallRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)
$ErrorActionPreference = "Stop"
$exe = [System.IO.Path]::GetFullPath((Join-Path $InstallRoot "sunshine.exe"))
$managedNames = @("LizardByte.Sunshine.TCP", "LizardByte.Sunshine.UDP")
try {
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
