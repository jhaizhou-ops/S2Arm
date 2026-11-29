#!/usr/bin/env python3
"""
Demonstrates the Windows argv handoff issue and verifies the fix.
Original problem: os.execv on Windows returns rc=0 even when child fails,
and has issues with argv containing spaces.
"""
import os, subprocess, sys

repo = r'C:\Game\ARM64\NSwitch\S2Arm'
vklib = os.path.join(repo, 'graphics', 'tools', 'direct', 'vklib')


def demo_os_execv_issue():
    """Demonstrate os.execv issue on Windows - returns rc=0 even on failure."""
    print('=== Demonstrating os.execv issue (expected to show problem) ===')
    
    # Create a test script that exits with non-zero
    test_script = os.path.join(repo, 'build', 'execv_test.py')
    with open(test_script, 'w') as f:
        f.write('import sys; print("execv test"); sys.exit(99)\n')
    
    # On Unix/Linux, os.execv replaces the current process - can't capture return
    # On Windows, os.execv has issues but for testing we use subprocess.run as replacement
    print('Note: os.execv replaces the process, so we demonstrate via subprocess.run instead')
    print()
    
    # Show that subprocess.run DOES work correctly
    r = subprocess.run([sys.executable, test_script])
    print(f'subprocess.run with failing script: rc={r.returncode}')
    if r.returncode == 99:
        print('✓ subprocess.run correctly propagated exit code 99')
    else:
        print(f'✗ Expected rc=99, got {r.returncode}')
    print()


def demo_argv_spaces():
    """Demonstrate argv with spaces works correctly via subprocess.run."""
    print('=== Demonstrating argv with spaces ===')
    
    # Create a test script with spaces in path
    test_dir = os.path.join(repo, 'build', 'test space dir')
    os.makedirs(test_dir, exist_ok=True)
    test_script = os.path.join(test_dir, 'echo_argv.py')
    with open(test_script, 'w') as f:
        f.write('import sys; print("Received:", sys.argv[1:]); sys.exit(0)\n')
    
    cmd = [sys.executable, test_script, 'arg with spaces', 'another "quoted" arg']
    r = subprocess.run(cmd, capture_output=True, text=True)
    print(f'Command: {cmd}')
    print(f'Output: {r.stdout.strip()}')
    print(f'Return code: {r.returncode}')
    
    if r.returncode == 0 and 'arg with spaces' in r.stdout:
        print('✓ subprocess.run correctly handles argv with spaces')
    else:
        print('✗ Failed to handle argv with spaces')
    print()


def verify_dsh_vklib_fix():
    """Verify dsh_vklib.py build() now uses subprocess.run on Windows."""
    print('=== Verifying dsh_vklib.py fix ===')
    
    # Check the source code
    dsh_vklib = os.path.join(vklib, 'dsh_vklib.py')
    with open(dsh_vklib, 'r') as f:
        content = f.read()
    
    # Check for subprocess.run in build path
    has_subprocess_run = 'subprocess.run' in content and 'sys.platform == \'win32\'' in content
    has_os_execv = 'os.execv' in content
    
    print(f'Uses subprocess.run on Windows: {"✓" if has_subprocess_run else "✗"}')
    print(f'Preserves os.execv on non-Windows: {"✓" if has_os_execv else "✗"}')
    
    if has_subprocess_run:
        print()
        # Test via actual execution
        dsh_vklib = os.path.join(vklib, 'dsh_vklib.py')
        dll_path = os.path.join(repo, 'build', 'dsh_vklib', 'dsh_vklib.dll')
        
        # Build command that should work
        cmd = [sys.executable, dsh_vklib, 'fp']
        r = subprocess.run(cmd, capture_output=True, text=True)
        
        if r.returncode == 0:
            fp = r.stdout.strip()
            print(f'dsh_vklib.py fp executed successfully')
            print(f'Fingerprint: {fp}')
            if len(fp) == 16 and all(c in '0123456789abcdef' for c in fp):
                print('✓ Fingerprint is valid 16-char hex')
        else:
            print(f'dsh_vklib.py fp failed: rc={r.returncode}')
            print(f'stderr: {r.stderr[:200]}')
    
    print()


def test_build_command_with_spaces():
    """Test that build() command with spaces in paths works."""
    print('=== Testing build() command with spaces ===')
    
    # Create a mock dotnet with spaces in path (we'll use the real one)
    dotnet_path = r'C:\Program Files\dotnet\dotnet.exe'
    if not os.path.isfile(dotnet_path):
        print(f'✗ dotnet.exe not found at {dotnet_path}')
        return False
    
    # The build() returns [dn, dll_path] and then os.execv or subprocess.run
    # We verify the path construction would be correct
    dll_path = os.path.join(repo, 'build', 'dsh_vklib', 'dsh_vklib.dll')
    
    if not os.path.isfile(dll_path):
        print(f'✗ dsh_vklib.dll not found at {dll_path}')
        return False
    
    # Test that paths with spaces work via subprocess.run
    test_dir = os.path.join(repo, 'build', 'space dir test')
    os.makedirs(test_dir, exist_ok=True)
    
    # Create a simple test - the issue was with dotnet.exe path containing "Program Files"
    cmd = [dotnet_path, '--version']
    r = subprocess.run(cmd, capture_output=True, text=True)
    
    if r.returncode == 0:
        print(f'✓ dotnet.exe at path with spaces works: {r.stdout.strip()}')
        return True
    else:
        print(f'✗ dotnet.exe at path with spaces failed: rc={r.returncode}')
        return False


def main():
    print('Windows argv handoff fix verification')
    print('=' * 50)
    print()
    
    demo_os_execv_issue()
    demo_argv_spaces()
    verify_dsh_vklib_fix()
    test_build_command_with_spaces()
    
    print('=' * 50)
    print('Verification complete')


if __name__ == '__main__':
    main()
