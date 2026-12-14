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
# The user PATH is edited raw, keeping its value kind, so %VAR% entries are never expanded.
$bin = Join-Path $root 'bin'
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
try {
    $userPath = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    if ($key.GetValueNames() -contains 'Path') { $kind = $key.GetValueKind('Path') }
    $newPath = $userPath
    if (-not (Test-PathListed $newPath $bin) -and -not (Test-PathListed $machinePath $bin)) {
        $newPath = if ([string]::IsNullOrEmpty($newPath)) { $bin } else { $bin + ';' + $newPath.TrimStart(';') }
    }
    if (-not (Test-PathListed $newPath $root) -and -not (Test-PathListed $machinePath $root)) {
        $newPath = $newPath.TrimEnd(';') + ';' + $root
    }
    if ($newPath -ne $userPath) {
        $key.SetValue('Path', $newPath, $kind)
        [Environment]::SetEnvironmentVariable('GETOLLAMA_PATH_REFRESH', '1', 'User')   # broadcasts WM_SETTINGCHANGE
        [Environment]::SetEnvironmentVariable('GETOLLAMA_PATH_REFRESH', [NullString]::Value, 'User')
    }
} finally {
    $key.Close()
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
