#Requires -Version 5.1
<#
.SYNOPSIS
Install an already-built OLIV Windows client for the current user.
.DESCRIPTION
Installs oliv.exe and, for dictation on this computer, Microsoft's ONNX Runtime
beside it (checked against a pinned SHA-256; downloaded from Microsoft's GitHub
release when the file is not next to this script). It then downloads the speech
model (about 545 MB, once; -SkipModel leaves that to "oliv.exe models download")
and starts OLIV. If ONNX Runtime cannot load because this PC has no Microsoft
Visual C++ runtime, Microsoft's installer for it is downloaded from Microsoft,
its signature is checked, and Windows asks for permission to run it
(-NoVCRuntime only reports it).
.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-client.ps1
.EXAMPLE
.\desktop\deploy\install-client.ps1 -BinaryPath .\desktop\target\x86_64-pc-windows-msvc\release\oliv.exe -NoStart
.EXAMPLE
# A client that only ever talks to an OLIV server: no ONNX Runtime, no model.
.\install-client.ps1 -ServerOnly
#>
[CmdletBinding()]
param(
    [string]$BinaryPath,
    [string]$InstallDir,
    # onnxruntime.dll of the pinned Microsoft build (default: next to this
    # script or the executable, else downloaded).
    [string]$OnnxRuntimePath,
    # Leave the speech model (about 545 MB) to "oliv.exe models download".
    [switch]$SkipModel,
    # The default now; kept so that older instructions still work.
    [switch]$DownloadModel,
    # Install Microsoft's Visual C++ runtime even if this PC seems to have it.
    [switch]$InstallVCRuntime,
    # Never install it; only say when ONNX Runtime needs it.
    [switch]$NoVCRuntime,
    # Skip ONNX Runtime: dictation through a server only.
    [switch]$ServerOnly,
    [switch]$NoStart,
    [switch]$NoAutoStart,
    # Holding Right Shift for 8 seconds is also Windows' Filter Keys shortcut,
    # whose prompt ends a longer dictation. Without either switch a person at
    # the console is asked once (docs/WINDOWS.md).
    [switch]$PauseFilterKeysShortcut,
    [switch]$KeepFilterKeysShortcut
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:OS -ne 'Windows_NT') { throw 'This installer requires Windows.' }
if (-not $env:APPDATA -or -not $env:LOCALAPPDATA) { throw 'APPDATA and LOCALAPPDATA must be set.' }
if (-not $InstallDir) { $InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\Oliv' }
$InstallDir = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InstallDir))

function Find-SourceFile([string[]]$Candidates, [string]$Description) {
    foreach ($candidate in $Candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    throw "Cannot find $Description. Extract the complete release ZIP or build desktop/Cargo.toml first."
}

function Invoke-WhileLocked([scriptblock]$Action) {
    # On ARM64 Windows the x64 emulator's cache service keeps an x64 oliv.exe
    # open for a moment after it exits (0.1-0.7 s measured), so replacing it just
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

# Only a person at a console is asked; a script, CI or a task without input
# gets no question and nothing changes. $null: no answer.
function Read-FilterKeysAnswer {
    try {
        if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected) { return $null }
        if ([Environment]::GetCommandLineArgs() -match '^-NonI') { return $null }
        Write-Host ''
        # Lines under 80 characters: a new console window is 80 wide.
        Write-Host 'Holding Right Shift for 8 seconds is also the Windows keyboard shortcut'
        Write-Host 'for Filter Keys. Windows then asks "Do you want to turn on Filter Keys?",'
        Write-Host 'and that ends a dictation longer than 8 seconds. OLIV can turn that'
        Write-Host 'shortcut off while it runs, until you sign out. Filter Keys itself and'
        Write-Host 'your saved Windows setting stay as they are, and uninstalling OLIV puts'
        Write-Host 'the shortcut back.'
        Write-Host -NoNewline 'Turn the Filter Keys shortcut off while OLIV runs? [y/N] (60 s) '
        $deadline = [DateTime]::UtcNow.AddSeconds(60)
        while ([DateTime]::UtcNow -lt $deadline) {
            if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 100; continue }
            $key = [Console]::ReadKey($true).Key
            if ($key -eq [ConsoleKey]::Y) { Write-Host 'y'; return $true }
            if ($key -in @([ConsoleKey]::N, [ConsoleKey]::Enter, [ConsoleKey]::Escape)) { Write-Host 'n'; return $false }
        }
        Write-Host 'no answer: left as it is'
    } catch { }
    return $null
}

