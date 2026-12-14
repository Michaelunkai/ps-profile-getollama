@echo off
call "%~dp0..\ollama.cmd" %*
exit /b %ERRORLEVEL%
