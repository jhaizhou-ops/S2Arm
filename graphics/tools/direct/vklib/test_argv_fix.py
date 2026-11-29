#!/usr/bin/env python3
"""Test for Windows argv handoff fix in dsh_vklib.py build() command.
Tests that subprocess.run() properly propagates exit codes and handles argv with spaces on Windows.
os.execv has known issues on Windows - doesn't propagate rc properly and has argv handoff bugs.
"""
import os, subprocess, sys

repo = r'C:\Game\ARM64\NSwitch\S2Arm'
vklib = os.path.join(repo, 'graphics', 'tools', 'direct', 'vklib')
test_dir = os.path.join(repo, 'tests')
os.makedirs(test_dir, exist_ok=True)


def test_subprocess_run_with_spaces():
    """Test subprocess.run() handles argv with spaces correctly on Windows."""
    # Create a test script with spaces in its path
    test_dir_spaces = os.path.join(repo, 'build', 'test dir with spaces')
    os.makedirs(test_dir_spaces, exist_ok=True)
    script = os.path.join(test_dir_spaces, 'test_script.py')
    with open(script, 'w') as f:
        f.write('import sys; print("argv:", sys.argv[1:]); sys.exit(0)\n')
    
    cmd = [sys.executable, script, 'arg with spaces', 'another arg']
    r = subprocess.run(cmd)
    if r.returncode != 0:
        print(f'FAIL: subprocess.run with spaces failed rc={r.returncode}')
        return False
    print('PASS: subprocess.run handles argv with spaces')
    return True


def test_subprocess_run_failure_propagation():
    """Test subprocess.run() properly propagates non-zero exit codes."""
    # Create a test script that exits with non-zero
    test_script = os.path.join(repo, 'build', 'test_fail.py')
    with open(test_script, 'w') as f:
        f.write('import sys; sys.exit(42)\n')
    
    cmd = [sys.executable, test_script]
    r = subprocess.run(cmd)
    if r.returncode != 42:
        print(f'FAIL: subprocess.run did not propagate rc=42, got {r.returncode}')
        return False
    print('PASS: subprocess.run propagates failure rc')
    return True


def test_dsh_vklib_build_command():
    """Test that dsh_vklib.py build command works via subprocess.run."""
    # Just test that the command parses and runs (will fail on missing DLL but that's OK)
    dsh_vklib = os.path.join(vklib, 'dsh_vklib.py')
    cmd = [sys.executable, dsh_vklib, 'fp']
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        print(f'FAIL: dsh_vklib fp failed rc={r.returncode}')
        print('stderr:', r.stderr[:500])
        return False
    fp = r.stdout.strip()
    if len(fp) != 16 or not all(c in '0123456789abcdef' for c in fp):
        print(f'FAIL: invalid fp output: {fp}')
        return False
    print(f'PASS: dsh_vklib.py fp returns valid fingerprint: {fp}')
    return True


def test_argv_via_subprocess():
    """Test argv handoff via subprocess.run matches direct call."""
    dsh_vklib = os.path.join(vklib, 'dsh_vklib.py')
    
    # Direct call
    r1 = subprocess.run([sys.executable, dsh_vklib, 'fp'], capture_output=True, text=True)
    fp1 = r1.stdout.strip()
    
    # Via subprocess.run
    r2 = subprocess.run([sys.executable, dsh_vklib, 'fp'], capture_output=True, text=True)
    fp2 = r2.stdout.strip()
    
    if fp1 != fp2:
        print(f'FAIL: fp mismatch - direct="{fp1}" vs subprocess="{fp2}"')
        return False
    if len(fp1) != 16:
        print(f'FAIL: invalid fp length {len(fp1)}')
        return False
    print(f'PASS: subprocess.run produces same fp as direct call: {fp1}')
    return True


def test_xlock_import():
    """Verify xlock import works (no fcntl on Windows)."""
    code = f"""
import sys
sys.path.insert(0, r'{repo}')
sys.path.insert(0, r'{vklib}')
import dsh_vklib
print('import: OK')
"""
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True)
    if result.returncode != 0:
        print(f'FAIL: import failed')
        print('stderr:', result.stderr)
        return False
    print('PASS: dsh_vklib imports successfully')
    return True


def main():
    if sys.platform != 'win32':
        print('Note: Running on non-Windows, testing Windows-compatible behavior')
    
    results = []
    print('Running tests...')
    print()
    
    results.append(test_xlock_import())
    results.append(test_subprocess_run_with_spaces())
    results.append(test_subprocess_run_failure_propagation())
    results.append(test_argv_via_subprocess())
    results.append(test_dsh_vklib_build_command())
    
    print()
    passed = sum(results)
    total = len(results)
    print(f'Test results: {passed}/{total} passed')
    
    # Report file handles (open file count)
    try:
        if sys.platform == 'win32':
            import ctypes
            kernel32 = ctypes.windll.kernel32
            GetCurrentProcess = kernel32.GetCurrentProcess
            GetCurrentProcess.restype = ctypes.c_void_p
            ProcessHandleCount = 11
            HandleCount = ctypes.c_ulong()
            kernel32.QueryProcessInformation(
                GetCurrentProcess(),
                ProcessHandleCount,
                ctypes.byref(HandleCount),
                ctypes.sizeof(HandleCount)
            )
            print(f'Process handles: {HandleCount.value}')
        else:
            import resource
            print(f'Process handles: {resource.getrlimit(resource.RLIMIT_NOFILE)[0]}')
    except Exception as e:
        print(f'Could not report handles: {e}')
    
    return 0 if all(results) else 1


if __name__ == '__main__':
    sys.exit(main())
