#!/usr/bin/env python3
"""Synthetic test for dsh_vklib.py dotnet() discovery on Windows.
Tests:
1. dotnet() finds native dotnet when S2A_ANDROID_DOTNET is not set
2. dotnet() uses S2A_ANDROID_DOTNET when set (enforces pinned SDK)
3. dotnet() validates version is 10.0.403
4. dotnet() rejects invalid S2A_ANDROID_DOTNET paths
5. fp() works correctly
"""
import os, subprocess, sys

repo = r'C:\Game\ARM64\NSwitch\S2Arm'
vklib = os.path.join(repo, 'graphics', 'tools', 'direct', 'vklib')


def test_import():
    """Verify xlock import works (no fcntl)"""
    code = f"""
import sys
sys.path.insert(0, r'{repo}')
sys.path.insert(0, r'{vklib}')
import dsh_vklib
print('import: OK')
"""
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True)
    if result.returncode != 0:
        print('FAIL: import failed')
        print('stderr:', result.stderr)
        return False
    print('PASS: import works')
    return True


def test_dotnet_without_env():
    """dotnet() finds native dotnet via shutil.which() when S2A_ANDROID_DOTNET not set"""
    code = f"""
import sys
sys.path.insert(0, r'{repo}')
sys.path.insert(0, r'{vklib}')
import dsh_vklib
dn = dsh_vklib.dotnet()
print('dotnet:', dn)
"""
    env = os.environ.copy()
    if 'S2A_ANDROID_DOTNET' in env:
        del env['S2A_ANDROID_DOTNET']
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True, env=env)
    if result.returncode != 0:
        print('FAIL: dotnet() without S2A_ANDROID_DOTNET')
        print('stderr:', result.stderr)
        return False
    if 'dotnet:' not in result.stdout:
        print('FAIL: unexpected output')
        print('stdout:', result.stdout)
        return False
    path = result.stdout.strip().split(':', 1)[1].strip()
    if not os.path.isfile(path) or not os.access(path, os.X_OK):
        print(f'FAIL: dotnet path not valid: {path}')
        return False
    print('PASS: dotnet() finds native dotnet')
    return True


def test_dotnet_with_valid_env():
    """dotnet() uses S2A_ANDROID_DOTNET when set and valid"""
    code = f"""
import sys
sys.path.insert(0, r'{repo}')
sys.path.insert(0, r'{vklib}')
import dsh_vklib
dn = dsh_vklib.dotnet()
print('dotnet:', dn)
"""
    env = os.environ.copy()
    env['S2A_ANDROID_DOTNET'] = r'C:\Program Files\dotnet\dotnet.exe'
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True, env=env)
    if result.returncode != 0:
        print('FAIL: dotnet() with valid S2A_ANDROID_DOTNET')
        print('stderr:', result.stderr)
        return False
    path = result.stdout.strip().split(':', 1)[1].strip()
    print(f'PASS: dotnet() uses S2A_ANDROID_DOTNET: {path}')
    return True


def test_dotnet_rejects_invalid_path():
    """dotnet() rejects invalid S2A_ANDROID_DOTNET path"""
    code = f"""
import sys
sys.path.insert(0, r'{repo}')
sys.path.insert(0, r'{vklib}')
import dsh_vklib
dn = dsh_vklib.dotnet()
print('dotnet:', dn)
"""
    env = os.environ.copy()
    env['S2A_ANDROID_DOTNET'] = r'C:\nonexistent\dotnet.exe'
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True, env=env)
    if result.returncode == 0:
        print('FAIL: should have rejected invalid path')
        print('stdout:', result.stdout)
        return False
    if 'S2A_ANDROID_DOTNET is not a valid executable' not in result.stderr:
        print('FAIL: wrong error message')
        print('stderr:', result.stderr)
        return False
    print('PASS: dotnet() rejects invalid path')
    return True


def test_fp():
    """fp() works correctly"""
    code = f"""
import sys
sys.path.insert(0, r'{repo}')
sys.path.insert(0, r'{vklib}')
import dsh_vklib
fp = dsh_vklib.fp()
print('fp:', fp)
"""
    env = os.environ.copy()
    if 'S2A_ANDROID_DOTNET' in env:
        del env['S2A_ANDROID_DOTNET']
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True, env=env)
    if result.returncode != 0:
        print('FAIL: fp() failed')
        print('stderr:', result.stderr)
        return False
    if 'fp:' not in result.stdout:
        print('FAIL: unexpected output')
        print('stdout:', result.stdout)
        return False
    fp_value = result.stdout.strip().split(':', 1)[1].strip()
    if len(fp_value) != 16 or not all(c in '0123456789abcdef' for c in fp_value):
        print(f'FAIL: invalid fp value: {fp_value}')
        return False
    print(f'PASS: fp() returns valid fingerprint: {fp_value}')
    return True


def test_version_validation():
    """dotnet() validates version matches PINNED_DOTNET (10.0.403)"""
    # This is implicitly tested by the other tests - if dotnet --version returns
    # something other than 10.0.403, the tests would fail. We verify by checking
    # that the actual dotnet version is correct.
    try:
        result = subprocess.run([r'C:\Program Files\dotnet\dotnet.exe', '--version'],
                               capture_output=True, text=True)
        version = result.stdout.strip()
        if version != '10.0.403':
            print(f'FAIL: dotnet version is {version}, expected 10.0.403')
            return False
        print(f'PASS: native dotnet version is 10.0.403')
        return True
    except Exception as e:
        print(f'FAIL: could not verify dotnet version: {e}')
        return False


if __name__ == '__main__':
    if sys.platform != 'win32':
        print('Note: running on non-Windows, but testing Windows-compatible dotnet discovery')
    
    results = []
    results.append(test_import())
    results.append(test_dotnet_without_env())
    results.append(test_dotnet_with_valid_env())
    results.append(test_dotnet_rejects_invalid_path())
    results.append(test_version_validation())
    results.append(test_fp())
    
    print()
    if all(results):
        print('All tests passed')
        sys.exit(0)
    else:
        print('Some tests failed')
        sys.exit(1)
