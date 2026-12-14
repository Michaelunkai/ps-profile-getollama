# bin\ollama.ps1 - PATH shim: PowerShell finds this before ..\ollama.exe; forwards to ..\ollama.ps1.
& (Join-Path (Split-Path -Parent $PSScriptRoot) 'ollama.ps1') @args
exit $LASTEXITCODE