# Set `Key = true|false` in config.toml's [Table], keeping the rest of the file.
function Set-ConfigFlag([string]$Path, [string]$Table, [string]$Key, [bool]$Value) {
    $text = [IO.File]::ReadAllText($Path)
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $line = '{0} = {1}' -f $Key, $(if ($Value) { 'true' } else { 'false' })
    $name = [regex]::Escape($Key)
    $set = [regex]('(?m)^[ \t]*' + $name + '[ \t]*=[^\r\n]*')
    $example = [regex]('(?m)^#[ \t]*' + $name + '[ \t]*=[^\r\n]*')
    $header = [regex]('(?m)^[ \t]*\[' + [regex]::Escape($Table) + '\][^\r\n]*')
    if ($set.IsMatch($text)) { $text = $set.Replace($text, $line, 1) }
    elseif ($example.IsMatch($text)) { $text = $example.Replace($text, $line, 1) }
    elseif ($header.IsMatch($text)) { $m = $header.Match($text); $text = $text.Insert($m.Index + $m.Length, $nl + $line) }
    else { $text = $text.TrimEnd() + $nl + $nl + "[$Table]" + $nl + $line + $nl }
    # Writing over the file keeps its private access list.
    [IO.File]::WriteAllText($Path, $text, (New-Object Text.UTF8Encoding($false)))
}

function Copy-IfDifferentPath([string]$Source, [string]$Destination) {
    if (-not [string]::Equals([IO.Path]::GetFullPath($Source), [IO.Path]::GetFullPath($Destination), [StringComparison]::OrdinalIgnoreCase)) {
        Invoke-WhileLocked { Copy-Item -LiteralPath $Source -Destination $Destination -Force }
    }
}

function Set-PrivateAcl([string]$Path, [switch]$Directory) {
    # Only this user and SYSTEM inherit access to new config/history/recordings.
    $acl = if ($Directory) { [Security.AccessControl.DirectorySecurity]::new() }
        else { [Security.AccessControl.FileSecurity]::new() }
    $acl.SetAccessRuleProtection($true, $false)
    $inherit = if ($Directory) { 'ContainerInherit, ObjectInherit' } else { 'None' }
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    foreach ($identity in @($sid, $system)) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $identity, 'FullControl', $inherit, 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    # Not Set-Acl: it also writes the owner and audit parts, which a standard
    # user may not do once the item is protected (every reinstall failed with
    # "does not possess the 'SeSecurityPrivilege' privilege"). The item's own
    # SetAccessControl writes the access list alone.
    (Get-Item -LiteralPath $Path -Force).SetAccessControl($acl)
}

# Microsoft's official ONNX Runtime release, the build oliv.exe is written
# against. The same pins are in desktop/local/src/runtime.rs.
$ortVersion = '1.32.0'
$ortPins = @{
    x64 = @{
        Archive = 'onnxruntime-win-x64-1.32.0.zip'
        ArchiveSha256 = 'aaa1d04fcf86bd31e84b90bc0cbde80e632bd0720dcc5d8ba05c4fe45c09d127'
        DllSha256 = '348c3d29d6995eee37e3451825eaddb7ea7400be3afda6ca2286b12bc775f042'
    }
    arm64 = @{
        Archive = 'onnxruntime-win-arm64-1.32.0.zip'
        ArchiveSha256 = '5eacf4eb3bee0cc99e280ddef563c90c561de61b1e08809fe648922326e3ce50'
        DllSha256 = 'd9db6113549a3bd1eae55dbcb96bd95ee1f35c2823f39a42972664abab6517d2'
    }
}
$ortNotices = @{ 'LICENSE' = 'ONNXRUNTIME-LICENSE.txt'; 'ThirdPartyNotices.txt' = 'ONNXRUNTIME-ThirdPartyNotices.txt' }

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# The processor an executable was built for: its ONNX Runtime must match it,
# not the processor of this PC (an x64 oliv.exe also runs on Windows on Arm).
function Get-ExecutableArchitecture([string]$Path) {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $reader = New-Object IO.BinaryReader($stream)
        $stream.Position = 0x3C
        $stream.Position = $reader.ReadUInt32() + 4
        $machine = $reader.ReadUInt16()
    } finally {
        $stream.Dispose()
    }
    if ($machine -eq 0x8664) { return 'x64' }
    if ($machine -eq 0xAA64) { return 'arm64' }
    throw "Unsupported executable architecture (machine 0x$($machine.ToString('x4'))): $Path"
}

