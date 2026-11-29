#!/usr/bin/env python3
"""Windows ARM64 native dependency installer for S2Arm Android build.
Downloads and configures Android SDK, NDK, and Vulkan SDK.
"""
from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

import urllib.request
import urllib.error


def download_file(url: str, dest: Path, desc: str = 'file') -> Path:
    """Download file from URL with progress."""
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


def ensure_java(home: Path | None = None) -> str:
    """Ensure Java 17+ is available. Returns path to java executable."""
    java_home = home or Path(os.environ.get('JAVA_HOME', ''))
    
    if java_home.exists():
        java_bin = java_home / 'bin' / 'java.exe'
        if java_bin.exists():
            return str(java_bin)
    
    # Check PATH
    java = shutil.which('java.exe')
    if java:
        return java
    
    print('Java 17+ not found. Please install:')
    print('  - Adoptium (Temurin): https://adoptium.net/')
    print('  - Oracle JDK: https://www.oracle.com/java/technologies/downloads/')
    raise RuntimeError('Java 17+ not found')


def ensure_android_sdk(sdk_path: Path, java_exe: str) -> None:
    """Download and install Android SDK."""
    sdk_path.mkdir(parents=True, exist_ok=True)
    
    # Check if SDK is already installed
    if (sdk_path / 'cmdline-tools').exists() or (sdk_path / 'build-tools').exists():
        print('Android SDK already exists')
        return
    
    # Download command line tools
    url = 'https://dl.google.com/android/repository/commandlinetools-win-9477386_latest.zip'
    zip_path = Path(tempfile.gettempdir()) / 'commandlinetools.zip'
    
    download_file(url, zip_path, 'Android SDK command-line tools')
    
    cmdline_tools = sdk_path / 'cmdline-tools'
    cmdline_tools.mkdir(parents=True)
    
    # Extract (PowerShell compatible)
    import zipfile
    with zipfile.ZipFile(zip_path, 'r') as zf:
        zf.extractall(cmdline_tools)
    zip_path.unlink(missing_ok=True)
    
    # Move to expected layout
    latest_dir = cmdline_tools / 'cmdline-tools' / 'latest'
    if latest_dir.exists():
        for item in (cmdline_tools / 'cmdline-tools').iterdir():
            if item.name != 'latest':
                shutil.move(str(item), str(latest_dir / item.name))
        shutil.rmtree(cmdline_tools / 'cmdline-tools')
    
    # Install packages
    sdk_manager = cmdline_tools / 'latest' / 'bin' / 'sdkmanager.bat'
    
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
        ], check=False)


def ensure_android_ndk(ndk_path: Path) -> None:
    """Download and install Android NDK."""
    ndk_path.mkdir(parents=True, exist_ok=True)
    
    ndk_version = '29.0.14206865'
    ndk_expected = ndk_path / f'android-ndk-{ndk_version}'
    
    if ndk_expected.exists():
        print(f'Android NDK {ndk_version} already exists')
        return
    
    # Download NDK
    url = f'https://dl.google.com/android/repository/android-ndk-r{ndk_version}-windows.zip'
    zip_path = Path(tempfile.gettempdir()) / f'android-ndk-{ndk_version}.zip'
    
    download_file(url, zip_path, f'Android NDK {ndk_version}')
    
    subprocess.run(['unzip', '-o', str(zip_path), '-d', str(ndk_path)], check=True)
    zip_path.unlink(missing_ok=True)
    
    print(f'Android NDK {ndk_version} installed')


def ensure_vulkan_sdk(vulkan_path: Path) -> None:
    """Download and install Vulkan SDK."""
    vulkan_path.mkdir(parents=True, exist_ok=True)
    
    # Check if already installed
    if (vulkan_path / 'Include' / 'vulkan' / 'vulkan.h').exists():
        print('Vulkan SDK already exists')
        return
    
    print('Vulkan SDK not found.')
    print('Please download and install from:')
    print('  https://vulkan.lunarg.com/sdk/home')
    print('Default install path: C:\\VulkanSDK\\X.Y.Z\\')
    
    # Suggest installation
    print('\nAfter installation, set environment variable:')
    print(f'  set VULKAN_SDK=C:\\VulkanSDK\\<version>')
    print('  or run: install_deps_windows.py --vulkan-path C:\\VulkanSDK\\<version>')


def show_env_vars(sdk_path: Path, ndk_path: Path, vulkan_path: Path) -> None:
    """Show environment variables to set."""
    print('\n' + '=' * 60)
    print('Set these environment variables:')
    print('=' * 60)
    print(f'set ANDROID_HOME={sdk_path}')
    print(f'set ANDROID_SDK_ROOT={sdk_path}')
    print(f'set ANDROID_NDK_HOME={ndk_path}')
    print(f'set ANDROID_NDK_ROOT={ndk_path}')
    print(f'set VULKAN_SDK=<path_to_vulkan_sdk>')
    print(f'set JAVA_HOME=<path_to_java>')
    print('=' * 60)
    print('\nOr add to your user environment variables via System Properties.')
    print('Restart your terminal after setting variables.')


def main():
    parser = argparse.ArgumentParser(
        description='Install Windows ARM64 Android build dependencies for S2Arm',
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog='''
Examples:
  python install_deps_windows.py --all
  python install_deps_windows.py --sdk C:/Android/sdk --ndk C:/Android/ndk
  python install_deps_windows.py --vulkan C:/VulkanSDK/1.3.280.0
        '''
    )
    
    parser.add_argument('--sdk', type=str, help='Android SDK installation path')
    parser.add_argument('--ndk', type=str, help='Android NDK installation path')
    parser.add_argument('--vulkan', type=str, help='Vulkan SDK installation path')
    parser.add_argument('--all', action='store_true', help='Install all dependencies')
    parser.add_argument('--show-env', action='store_true', help='Show environment variables')
    
    args = parser.parse_args()
    
    sdk_path = Path(args.sdk or os.environ.get('ANDROID_HOME') or '~/.android/sdk').expanduser()
    ndk_path = Path(args.ndk or os.environ.get('ANDROID_NDK_HOME') or sdk_path / 'ndk').expanduser()
    vulkan_path = Path(args.vulkan or os.environ.get('VULKAN_SDK', 'C:/VulkanSDK')).expanduser()
    
    try:
        # Java check
        java_exe = ensure_java()
        print(f'Java found: {java_exe}')
        
        if args.all or args.sdk:
            ensure_android_sdk(sdk_path, java_exe)
        
        if args.all or args.ndk:
            ensure_android_ndk(ndk_path)
        
        if args.all or args.vulkan:
            ensure_vulkan_sdk(vulkan_path)
        
        if args.show_env or not (args.all or args.sdk or args.ndk or args.vulkan):
            show_env_vars(sdk_path, ndk_path, vulkan_path)
        
        print('\n✅ Dependencies setup complete!')
        
    except Exception as e:
        print(f'\n❌ Setup failed: {e}', file=sys.stderr)
        sys.exit(1)


if __name__ == '__main__':
    main()
