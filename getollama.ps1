<#
getollama - install, repair and verify the portable Ollama in F:\backup\windowsapps\installed\ollama.

Idempotent: run it any time something about Ollama looks wrong.
  1. data folders
  2. ollama.exe (restored from packages\*.zip, else downloaded from the official release)
  3. launcher kit (Ensure-OllamaServer.ps1, ollama.ps1, ollama.cmd, bin\ollama.cmd, ...)
  4. user environment: OLLAMA_MODELS, OLLAMA_HOME, OLLAMA_HOST, PATH
  5. server port pinned with a persistent Windows port exclusion, so Hyper-V/WinNAT can
     never reserve it (that is what broke 11434: it sits in a reserved range here)
  6. server started and checked: API, 'ollama list' via PowerShell and via cmd

Usage:  getollama [-Port <n>] [-InstallRoot <dir>] [-SkipReserve] [-NoVerify]
Exit:   0 PASS, 1 FAIL
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 65535)][int]$Port = 0,
    [string]$InstallRoot = 'F:\backup\windowsapps\installed\ollama',
    [switch]$SkipReserve,
    [switch]$NoVerify,
    [string]$ElevatedReserve   # internal: result file of the elevated port-reservation helper
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$DefaultPort = 21434
$RepoRaw = 'https://raw.githubusercontent.com/Michaelunkai/ps-profile-getollama/main'
$ReleaseZip = 'https://github.com/ollama/ollama/releases/latest/download/ollama-windows-amd64.zip'
$KitFiles = @('Ensure-OllamaServer.ps1', 'ollama.ps1', 'ollama.cmd', 'bin\ollama.ps1', 'bin\ollama.cmd', 'Initialize-Ollama.ps1', 'README.md')

function Get-ExclusionRows {
    $rows = @()
    foreach ($line in @(& netsh.exe interface ipv4 show excludedportrange protocol=tcp 2>$null)) {
        if ($line -match '^\s*(\d+)\s+(\d+)\s*(\*?)\s*$') {
            $rows += , @{ Start = [int]$Matches[1]; End = [int]$Matches[2]; Administered = ($Matches[3] -eq '*') }
        }
    }
    return , $rows
}

function Get-ExclusionFor([int]$P) {
    foreach ($r in (Get-ExclusionRows)) { if ($P -ge $r.Start -and $P -le $r.End) { return $r } }
    return $null
}

function Stop-OllamaOnPort([int]$P) {
    $stopped = @()
    foreach ($c in @(Get-NetTCPConnection -LocalPort $P -State Listen -ErrorAction SilentlyContinue)) {
        $proc = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue
        if (-not $proc -or $proc.ProcessName -notmatch '^ollama') { continue }
        # The server's runners (ollama runner / llama-server) are its descendants: stop the whole tree.
        $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
        $tree = @($proc.Id)
        for ($i = 0; $i -lt $tree.Count; $i++) {
            foreach ($child in $all) { if ($child.ParentProcessId -eq $tree[$i] -and $tree -notcontains [int]$child.ProcessId) { $tree += [int]$child.ProcessId } }
        }
        [array]::Reverse($tree)
        foreach ($id in $tree) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
        $stopped += ('{0} (PID {1})' -f $proc.ProcessName, $proc.Id)
    }
    $until = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $until -and @(Get-NetTCPConnection -LocalPort $P -State Listen -ErrorAction SilentlyContinue).Count -gt 0) {
        Start-Sleep -Milliseconds 200
    }
    return , $stopped
}

