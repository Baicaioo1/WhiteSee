@echo off
cd /d "%~dp0"
if exist "dist\WhiteSee\WhiteSee.exe" (
    start "" "dist\WhiteSee\WhiteSee.exe" %*
) else if exist "..\WhiteSee\WhiteSee.exe" (
    start "" "..\WhiteSee\WhiteSee.exe" %*
) else if exist ".venv\Scripts\pythonw.exe" (
    start "" ".venv\Scripts\pythonw.exe" "%~dp0main.py" %*
) else (
    start "" pythonw "%~dp0main.py" %*
)
