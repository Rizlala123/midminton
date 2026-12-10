#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Launch,
    [string]$PersonManifest,
    [string]$ShuttleManifest,
    [string]$TrackNetArchive
)

$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Open 64-bit PowerShell on an x64 Windows PC.'
}

$root = $PSScriptRoot
$modelDir = Join-Path $root 'models\local'
$cache = Join-Path $modelDir 'setup-cache'
$python = Join-Path $root '.venv\Scripts\python.exe'
$converter = Join-Path $root '.venv-convert\Scripts\python.exe'
$settings = Join-Path $modelDir 'defaults.json'
$programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
$vswhere = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
$trackNetId = '1CfzE87a0f6LhBp0kniSl1-89zaLCZ8cA'
$drivePage = "https://drive.google.com/file/d/$trackNetId/view"
$trackNetSource = 'https://raw.githubusercontent.com/qaz812345/TrackNetV3/6eda442ada1740573f200f836d93edc9a541ee86'
$callerDir = (Get-Location).ProviderPath

function Skip-Step([string]$Name) { Write-Host "[skip] $Name is already ready." }

function Invoke-Checked([string]$File, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    & $File @Arguments 2>&1 | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path -Leaf $File) $($Arguments[0]) exited with code $LASTEXITCODE."
    }
}

function Invoke-Probe([string]$File, [string[]]$Arguments) {
    $command = Get-Command $File -CommandType Application -ErrorAction SilentlyContinue
    if (-not $command) { return }
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $output = @(& $command.Source @Arguments 2>&1)
    $code = $LASTEXITCODE
    # Keep probe output in the transcript only. Return it separately to the readiness check.
    if ($output.Count) { $output | Out-Host }
    if ($code -eq 0) { $output | Where-Object { $_ -is [string] } }
}

function Refresh-Path {
    $entries = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'),
        [Environment]::GetEnvironmentVariable('Path', 'User'),
        "$env:USERPROFILE\.cargo\bin", "$env:LOCALAPPDATA\Microsoft\WinGet\Links") -join ';'
    $env:Path = (($entries -split ';' | Where-Object { $_ } | Select-Object -Unique) |
        ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) }) -join ';'
}

function Ensure-Winget([string]$Name, [string]$Id, [scriptblock]$Ready) {
    if (& $Ready) { Skip-Step $Name; return }
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        throw "Windows App Installer (winget) is needed to install $Name. Install App Installer and rerun setup."
    }
    Write-Host "[install] $Name"
    Invoke-Checked winget.exe @('install', '--id', $Id, '--exact', '--source', 'winget',
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    Refresh-Path
    if (-not (& $Ready)) {
        throw "$Name is still unavailable. Restart PowerShell (or Windows if the installer requested it) and rerun setup."
    }
}

function Get-Download([string]$Uri, [string]$Destination) {
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        Skip-Step (Split-Path -Leaf $Destination)
        return
    }
    Write-Host "[download] $Uri"
    $partial = "$Destination.part"
    Invoke-WebRequest -Uri $Uri -UseBasicParsing -OutFile $partial
    if ((Get-Item -LiteralPath $partial).Length -eq 0) { throw "Empty download: $Uri" }
    Move-Item -LiteralPath $partial -Destination $Destination
}

function Find-BasePython {
    $probe = "import sys, struct; print(sys.executable) if (3, 11) <= sys.version_info[:2] <= (3, 12) and struct.calcsize('P') == 8 else sys.exit(1)"
    foreach ($selector in '-3.11', '-3.12') {
        $path = Invoke-Probe py.exe @($selector, '-c', $probe)
        if ($path) { return $path }
    }
    foreach ($name in @('python.exe', "$env:LOCALAPPDATA\Programs\Python\Python311\python.exe",
            "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe")) {
        $path = Invoke-Probe $name @('-c', $probe)
        if ($path) { return $path }
    }
}

function Ensure-Venv([string]$Interpreter) {
    $probe = "import sys, struct; print('ready') if (3, 11) <= sys.version_info[:2] <= (3, 12) and struct.calcsize('P') == 8 and sys.prefix != sys.base_prefix else sys.exit(1)"
    if (Invoke-Probe $Interpreter @('-c', $probe)) { Skip-Step $Interpreter; return }
    $directory = Split-Path -Parent (Split-Path -Parent $Interpreter)
    if (Test-Path -LiteralPath (Join-Path $directory 'pyvenv.cfg')) {
        throw "Existing environment $directory is unusable. Repair it or move it aside, then rerun setup."
    }
    Ensure-Winget 'Python 3.11/3.12 x64' 'Python.Python.3.11' { [bool](Find-BasePython) }
    Invoke-Checked (Find-BasePython) @('-m', 'venv', $directory)
}

