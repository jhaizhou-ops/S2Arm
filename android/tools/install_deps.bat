@echo off
:: Windows ARM64 native dependency installer for S2Arm Android build
:: Usage: install_deps.bat [--sdk <dir>] [--ndk <dir>] [--vulkan <dir>] [--all]

setlocal EnableExtensions

:: Parse arguments
set "SDK_PATH="
set "NDK_PATH="
set "VULKAN_PATH="
set "ALL_FLAG="

:parse_args
if "%~1"=="" goto :end_parse
if "%~1"=="--sdk" (
    set "SDK_PATH=%~2"
    shift
    shift
    goto :parse_args
)
if "%~1"=="--ndk" (
    set "NDK_PATH=%~2"
    shift
    shift
    goto :parse_args
)
if "%~1"=="--vulkan" (
    set "VULKAN_PATH=%~2"
    shift
    shift
    goto :parse_args
)
if "%~1"=="--all" (
    set "ALL_FLAG=1"
    shift
    goto :parse_args
)
if "%~1"=="-h" goto :help
if "%~1"=="--help" goto :help
shift
goto :parse_args
:end_parse

:: Run Python installer
python "%~dp0..\android\tools\install_deps_windows.py" ^
    %SDK_PATH:+% ^
    %NDK_PATH:+% ^
    %VULKAN_PATH:+% ^
    %ALL_FLAG:+%

if errorlevel 1 (
    echo.
    echo ERROR: Dependency installation failed!
    exit /b 1
)

echo.
echo SUCCESS: Dependencies setup complete!
pause