# ---- elevated helper: stop Ollama on the port, then add the persistent exclusion ----
if ($ElevatedReserve) {
    $log = New-Object Collections.Generic.List[string]
    try {
        foreach ($s in (Stop-OllamaOnPort $Port)) { $log.Add('stopped ' + $s) }
        $out = @(& netsh.exe interface ipv4 add excludedportrange protocol=tcp startport=$Port numberofports=1 store=persistent 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
        $log.Add(('netsh exit {0}: {1}' -f $LASTEXITCODE, ($out -join ' ')))
    } catch {
        $log.Add('error: ' + $_.Exception.Message)
    }
    [IO.File]::WriteAllLines($ElevatedReserve, $log.ToArray())
    exit 0
}

$failures = New-Object Collections.Generic.List[string]
function Write-Step([string]$Text) { Write-Host ('getollama: ' + $Text) -ForegroundColor Cyan }
function Write-Ok([string]$Text) { Write-Host ('  OK   ' + $Text) -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host ('  WARN ' + $Text) -ForegroundColor Yellow }
function Write-Fail([string]$Text) { Write-Host ('  FAIL ' + $Text) -ForegroundColor Red; $failures.Add($Text) }

function Test-Admin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-PortBindable([int]$P) {
    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $P)
    try { $l.Start(); return $true } catch { return $false } finally { try { $l.Stop() } catch { } }
}

function Find-UsablePort([int]$From) {
    $rows = Get-ExclusionRows
    for ($p = $From; $p -le 65535; $p++) {
        $hit = $false
        foreach ($r in $rows) { if ($p -ge $r.Start -and $p -le $r.End) { $hit = $true; break } }
        if (-not $hit -and (Test-PortBindable $p)) { return $p }
    }
    throw 'no usable TCP port found'
}

function Test-PathListed([string]$List, [string]$Dir) {
    foreach ($entry in @(('' + $List) -split ';')) {
        if ($entry.Trim().Trim('"').TrimEnd('\') -ieq $Dir.TrimEnd('\')) { return $true }
    }
    return $false
}

function Get-OllamaVersion([string]$Exe) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $null }
    try {
        $text = (@(& $Exe --version 2>&1 | ForEach-Object { "$_" }) -join ' ')
        if ($LASTEXITCODE -ne 0) { return $null }
        $m = [regex]::Match($text, 'version is (\S+)')
        if ($m.Success) { return $m.Groups[1].Value }
        return 'unknown'
    } catch {
        return $null
    }
}

function Get-WebFile([string]$Url, [string]$OutFile) {
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $curl) {
        & $curl -fsSL --retry 3 -o $OutFile $Url
        if ($LASTEXITCODE -ne 0) { throw "download failed ($LASTEXITCODE): $Url" }
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $OutFile
    }
}

function Set-UserEnv([string]$Name, [string]$Value) {
    if ([Environment]::GetEnvironmentVariable($Name, 'User') -ne $Value) {
        [Environment]::SetEnvironmentVariable($Name, $Value, 'User')
        Write-Ok ('user {0} = {1}' -f $Name, $Value)
    }
    Set-Item -Path ('Env:' + $Name) -Value $Value
}

