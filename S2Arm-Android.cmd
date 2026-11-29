@echo off
rem SPDX-License-Identifier: Apache-2.0
rem Copyright 2026 S2Arm contributors
setlocal
cd /d "%~dp0"
set "S2A_MENU_PYTHON="
if defined S2A_PYTHON call :try_python "%S2A_PYTHON%"
if defined S2A_MENU_PYTHON goto launch
call :try_python "%~dp0Runtime\python\python.exe"
for /d %%D in ("%LOCALAPPDATA%\hermes\tools\python-*") do call :try_python "%%~fD\python.exe"
for /d %%D in ("%LOCALAPPDATA%\Programs\Python\Python*") do call :try_python "%%~fD\python.exe"
if defined S2A_MENU_PYTHON goto launch
for /f "delims=" %%P in ('where python.exe 2^>nul') do call :try_python "%%P"
if defined S2A_MENU_PYTHON goto launch
echo No usable Python 3.12+ with tkinter was found.
echo Set S2A_PYTHON to an installed python.exe, then run this launcher again.
if /i not "%~1"=="--smoke-test" pause
exit /b 1

:launch
"%S2A_MENU_PYTHON%" -X utf8 "%~dp0launchers\windows\android_menu.py" %*
set "S2A_MENU_EXIT=%errorlevel%"
if not "%S2A_MENU_EXIT%"=="0" if /i not "%~1"=="--smoke-test" pause
exit /b %S2A_MENU_EXIT%

:try_python
if defined S2A_MENU_PYTHON exit /b 0
if not exist "%~1" exit /b 0
if /i "%~dp1"=="%LOCALAPPDATA%\Microsoft\WindowsApps\" exit /b 0
"%~1" -c "import sys, tkinter; assert sys.version_info >= (3, 12)" >nul 2>&1
if not errorlevel 1 set "S2A_MENU_PYTHON=%~1"
exit /b 0
