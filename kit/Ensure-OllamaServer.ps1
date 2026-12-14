# Ensure-OllamaServer.ps1 - make sure the portable Ollama server answers, starting it if needed.
#
# Prints the server base URL (for example http://127.0.0.1:21434) on success and exits 0.
# Prints a reason on stderr and exits 1 on failure. Never changes the caller's environment,
# so it is safe to run in-process from ollama.ps1.
#
# Host rule (shared by every launcher): OLLAMA_HOST from the process, else the user's
# OLLAMA_HOST, else http://127.0.0.1:21434. A process value of the old hardcoded
# 127.0.0.1:11434 is ignored when the user value differs, because 11434 sits in a
# Windows-reserved port range on this machine and old launchers leaked it into sessions.
#
#   -ResolveOnly   print the resolved URL without probing or starting the server
#   -TimeoutSec    how long to wait for a starting server (default 60)
[CmdletBinding()]
param(
    [switch]$ResolveOnly,
    [int]$TimeoutSec = 60
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = $PSScriptRoot
$defaultHost = 'http://127.0.0.1:21434'

function ConvertTo-OllamaBaseUri([string]$Value) {
    $v = ('' + $Value).Trim().Trim('"').TrimEnd('/')
    if ($v -eq '') { return $null }
    if ($v -notmatch '^[a-zA-Z][a-zA-Z0-9+.-]*://') { $v = 'http://' + $v }
    $u = $null
    if (-not [Uri]::TryCreate($v, [UriKind]::Absolute, [ref]$u)) { return $null }
    $h = $u.Host
    if ($h -eq '') { $h = '127.0.0.1' }
    $p = $u.Port
    if ($p -le 0 -or $v -notmatch ':\d+$') { $p = 11434 }
    return ('{0}://{1}:{2}' -f $u.Scheme, $h, $p)
}

function Resolve-OllamaBaseUri {
    $userValue = ConvertTo-OllamaBaseUri ([Environment]::GetEnvironmentVariable('OLLAMA_HOST', 'User'))
    $procValue = ConvertTo-OllamaBaseUri $env:OLLAMA_HOST
    if ($procValue -and $procValue -match '^http://(127\.0\.0\.1|localhost):11434$' -and $userValue -and $userValue -ne $procValue) {
        $procValue = $null
    }
    if ($procValue) { return $procValue }
    if ($userValue) { return $userValue }
    return $defaultHost
}

function Test-OllamaReady([string]$ProbeUri) {
    # Direct request with no proxy: a system or HTTP_PROXY proxy must never see the loopback probe.
    $resp = $null
    try {
        $req = [Net.WebRequest]::Create($ProbeUri + '/api/version')
        $req.Proxy = $null
        $req.Timeout = 2000
        $req.ReadWriteTimeout = 2000
        $resp = $req.GetResponse()
        $body = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd()
        return ([int]$resp.StatusCode -eq 200 -and $body -match '"version"')
    } catch {
        return $false
    } finally {
        if ($resp) { $resp.Close() }
    }
}

function Get-ExcludedRange([int]$Port) {
    # Returns the Windows TCP exclusion row covering $Port as @{Start;End;Administered}, or $null.
    $lines = @(& netsh.exe interface ipv4 show excludedportrange protocol=tcp 2>$null)
    foreach ($line in $lines) {
        if ($line -match '^\s*(\d+)\s+(\d+)\s*(\*?)\s*$') {
            $s = [int]$Matches[1]; $e = [int]$Matches[2]
            if ($Port -ge $s -and $Port -le $e) {
                return @{ Start = $s; End = $e; Administered = ($Matches[3] -eq '*') }
            }
        }
    }
    return $null
}

function Get-PortState([int]$Port) {
    # Fast check without CIM: 'free', 'inuse' (something listens) or 'forbidden' (Windows-reserved).
    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
    try {
        $l.Start()
        return 'free'
    } catch {
        $e = $_.Exception
        while ($e -and -not ($e -is [Net.Sockets.SocketException])) { $e = $e.InnerException }
        if ($e -and $e.SocketErrorCode -eq [Net.Sockets.SocketError]::AccessDenied) { return 'forbidden' }
        return 'inuse'
    } finally {
        try { $l.Stop() } catch { }
    }
}

function Get-ListenerProcess([int]$Port) {
    try {
        $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop | Select-Object -First 1
        if (-not $c) { return $null }
        $name = '?'
        try { $name = (Get-Process -Id $c.OwningProcess -ErrorAction Stop).ProcessName } catch { }
        return @{ Id = [int]$c.OwningProcess; Name = $name }
    } catch {
        return $null
    }
}

function Get-LogTail([string]$Path, [long]$Offset, [int]$Lines) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite,Delete')
        try {
            if ($Offset -gt $fs.Length) { $Offset = 0 }
            [void]$fs.Seek($Offset, 'Begin')
            $text = (New-Object IO.StreamReader($fs)).ReadToEnd()
        } finally { $fs.Dispose() }
        $all = @($text -split "`r?`n" | Where-Object { $_ -ne '' })
        return (($all | Select-Object -Last $Lines) -join [Environment]::NewLine)
    } catch {
        return ''
    }
}

