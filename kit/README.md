# Ollama portable installation

This folder is a self-contained Ollama for Windows x64. Model data, runners, temporary files and
configuration stay in subfolders here. The launchers in this folder are managed by `getollama`
(repo: https://github.com/Michaelunkai/ps-profile-getollama); edit them there, not here.

## Use

```powershell
ollama list            # PowerShell resolves bin\ollama.ps1, cmd.exe resolves bin\ollama.cmd
ollama run <model>
getollama              # install / repair / verify everything (profile function)
```

`bin` is on the user PATH ahead of this folder, so a bare `ollama` in PowerShell or cmd.exe always
goes through a wrapper that starts the server first. This folder stays on PATH for programs that
look for `ollama.exe` itself.

Client commands start the local server automatically (`Ensure-OllamaServer.ps1`). Server output
goes to `logs\server.log`; when the server cannot start, the last log lines are shown.

## Server address

One rule in every launcher: `OLLAMA_HOST` from the process, else the user's `OLLAMA_HOST`, else
`http://127.0.0.1:21434`. The Ollama default port 11434 is not used: on this machine Windows
reserves 11401-11500 for Hyper-V/WinNAT, so `ollama serve` fails there with "bind: An attempt
was made to access a socket in a way forbidden by its access permissions". `getollama` pins the
chosen port with a persistent administered exclusion
(`netsh int ipv4 add excludedportrange protocol=tcp startport=21434 numberofports=1 store=persistent`)
so Windows can never reserve it after a reboot.

## Files

* `Ensure-OllamaServer.ps1` - probe `/api/version`, start `ollama.exe serve` if needed, print the URL
* `ollama.ps1` - PowerShell launcher; restores the caller's environment after each call
* `ollama.cmd`, `bin\ollama.cmd` - cmd.exe launchers
* `bin\ollama.ps1` - PATH shim that forwards to `ollama.ps1`
* `Initialize-Ollama.ps1` - minimal in-folder setup (folders, PATH, binary check)
* `packages\` - official archives kept for local repair; `getollama` re-extracts them if `ollama.exe` breaks
