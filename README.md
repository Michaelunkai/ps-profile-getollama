# getollama

`getollama` installs, repairs and verifies the portable Ollama in
`F:\backup\windowsapps\installed\ollama`, and keeps the `ollama` command working in PowerShell 5.1,
PowerShell 7 and cmd.exe. It is safe to run any time; every step is idempotent.

```powershell
getollama                 # repair + verify, prints PASS/FAIL (exit 0/1)
getollama -Port 21500     # move the server to another port (pinned the same way)
getollama -NoVerify       # repair only
getollama -SkipReserve    # do not pin the port (no elevation)
```

## The bug this fixes

`ollama` / `olll` failed with `Ollama server exited before becoming ready (exit code 1)`.
The real error was hidden: `ollama serve` could not bind `127.0.0.1:11434`:

```
Error: listen tcp 127.0.0.1:11434: bind: An attempt was made to access a socket in a way forbidden by its access permissions.
```

On this machine the TCP dynamic port range starts at 10000, and Hyper-V/WinNAT reserves blocks
inside it at boot (`netsh int ipv4 show excludedportrange protocol=tcp` showed 11401-11500).
The launchers hardcoded 11434, while the user environment already pointed clients at
`OLLAMA_HOST=http://127.0.0.1:21434`.

## What getollama does

1. Creates the data folders.
2. Checks `ollama.exe --version`; if it is missing or broken, re-extracts the official archives in
   `packages\` (or downloads `ollama-windows-amd64.zip` from the latest Ollama release).
3. Lays down the launcher kit from `kit\` (or from this repo when run standalone).
4. Sets user `OLLAMA_MODELS`, `OLLAMA_HOME`, `OLLAMA_HOST`; puts `<root>\bin` ahead of `<root>` on
   the user PATH so a bare `ollama` always goes through a wrapper that starts the server; with an
   NVIDIA GPU sets `OLLAMA_VULKAN=0` (the Vulkan probe only found GPUs Ollama drops and cost ~10 s
   per server start) unless you already set it; repairs a session the old launcher polluted.
5. Pins the server port with a persistent administered exclusion, so Windows can never reserve it:
   `netsh int ipv4 add excludedportrange protocol=tcp startport=21434 numberofports=1 store=persistent`
   (self-elevates once; an Ollama server holding the port is stopped first and restarted after).
   If the port is already inside a Windows-reserved range, it picks the next usable port.
6. Starts the server and checks `/api/version`, `ollama list` via PowerShell and via cmd.

## Launcher kit (`kit\`)

| File | Role |
| --- | --- |
| `Ensure-OllamaServer.ps1` | Probe `/api/version`; start `ollama.exe serve` hidden with output in `logs\server.log`; on failure print the reason and the log tail. One starter at a time (named mutex). Prints the server URL. |
| `ollama.ps1` | PowerShell launcher. Sets the portable data paths only around the `ollama.exe` call and restores the caller's environment (the old one leaked `USERPROFILE`, `TEMP`, `OLLAMA_HOST` into the session). |
| `ollama.cmd` | cmd.exe launcher; same behaviour, scoped with `setlocal`. |
| `bin\ollama.ps1`, `bin\ollama.cmd` | PATH shims in front of `ollama.exe`. |
| `Initialize-Ollama.ps1` | Minimal in-folder setup (folders, PATH, binary check). |
| `README.md` | Installed next to the binary. |

Host rule, shared by every launcher: process `OLLAMA_HOST`, else user `OLLAMA_HOST`, else
`http://127.0.0.1:21434`. A process value of the old `127.0.0.1:11434` is ignored when the user
value differs.

## Profile function

The PowerShell profile keeps a thin launcher (`profile-function.ps1`): it runs the local copy of
`getollama.ps1` and falls back to this repo's raw `getollama.ps1` when the local copy is missing.

## Tested

Windows 11, PowerShell 5.1 and 7, Ollama 0.34.0, RTX 5080: cold start from PS 5.1 with profile
(`olll`), pwsh 7, bare `ollama list` in cmd.exe, four concurrent cold callers (one server, all exit 0),
`--version` without a server, stale `OLLAMA_HOST=127.0.0.1:11434` in the session, a clear error
for a reserved port, `getollama` from PS 5.1 and pwsh 7, from a session polluted by the old launcher
(restored, user PATH byte-identical), and standalone from this repo's raw `getollama.ps1`.
Cold start about 8-11 s, warm about 0.5 s.

Notes: the user PATH is edited raw with its registry value kind kept (going through
`[Environment]` would expand `%VAR%` entries with the session's values). Absent variables are
restored with `Remove-Item Env:`, because pwsh passes `$null` to .NET as `""`.
