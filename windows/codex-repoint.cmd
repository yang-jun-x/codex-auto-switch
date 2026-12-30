@echo off
rem codex-repoint Windows wrapper: lets you type "codex-repoint" as a plain command.
rem (ASCII only on purpose: cmd.exe reads this file in the OEM code page,
rem  so non-ASCII comments here would show up as garbage.)
python "%~dp0codex-repoint" %*