function Test-WebView2 {
    $id = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    foreach ($key in @("HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$id",
            "HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$id")) {
        $installed = Get-ItemProperty -LiteralPath $key -Name pv -ErrorAction SilentlyContinue
        if ($installed -and [version]$installed.pv -gt [version]'0.0.0.0') { return $true }
    }
    return $false
}

function Test-Msvc {
    $compiler = Invoke-Probe $vswhere @('-latest', '-products', '*', '-requires',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath')
    $sdk = Get-Item -Path "$programFilesX86\Windows Kits\10\Lib\*\um\x64\kernel32.lib" -ErrorAction SilentlyContinue
    return [bool]($compiler -and $sdk)
}

function Ensure-Msvc {
    if (Test-Msvc) { Skip-Step 'MSVC and Windows SDK'; return }
    Write-Host '[install] Visual Studio C++ Build Tools and Windows SDK (may request administrator approval)'
    $arguments = @('--passive', '--norestart', '--add', 'Microsoft.VisualStudio.Workload.VCTools', '--includeRecommended')
    $installed = Invoke-Probe $vswhere @('-latest', '-products', 'Microsoft.VisualStudio.Product.BuildTools', '-property', 'installationPath')
    if ($installed) {
        $installer = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\setup.exe'
        $arguments = @('modify', '--installPath', ('"{0}"' -f $installed)) + $arguments
    } else {
        $installer = Join-Path $cache 'vs_BuildTools.exe'
        Get-Download 'https://aka.ms/vs/17/release/vs_BuildTools.exe' $installer
        $arguments += '--wait'
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $installer
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Microsoft Corporation') {
        throw 'Could not verify the Microsoft Visual Studio installer signature.'
    }
    $process = Start-Process -FilePath $installer -ArgumentList $arguments -Verb RunAs -Wait -PassThru
    Write-Host "Visual Studio Installer exit code: $($process.ExitCode)"
    if ($process.ExitCode -in 1641, 3010) { throw 'Restart Windows to finish installing MSVC, then rerun setup.' }
    if ($process.ExitCode -ne 0 -or -not (Test-Msvc)) {
        throw 'MSVC installation did not finish successfully. Check Visual Studio Installer and rerun setup.'
    }
}

function Ensure-Rust {
    $hostInfo = Invoke-Probe rustc.exe @('-vV')
    if (($hostInfo -match '^host: x86_64-pc-windows-msvc$') -and (Invoke-Probe cargo.exe @('--version'))) {
        Skip-Step 'Rust MSVC and Cargo'
        return
    }
    Ensure-Winget 'rustup' 'Rustlang.Rustup' { [bool](Get-Command rustup.exe -ErrorAction SilentlyContinue) }
    $toolchain = 'stable-x86_64-pc-windows-msvc'
    if (-not (Invoke-Probe rustup.exe @('run', $toolchain, 'rustc', '--version')) -or
        -not (Invoke-Probe rustup.exe @('run', $toolchain, 'cargo', '--version'))) {
        Invoke-Checked rustup.exe @('toolchain', 'install', $toolchain, '--profile', 'minimal')
    }
    $env:RUSTUP_TOOLCHAIN = $toolchain
}

function Ensure-ProjectPackages {
    Ensure-Venv $python
    if (-not (Invoke-Probe $python @('-m', 'pip', '--version'))) {
        Invoke-Checked $python @('-m', 'ensurepip')
    }
    $hasCpu = [bool](Invoke-Probe $python @('-m', 'pip', 'show', 'onnxruntime'))
    $hasGpu = [bool](Invoke-Probe $python @('-m', 'pip', 'show', 'onnxruntime-gpu'))
    if ($hasCpu -and $hasGpu) {
        throw 'The environment has both ONNX Runtime variants. Keep one in .venv and rerun setup.'
    }
    $extra = if ($hasGpu) { 'gpu' } else { 'vision' }
    $probe = @'
import importlib.metadata as md
import pathlib, sys, tomllib
from pip._vendor.packaging.requirements import Requirement

project = tomllib.loads(pathlib.Path('python/pyproject.toml').read_text(encoding='utf-8'))['project']
groups = project['optional-dependencies']
try:
    ready = md.version(project['name']) == project['version'] and all(
        (req := Requirement(item)).specifier.contains(md.version(req.name))
        for group in (sys.argv[1], 'export', 'test') for item in groups[group]
    )
except md.PackageNotFoundError:
    ready = False
if ready:
    print('ready')
'@
    if (Invoke-Probe $python @('-c', $probe, $extra)) { Skip-Step 'Midminton Python dependencies' }
    else { Invoke-Checked $python @('-m', 'pip', 'install', '-e', "./python[$extra,export,test]") }

    if ((Test-Path -LiteralPath 'src-tauri\icons\icon.ico' -PathType Leaf) -and
        (Test-Path -LiteralPath 'src-tauri\icons\icon.png' -PathType Leaf)) {
        Skip-Step 'Desktop icons'
    } else { Invoke-Checked $python @('tools/prepare_icons.py') }
    if ((Test-Path -LiteralPath 'node_modules\.bin\tauri.cmd' -PathType Leaf) -and
        (Invoke-Probe npm.cmd @('ls', '--depth=0', '--json'))) {
        Skip-Step 'npm dependencies'
    } else { Invoke-Checked npm.cmd @('install') }
}

function Read-Manifest([string]$Path, [string]$Kind) {
    $manifest = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($manifest.kind -ne $Kind -or -not $manifest.file -or $manifest.sha256 -notmatch '^[0-9a-f]{64}$') {
        throw "Invalid $Kind manifest: $Path"
    }
    $model = $manifest.file
    if (-not [IO.Path]::IsPathRooted($model)) { $model = Join-Path (Split-Path -Parent $Path) $model }
    if ((Get-FileHash -LiteralPath $model -Algorithm SHA256).Hash -ine $manifest.sha256) {
        throw "Model checksum differs from its manifest: $model"
    }
    if ($Kind -eq 'tracknetv3' -and ($manifest.fps -notin @(25, 30, 50, 60) -or
        $manifest.sequence_length -notin (1..16) -or $manifest.bg_mode -notin @('', 'concat'))) {
        throw "Unsupported TrackNet settings in $Path."
    }
}

function Get-TrackNetCheckpoint {
    $checkpoint = Join-Path $modelDir 'TrackNet_best.pt'
    if (Test-Path -LiteralPath $checkpoint -PathType Leaf) {
        Skip-Step 'TrackNet checkpoint'
        return $checkpoint
    }
    $archive = $TrackNetArchive
    if (-not $archive) {
        $archive = Join-Path $modelDir 'TrackNetV3_ckpts.zip'
        if (-not (Test-Path -LiteralPath $archive)) { $archive = Join-Path $cache 'TrackNetV3_ckpts.zip' }
    }
    if (Test-Path -LiteralPath $archive -PathType Leaf) {
        Skip-Step 'TrackNet checkpoint archive'
    } else {
        $downloader = Join-Path $root '.venv-convert\Scripts\gdown.exe'
        if (Invoke-Probe $downloader @('--version')) { Skip-Step 'gdown' }
        else { Invoke-Checked $converter @('-m', 'pip', 'install', 'gdown>=5.2,<6') }
        try {
            Write-Host '[download] Official TrackNetV3 checkpoint archive'
            Invoke-Checked $downloader @($trackNetId, '--output', "$archive.part")
            Move-Item -LiteralPath "$archive.part" -Destination $archive
        } catch {
            throw "TrackNet download failed. Open $drivePage and rerun with -TrackNetArchive pointing to the official ZIP. $($_.Exception.Message)"
        }
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($archive)
        try {
            $entry = @($zip.Entries | Where-Object { $_.Name -ceq 'TrackNet_best.pt' })
            if ($entry.Count -ne 1 -or $entry[0].Length -eq 0) { throw 'ZIP must contain exactly one TrackNet_best.pt.' }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry[0], "$checkpoint.part", $true)
        } finally { $zip.Dispose() }
    } catch {
        throw "Cannot extract TrackNet from $archive. Supply the official ZIP from $drivePage using -TrackNetArchive."
    }
    Move-Item -LiteralPath "$checkpoint.part" -Destination $checkpoint
    return $checkpoint
}

