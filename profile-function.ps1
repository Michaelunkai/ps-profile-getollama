$script = 'F:\study\Platforms\windows\functions\getollama\getollama.ps1'
if (-not (Test-Path -LiteralPath $script -PathType Leaf)) {
    $script = Join-Path ([IO.Path]::GetTempPath()) 'getollama.ps1'
    Write-Host 'getollama: local script missing - fetching it from github.com/Michaelunkai/ps-profile-getollama' -ForegroundColor Yellow
    Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/Michaelunkai/ps-profile-getollama/main/getollama.ps1' -OutFile $script
}
& $script @args