@echo off
:: Windows ARM64 native Android APK builder for S2Arm
:: Usage: build_apk.bat [--variant debug|release] [--output <dir>] [--direct]

setlocal EnableExtensions

:: Configuration
set "PROJECT_DIR=%~dp0.."
set "OUTPUT_DIR=%~dp0..\build\apk"
set "VARIANT=release"
set "DIRECT="

:: Parse arguments
:parse_args
if "%~1"=="" goto :end_parse
if "%~1"=="--variant" (
    set "VARIANT=%~2"
    shift
    shift
    goto :parse_args
)
if "%~1"=="--output" (
    set "OUTPUT_DIR=%~2"
    shift
    shift
    goto :parse_args
)
if "%~1"=="--direct" (
    set "DIRECT=--direct"
    shift
    goto :parse_args
)
if "%~1"=="-h" goto :help
if "%~1"=="--help" goto :help
shift
goto :parse_args
:end_parse

:: Validate variant
if not "%VARIANT%"=="debug" if not "%VARIANT%"=="release" (
    echo ERROR: Variant must be 'debug' or 'release'
    exit /b 1
)

:: Check Python
python --version >nul 2>&1
if errorlevel 1 (
    echo ERROR: Python not found. Please install Python 3.10+
    exit /b 1
)

:: Run Python build script
echo Building S2Arm Android APK (variant: %VARIANT%)...
echo Output directory: %OUTPUT_DIR%
if defined DIRECT echo Direct output mode enabled
echo.

python "%PROJECT_DIR%\android\tools\build_apk_windows.py" ^
    --project-dir "%PROJECT_DIR%" ^
    --output-dir "%OUTPUT_DIR%" ^
    --variant %VARIANT% ^
    %DIRECT%

if errorlevel 1 (
    echo.
    echo ERROR: APK build failed!
    exit /b 1
)

echo.
echo SUCCESS: APK built successfully!
if defined DIRECT (
    echo Location: %OUTPUT_DIR%\app-%VARIANT%-YYYYMMDD_HHMMSS.apk
) else (
    echo Location: %OUTPUT_DIR%\app-%VARIANT%.apk
)
pause
