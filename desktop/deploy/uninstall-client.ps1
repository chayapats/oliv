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