function Export-TrackNet([string]$Manifest) {
    $readyDir = Join-Path $cache 'tracknet-export'
    $stagedModel = Join-Path $readyDir 'tracknet.onnx'
    $stagedManifest = Join-Path $readyDir 'tracknet.json'
    $destination = Join-Path $modelDir 'tracknet.onnx'
    if (-not (Test-Path -LiteralPath $stagedManifest)) {
        if (Test-Path -LiteralPath $destination) {
            throw 'tracknet.onnx is missing its manifest. Supply its matching JSON with -ShuttleManifest, or move the ONNX file aside to prepare the official model.'
        }
        Ensure-Venv $converter
        $checkpoint = Get-TrackNetCheckpoint
        if (Invoke-Probe $converter @('-c', 'import torch; print(torch.__version__)')) { Skip-Step 'PyTorch' }
        else { Invoke-Checked $converter @('-m', 'pip', 'install', '--index-url',
            'https://download.pytorch.org/whl/cpu', 'torch>=2.6,<3') }
        if (Invoke-Probe $converter @('-c', 'import onnx; print(onnx.__version__)')) { Skip-Step 'ONNX' }
        else { Invoke-Checked $converter @('-m', 'pip', 'install', 'onnx>=1.17,<2') }
        Get-Download "$trackNetSource/model.py" (Join-Path $cache 'model.py')
        Get-Download "$trackNetSource/LICENSE" (Join-Path $cache 'TrackNetV3-LICENSE.txt')
        $work = Join-Path $cache ('export-' + [guid]::NewGuid().ToString('N'))
        Invoke-Checked $converter @('tools/export_tracknet.py', '--source', $cache,
            '--checkpoint', $checkpoint, '--output', (Join-Path $work 'tracknet.onnx'), '--fps', '30')
        Move-Item -LiteralPath $work -Destination $readyDir
    }
    Read-Manifest $stagedManifest 'tracknetv3'
    if (Test-Path -LiteralPath $destination) {
        if ((Get-FileHash -LiteralPath $destination).Hash -ne (Get-FileHash -LiteralPath $stagedModel).Hash) {
            throw 'Existing tracknet.onnx differs from the prepared model. Supply a matching manifest or move that file aside.'
        }
    } else {
        Copy-Item -LiteralPath $stagedModel -Destination "$destination.part" -Force
        Move-Item -LiteralPath "$destination.part" -Destination $destination
    }
    Copy-Item -LiteralPath $stagedManifest -Destination $Manifest
}

