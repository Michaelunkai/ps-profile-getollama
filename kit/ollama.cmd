@echo off
rem ollama.cmd - cmd.exe entry point for the portable Ollama install.
rem Starts the local server when a client command needs one (via Ensure-OllamaServer.ps1),
rem then runs ollama.exe with the portable data paths. All changes stay inside setlocal.
setlocal EnableExtensions
set "OLLAMA_ROOT=%~dp0"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "ENSURE_ARGS="
if /I "%~1"=="serve" set "ENSURE_ARGS=-ResolveOnly"
if /I "%~1"=="help" set "ENSURE_ARGS=-ResolveOnly"
if /I "%~1"=="-h" set "ENSURE_ARGS=-ResolveOnly"
if /I "%~1"=="--help" set "ENSURE_ARGS=-ResolveOnly"
if /I "%~1"=="version" set "ENSURE_ARGS=-ResolveOnly"
if /I "%~1"=="-v" set "ENSURE_ARGS=-ResolveOnly"
if /I "%~1"=="--version" set "ENSURE_ARGS=-ResolveOnly"

"%PS_EXE%" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%OLLAMA_ROOT%Ensure-OllamaServer.ps1" %ENSURE_ARGS% >nul
if errorlevel 1 exit /b 1
set "OLLAMA_HOST="
if exist "%OLLAMA_ROOT%config\active-host.txt" set /p OLLAMA_HOST=<"%OLLAMA_ROOT%config\active-host.txt"
if not defined OLLAMA_HOST set "OLLAMA_HOST=http://127.0.0.1:21434"

set "OLLAMA_MODELS=%OLLAMA_ROOT%models"
set "OLLAMA_TMPDIR=%OLLAMA_ROOT%tmp"
set "OLLAMA_RUNNERS_DIR=%OLLAMA_ROOT%runners"
set "OLLAMA_NOHISTORY=1"
set "TEMP=%OLLAMA_ROOT%tmp"
set "TMP=%OLLAMA_ROOT%tmp"
set "HOME=%OLLAMA_ROOT%config"
set "USERPROFILE=%OLLAMA_ROOT%config"

"%OLLAMA_ROOT%ollama.exe" %*
set "EXITCODE=%ERRORLEVEL%"
endlocal & exit /b %EXITCODE%
