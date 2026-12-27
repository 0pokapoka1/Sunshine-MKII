BeforeAll {
    $script:scriptPath = Join-Path $PSScriptRoot "..\..\src_assets\windows\misc\path\update-path.ps1"
    $script:registrySubKey = "Software\Sunshine.Tests\$([guid]::NewGuid().ToString('N'))"
    $script:registryKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:registrySubKey)
    $script:sunshineRoot = Join-Path $TestDrive "Sunshine install"
    New-Item -ItemType Directory -Path $script:sunshineRoot -Force | Out-Null
    $script:powershellPath = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"

    function Invoke-PathUpdate {
        <#
        .SYNOPSIS
        Runs the PowerShell PATH updater with registry access redirected to an isolated test key.

        .PARAMETER Action
        The add or remove operation to run.
        #>
        param([string]$Action)

        $output = & $script:powershellPath -NoProfile -ExecutionPolicy Bypass -File $script:scriptPath -Action $Action -InstallRoot $script:sunshineRoot -RegistryPath "HKCU:\$script:registrySubKey" 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }
}

AfterAll {
    if ($script:registryKey) {
        $script:registryKey.Dispose()
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:registrySubKey)
    }
}

Describe "update-path.ps1" {
    It "preserves unrelated entries ending in <TrailingBackslashes> backslashes across install and uninstall" -TestCases @(
        @{ TrailingBackslashes = 0 }
        @{ TrailingBackslashes = 1 }
        @{ TrailingBackslashes = 2 }
        @{ TrailingBackslashes = 3 }
    ) {
        param($TrailingBackslashes)

        $original = '%SystemRoot%;C:\Program Files\WSL' + ('\' * $TrailingBackslashes)
        $script:registryKey.SetValue('Path', $original, [Microsoft.Win32.RegistryValueKind]::ExpandString)

        Invoke-PathUpdate -Action "add"

        $script:registryKey.GetValue('Path', $null, 'DoNotExpandEnvironmentNames') |
            Should -BeExactly "$original;$script:sunshineRoot;$script:sunshineRoot\tools"
        $script:registryKey.GetValueKind('Path') | Should -Be 'ExpandString'

        Invoke-PathUpdate -Action "remove"

        $script:registryKey.GetValue('Path', $null, 'DoNotExpandEnvironmentNames') |
            Should -BeExactly $original
        $script:registryKey.GetValueKind('Path') | Should -Be 'ExpandString'

        Invoke-PathUpdate -Action "add"

        $script:registryKey.GetValue('Path', $null, 'DoNotExpandEnvironmentNames') |
            Should -BeExactly "$original;$script:sunshineRoot;$script:sunshineRoot\tools"
    }

    It "preserves a trailing backslash when Sunshine entries occur in the middle of PATH" {
        $original = "C:\Windows;$script:sunshineRoot;C:\Other;$script:sunshineRoot\tools;C:\Last\"
        $script:registryKey.SetValue('Path', $original, [Microsoft.Win32.RegistryValueKind]::ExpandString)

        Invoke-PathUpdate -Action "remove"

        $script:registryKey.GetValue('Path', $null, 'DoNotExpandEnvironmentNames') |
            Should -BeExactly 'C:\Windows;C:\Other;C:\Last\'
    }

    It "can remove Sunshine when it is the only PATH entry" {
        $script:registryKey.SetValue('Path', $script:sunshineRoot, [Microsoft.Win32.RegistryValueKind]::ExpandString)

        Invoke-PathUpdate -Action "remove"

        $script:registryKey.GetValue('Path', $null, 'DoNotExpandEnvironmentNames') | Should -BeExactly ''
    }

    It "does not rewrite the value when both Sunshine directories are already present" {
        $original = "$script:sunshineRoot;$script:sunshineRoot\tools;C:\Last\"
        $script:registryKey.SetValue('Path', $original, [Microsoft.Win32.RegistryValueKind]::String)

        Invoke-PathUpdate -Action "add"

        $script:registryKey.GetValue('Path') | Should -BeExactly $original
        $script:registryKey.GetValueKind('Path') | Should -Be 'String'
    }
}
