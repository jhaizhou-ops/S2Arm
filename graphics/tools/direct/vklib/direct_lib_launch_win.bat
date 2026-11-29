@echo off
REM Windows-native launch for direct_lib.sh with verified reuse shim
REM This script copies direct_lib.sh and replaces dsh_vklib.py build command with the shim

setlocal

REM Get script directory
set "SCRIPT_DIR=%~dp0"
set "SCRIPT_DIR=%SCRIPT_DIR:\=/%"

REM Repository root: go up 4 levels from graphics/tools/direct/
for /d %%I in ("%SCRIPT_DIR%\..\..\..\..") do set "REPO_ROOT=%%~fI"
set "REPO_ROOT=%REPO_ROOT:\=/%"

REM Paths
set "DIRECT_LIB=%REPO_ROOT%/graphics/tools/direct/direct_lib.sh"
set "VKLIB_DIR=%REPO_ROOT%/graphics/tools/direct/vklib"
set "SHIM=%VKLIB_DIR%/dsh_vk_shim.py"

REM Check if direct_lib.sh exists
if not exist "%DIRECT_LIB%" (
    echo [RED] direct_lib.sh not found: %DIRECT_LIB%
    exit /b 1
)

REM Check if shim exists
if not exist "%SHIM%" (
    echo [RED] dsh_vk_shim.py not found: %SHIM%
    exit /b 1
)

REM Create scratch directory for copied script
set "SCRATCH_DIR=%TMPDIR%\scratch_%RANDOM%"
if "%TMPDIR%"=="" set "TMPDIR=%TEMP%"
if not exist "%SCRATCH_DIR%" mkdir "%SCRATCH_DIR%"

REM Copy direct_lib.sh to scratch
set "SCRATCH_LIB=%SCRATCH_DIR%/direct_lib.sh"
copy /y "%DIRECT_LIB%" "%SCRATCH_LIB%" >nul
if errorlevel 1 (
    echo [RED] Failed to copy direct_lib.sh
    exit /b 1
)

REM Replace dsh_vklib.py with shim in the build command
REM Original: "$PY" "$R/graphics/tools/direct/vklib/dsh_vklib.py" build ...
REM New: "$PY" "$R/graphics/tools/direct/vklib/dsh_vk_shim.py" build ...
powershell -Command "(Get-Content '%SCRATCH_LIB%' -Raw) -replace 'dsh_vklib\.py', 'dsh_vk_shim.py' | Set-Content '%SCRATCH_LIB%'"

if errorlevel 1 (
    echo [RED] Failed to replace dsh_vklib.py with shim
    exit /b 1
)

echo [dsh_vk_shim] Launching direct_lib.sh with verified reuse shim
echo [dsh_vk_shim] Scratch script: %SCRATCH_LIB%

REM Forward arguments to the modified script
bash "%SCRATCH_LIB%" %*

REM Clean up scratch directory (optional)
REM rmdir /s /q "%SCRATCH_DIR%" 2>nul

endlocal