# Download Microsoft's release archive, check it, and take the library and its
# licence files out of it. Returns the folder holding them.
function Get-OnnxRuntimeRelease([hashtable]$Pin) {
    $work = Join-Path ([IO.Path]::GetTempPath()) ('oliv-onnxruntime-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $archive = Join-Path $work $Pin.Archive
    $url = "https://github.com/microsoft/onnxruntime/releases/download/v$ortVersion/$($Pin.Archive)"
    Write-Host "Downloading ONNX Runtime $ortVersion from Microsoft's release (about 97 MB): $url"
    # Windows PowerShell 5.1 may still default to older protocol versions.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $downloaded = $false
    foreach ($attempt in 1..3) {
        $client = New-Object Net.WebClient
        try {
            $client.DownloadFile($url, $archive)
            $downloaded = $true
            break
        } catch {
            Write-Host "Download attempt $attempt failed: $($_.Exception.Message)"
            Start-Sleep -Seconds (2 * $attempt)
        } finally {
            $client.Dispose()
        }
    }
    if (-not $downloaded) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        throw "Could not download $url. Download it yourself, extract lib\onnxruntime.dll and pass -OnnxRuntimePath, or pass -ServerOnly."
    }
    if ((Get-Sha256 $archive) -ne $Pin.ArchiveSha256) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        throw "The downloaded $($Pin.Archive) does not match its pinned SHA-256; nothing was installed from it."
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $wanted = @{ 'lib/onnxruntime.dll' = 'onnxruntime.dll' }
        foreach ($name in $ortNotices.Keys) { $wanted[$name] = $ortNotices[$name] }
        foreach ($entry in $zip.Entries) {
            # Entries are "<archive name>/lib/onnxruntime.dll" and so on.
            $inside = ($entry.FullName -replace '\\', '/') -replace '^[^/]+/', ''
            if ($wanted.ContainsKey($inside)) {
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $work $wanted[$inside]), $true)
            }
        }
    } finally {
        $zip.Dispose()
    }
    Remove-Item -LiteralPath $archive -Force
    if (-not (Test-Path -LiteralPath (Join-Path $work 'onnxruntime.dll') -PathType Leaf)) {
        throw "$($Pin.Archive) holds no lib\onnxruntime.dll."
    }
    return $work
}

if ($BinaryPath) {
    $sourceExe = Find-SourceFile @($BinaryPath) 'oliv.exe'
} else {
    $sourceExe = Find-SourceFile @(
        (Join-Path $PSScriptRoot 'oliv.exe'),
        (Join-Path $PSScriptRoot '..\target\release\oliv.exe'),
        (Join-Path $PSScriptRoot '..\target\x86_64-pc-windows-msvc\release\oliv.exe')
    ) 'oliv.exe'
}
$example = Find-SourceFile @(
    (Join-Path $PSScriptRoot 'config.example.toml'),
    (Join-Path $PSScriptRoot '..\config.example.toml')
) 'config.example.toml'
$uninstaller = Find-SourceFile @((Join-Path $PSScriptRoot 'uninstall-client.ps1')) 'uninstall-client.ps1'
$destinationExe = Join-Path $InstallDir 'oliv.exe'
$destinationDll = Join-Path $InstallDir 'onnxruntime.dll'
$launcher = Join-Path $InstallDir 'start-oliv.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runName = 'OlivWindows'
$runCommand = '"{0}" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{1}"' -f $powershell, $launcher
if (-not $NoAutoStart) {
    $oldRun = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run', $runName, $null)
    if ($oldRun -and $oldRun -ne $runCommand) {
        throw "The $runName startup entry belongs to another installation. Uninstall that installation before changing InstallDir."
    }
}

