"""Windows-native helpers for building one S2Arm Android game package."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess


CODEC_ARCHIVES = ('libs2a_avc.a', 'libs2a_opus.a', 'libs2a_vpx.a')
PINNED_DOTNET = '10.0.403'
OPENSSL_LIBRARIES = ('libssl.so', 'libcrypto.so')


def verify_arm64_library(data, name):
    """Read ELF64 program headers: target ABI and 16 KiB LOAD alignment."""
    import struct
    try:
        if data[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', data, 18)[0] != 183:
            raise ValueError('not Android ARM64 ELF64')
        offset = struct.unpack_from('<Q', data, 32)[0]
        size, count = struct.unpack_from('<HH', data, 54)
        if size < 56 or not count or offset + size * count > len(data):
            raise ValueError('invalid ELF program headers')
        loads = [struct.unpack_from('<IIQQQQQQ', data, offset + i * size)
                 for i in range(count)]
        loads = [h for h in loads if h[0] == 1]
        if not loads or any(h[-1] < 16384 or h[2] % 16384 != h[3] % 16384 for h in loads):
            raise ValueError('LOAD alignment below 16 KiB')
    except (ValueError, struct.error) as error:
        raise ValueError(f'{name}: {error}') from error


def verify_runtime_payload(directory):
    directory = Path(directory)
    files = [directory / 'jniLibs/arm64-v8a' / n for n in OPENSSL_LIBRARIES]
    files.append(directory / 'assets/licenses/openssl-LICENSE.txt')
    for file in files:
        if not file.is_file() or file.is_symlink() or file.stat().st_size == 0:
            raise ValueError(f'Android runtime input 缺少 {file.name}；请准备完整运行时（含 OpenSSL），不可发布缺库 APK。')
    for file in files[:2]:
        verify_arm64_library(file.read_bytes(), file.name)
    return files


def verify_apk_runtime(apk):
    import zipfile
    with zipfile.ZipFile(apk) as archive:
        for name in OPENSSL_LIBRARIES:
            member = 'lib/arm64-v8a/' + name
            if member not in archive.namelist():
                raise ValueError('APK 缺少 ' + name)
            verify_arm64_library(archive.read(member), name)
        if not archive.read('assets/licenses/openssl-LICENSE.txt'):
            raise ValueError('APK 缺少 OpenSSL license')


def _digest_files(files):
    digest = hashlib.sha256()
    for path in sorted({Path(p).resolve() for p in files}, key=lambda p: str(p).casefold()):
        digest.update(str(path).replace('\\', '/').encode('utf-8'))
        digest.update(b'\0')
        with path.open('rb') as stream:
            for block in iter(lambda: stream.read(4 << 20), b''):
                digest.update(block)
    return digest.hexdigest()


def prepare_runtime_inputs(repo_root, build_source, env):
    """Stage the already-validated NativeAOT output for the isolated Gradle tree.

    Windows' proven base build produced these static runtime and codec archives.
    This copies only those build inputs; it neither edits nor cleans the source
    checkout or shared caches. Every link input is existence-checked and hashed.
    """
    repo_root = Path(repo_root).resolve()
    build_source = Path(build_source).resolve()
    source = Path(env.get('S2A_ANDROID_RUNTIME_DIR') or repo_root / 'build/android-cs').resolve()
    verify_runtime_payload(source)
    static = source / 'static'
    link_file = static / 'link.txt'
    required_static = static / 'libs2a_cs.a'
    if not link_file.is_file() or not required_static.is_file():
        raise ValueError(f'缺少已验证的 NativeAOT static 输出：{static}；不在此流程重建通用 APK。')

    link_entries = [line.strip() for line in link_file.read_text(encoding='utf-8').splitlines() if line.strip()]
    external = []
    codecs = {}
    for entry in link_entries:
        if entry.startswith('-'):
            continue
        path = Path(entry)
        if not path.is_absolute():
            path = repo_root / path
        if not path.is_file():
            raise ValueError(f'NativeAOT/link 输入缺失：{path}')
        external.append(path)
        if path.name in CODEC_ARCHIVES:
            codecs[path.name] = path
    missing = [name for name in CODEC_ARCHIVES if name not in codecs]
    if missing:
        raise ValueError('NativeAOT link.txt 缺少编解码器静态库：' + ', '.join(missing))

    destination = build_source / 'build/android-cs'
    destination.mkdir(parents=True, exist_ok=True)
    copied = []
    for name in ('static', 'assets', 'jniLibs'):
        src, dst = source / name, destination / name
        if src.exists():
            if not src.is_dir() or src.is_symlink():
                raise ValueError(f'Android runtime input 不是普通目录：{src}')
            for item in src.rglob('*'):
                if item.is_symlink():
                    raise ValueError(f'Android runtime input 含软链，拒绝复制：{item}')
            shutil.copytree(src, dst, dirs_exist_ok=True)
            copied.extend(p for p in src.rglob('*') if p.is_file())
        else:
            dst.mkdir(parents=True, exist_ok=True)
    env['S2ARM_ANDROID_CS_SERVICES'] = 'static'
    env['S2ARM_ANDROID_VK_ENGINE'] = env.get('S2ARM_ANDROID_VK_ENGINE', '1')
    env['S2ARM_ANDROID_CODEC_LIBS'] = ';'.join(str(codecs[name]) for name in CODEC_ARCHIVES)
    return _digest_files([*copied, *external])


def gradle_arguments(build_source, variant='release', clean=True):
    """Arguments for a title-specific APK; never build the generic diagnostic APK."""
    if variant not in ('debug', 'release'):
        raise ValueError('Android variant must be debug or release')
    task = variant.capitalize()
    return [
        '--no-daemon', '--max-workers=2', '--offline',
        '--project-cache-dir', str(Path(build_source) / 'build/android-gradle-project'),
        '-Ps2arm.nativeMode=game',
        '-Ps2arm.gameDir=build/android-game/input',
        *([':app:clean'] if clean else []), f':app:assemble{task}', f':app:lint{task}',
    ]


def run_batch(batch_file, args, cwd, env):
    """Run a Windows .bat/.cmd from Python without invoking a POSIX shell."""
    batch_file = Path(batch_file).resolve()
    if not batch_file.is_file():
        raise FileNotFoundError(f'Windows batch entry not found: {batch_file}')
    command = subprocess.list2cmdline([str(batch_file), *map(str, args)])
    return subprocess.run(command, shell=True, cwd=str(cwd), env=env, check=True)


def build_direct_identity(build_source, env):
    """Build the same-source direct-compiler identity required by graphics.v1."""
    build_source = Path(build_source).resolve()
    dotnet = env.get('S2A_ANDROID_DOTNET') or shutil.which('dotnet.exe', path=env.get('PATH', os.defpath)) or shutil.which('dotnet', path=env.get('PATH', os.defpath))
    if not dotnet:
        raise ValueError('找不到已安装的 .NET SDK 10.0.403，无法生成直连编译器身份。')
    version = subprocess.run([dotnet, '--version'], env=env, capture_output=True, text=True, check=True).stdout.strip()
    if version != PINNED_DOTNET:
        raise ValueError(f'直连编译器需要固定 .NET SDK {PINNED_DOTNET}，当前是 {version}。')
    cli = build_source / 'graphics/tools/direct/compiler/cli/S2A.DirectCompiler.Cli.csproj'
    if not cli.is_file():
        raise ValueError(f'直连编译器项目缺失：{cli}')
    identity_dir = build_source / 'build/android-direct'
    identity_dir.mkdir(parents=True, exist_ok=True)
    output = identity_dir / 'identity.json'
    temporary = identity_dir / 'identity.json.tmp'
    subprocess.run([dotnet, 'build', str(cli), '-c', 'Release', '-nologo',
                    '--disable-build-servers', '-nodeReuse:false'],
                   cwd=build_source, env=env, check=True)
    with temporary.open('w', encoding='utf-8', newline='\n') as stream:
        subprocess.run([dotnet, 'run', '--no-build', '-c', 'Release', '--project', str(cli), '--', 'identity'],
                       cwd=build_source, env=env, stdout=stream, check=True)
    doc = json.loads(temporary.read_text(encoding='utf-8'))
    if doc.get('schema') != 's2a-direct-identity-v1' or not doc.get('translatorClosure'):
        temporary.unlink(missing_ok=True)
        raise ValueError('直连编译器身份输出缺失 schema 或 translatorClosure。')
    os.replace(temporary, output)
    return output


def build_game_apk(build_source, env, variant='release', clean=True):
    """Invoke only the per-game Gradle variant inside the private source snapshot."""
    android = Path(build_source).resolve() / 'android'
    wrapper = android / 'gradlew.bat'
    args = gradle_arguments(build_source, variant, clean=clean)
    run_batch(wrapper, args, cwd=android, env=env)
    apk = Path(build_source) / f'android/app/build/outputs/apk/{variant}/app-{variant}.apk'
    if not apk.is_file() or apk.is_symlink():
        raise ValueError(f'Gradle 未产生单游戏 APK：{apk}')
    verify_apk_runtime(apk)
    return apk
