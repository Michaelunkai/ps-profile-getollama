# Initialize-Ollama.ps1 - in-folder setup for the portable Ollama install (PowerShell 5.1+).
# Creates the data folders, validates ollama.exe, makes sure this folder is on the user PATH
# (PowerShell then resolves ollama.ps1, cmd.exe resolves ollama.exe), and prints the server
# URL from the shared host rule in Ensure-OllamaServer.ps1. 'getollama' does all of this and
# also reserves the server port and verifies a running server.
$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$exe = Join-Path $root 'ollama.exe'

foreach ($name in @('bin', 'models', 'tmp', 'runners', 'config', 'logs')) {
    $dir = Join-Path $root $name
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { [void][IO.Directory]::CreateDirectory($dir) }
}

foreach ($file in @('ollama.exe', 'ollama.ps1', 'ollama.cmd', 'Ensure-OllamaServer.ps1', 'bin\ollama.cmd')) {
    $path = Join-Path $root $file
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required Ollama file is missing: $path (run 'getollama' to repair)" }
}

function Test-PathListed([string]$List, [string]$Dir) {
    foreach ($entry in @(('' + $List) -split ';')) {
        if ($entry.Trim().Trim('"').TrimEnd('\') -ieq $Dir.TrimEnd('\')) { return $true }
    }
    return $false
}

# bin (wrappers) first so a bare 'ollama' auto-starts the server; root keeps ollama.exe findable.
$bin = Join-Path $root 'bin'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if (-not (Test-PathListed $userPath $bin) -and -not (Test-PathListed $machinePath $bin)) {
    $userPath = if ([string]::IsNullOrEmpty($userPath)) { $bin } else { $bin + ';' + $userPath.TrimStart(';') }
    [Environment]::SetEnvironmentVariable('Path', $userPath, 'User')
}
if (-not (Test-PathListed $userPath $root) -and -not (Test-PathListed $machinePath $root)) {
    [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ';' + $root), 'User')
}
if (-not (Test-PathListed $env:Path $bin)) { $env:Path = $bin + ';' + $env:Path }
if (-not (Test-PathListed $env:Path $root)) { $env:Path = $env:Path.TrimEnd(';') + ';' + $root }

$versionOutput = @(& $exe --version 2>&1 | ForEach-Object { "$_" })
if ($LASTEXITCODE -ne 0) { throw "ollama.exe --version failed with exit code ${LASTEXITCODE}: $($versionOutput -join ' ')" }

$baseUri = & (Join-Path $root 'Ensure-OllamaServer.ps1') -ResolveOnly
if ($LASTEXITCODE -ne 0) { throw 'Could not resolve the Ollama server URL.' }

Write-Output ('Ollama initialized: ' + (($versionOutput | Where-Object { $_ -match 'version' }) -join ' '))
Write-Output ('Ollama data root: ' + $root)
Write-Output ('Ollama server URL: ' + $baseUri)
