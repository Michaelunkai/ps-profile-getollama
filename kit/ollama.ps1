# ollama.ps1 - PowerShell entry point for the portable Ollama install.
# PowerShell resolves this before ollama.exe on PATH. It starts the local server when a
# client command needs one, runs ollama.exe with the portable data paths, and restores the
# caller's environment afterwards (the old launcher left USERPROFILE/TEMP/OLLAMA_HOST
# pointing into this folder for the rest of the session).
$root = $PSScriptRoot
$exe = Join-Path $root 'ollama.exe'
$ensure = Join-Path $root 'Ensure-OllamaServer.ps1'
$noServer = @('serve', 'help', '-h', '--help', 'version', '-v', '--version')

if ($args.Count -gt 0 -and $noServer -contains [string]$args[0]) {
    $baseUri = & $ensure -ResolveOnly
} else {
    $baseUri = & $ensure
}
if ($LASTEXITCODE -ne 0 -or -not $baseUri) { exit 1 }
$baseUri = @($baseUri)[-1]

$config = Join-Path $root 'config'
$tmp = Join-Path $root 'tmp'
$clientEnv = [ordered]@{
    OLLAMA_HOST        = $baseUri
    OLLAMA_MODELS      = (Join-Path $root 'models')
    OLLAMA_TMPDIR      = $tmp
    OLLAMA_RUNNERS_DIR = (Join-Path $root 'runners')
    OLLAMA_NOHISTORY   = '1'
    TEMP               = $tmp
    TMP                = $tmp
    HOME               = $config
    USERPROFILE        = $config
}
$saved = @{}
foreach ($name in $clientEnv.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
$code = 1
try {
    foreach ($name in $clientEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $clientEnv[$name], 'Process') }
    & $exe @args
    $code = $LASTEXITCODE
} finally {
    # Remove-Item for variables that were absent: pwsh turns a $null .NET argument into "".
    foreach ($name in $clientEnv.Keys) {
        if ($null -eq $saved[$name]) { Remove-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
}
exit $code
