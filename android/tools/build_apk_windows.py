#!/usr/bin/env python3
"""Windows ARM64 native Android APK builder for S2Arm.
Uses Gradle wrapper (gradlew.bat) and MSVC/NDK toolchains.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SYSTEM = platform.system()


def download_file(url: str, dest: Path, desc: str = 'file') -> Path:
    """Download file from URL with progress."""
    import urllib.request
    import urllib.error
    
    dest.parent.mkdir(parents=True, exist_ok=True)
    print(f'Downloading {desc}...')
    try:
        with urllib.request.urlopen(url) as response:
            total_size = int(response.headers.get('content-length', 0))
            downloaded = 0
            with dest.open('wb') as f:
                while True:
                    chunk = response.read(65536)
                    if not chunk:
                        break
                    f.write(chunk)
                    downloaded += len(chunk)
                    if total_size > 0:
                        pct = downloaded / total_size * 100
                        print(f'\r  {pct:5.1f}% ({downloaded}/{total_size} bytes)', end='', flush=True)
        print(f'\r  Downloaded: {dest}')
        return dest
    except Exception as e:
        dest.unlink(missing_ok=True)
        raise RuntimeError(f'Failed to download {url}: {e}')


def ensure_sdk_tools(sdk_path: Path) -> None:
    """Ensure Android SDK command-line tools are installed."""
    sdk_path.mkdir(parents=True, exist_ok=True)
    
    cmdline_tools = sdk_path / 'cmdline-tools'
    if cmdline_tools.exists():
        return
    
    # Download latest command line tools for Windows
    url = 'https://dl.google.com/android/repository/commandlinetools-win-9477386_latest.zip'
    zip_path = tempfile.gettempdir() + '/commandlinetools.zip'
    
    download_file(url, Path(zip_path), 'Android SDK command-line tools')
    
    cmdline_tools.mkdir(parents=True)
    subprocess.run(['unzip', '-o', zip_path, '-d', str(cmdline_tools)], check=True)
    Path(zip_path).unlink(missing_ok=True)
    
    # Move contents to expected layout
    latest_dir = cmdline_tools / 'cmdline-tools' / 'latest'
    if latest_dir.exists():
        for item in (cmdline_tools / 'cmdline-tools').iterdir():
            if item.name != 'latest':
                shutil.move(str(item), str(latest_dir / item.name))
        shutil.rmtree(cmdline_tools / 'cmdline-tools')


def ensure_ndk(ndk_path: Path) -> None:
    """Ensure Android NDK is installed."""
    ndk_path.mkdir(parents=True, exist_ok=True)
    
    ndk_version = '29.0.14206865'  # Match app/build.gradle ndkVersion
    ndk_expected = ndk_path / f'android-ndk-{ndk_version}'
    
    if ndk_expected.exists():
        return
    
    # Download NDK
    url = f'https://dl.google.com/android/repository/android-ndk-r{ndk_version}-windows.zip'
    zip_path = tempfile.gettempdir() + f'/android-ndk-{ndk_version}.zip'
    
    download_file(url, Path(zip_path), f'Android NDK {ndk_version}')
    
    subprocess.run(['unzip', '-o', zip_path, '-d', str(ndk_path)], check=True)
    Path(zip_path).unlink(missing_ok=True)
    
    # Create symlink if needed
    if not ndk_expected.is_symlink() and ndk_expected.parent.exists():
        for item in ndk_path.iterdir():
            if item.name.startswith('android-ndk-'):
                if item.name != ndk_version:
                    shutil.rmtree(ndk_expected, ignore_errors=True)
                    shutil.move(str(item), str(ndk_expected))


def ensure_sdk_packages(sdk_path: Path) -> None:
    """Install required SDK packages."""
    sdk_manager = sdk_path / 'cmdline-tools' / 'bin' / 'sdkmanager.bat'
    if not sdk_manager.exists():
        sdk_manager = sdk_path / 'cmdline-tools' / 'latest' / 'bin' / 'sdkmanager.bat'
    if not sdk_manager.exists():
        print('SDK manager not found, skipping package install')
        return
    
    packages = [
        'platforms;android-36',
        'build-tools;36.0.0',
        'platform-tools',
    ]
    
    for pkg in packages:
        print(f'Installing SDK package: {pkg}')
        subprocess.run([
            str(sdk_manager),
            '--install', pkg,
            '--sdk_root=' + str(sdk_path)
        ], check=False)  # May fail if already installed


def ensure_vulkan_sdk(vulkan_path: Path) -> None:
    """Ensure Vulkan SDK is available."""
    vulkan_path.mkdir(parents=True, exist_ok=True)
    
    # Check for Vulkan SDK
    vulkan_sdk = os.environ.get('VULKAN_SDK')
    if vulkan_sdk:
        vulkan_path = Path(vulkan_sdk)
    
    if (vulkan_path / 'Include' / 'vulkan' / 'vulkan.h').exists():
        return
    
    print('Vulkan SDK not found. Please install from https://vulkan.lunarg.com/sdk/home')
    print('Set VULKAN_SDK environment variable or place SDK at:', vulkan_path)


def build_apk(
    project_dir: Path,
    output_dir: Path,
    variant: str = 'release',
    sdk_path: Path | None = None,
    ndk_path: Path | None = None,
    vulkan_path: Path | None = None,
    direct: bool = False,
) -> Path:
    """Build Android APK using Gradle wrapper.
    
    Args:
        project_dir: Project root directory
        output_dir: Output directory for APK
        variant: Build variant ('debug' or 'release')
        sdk_path: Android SDK path
        ndk_path: Android NDK path
        vulkan_path: Vulkan SDK path
        direct: Direct output mode (no intermediate files in output_dir)
    """
    
    sdk_path = sdk_path or Path(os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT') or '~/.android/sdk').expanduser()
    ndk_path = ndk_path or Path(os.environ.get('ANDROID_NDK_HOME') or os.environ.get('ANDROID_NDK_ROOT') or sdk_path / 'ndk').expanduser()
    vulkan_path = vulkan_path or Path(os.environ.get('VULKAN_SDK', 'C:/VulkanSDK')).expanduser()
    
    # Ensure dependencies
    ensure_sdk_tools(sdk_path)
    ensure_ndk(ndk_path)
    ensure_sdk_packages(sdk_path)
    ensure_vulkan_sdk(vulkan_path)
    
    # Set environment
    env = os.environ.copy()
    env['ANDROID_HOME'] = str(sdk_path)
    env['ANDROID_SDK_ROOT'] = str(sdk_path)
    env['ANDROID_NDK_HOME'] = str(ndk_path)
    env['ANDROID_NDK_ROOT'] = str(ndk_path)
    env['VULKAN_SDK'] = str(vulkan_path)
    env['GRADLE_USER_HOME'] = str(project_dir / '.gradle')
    
    # Build APK
    gradlew = project_dir / 'gradlew.bat'
    if not gradlew.exists():
        raise FileNotFoundError(f'gradlew.bat not found at {gradlew}')
    
    output_dir.mkdir(parents=True, exist_ok=True)
    apk_name = f'app-{variant}.apk'
    apk_output = project_dir / f'android/app/build/outputs/apk/{variant}/{apk_name}'
    
    print(f'Building {variant} APK...')
    subprocess.run([
        str(gradlew),
        ':app:clean',
        f':app:assemble{variant.capitalize()}',
    ], env=env, check=True, cwd=str(project_dir))
    
    if not apk_output.exists():
        raise FileNotFoundError(f'APK not found at {apk_output}')
    
    # Direct output: copy to output directory with timestamp
    if direct:
        timestamp = time.strftime('%Y%m%d_%H%M%S', time.localtime())
        apk_name = f'app-{variant}-{timestamp}.apk'
    
    dest_apk = output_dir / apk_name
    shutil.copy2(str(apk_output), str(dest_apk))
    
    # Calculate SHA-256
    sha256_hash = hashlib.sha256()
    with dest_apk.open('rb') as f:
        for chunk in iter(lambda: f.read(65536), b''):
            sha256_hash.update(chunk)
    
    result = {
        'apk': str(dest_apk),
        'sha256': sha256_hash.hexdigest(),
        'variant': variant,
        'timestamp': time.strftime('%Y-%m-%d %H:%M:%S', time.localtime()),
        'direct': direct,
    }
    
    print(f'APK built successfully: {dest_apk}')
    print(json.dumps(result, indent=2))
    
    return dest_apk


def main():
    parser = argparse.ArgumentParser(description='Build S2Arm Android APK on Windows')
    parser.add_argument('--project-dir', type=str, help='Project root directory')
    parser.add_argument('--output-dir', '-o', type=str, required=True, help='Output directory for APK')
    parser.add_argument('--variant', '-v', choices=['debug', 'release'], default='release', help='Build variant')
    parser.add_argument('--sdk-path', type=str, help='Android SDK path')
    parser.add_argument('--ndk-path', type=str, help='Android NDK path')
    parser.add_argument('--vulkan-path', type=str, help='Vulkan SDK path')
    parser.add_argument('--json', action='store_true', help='Output JSON result only')
    parser.add_argument('--direct', action='store_true', help='Direct output mode (no intermediate files)')
    
    args = parser.parse_args()
    
    project_dir = Path(args.project_dir or ROOT)
    output_dir = Path(args.output_dir).resolve()
    
    try:
        result = build_apk(
            project_dir=project_dir,
            output_dir=output_dir,
            variant=args.variant,
            sdk_path=Path(args.sdk_path) if args.sdk_path else None,
            ndk_path=Path(args.ndk_path) if args.ndk_path else None,
            vulkan_path=Path(args.vulkan_path) if args.vulkan_path else None,
            direct=args.direct,
        )
        if args.json:
            print(json.dumps({'success': True, 'apk': str(result)}))
        else:
            print(f'\n✅ APK built: {result}')
    except Exception as e:
        if args.json:
            print(json.dumps({'success': False, 'error': str(e)}))
        else:
            print(f'\n❌ Build failed: {e}', file=sys.stderr)
        sys.exit(1)


if __name__ == '__main__':
    main()
