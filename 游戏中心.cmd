@echo off
cd /d "%~dp0"
where pythonw >nul 2>nul
if not errorlevel 1 (
    start "K9 Game Center" pythonw "%~dp0host\k9gui.py"
) else (
    python "%~dp0host\k9gui.py"
    pause
)