try {
    $InstallRoot = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    $exe = Join-Path $InstallRoot 'ollama.exe'

    # 1. folders --------------------------------------------------------------------
    Write-Step ('install root ' + $InstallRoot)
    foreach ($name in @('', 'bin', 'models', 'tmp', 'runners', 'config', 'logs', 'packages')) {
        $dir = Join-Path $InstallRoot $name
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { [void][IO.Directory]::CreateDirectory($dir); Write-Ok ('created ' + $dir) }
    }

    # 2. binary ---------------------------------------------------------------------
    Write-Step 'ollama.exe'
    $version = Get-OllamaVersion $exe
    if (-not $version) {
        $packages = Join-Path $InstallRoot 'packages'
        $zip = Get-ChildItem -LiteralPath $packages -Filter 'ollama-windows-amd64*.zip' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '-(rocm|mlx)-' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $zip) {
            $zipPath = Join-Path $packages 'ollama-windows-amd64.zip'
            Write-Host ('  downloading ' + $ReleaseZip)
            Get-WebFile $ReleaseZip $zipPath
            $zip = Get-Item -LiteralPath $zipPath
        }
        $extras = @(Get-ChildItem -LiteralPath $packages -Filter 'ollama-windows-amd64-*.zip' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '-(rocm|mlx)-' })
        foreach ($archive in @(@($zip) + $extras)) {
            Write-Host ('  extracting ' + $archive.Name)
            & (Join-Path $env:SystemRoot 'System32\tar.exe') -xf $archive.FullName -C $InstallRoot
            if ($LASTEXITCODE -ne 0) { throw ('extracting {0} failed ({1})' -f $archive.Name, $LASTEXITCODE) }
        }
        $version = Get-OllamaVersion $exe
    }
    if ($version) { Write-Ok ('ollama ' + $version) } else { Write-Fail ('ollama.exe is missing or broken: ' + $exe) }

    # 3. launcher kit ---------------------------------------------------------------
    Write-Step 'launchers'
    $kitDir = Join-Path $PSScriptRoot 'kit'
    foreach ($rel in $KitFiles) {
        $dst = Join-Path $InstallRoot $rel
        $src = Join-Path $kitDir $rel
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
            $src = Join-Path ([IO.Path]::GetTempPath()) ('getollama-kit-' + ($rel -replace '[\\/]', '-'))
            Get-WebFile ($RepoRaw + '/kit/' + ($rel -replace '\\', '/')) $src
        }
        $dstDir = Split-Path -Parent $dst
        if (-not (Test-Path -LiteralPath $dstDir -PathType Container)) { [void][IO.Directory]::CreateDirectory($dstDir) }
        if (-not (Test-Path -LiteralPath $dst -PathType Leaf) -or (Get-FileHash -LiteralPath $src).Hash -ne (Get-FileHash -LiteralPath $dst).Hash) {
            Copy-Item -LiteralPath $src -Destination $dst -Force
            Write-Ok ('updated ' + $rel)
        }
    }
    Write-Ok 'launchers current'

    # 4. environment ----------------------------------------------------------------
    Write-Step 'environment'

    # First undo what the old ollama.ps1 leaked into this session (it never restored these), so
    # nothing below reads or expands values that point into the install folder.
    $profileDir = $null
    try {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $profileDir = (Get-ItemProperty -LiteralPath ('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\' + $sid) -ErrorAction Stop).ProfileImagePath
    } catch { }
    if ($profileDir -and $env:USERPROFILE -like ($InstallRoot + '*')) { $env:USERPROFILE = $profileDir; Write-Ok ('session USERPROFILE restored to ' + $profileDir) }
    $userEnvKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    try {
        if ($env:HOME -like ($InstallRoot + '*')) {
            $raw = $null
            if ($userEnvKey) { $raw = $userEnvKey.GetValue('HOME', $null, 'DoNotExpandEnvironmentNames') }
            if ($raw) { $env:HOME = [Environment]::ExpandEnvironmentVariables($raw) } else { Remove-Item Env:HOME -ErrorAction SilentlyContinue }
            Write-Ok 'session HOME restored'
        }
        foreach ($name in @('TEMP', 'TMP')) {
            if ((Get-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue).Value -like ($InstallRoot + '*')) {
                $raw = $null
                if ($userEnvKey) { $raw = $userEnvKey.GetValue($name, $null, 'DoNotExpandEnvironmentNames') }
                if (-not $raw) { $raw = '%USERPROFILE%\AppData\Local\Temp' }
                Set-Item -Path ('Env:' + $name) -Value ([Environment]::ExpandEnvironmentVariables($raw))
                Write-Ok ('session {0} restored' -f $name)
            }
        }
    } finally {
        if ($userEnvKey) { $userEnvKey.Close() }
    }

    Set-UserEnv 'OLLAMA_MODELS' (Join-Path $InstallRoot 'models')
    Set-UserEnv 'OLLAMA_HOME' $InstallRoot
    # With an NVIDIA GPU, Ollama uses CUDA; its Vulkan probe only finds GPUs it then drops and
    # adds ~10 s to every server start. Default it off unless the user already chose a value.
    if ($null -eq [Environment]::GetEnvironmentVariable('OLLAMA_VULKAN', 'User') -and $null -eq [Environment]::GetEnvironmentVariable('OLLAMA_VULKAN', 'Machine')) {
        if (@(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'NVIDIA' }).Count -gt 0) {
            Set-UserEnv 'OLLAMA_VULKAN' '0'
            Write-Ok 'NVIDIA GPU found: Vulkan probe off for faster server start (set user OLLAMA_VULKAN=1 to undo)'
        }
    }
    foreach ($name in @('OLLAMA_MODELS', 'OLLAMA_HOME')) {
        $machineValue = [Environment]::GetEnvironmentVariable($name, 'Machine')
        if ($machineValue -and $machineValue.TrimEnd('\') -notlike ($InstallRoot + '*')) {
            Write-Warn ('machine {0} = {1} (user value wins in new sessions)' -f $name, $machineValue)
        }
    }

    # PATH: <root>\bin (ollama.ps1 + ollama.cmd wrappers) must come before <root> (ollama.exe),
    # so a bare 'ollama' in PowerShell and in cmd.exe always goes through a wrapper that starts
    # the server. <root> stays on PATH for programs that look for ollama.exe itself.
    # The user PATH is read raw and written back with its original value kind: going through
    # [Environment] would expand %VAR% entries with this session's values and store them as text.
    $binDir = Join-Path $InstallRoot 'bin'
    $machineListed = Test-PathListed ([Environment]::GetEnvironmentVariable('Path', 'Machine')) $InstallRoot
    $pathKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $userPath = [string]$pathKey.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        $pathKind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        if ($pathKey.GetValueNames() -contains 'Path') { $pathKind = $pathKey.GetValueKind('Path') }
        $entries = @($userPath -split ';' | Where-Object { $_.Trim() -ne '' })
        $isOurs = { param($e) $x = [Environment]::ExpandEnvironmentVariables($e.Trim().Trim('"')).TrimEnd('\'); ($x -ieq $binDir -or $x -ieq $InstallRoot) }
        $kept = @($entries | Where-Object { -not (& $isOurs $_) })
        $insertAt = $kept.Count
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if (& $isOurs $entries[$i]) { $insertAt = @($entries[0..$i] | Where-Object { -not (& $isOurs $_) }).Count; break }
        }
        $wanted = @($binDir); if (-not $machineListed) { $wanted += $InstallRoot }
        $newEntries = @()
        if ($insertAt -gt 0) { $newEntries += $kept[0..($insertAt - 1)] }
        $newEntries += $wanted
        if ($insertAt -lt $kept.Count) { $newEntries += $kept[$insertAt..($kept.Count - 1)] }
        $newUserPath = $newEntries -join ';'
        if ($newUserPath -ne $userPath.TrimEnd(';')) {
            $pathKey.SetValue('Path', $newUserPath, $pathKind)
            # Tell Explorer and new processes (WM_SETTINGCHANGE) without compiling a P/Invoke.
            [Environment]::SetEnvironmentVariable('GETOLLAMA_PATH_REFRESH', '1', 'User')
            [Environment]::SetEnvironmentVariable('GETOLLAMA_PATH_REFRESH', [NullString]::Value, 'User')   # [NullString]: pwsh would pass "" for $null
            Write-Ok ('user PATH: {0} before {1}' -f $binDir, $InstallRoot)
        }
    } finally {
        $pathKey.Close()
    }
    if ($machineListed) { Write-Warn ('{0} is on the machine PATH, which precedes the user PATH: cmd.exe may run ollama.exe without auto-start' -f $InstallRoot) }
    $procEntries = @(@($env:Path -split ';') | Where-Object { $_.Trim() -ne '' -and $_.Trim().Trim('"').TrimEnd('\') -ine $binDir })
    $env:Path = (@($binDir) + $procEntries) -join ';'
    if (-not (Test-PathListed $env:Path $InstallRoot)) { $env:Path = $env:Path + ';' + $InstallRoot }

    # 5. port -----------------------------------------------------------------------
    Write-Step 'server port'
    $hostName = '127.0.0.1'
    $currentPort = $DefaultPort
    $userHost = [Environment]::GetEnvironmentVariable('OLLAMA_HOST', 'User')
    if ($userHost -match '^(?:https?://)?(\[[^\]]+\]|[^/:]+):(\d+)/?$') { $hostName = $Matches[1]; $currentPort = [int]$Matches[2] }
    if ($Port -gt 0) { $currentPort = $Port }
    $Port = $currentPort

    $row = Get-ExclusionFor $Port
    if ($row -and -not $row.Administered) {
        $newPort = Find-UsablePort ($Port + 1)
        Write-Warn ('port {0} is inside Windows-reserved range {1}-{2}; moving the server to {3}' -f $Port, $row.Start, $row.End, $newPort)
        $Port = $newPort
        $row = $null
    }
    if ($row -and $row.Administered) {
        Write-Ok ('port {0} is pinned (persistent administered exclusion)' -f $Port)
    } elseif ($SkipReserve) {
        Write-Warn ('port {0} is not pinned (-SkipReserve); Windows may reserve it after a reboot' -f $Port)
    } else {
        $resultFile = Join-Path ([IO.Path]::GetTempPath()) ('getollama-reserve-{0}.txt' -f [guid]::NewGuid().ToString('N'))
        $helperArgs = @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath),
            '-ElevatedReserve', ('"{0}"' -f $resultFile), '-Port', $Port, '-InstallRoot', ('"{0}"' -f $InstallRoot))
        $ps5 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        try {
            if (Test-Admin) {
                Start-Process -FilePath $ps5 -ArgumentList $helperArgs -WindowStyle Hidden -Wait
            } else {
                Start-Process -FilePath $ps5 -ArgumentList $helperArgs -Verb RunAs -WindowStyle Hidden -Wait
            }
        } catch {
            Write-Warn ('elevation refused or failed: ' + $_.Exception.Message)
        }
        if (Test-Path -LiteralPath $resultFile) {
            foreach ($line in [IO.File]::ReadAllLines($resultFile)) { Write-Host ('  ' + $line) }
            Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue
        }
        $row = Get-ExclusionFor $Port
        if ($row -and $row.Administered) {
            Write-Ok ('port {0} pinned with a persistent exclusion' -f $Port)
        } else {
            Write-Warn ('port {0} could not be pinned; it works now but Windows may reserve it after a reboot (rerun getollama as admin)' -f $Port)
        }
    }
    Set-UserEnv 'OLLAMA_HOST' ('http://{0}:{1}' -f $hostName, $Port)

    # 6. verify ---------------------------------------------------------------------
    if (-not $NoVerify) {
        Write-Step 'verify'
        $baseUri = @(& (Join-Path $InstallRoot 'Ensure-OllamaServer.ps1'))[-1]
        if ($LASTEXITCODE -ne 0 -or -not $baseUri) {
            Write-Fail 'server did not start (see message above)'
        } else {
            $listener = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
            Write-Ok ('server ready at {0}{1}' -f $baseUri, $(if ($listener) { ' (PID ' + $listener.OwningProcess + ')' } else { '' }))
            try {
                $req = [Net.WebRequest]::Create($baseUri + '/api/version'); $req.Proxy = $null; $req.Timeout = 5000
                $resp = $req.GetResponse()
                try { $body = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
                Write-Ok ('API /api/version ' + $body)
            } catch {
                Write-Fail ('API /api/version: ' + $_.Exception.Message)
            }
            $ps5 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $psOut = @(& $ps5 -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $InstallRoot 'ollama.ps1') list 2>&1 | ForEach-Object { "$_" })
            if ($LASTEXITCODE -eq 0) { Write-Ok ('ollama list via PowerShell: {0} model(s)' -f [Math]::Max(0, $psOut.Count - 1)) } else { Write-Fail ('ollama list via PowerShell exit {0}: {1}' -f $LASTEXITCODE, ($psOut -join ' ')) }
            $cmdOut = @(& (Join-Path $env:SystemRoot 'System32\cmd.exe') /d /c ('"{0}" list' -f (Join-Path $InstallRoot 'ollama.cmd')) 2>&1 | ForEach-Object { "$_" })
            if ($LASTEXITCODE -eq 0) { Write-Ok ('ollama list via cmd: {0} model(s)' -f [Math]::Max(0, $cmdOut.Count - 1)) } else { Write-Fail ('ollama list via cmd exit {0}: {1}' -f $LASTEXITCODE, ($cmdOut -join ' ')) }
            foreach ($line in $psOut) { Write-Host ('  ' + $line) }
        }
    }
} catch {
    Write-Fail $_.Exception.Message
}

if ($failures.Count -gt 0) {
    Write-Host ('getollama: FAIL ({0} problem(s))' -f $failures.Count) -ForegroundColor Red
    exit 1
}
Write-Host 'getollama: PASS' -ForegroundColor Green
exit 0
