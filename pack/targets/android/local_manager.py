# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Local Android control plane. No game/device-specific build switches."""
from __future__ import annotations
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from . import windows_build

ROOT = Path(__file__).resolve().parents[3]


def build_command(kind, source, out, dirty=False, category='standard'):
    if category not in ('standard', 'D2'):
        raise ValueError('unknown category')
    if kind == 'root':
        cmd = [sys.executable, '-X', 'utf8', '-m', 'pack.targets.android.package',
               '--root', str(source), '--out', str(out)]
    elif kind in ('source', 'extract'):
        cmd = [sys.executable, '-X', 'utf8', '-m', 'pack.orch.oneclick_win',
               '--target', 'android', '--out', str(out)]
        cmd += ['--from-extract', str(source)] if kind == 'extract' else [str(source)]
    else:
        raise ValueError('unknown input kind')
    if dirty:
        cmd.append('--allow-dirty-sources')
    if category == 'D2':
        cmd += ['--category', 'D2']
    return cmd


def state_home():
    base = Path(os.environ.get('LOCALAPPDATA') or Path.home() / '.local/share')
    return base / 'S2Arm/android-local'


def read_json(path, default=None):
    p = Path(path)
    return json.loads(p.read_text(encoding='utf-8')) if p.exists() else default


def write_json(path, data):
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=p.name, suffix='.tmp', dir=p.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write('\n')
        os.replace(tmp, p)
    finally:
        Path(tmp).unlink(missing_ok=True)


def sha256(path):
    with Path(path).open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def register_release(apk, resources, registry):
    apk, resources = Path(apk).resolve(), Path(resources).resolve()
    windows_build.verify_apk_runtime(apk)
    artifact = read_json(resources / 'game-build-artifact.json')
    manifest = read_json(resources / 'manifest.json')
    digest = sha256(apk)
    if not artifact or not manifest or artifact['apk']['sha256'] != digest:
        raise ValueError('APK 与配套资源身份不一致；请重新生成 resources')
    if sha256(resources / 'index.tsv') != manifest['index_sha256']:
        raise ValueError('资源索引哈希不一致')
    if artifact['contentRoot'] != 'sha256-' + manifest['index_sha256']:
        raise ValueError('contentRoot 与资源索引不一致')
    total = 0
    seen = set()
    for line in (resources / 'index.tsv').read_text(encoding='utf-8').splitlines():
        parts = line.split('\t')
        if len(parts) != 3:
            raise ValueError('资源 index 行格式无效')
        name, size, checksum = parts
        relative = Path(name)
        if relative.is_absolute() or '..' in relative.parts or ':' in name or '\\' in name or name in seen:
            raise ValueError('资源 index 路径无效')
        seen.add(name)
        file = resources / relative
        if not file.is_file() or not file.resolve().is_relative_to(resources) or file.stat().st_size != int(size):
            raise ValueError('不是完整资源包；缺少或大小不符：' + name)
        if sha256(file) != checksum:
            raise ValueError('完整资源包文件哈希不符：' + name)
        total += int(size)
    if len(seen) != manifest['files'] or total != manifest['total']:
        raise ValueError('完整资源包计数与 manifest 不一致')
    data = read_json(registry, {'schema': 's2a-local-registry-v1', 'releases': {}, 'devices': {}, 'tests': []})
    data['releases'][digest] = {'apk': str(apk), 'resources': str(resources),
                                'abi': 'arm64-v8a', 'contentRoot': artifact['contentRoot'],
                                'status': 'packaged-not-device-tested'}
    write_json(registry, data)
    return digest


def adb_devices(adb):
    def run(*args):
        return subprocess.run([str(adb), *args], check=True, capture_output=True,
                              text=True, encoding='utf-8', errors='replace', timeout=30).stdout.strip()
    result = []
    for line in run('devices', '-l').splitlines()[1:]:
        fields = line.split()
        if len(fields) < 2:
            continue
        serial, state = fields[:2]
        row = {'serial': serial, 'state': state}
        if state == 'device':
            for key, prop in [('model', 'ro.product.model'), ('abi', 'ro.product.cpu.abi'),
                              ('soc', 'ro.soc.model'), ('android', 'ro.build.version.release'),
                              ('sdk', 'ro.build.version.sdk')]:
                row[key] = run('-s', serial, 'shell', 'getprop', prop)
            sf = run('-s', serial, 'shell', 'dumpsys', 'SurfaceFlinger')
            row['gpu'] = next((l.strip() for l in sf.splitlines() if 'GLES:' in l), 'unknown')
        result.append(row)
    return result


