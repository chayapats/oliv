#Requires -Version 5.1
<#
.SYNOPSIS
Remove the current user's OLIV client. Config, history, recordings, and the
downloaded speech model are kept unless -RemoveUserData is given.
.EXAMPLE
.\uninstall-client.ps1
.EXAMPLE
.\uninstall-client.ps1 -RemoveUserData
#>
[CmdletBinding()]
param(
    [string]$InstallDir,
    [switch]$RemoveUserData
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:OS -ne 'Windows_NT') { throw 'This uninstaller requires Windows.' }
if (-not $env:APPDATA -or -not $env:LOCALAPPDATA) { throw 'APPDATA and LOCALAPPDATA must be set.' }
if (-not $InstallDir) {
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'start-oliv.ps1')) { $InstallDir = $PSScriptRoot }
    else { $InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\Oliv' }
}
$InstallDir = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InstallDir))
$destinationExe = Join-Path $InstallDir 'oliv.exe'

function Invoke-WhileLocked([scriptblock]$Action) {
    # On ARM64 Windows the x64 emulator's cache service keeps an x64 oliv.exe
    # open for a moment after it exits (0.1-0.7 s measured), so removing it just
    # after the daemon or a command stopped can fail once. Retry for a while.
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ($true) {
        try { & $Action; return } catch {
            $e = $_.Exception
            while ($e -and -not ($e -is [IO.IOException] -or $e -is [UnauthorizedAccessException])) { $e = $e.InnerException }
            if (-not $e -or [DateTime]::UtcNow -ge $deadline) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}
$launcher = Join-Path $InstallDir 'start-oliv.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runName = 'OlivWindows'
$runCommand = '"{0}" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{1}"' -f $powershell, $launcher
$oldRun = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run', $runName, $null)
if ($oldRun -eq $runCommand) {
    Remove-ItemProperty -LiteralPath $runKey -Name $runName
}

# Compare the complete executable path; never stop all processes named oliv.
foreach ($running in @(Get-Process -Name 'oliv' -ErrorAction SilentlyContinue)) {
    try { $runningPath = $running.Path } catch { continue }
    if ($runningPath -and [string]::Equals($runningPath, $destinationExe, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Process -InputObject $running -Force
        $running.WaitForExit()
    }
}
function Restore-FilterKeysShortcut {
    # OLIV turned only Windows' Filter Keys shortcut off, for this sign-in and
    # without saving it; put back what the user's saved setting says.
    try {
        $saved = (Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Accessibility\Keyboard Response' -Name Flags -ErrorAction Stop).Flags
        if (([int]$saved -band 4) -eq 0) { return }
        if (-not ('OlivSetup.FilterKeys' -as [type])) {
            Add-Type -Namespace OlivSetup -Name FilterKeys -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Settings { public uint Size, Flags, Wait, Delay, Repeat, Bounce; }
[DllImport("user32.dll", SetLastError = true)] public static extern bool SystemParametersInfoW(uint action, uint size, ref Settings value, uint save);
'@
        }
        $settings = New-Object OlivSetup.FilterKeys+Settings
        $settings.Size = 24
        if (-not [OlivSetup.FilterKeys]::SystemParametersInfoW(0x32, 24, [ref]$settings, 0)) { return }
        if ($settings.Flags -band 4) { return }
        $settings.Flags = $settings.Flags -bor 4
        if ([OlivSetup.FilterKeys]::SystemParametersInfoW(0x33, 24, [ref]$settings, 0)) {
            Write-Host 'The Filter Keys keyboard shortcut is back on, as your Windows setting says.'
        }
    } catch {
        Write-Warning "Could not put the Filter Keys shortcut back: $_ (it comes back when you sign out)."
    }
}

# Only when the user had said yes to turning it off (config.toml, [windows]).
$configFile = Join-Path $env:APPDATA 'oliv\config.toml'
if ((Test-Path -LiteralPath $configFile -PathType Leaf) -and
    ([IO.File]::ReadAllText($configFile) -match '(?m)^[ \t]*pause_filter_keys_shortcut[ \t]*=[ \t]*true\b')) {
    Restore-FilterKeysShortcut
}

$installed = @('oliv.exe', 'start-oliv.ps1', 'uninstall-client.ps1', 'config.example.toml',
    'onnxruntime.dll', 'ONNXRUNTIME-LICENSE.txt', 'ONNXRUNTIME-ThirdPartyNotices.txt')
foreach ($name in $installed) {
    $file = Join-Path $InstallDir $name
    if (Test-Path -LiteralPath $file -PathType Leaf) { Invoke-WhileLocked { Remove-Item -LiteralPath $file -Force } }
}
if ((Test-Path -LiteralPath $InstallDir -PathType Container) -and
    @(Get-ChildItem -LiteralPath $InstallDir -Force).Count -eq 0) {
    Remove-Item -LiteralPath $InstallDir
}
if ($RemoveUserData) {
    foreach ($dir in @((Join-Path $env:APPDATA 'oliv'), (Join-Path $env:LOCALAPPDATA 'oliv'))) {
        if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    Write-Host 'OLIV removed, including config, token, history, pending recordings, and the speech model.'
} else {
    Write-Host 'OLIV removed. Config, token, history, and pending recordings were preserved.'
    $models = Join-Path $env:LOCALAPPDATA 'oliv\models'
    if (Test-Path -LiteralPath $models -PathType Container) {
        Write-Host "The downloaded speech model was kept too: $models (delete that folder, or use -RemoveUserData, to free the space)."
    }
}