function Connect-Models {
    $previous = if (Test-Path -LiteralPath $settings) { Get-Content -LiteralPath $settings -Raw | ConvertFrom-Json }
    $person = if ($PersonManifest) { $PersonManifest } elseif ($previous.people) { $previous.people }
        else { Join-Path $modelDir 'yolox_tiny.json' }
    $shuttle = if ($ShuttleManifest) { $ShuttleManifest } elseif ($previous.shuttle) { $previous.shuttle }
        else { Join-Path $modelDir 'tracknet.json' }

    if (Test-Path -LiteralPath $person -PathType Leaf) { Skip-Step 'YOLOX person model registration' }
    elseif ($person -eq (Join-Path $modelDir 'yolox_tiny.json')) {
        $onnx = Join-Path $modelDir 'yolox_tiny.onnx'
        Get-Download 'https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx' $onnx
        Invoke-Checked $python @('tools/register_yolox.py', $onnx, '--size', '416')
    } else { throw "Saved person manifest is missing. Pass -PersonManifest to replace it: $person" }
    Read-Manifest $person 'yolox'

    if (Test-Path -LiteralPath $shuttle -PathType Leaf) { Skip-Step 'TrackNet shuttle model conversion' }
    elseif ($shuttle -eq (Join-Path $modelDir 'tracknet.json')) { Export-TrackNet $shuttle }
    else { throw "Saved shuttle manifest is missing. Pass -ShuttleManifest to replace it: $shuttle" }
    Read-Manifest $shuttle 'tracknetv3'

    if ($previous.people -eq $person -and $previous.shuttle -eq $shuttle) { Skip-Step 'App model defaults'; return }
    # JSON paths stay machine-local and models/local is ignored by Git.
    $json = @{ people = $person; shuttle = $shuttle } | ConvertTo-Json
    [IO.File]::WriteAllText("$settings.part", $json)
    if (Test-Path -LiteralPath $settings) { [IO.File]::Replace("$settings.part", $settings, [NullString]::Value) }
    else { [IO.File]::Move("$settings.part", $settings) }
}