def record_device_test(registry, apk_hash, device, evidence):
    """Store an observation for this APK and exact device, never a compatibility promise."""
    import re
    import shutil
    import time
    import uuid
    data = read_json(registry)
    if not data or apk_hash not in data['releases']:
        raise ValueError('register the matching APK first')
    serial = device['serial']
    text = Path(evidence).read_text(encoding='utf-8', errors='replace')
    lines = [l for l in text.splitlines() if 'prev|' not in l]
    pids = {m[1] for l in lines if 'Game startup accepted:' in l
            and (m := re.match(r'\S+\s+\S+\s+(\d+)\s+', l))}
    own = '\n'.join(l for l in lines if (m := re.match(r'\S+\s+\S+\s+(\d+)\s+', l)) and m[1] in pids)
    windows = re.findall(r'分时：[0-9.]+ 秒上屏 (\d+) 帧（每秒 ([0-9.]+)）', own)
    fps = [float(f) for n, f in windows if int(n) > 0]
    crashed = 'Fatal signal' in own or 'Unhandled exception' in own
    status = 'crash' if crashed else ('first-frame-only' if fps else ('startup-only' if pids else 'not-accepted'))
    saved = Path(registry).parent / 'evidence' / (uuid.uuid4().hex + '.log')
    saved.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(evidence, saved)
    record = {'apkSha256': apk_hash, 'serial': serial, 'device': dict(device),
              'status': status, 'fpsWindows': fps, 'evidence': str(saved),
              'evidenceSha256': sha256(saved), 'recordedAt': time.time()}
    data['devices'][serial] = dict(device)
    data['tests'].append(record)
    write_json(registry, data)
    return record


def rebuild_project(project, pack, out, runtime, debug=False, env=None, reuse_from=None, category='standard'):
    """Rebuild an existing single-game engineering snapshot, then issue paired resources."""
    import shutil
    import time
    import uuid
    from . import package
    project, pack, out = Path(project).resolve(), Path(pack).resolve(), Path(out).resolve()
    if not (project / 'build/android-game/input/game.properties').is_file() or not (project / 'android/gradlew.bat').is_file():
        raise ValueError('请选择已生成的单游戏工程根目录，不是通用诊断工程')
    if out == project or out.is_relative_to(project) or out == pack or out.is_relative_to(pack):
        raise ValueError('交付输出不能覆盖工程或资源输入')
    # Category check: read from project's category.json and reject mismatch before any write
    category_path = project / 'build/android-game/input/category.json'
    stored = read_json(category_path, {}).get('category', 'standard')
    if stored != category:
        raise ValueError('工程类别不匹配，请从原始输入重新构建')
    if category not in ('standard', 'D2'):
        raise ValueError('unknown category')
    child = package.build_environment(os.environ if env is None else env)
    child['S2A_ANDROID_RUNTIME_DIR'] = str(Path(runtime).resolve())
    ndkbin = Path(child['ANDROID_HOME']) / 'ndk' / package.sdk_pins()['ndk'] / 'toolchains/llvm/prebuilt/windows-x86_64/bin'
    child['PATH'] = str(ndkbin) + os.pathsep + child.get('PATH', os.defpath)
    variant = 'debug' if debug else 'release'
    releases = out / 'android-releases'; releases.mkdir(parents=True, exist_ok=True)
    with (project / 'build/.android-local-build.lock').open('a') as project_lock, (out / '.android-oneclick.lock').open('a') as lock:
        package.cross_platform_lock(project_lock)
        package.cross_platform_lock(lock)
        child['S2A_ANDROID_RUNTIME_INPUTS_SHA256'] = windows_build.prepare_runtime_inputs(ROOT, project, child)
        with tempfile.TemporaryDirectory(prefix='.project-release-', dir=releases) as d:
            stage = Path(d)
            built = windows_build.build_game_apk(project, child, variant, clean=False)
            apk = stage / 'game.apk'; shutil.copy2(built, apk)
            subprocess.run([sys.executable, str(project / 'android/verify-apk.py'), str(apk)], check=True, env=child)
            package.verify_signature(project, apk, child, 'windows', variant)
            # Keep imports in a child: android/tools/pack.py must not shadow the pack namespace.
            subprocess.run([sys.executable, str(ROOT / 'android/tools/game_apk.py'), '--resources',
                            *(['--reuse-from', str(reuse_from)] if reuse_from else []),
                            str(pack), str(apk), str(stage / 'resources')], check=True, env=child)
            manifest = {'schema': 's2a-local-project-build-v1', 'project': str(project),
                        'apkSha256': sha256(apk), 'runtimeInputsSha256': child['S2A_ANDROID_RUNTIME_INPUTS_SHA256'],
                        'variant': variant, 'recordedAt': time.time(), 'deviceTested': False}
            write_json(stage / 'build-record.json', manifest)
            destination = releases / uuid.uuid4().hex
            os.replace(stage, destination)
    return {'apk': str(destination / 'game.apk'), 'resources': str(destination / 'resources'),
            'buildRecord': str(destination / 'build-record.json')}