function Exit-Failure([string]$Message) {
    $host.UI.WriteErrorLine('ollama: ' + $Message)
    exit 1
}

$mutex = $null
try {
    $baseUri = Resolve-OllamaBaseUri
    $uri = [Uri]$baseUri
    $port = $uri.Port
    $probeHost = $uri.Host
    if ($probeHost -eq '0.0.0.0' -or $probeHost -eq '::' -or $probeHost -eq '[::]') { $probeHost = '127.0.0.1' }
    $probeUri = '{0}://{1}:{2}' -f $uri.Scheme, $probeHost, $port

    $configDir = Join-Path $root 'config'
    if (-not (Test-Path -LiteralPath $configDir -PathType Container)) { [void][IO.Directory]::CreateDirectory($configDir) }
    $activeFile = Join-Path $configDir 'active-host.txt'

    if ($ResolveOnly) {
        [IO.File]::WriteAllText($activeFile, $baseUri, (New-Object Text.ASCIIEncoding))
        Write-Output $baseUri
        exit 0
    }

    if (Test-OllamaReady $probeUri) {
        [IO.File]::WriteAllText($activeFile, $baseUri, (New-Object Text.ASCIIEncoding))
        Write-Output $baseUri
        exit 0
    }

    # One starter at a time; a second caller waits and then finds the server ready.
    $mutex = New-Object Threading.Mutex($false, 'Local\OllamaPortableEnsureServer')
    try { [void]$mutex.WaitOne([TimeSpan]::FromSeconds($TimeoutSec + 5)) } catch [Threading.AbandonedMutexException] { }

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $ready = Test-OllamaReady $probeUri
    if (-not $ready) {
        $state = 'free'
        $listener = $null
        if ($probeHost -eq '127.0.0.1' -or $probeHost -eq 'localhost') { $state = Get-PortState $port } else { $state = 'inuse' }
        if ($state -eq 'forbidden') {
            $excluded = Get-ExcludedRange $port
            $range = if ($excluded) { '{0}-{1}' -f $excluded.Start, $excluded.End } else { 'unknown' }
            Exit-Failure ("port {0} is reserved by Windows (excluded range {1}). Run 'getollama' to reserve a usable port." -f $port, $range)
        }
        if ($state -eq 'inuse') {
            $listener = Get-ListenerProcess $port
            if ($listener -and $listener.Name -notmatch '^ollama') {
                Exit-Failure ("port {0} is in use by {1} (PID {2}), not Ollama. Free it or run 'getollama -Port <other>'." -f $port, $listener.Name, $listener.Id)
            }
        }
        if ($state -eq 'free') {
            $exe = Join-Path $root 'ollama.exe'
            if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
                Exit-Failure ("missing {0}. Run 'getollama' to reinstall." -f $exe)
            }
            $logDir = Join-Path $root 'logs'
            $tmpDir = Join-Path $root 'tmp'
            foreach ($d in @($logDir, $tmpDir, (Join-Path $root 'models'))) {
                if (-not (Test-Path -LiteralPath $d -PathType Container)) { [void][IO.Directory]::CreateDirectory($d) }
            }
            $log = Join-Path $logDir 'server.log'
            if ((Test-Path -LiteralPath $log -PathType Leaf) -and (Get-Item -LiteralPath $log).Length -gt 20MB) {
                Move-Item -LiteralPath $log -Destination ($log + '.1') -Force -ErrorAction SilentlyContinue
            }
            $logOffset = 0L
            if (Test-Path -LiteralPath $log -PathType Leaf) { $logOffset = (Get-Item -LiteralPath $log).Length }
            Add-Content -LiteralPath $log -Value ('==== {0:yyyy-MM-dd HH:mm:ss} serve on {1} (pid {2} starting)' -f (Get-Date), $baseUri, $PID) -Encoding ASCII

            $serverEnv = [ordered]@{
                OLLAMA_HOST        = $baseUri
                OLLAMA_MODELS      = (Join-Path $root 'models')
                OLLAMA_TMPDIR      = $tmpDir
                OLLAMA_RUNNERS_DIR = (Join-Path $root 'runners')
                OLLAMA_NOHISTORY   = '1'
                TEMP               = $tmpDir
                TMP                = $tmpDir
                HOME               = $configDir
                USERPROFILE        = $configDir
            }
            $saved = @{}
            foreach ($n in $serverEnv.Keys) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
            try {
                foreach ($n in $serverEnv.Keys) { [Environment]::SetEnvironmentVariable($n, $serverEnv[$n], 'Process') }
                $cmdLine = '/d /c ""{0}" serve >>"{1}" 2>&1"' -f $exe, $log
                $server = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList $cmdLine -WorkingDirectory $root -WindowStyle Hidden -PassThru
                $null = $server.Handle   # keep the handle so ExitCode is readable after exit
            } finally {
                # Remove-Item for variables that were absent: pwsh turns a $null .NET argument into "".
                foreach ($n in $serverEnv.Keys) {
                    if ($null -eq $saved[$n]) { Remove-Item -LiteralPath ('Env:' + $n) -ErrorAction SilentlyContinue }
                    else { [Environment]::SetEnvironmentVariable($n, $saved[$n], 'Process') }
                }
            }

            while (-not $ready -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 250
                $ready = Test-OllamaReady $probeUri
                if (-not $ready -and $server.HasExited) {
                    # A concurrent starter may own the port; give it a moment before failing.
                    Start-Sleep -Milliseconds 500
                    $ready = Test-OllamaReady $probeUri
                    if (-not $ready) {
                        $tail = Get-LogTail $log $logOffset 12
                        Exit-Failure ("server exited before becoming ready (exit code {0}). Log {1}:{2}{3}" -f $server.ExitCode, $log, [Environment]::NewLine, $tail)
                    }
                }
            }
        } else {
            # An Ollama process already owns the port and is still starting: wait for it.
            while (-not $ready -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 250
                $ready = Test-OllamaReady $probeUri
            }
        }
    }

    if (-not $ready) {
        Exit-Failure ("timed out after {0}s waiting for the server at {1}. See {2}" -f $TimeoutSec, $baseUri, (Join-Path $root 'logs\server.log'))
    }
    [IO.File]::WriteAllText($activeFile, $baseUri, (New-Object Text.ASCIIEncoding))
    Write-Output $baseUri
    exit 0
} catch {
    Exit-Failure $_.Exception.Message
} finally {
    if ($mutex) { try { $mutex.ReleaseMutex() } catch { }; $mutex.Dispose() }
}