function Save-RedactedLog([string]$Raw, [string]$Destination) {
    # Redact the entire line when a path or credential marker appears. Paths
    # can contain spaces and appear with escaped slashes or as file URIs.
    $esc = [string][char]27
    $pathPattern = '(?i)(?:(?<![a-z0-9])[a-z]:[\\/]|\\\\|file:/{1,3}|(?:^|[\s"(])/(?:[a-z]/|mnt/|users/|home/|tmp/|var/|programdata/|windows/)|(?:^|[\s"(])~[\\/]|%(?:userprofile|localappdata|appdata|temp)%|\$env:(?:userprofile|localappdata|appdata|temp))'
    $secretPattern = '(?i)(?:authorization\s*:|(?:api[-_ ]?key|token|password|secret|username|machine|host application|process id|runas user)\s*[:=]|https?://[^/\s]+@|gh[pousr]_[a-z0-9]{20,}|github_pat_[a-z0-9_]+|S-1-5-21-(?:\d+-){2,}\d+)'
    $writer = [IO.StreamWriter]::new("$Destination.part", $false)
    try {
        foreach ($line in [IO.File]::ReadLines($Raw)) {
            $plain = ($line -replace "$esc\[[0-?]*[ -/]*[@-~]", '') -replace '[\x00-\x08\x0b-\x1f\x7f]', ''
            $decoded = [Uri]::UnescapeDataString($plain)
            if ($decoded -match $pathPattern -or $decoded -match $secretPattern) {
                $writer.WriteLine('[redacted: local path or sensitive detail]')
            } else { $writer.WriteLine($plain) }
        }
    } finally { $writer.Dispose() }
    if (Test-Path -LiteralPath $Destination) {
        [IO.File]::Replace("$Destination.part", $Destination, [NullString]::Value)
    } else {
        [IO.File]::Move("$Destination.part", $Destination)
    }
}

$rawLog = Join-Path ([IO.Path]::GetTempPath()) ('midminton-setup-' + [guid]::NewGuid().ToString('N') + '.txt')
$logDir = Join-Path $root 'setup-logs'
$cleanLog = Join-Path $logDir 'target-pc.txt'
Push-Location -LiteralPath $root
try {
    Start-Transcript -LiteralPath $rawLog -UseMinimalHeader | Out-Null
    try {
        foreach ($name in 'PersonManifest', 'ShuttleManifest', 'TrackNetArchive') {
            $value = Get-Variable -Name $name -ValueOnly
            if ($value) {
                if (-not [IO.Path]::IsPathRooted($value)) { $value = Join-Path $callerDir $value }
                Set-Variable -Name $name -Value (Resolve-Path -LiteralPath $value).Path
            }
        }
        $null = New-Item -ItemType Directory -Path $cache -Force
        Refresh-Path
        Ensure-Winget 'Git' 'Git.Git' { [bool](Invoke-Probe git.exe @('--version')) }
        Ensure-Winget 'Node.js 22.12+ and npm' 'OpenJS.NodeJS.LTS' {
            $version = Invoke-Probe node.exe @('--version')
            [bool]($version -is [string] -and $version -match '^v(\d+\.\d+\.\d+)' -and
                [version]$Matches[1] -ge [version]'22.12.0' -and (Invoke-Probe npm.cmd @('--version')))
        }
        Ensure-Winget 'FFmpeg and ffprobe' 'Gyan.FFmpeg' {
            [bool]((Invoke-Probe ffmpeg.exe @('-version')) -and (Invoke-Probe ffprobe.exe @('-version')))
        }
        if (-not ((Invoke-Probe ffmpeg.exe @('-hide_banner', '-encoders')) -match '\blibx264\b')) {
            throw 'FFmpeg on PATH lacks libx264. Put the full Gyan FFmpeg build on PATH and rerun setup.'
        }
        Ensure-Winget 'WebView2 Runtime' 'Microsoft.EdgeWebView2Runtime' { Test-WebView2 }
        Ensure-Msvc
        Ensure-Rust
        Ensure-ProjectPackages
        Connect-Models
        $env:MIDMINTON_PYTHON = $python
        Write-Host 'Setup complete. Use .\setup.ps1 -Launch to start Midminton.'
        if ($Launch) { Invoke-Checked npm.cmd @('run', 'desktop') }
    } catch {
        Write-Host "Setup stopped: $($_.Exception.Message)"
        throw
    } finally {
        Stop-Transcript | Out-Null
        $null = New-Item -ItemType Directory -Path $logDir -Force
        Save-RedactedLog $rawLog $cleanLog
        Write-Host 'Redacted output saved to setup-logs/target-pc.txt. Review that file before committing it.'
    }
} finally { Pop-Location }