def _deduplicate_path(path):
    seen, ordered = set(), []
    for entry in path.split(os.pathsep):
        entry = entry.strip().strip('"')
        key = os.path.normcase(os.path.normpath(entry))
        if entry and key not in seen:
            seen.add(key)
            ordered.append(entry)
    return os.pathsep.join(ordered)


def native_environment(environ, bash=None, profile=None):
    env = dict(environ, PYTHONUTF8='1')
    if profile and Path(profile).is_file():
        config = read_json(profile)
        allowed = {'CC', 'CXX', 'CMAKE_GENERATOR', 'CMAKE_MAKE_PROGRAM', 'INCLUDE', 'LIB', 'LIBPATH',
                   'VCToolsInstallDir', 'WindowsSdkDir', 'WindowsSDKVersion', 'S2A_REWRITER_DEPS',
                   'S2A_REWRITER_CACHE', 'S2A_FONTS', 'S2A_TZDATA_CACHE', 'S2A_ZSTD_LIB',
                   'S2A_CLANG', 'S2A_CXX', 'S2A_RUN_ROOT'}
        variables = config.get('variables', {})
        paths = config.get('pathEntries', [])
        if (config.get('schema') != 's2a-local-tools-v1' or not isinstance(variables, dict)
                or not set(variables).issubset(allowed) or not isinstance(paths, list)
                or any(not isinstance(v, str) or '\0' in v for v in [*variables.values(), *paths])):
            raise ValueError('本机工具配置格式无效或含不允许的变量（不保存 key / 凭据）')
        env.update(variables)
        if config.get('pythonExecutable'):
            interpreter = Path(config['pythonExecutable']).resolve(strict=True)
            if not interpreter.is_file():
                raise ValueError('本机依赖解释器不是文件')
            env['S2A_PYTHON'] = str(interpreter)
        if paths:
            env['PATH'] = os.pathsep.join(paths) + os.pathsep + env.get('PATH', os.defpath)
    if not bash:
        env['PATH'] = _deduplicate_path(env.get('PATH', os.defpath))
        return env
    from pack.orch.bash import is_wsl_stub
    bash = Path(bash).resolve()
    if is_wsl_stub(str(bash)) or not bash.is_file():
        raise ValueError('请选择本机 Git Bash，不使用 WSL')
    subprocess.run([str(bash), '--version'], check=True, capture_output=True, timeout=15)
    gitroot = bash.parent.parent.parent if bash.parent.parent.name == 'usr' else bash.parent.parent
    env['PATH'] = os.pathsep.join(str(gitroot / d) for d in ('cmd', 'bin', 'usr/bin')) + os.pathsep + env.get('PATH', os.defpath)
    env['S2A_BASH'] = str(bash)
    git = gitroot / 'cmd/git.exe'
    if git.is_file():
        env.setdefault('S2A_GIT', str(git))
    env['PATH'] = _deduplicate_path(env.get('PATH', os.defpath))
    return env


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--registry', type=Path, default=state_home() / 'registry.json')
    sub = ap.add_subparsers(dest='action', required=True)
    p = sub.add_parser('devices'); p.add_argument('--adb', required=True)
    p = sub.add_parser('register'); p.add_argument('--apk', required=True); p.add_argument('--resources', required=True)
    p = sub.add_parser('check-runtime'); p.add_argument('directory')
    p = sub.add_parser('build'); p.add_argument('--kind', choices=('source', 'extract', 'root', 'project'), default='source')
    p.add_argument('--input', required=True); p.add_argument('--out', required=True)
    p.add_argument('--pack', help='project rebuild: original direct-pack source')
    p.add_argument('--bash', help='native Git Bash executable; never WSL')
    p.add_argument('--runtime', required=True); p.add_argument('--allow-dirty-sources', action='store_true')
    p.add_argument('--debug', action='store_true')
    p.add_argument('--category', choices=('standard', 'D2'), default='standard')
    a = ap.parse_args(argv)
    if a.action == 'devices':
        print(json.dumps(adb_devices(a.adb), ensure_ascii=False)); return 0
    if a.action == 'register':
        print(register_release(a.apk, a.resources, a.registry)); return 0
    if a.action == 'check-runtime':
        windows_build.verify_runtime_payload(a.directory)
        print('ARM64 OpenSSL payload and license: OK'); return 0
    windows_build.verify_runtime_payload(a.runtime)
    env = dict(os.environ, PYTHONUTF8='1', S2A_ANDROID_RUNTIME_DIR=str(Path(a.runtime).resolve()))
    if a.debug:
        env['S2A_ANDROID_DEBUG_BUILD'] = '1'
    else:
        env.pop('S2A_ANDROID_DEBUG_BUILD', None)
    env = native_environment(env, a.bash, state_home() / 'tool-environment.json')
    dependency_python = Path(env.get('S2A_PYTHON') or sys.executable).resolve()
    if dependency_python != Path(sys.executable).resolve():
        forwarded = list(sys.argv[1:] if argv is None else argv)
        return subprocess.run([str(dependency_python), '-X', 'utf8', '-m',
                               'pack.targets.android.local_manager', *forwarded],
                              cwd=ROOT, env=env).returncode
    if a.kind == 'project':
        if not a.pack:
            ap.error('工程复编需要 --pack 指向原始 direct-pack')
        history = read_json(a.registry, {'releases': {}})
        previous = next((v['resources'] for v in reversed(list(history['releases'].values()))
                         if Path(v['resources']).is_dir()), None)
        result = rebuild_project(a.input, a.pack, a.out, a.runtime, a.debug, env, previous, a.category)
        register_release(result['apk'], result['resources'], a.registry)
        print(json.dumps(result, ensure_ascii=False))
        return 0
    command = build_command(a.kind, a.input, a.out, a.allow_dirty_sources, a.category)
    event_path = None
    if a.kind in ('source', 'extract'):
        import uuid
        Path(a.out).mkdir(parents=True, exist_ok=True)
        event_path = Path(a.out) / ('local-events-' + uuid.uuid4().hex + '.jsonl')
        command += ['--events', str(event_path)]
    found = None
    with subprocess.Popen(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, encoding='utf-8', errors='replace') as process:
        for line in process.stdout:
            print(line, end='', flush=True)
            try:
                result = json.loads(line)
                if isinstance(result, dict) and 'apk' in result and 'resources' in result:
                    found = result
            except ValueError:
                pass
        code = process.wait()
    if code:
        return code
    if event_path and event_path.exists():
        for line in event_path.read_text(encoding='utf-8').splitlines():
            event = json.loads(line)
            if event.get('ev') == 'result' and event.get('ok') and 'apk' in event and 'resources' in event:
                found = event
    if not found:
        raise ValueError('构建退出 0，但没有匹配的 APK / resources 成功记录，不登记交付')
    register_release(found['apk'], found['resources'], a.registry)
    print(json.dumps(found, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