# Settle where ONNX Runtime comes from before anything is changed, so a
# failed download or a wrong file leaves the current installation as it was.
$ortSource = $null
$ortDownloaded = $null
if (-not $ServerOnly) {
    $pin = $ortPins[(Get-ExecutableArchitecture $sourceExe)]
    $candidates = @()
    if ($OnnxRuntimePath) {
        $candidates += (Find-SourceFile @($OnnxRuntimePath) 'onnxruntime.dll')
    } else {
        $candidates += @(
            (Join-Path $PSScriptRoot 'onnxruntime.dll'),
            (Join-Path (Split-Path -Parent $sourceExe) 'onnxruntime.dll'),
            $destinationDll
        )
    }
    foreach ($candidate in $candidates) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        if ((Get-Sha256 $candidate) -eq $pin.DllSha256) {
            $ortSource = (Resolve-Path -LiteralPath $candidate).Path
            break
        }
        if ($OnnxRuntimePath) {
            throw "$candidate is not Microsoft's ONNX Runtime $ortVersion build for this oliv.exe (SHA-256 differs from the pinned one)."
        }
    }
    if (-not $ortSource) {
        $ortDownloaded = Get-OnnxRuntimeRelease $pin
        $ortSource = Join-Path $ortDownloaded 'onnxruntime.dll'
        if ((Get-Sha256 $ortSource) -ne $pin.DllSha256) {
            Remove-Item -LiteralPath $ortDownloaded -Recurse -Force -ErrorAction SilentlyContinue
            throw "onnxruntime.dll inside $($pin.Archive) does not match its pinned SHA-256; nothing was installed."
        }
    }
}

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
# Never kill another checkout or an unrelated program with the same process name.
foreach ($running in @(Get-Process -Name 'oliv' -ErrorAction SilentlyContinue)) {
    try { $runningPath = $running.Path } catch { continue }
    if ($runningPath -and [string]::Equals($runningPath, $destinationExe, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Process -InputObject $running -Force
        $running.WaitForExit()
    }
}
Copy-IfDifferentPath $sourceExe $destinationExe
Copy-IfDifferentPath $uninstaller (Join-Path $InstallDir 'uninstall-client.ps1')
Copy-IfDifferentPath $example (Join-Path $InstallDir 'config.example.toml')
if ($ortSource) {
    # Beside oliv.exe, which loads it by its full path: Windows has an older
    # onnxruntime.dll of its own in System32 that must not be picked up.
    Copy-IfDifferentPath $ortSource $destinationDll
    foreach ($notice in $ortNotices.Values) {
        $from = Join-Path (Split-Path -Parent $ortSource) $notice
        if (Test-Path -LiteralPath $from -PathType Leaf) {
            Copy-IfDifferentPath $from (Join-Path $InstallDir $notice)
        }
    }
    if ($ortDownloaded) { Remove-Item -LiteralPath $ortDownloaded -Recurse -Force -ErrorAction SilentlyContinue }
}

$configDir = Join-Path $env:APPDATA 'oliv'
$dataDir = Join-Path $env:LOCALAPPDATA 'oliv'
foreach ($dir in @($configDir, $dataDir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Set-PrivateAcl -Path $dir -Directory
}
$config = Join-Path $configDir 'config.toml'
$newConfig = -not (Test-Path -LiteralPath $config)
if ($newConfig) {
    # No credentials are downloaded, logged, embedded, or requested on the CLI.
    Copy-Item -LiteralPath $example -Destination $config
}
# An existing file can have a protected, broadly readable ACL of its own.
# Securing only its parent would leave that token accessible to other users.
Set-PrivateAcl -Path $config

# Windows' Filter Keys shortcut (Right Shift held 8 s): changed only on a yes.
# The daemon reads the answer when it starts, before the first dictation.
$filterKeysFlag = 'pause_filter_keys_shortcut'
$configText = [IO.File]::ReadAllText($config)
$pausedBefore = $configText -match ('(?m)^[ \t]*' + $filterKeysFlag + '[ \t]*=[ \t]*true\b')
$answeredBefore = $configText -match ('(?m)^[ \t]*' + $filterKeysFlag + '[ \t]*=')
$shortcutSaved = $true
try {
    $shortcutSaved = ([int](Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Accessibility\Keyboard Response' -Name Flags -ErrorAction Stop).Flags -band 4) -ne 0
} catch { }
$pauseFilterKeys = if ($PauseFilterKeysShortcut) { $true }
    elseif ($KeepFilterKeysShortcut) { $false }
    elseif (-not $answeredBefore -and $shortcutSaved) { Read-FilterKeysAnswer }
    else { $null }
if ($null -ne $pauseFilterKeys) {
    Set-ConfigFlag $config 'windows' $filterKeysFlag $pauseFilterKeys
    if ($pausedBefore -and -not $pauseFilterKeys) { Restore-FilterKeysShortcut }
}
if ($pauseFilterKeys -or ($null -eq $pauseFilterKeys -and $pausedBefore)) {
    Write-Host 'Filter Keys shortcut (Right Shift held 8 s): off while OLIV runs ([windows] pause_filter_keys_shortcut = true).'
} elseif ($shortcutSaved) {
    Write-Host 'Filter Keys shortcut (Right Shift held 8 s) left on: a dictation held longer ends at its prompt. See docs/WINDOWS.md.'
}

# Windows PowerShell ships with Windows; this does not require VBScript.
# A literal here-string also keeps user-specific paths out of executable code.
$launcherText = @'
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$executable = Join-Path $PSScriptRoot 'oliv.exe'
foreach ($running in @(Get-CimInstance Win32_Process -Filter "Name = 'oliv.exe'")) {
    # `retry` can run for a long time; it must not prevent the daemon starting.
    # Match the complete CLI, accounting for a quoted executable path/argument.
    if ($running.ExecutablePath -and
        [string]::Equals($running.ExecutablePath, $executable, [StringComparison]::OrdinalIgnoreCase) -and
        $running.CommandLine -match '^\s*(?:"[^"]*"|\S+)\s+(?:"daemon"|daemon)\s*$') {
        return
    }
}
$dataDir = Join-Path $env:LOCALAPPDATA 'oliv'
New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
$daemon = Start-Process -FilePath $executable -ArgumentList 'daemon' -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $dataDir 'daemon.stdout.log') `
    -RedirectStandardError (Join-Path $dataDir 'daemon.stderr.log')
try {
    $null = $daemon.Handle
    if ($daemon.WaitForExit(1000)) {
        throw "OLIV daemon exited during startup (code $($daemon.ExitCode)). Check $(Join-Path $dataDir 'daemon.stderr.log')."
    }
} finally {
    $daemon.Dispose()
}
'@
[IO.File]::WriteAllText($launcher, $launcherText, (New-Object Text.UTF8Encoding($false)))
if (-not $NoAutoStart) {
    if (-not (Test-Path -LiteralPath $runKey)) { New-Item -Path $runKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $runKey -Name $runName -Value $runCommand -PropertyType String -Force | Out-Null
}

Write-Host "Installed: $destinationExe"
Write-Host "Config (preserved if already present): $config"
Write-Host "History, pending recordings, and logs: $dataDir"

# Run oliv.exe with its output on this console; returns its exit code.
function Invoke-Oliv([string[]]$Arguments) {
    $process = Start-Process -FilePath $destinationExe -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    try { return $process.ExitCode } finally { $process.Dispose() }
}

# What the installed client says about dictation on this computer.
function Get-OlivReport {
    $report = $null
    # Windows PowerShell 5.1 turns a program's error output into a terminating
    # error when it is redirected under 'Stop'; the exit code is not needed here.
    $ErrorActionPreference = 'Continue'
    try { $report = (& $destinationExe models --json 2>$null) | ConvertFrom-Json } catch { $report = $null }
    return $report
}

# The Microsoft Visual C++ runtime files that Microsoft's onnxruntime.dll
# imports, as this PC's 64-bit system folder has them or not.
function Test-VCRuntime([string]$Architecture) {
    $system = [Environment]::SystemDirectory
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        $system = Join-Path $env:SystemRoot 'Sysnative'
    }
    $names = @('vcruntime140.dll', 'msvcp140.dll')
    if ($Architecture -eq 'x64') { $names += @('vcruntime140_1.dll', 'msvcp140_1.dll') }
    foreach ($name in $names) {
        if (-not (Test-Path -LiteralPath (Join-Path $system $name))) { return $false }
    }
    return $true
}

# Microsoft's own installer for that runtime, from Microsoft's address, run
# only when Windows confirms Microsoft signed the file. It installs for the
# whole PC, so Windows asks for administrator permission. Returns whether it
# finished.
function Install-VCRuntime([string]$Architecture) {
    $name = "vc_redist.$Architecture.exe"
    $url = "https://aka.ms/vs/17/release/$name"
    $download = Join-Path ([IO.Path]::GetTempPath()) ('oliv-' + [Guid]::NewGuid().ToString('N') + '-' + $name)
    try {
        Write-Host "Downloading Microsoft's Visual C++ runtime (about 25 MB): $url"
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $downloaded = $false
        foreach ($attempt in 1..3) {
            $client = New-Object Net.WebClient
            try {
                $client.DownloadFile($url, $download)
                $downloaded = $true
                break
            } catch {
                Write-Host "Download attempt $attempt failed: $($_.Exception.Message)"
                Start-Sleep -Seconds (2 * $attempt)
            } finally {
                $client.Dispose()
            }
        }
        if (-not $downloaded) { throw "could not download $url" }
        $signature = Get-AuthenticodeSignature -LiteralPath $download
        if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or
            $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
            throw "the downloaded $name is not signed by Microsoft (signature: $($signature.Status))"
        }
        Write-Host "Installing it (signed by Microsoft). Windows may ask for permission."
        $process = Start-Process -FilePath $download -ArgumentList @('/install', '/quiet', '/norestart') -Verb RunAs -Wait -PassThru
        try { $code = $process.ExitCode } finally { $process.Dispose() }
        # 0: installed. 3010: installed, Windows wants a restart some time.
        # 1638: a newer version of the runtime is already installed.
        if (@(0, 3010, 1638) -notcontains $code) { throw "Microsoft's installer ended with code $code" }
        Write-Host "Microsoft's Visual C++ runtime is installed (installer code $code)."
        return $true
    } catch {
        Write-Host "Microsoft's Visual C++ runtime was not installed: $($_.Exception.Message)"
        return $false
    } finally {
        Remove-Item -LiteralPath $download -Force -ErrorAction SilentlyContinue
    }
}

# A config that names a server (an existing installation) is left to work as
# before.
$report = Get-OlivReport
$local = $report -and $report.engine -eq 'local'
if ($local -and $ServerOnly) {
    Write-Host 'This config dictates on this computer, and -ServerOnly installed no ONNX Runtime: set up [server] in config.toml, or run the installer again without -ServerOnly.'
} elseif ($local) {
    Write-Host 'Dictation runs on this computer (config.toml: [engine] mode = "local"). Audio never leaves it.'
    $architecture = Get-ExecutableArchitecture $destinationExe
    $needsRuntime = (-not $report.onnxruntime.loads) -and (-not (Test-VCRuntime $architecture))
    if (($needsRuntime -or $InstallVCRuntime) -and -not $NoVCRuntime) {
        if ($needsRuntime) { Write-Host "ONNX Runtime needs Microsoft's Visual C++ runtime, which this PC does not have." }
        if (Install-VCRuntime $architecture) { $report = Get-OlivReport }
    }
    if ($report -and -not $report.onnxruntime.loads) {
        # The file is Microsoft's and still does not load.
        Write-Host "ONNX Runtime does not load: $($report.onnxruntime.problem)"
        Write-Host 'Dictation on this computer will not work until it does. After fixing that, run this installer again.'
    }
    if ($report -and $report.bytes_to_fetch -gt 0) {
        $megabytes = [Math]::Ceiling($report.bytes_to_fetch / 1000000)
        if ($SkipModel) {
            Write-Host "The speech model is not downloaded yet ($megabytes MB, VISAI OpenSpeech, CC BY-SA 4.0). Fetch it with:"
            Write-Host "  & `"$destinationExe`" models download"
        } else {
            Write-Host "Downloading the speech model ($megabytes MB, once). If it is interrupted, run this installer again and it continues."
            if ((Invoke-Oliv @('models', 'download')) -ne 0) {
                throw "The speech model download did not finish. Run this installer again, or: `"$destinationExe`" models download"
            }
        }
    }
} elseif ($DownloadModel) {
    Write-Host 'The speech model was not downloaded: config.toml sends dictation to a server ([engine] mode = "local" switches to this computer).'
}
if (-not $NoStart) {
    & $launcher
    Write-Host 'OLIV started. Hold Right Shift to record; release to dictate; Escape cancels.'
} else {
    Write-Host "Start OLIV with: powershell -NoProfile -ExecutionPolicy Bypass -File `"$launcher`""
}
if ($NoAutoStart) { Write-Host 'Startup entry was left unchanged (-NoAutoStart).' }
else { Write-Host 'OLIV will start hidden when this user next signs in.' }
