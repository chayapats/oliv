#Requires -Version 5.1
<#
.SYNOPSIS
Install an already-built OLIV Windows client for the current user.
.DESCRIPTION
Installs oliv.exe and, for dictation on this computer, Microsoft's ONNX Runtime
beside it (checked against a pinned SHA-256; downloaded from Microsoft's GitHub
release when the file is not next to this script). The speech model is a
separate download of about 545 MB: pass -DownloadModel, or run
"oliv.exe models download" afterwards.
.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-client.ps1 -DownloadModel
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
    # Fetch the speech model now (about 545 MB; continues an earlier attempt).
    [switch]$DownloadModel,
    # Skip ONNX Runtime: dictation through a server only.
    [switch]$ServerOnly,
    [switch]$NoStart,
    [switch]$NoAutoStart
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

function Copy-IfDifferentPath([string]$Source, [string]$Destination) {
    if (-not [string]::Equals([IO.Path]::GetFullPath($Source), [IO.Path]::GetFullPath($Destination), [StringComparison]::OrdinalIgnoreCase)) {
        Copy-Item -LiteralPath $Source -Destination $Destination -Force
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
    Set-Acl -LiteralPath $Path -AclObject $acl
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

# What the installed client says about dictation on this computer. A config
# that names a server (an existing installation) is left to work as before.
$report = $null
# Windows PowerShell 5.1 turns a program's error output into a terminating
# error when it is redirected under 'Stop'; the exit code is not needed here.
$ErrorActionPreference = 'Continue'
try { $report = (& $destinationExe models --json 2>$null) | ConvertFrom-Json } catch { $report = $null }
finally { $ErrorActionPreference = 'Stop' }
$local = $report -and $report.engine -eq 'local'
if ($local -and $ServerOnly) {
    Write-Host 'This config dictates on this computer, and -ServerOnly installed no ONNX Runtime: set up [server] in config.toml, or run the installer again without -ServerOnly.'
} elseif ($local) {
    Write-Host 'Dictation runs on this computer (config.toml: [engine] mode = "local"). Audio never leaves it.'
    if (-not $report.onnxruntime.loads) {
        # The file is Microsoft's and still did not load: on a new Windows
        # installation the Visual C++ runtime it needs can be missing.
        Write-Host "ONNX Runtime did not load: $($report.onnxruntime.problem)"
        Write-Host 'After installing that Microsoft package, run this installer again.'
    }
    if ($DownloadModel) {
        if ((Invoke-Oliv @('models', 'download')) -ne 0) {
            throw "The speech model download did not finish. Run this again to continue it: `"$destinationExe`" models download"
        }
    } elseif ($report.bytes_to_fetch -gt 0) {
        $megabytes = [Math]::Ceiling($report.bytes_to_fetch / 1000000)
        Write-Host "The speech model is not downloaded yet ($megabytes MB, VISAI OpenSpeech, CC BY-SA 4.0). Fetch it with:"
        Write-Host "  & `"$destinationExe`" models download"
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
