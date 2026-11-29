# Windows ARM64 Native Android Build Support for S2Arm

> 单游戏打包现行入口：仓库根目录 `S2Arm-Android.cmd`。
> 详见 [本地主菜单、完整资源与设备验收管理](../docs/Windows-Android-local-menu.md)。
> 下文早期 `build_apk_windows.py` / 依赖下载工具不是已验收的单游戏一键交付入口，请勿把通用诊断 APK 当作游戏包。

This directory contains Windows ARM64 native build tools for S2Arm Android APK generation.

## Files

| File | Description |
|------|-------------|
| `tools/build_apk_windows.py` | Python script to build APK using Gradle wrapper |
| `tools/install_deps_windows.py` | Python script to install Android SDK/NDK/Vulkan SDK |
| `tools/build_apk.bat` | Windows batch wrapper for `build_apk_windows.py` |
| `tools/install_deps.bat` | Windows batch wrapper for `install_deps_windows.py` |

## Prerequisites

- **Python 3.10+** (required for `pathlib.Path.expanduser()`)
- **Git Bash / MSYS2** (optional, for `unzip` command)
- **Windows 11 ARM64** (primary target)

## Quick Start

### 1. Install Dependencies

```bat
# Interactive
cd C:\Game\ARM64\NSwitch\S2Arm\android\tools
install_deps.bat --all

# Or specify paths
install_deps.bat --sdk C:\Android\sdk --ndk C:\Android\ndk --vulkan C:\VulkanSDK\1.3.280.0
```

### 2. Build APK

```bat
# Release build (default)
build_apk.bat --variant release --output C:\output\apk

# Debug build
build_apk.bat --variant debug --output C:\output\apk

# Direct output (timestamped APK names)
build_apk.bat --variant release --output C:\output\apk --direct
```

## Environment Variables

Set these variables ( permanently via System Properties or temporarily in your shell):

```bat
set ANDROID_HOME=C:\Android\sdk
set ANDROID_SDK_ROOT=C:\Android\sdk
set ANDROID_NDK_HOME=C:\Android\ndk
set ANDROID_NDK_ROOT=C:\Android\ndk
set VULKAN_SDK=C:\VulkanSDK\1.3.280.0
set JAVA_HOME=C:\Program Files\Java\jdk-17
```

## How It Works

### Build Flow

```
User runs build_apk.bat
    ↓
Python script validates dependencies
    ↓
ensure_android_sdk() → Downloads cmdline-tools if missing
    ↓
ensure_android_ndk() → Downloads NDK r29 if missing
    ↓
ensure_vulkan_sdk() → Checks Vulkan SDK (user must install)
    ↓
Gradle wrapper (gradlew.bat) builds APK
    ↓
Output: app-release.apk or app-debug.apk
```

### Dependency Management

| Component | Download URL | Install Path |
|-----------|-------------|--------------|
| Android SDK Command-Line Tools | `https://dl.google.com/android/repository/commandlinetools-win-9477386_latest.zip` | `$ANDROID_HOME/cmdline-tools/` |
| Android NDK r29 | `https://dl.google.com/android/repository/android-ndk-r29-windows.zip` | `$ANDROID_HOME/ndk/android-ndk-29.0.14206865/` |
| Vulkan SDK | Manual install | User-defined (check `VULKAN_SDK` env var) |

## Integration with nx2android GUI

The Python scripts (`build_apk_windows.py`, `install_deps_windows.py`) can be called from any GUI frontend (including nx2android's PySide6 GUI) via:

```python
import subprocess
subprocess.run([
    'python', 'tools/build_apk_windows.py',
    '--project-dir', 'C:/Game/ARM64/NSwitch/S2Arm',
    '--output-dir', 'C:/output/apk',
    '--variant', 'release'
], check=True)
```

## Differences from Linux/macOS Build

| Aspect | Linux/macOS | Windows ARM64 |
|--------|-------------|---------------|
| Build script | `bash android/host/build.sh` | `python tools/build_apk_windows.py` |
| SDK Manager | `sdkmanager` (bash) | `sdkmanager.bat` |
| Gradle Wrapper | `./gradlew` | `gradlew.bat` |
| Compiler | Clang (NDK) | MSVC ARM64 + Clang (NDK) |
| Vulkan | `vulkan-1.dll` system path | `VULKAN_SDK` env var |
| Direct Output | N/A | `--direct` flag adds timestamp to APK name |

## Direct Output Mode

When `--direct` is used, APK files are named with timestamps:
- `app-release-20241114_153045.apk`
- `app-debug-20241114_160000.apk`

This prevents overwriting previous builds and enables traceability.

## Troubleshooting

### "Java not found"
- Install JDK 17: https://adoptium.net/
- Set `JAVA_HOME` environment variable

### "SDK manager not found"
- Run `install_deps.bat --all` to download SDK

### "Gradle build failed"
- Verify `ANDROID_HOME`, `ANDROID_NDK_HOME` are set
- Run `gradlew.bat --version` to test Gradle

### "Vulkan SDK not found"
- Install from: https://vulkan.lunarg.com/sdk/home
- Set `VULKAN_SDK` environment variable

## Version Compatibility

| Component | Version |
|-----------|---------|
| Android SDK | API 36 |
| Android Build Tools | 36.0.0 |
| Android NDK | r29 (29.0.14206865) |
| Gradle | 8.0+ (bundled with AGP 8.0+) |

## Development Workflow

### 1. Modify S2Arm Android Source

| Location | Purpose |
|----------|---------|
| `android/app/src/main/java/` | Java/Kotlin app code |
| `android/app/src/main/jni/` | C/C++ native code |
| `android/native/direct/` | NVN→Vulkan direct layer |

### 2. Incremental Build

```bat
:: In project root
cd C:\Game\ARM64\NSwitch\S2Arm
.\gradlew.bat :app:assembleDebug

:: Or using the wrapper script
cd android\tools
build_apk.bat --variant debug --output C:\output\apk
```

### 3. Install to Device

```bat
:: Connect Android device via USB, enable USB debugging
adb devices
adb install -r android\app\build\outputs\apk\debug\app-debug.apk

:: Or use the built APK from output directory
adb install -r C:\output\apk\app-debug-YYYYMMDD_HHMMSS.apk
```

### 4. Debug

```bat
:: View logcat
adb logcat -s DEBUG

:: Or filter by package
adb logcat -s DEBUG | findstr "com.example.s2arm"
```
