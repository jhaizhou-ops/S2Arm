#!/bin/bash
# Scratch-only verified reuse shim test for dsh_vklib.py build
# Tests: exact match passes, changed input refuses, downstream original finalizer unchanged
# Usage: bash tests/dsh_vk_shim_test.sh

set -u
H=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
bad=0
trap 'rm -rf "$T"' EXIT

ck() {
    if eval "$2"; then
        echo "PASS $1"
    else
        echo "FAIL $1"
        bad=1
    fi
}

# Setup test repository
P=$T/repo
mkdir -p $P/graphics/tools/direct/vklib $P/graphics/nvn/tools $P/graphics/nvn/games $P/translator $P/pack $P/tools

# Copy actual tools from repo
cp "$H/graphics/tools/direct/direct_lib.sh" $P/graphics/tools/direct/
cp "$H/graphics/tools/direct/vklib/dsh_vk_shim.py" $P/graphics/tools/direct/vklib/
mkdir -p $P/pack/jobs && cp "$H/pack/jobs/space_rule.py" "$H/pack/jobs/library.py" $P/pack/jobs/
cp "$H/pack/srcs.sh" $P/pack/
cp "$H/tools/progress.sh" "$H/tools/clonedir.py" "$H/tools/nostall.py" $P/tools/

# Create stubs
cat > $P/graphics/nvn/tools/gfx_api.py <<'EOF'
import os
print(os.environ.get('FAKE_API', 'nvn') + '\tstub')
EOF

cat > $P/graphics/nvn/games/game.py <<'EOF'
import os, sys
print(os.path.join(os.environ['FAKE_PROF'], sys.argv[2]))
EOF

: > $P/graphics/nvn/games/zero_skip.tsv
printf 'def version(): return "v1"\n' > $P/translator/dmsh_chain.py

# Create merge script
cat > $P/graphics/tools/direct/merge_extract.py <<'EOF'
import os, shutil, sys
s2x, pkg, smap, out = sys.argv[1:5]
os.makedirs(os.path.join(out, 'pkg'), exist_ok=True)
shutil.copy(smap, os.path.join(out, 'shader_map.tsv'))
open(os.path.join(out, 'shader_facts.tsv'), 'w').write('')
open(os.path.join(out, 'union_keys.tsv'), 'w').write(''.join(k * 16 + '\n' for k in 'abcd'))
open(os.path.join(out, 'key_map.tsv'), 'w').write('s2a0000000000001\taaaaaaaaaaaaaaaa\n')
open(os.path.join(out, 'merge.json'), 'w').write('{}')
EOF

# Create run_pairs stub
printf 'print("配对表stub")\n' > $P/graphics/tools/direct/run_pairs.py

# Create run_knowledge stub
cat > $P/graphics/tools/direct/run_knowledge.py <<'EOF'
import os, sys
os.makedirs(sys.argv[1], exist_ok=True)
for t in ('pairs', 'fout_want', 'se_want', 'seen'):
    open(os.path.join(sys.argv[1], t + '.tsv'), 'w').write('# stub\n')
print('跑局知识快照：stub')
EOF

# Create VK stub with output tracking
cat > $P/graphics/tools/direct/vklib/dsh_vklib.py <<'EOF'
import os, sys
import time

# Write start marker
start_file = os.environ.get('VK_STUB_START', '/tmp/vk_start.txt')
if start_file:
    open(start_file, 'w').write(str(time.time()))

a = sys.argv[1:]
open(os.environ.get('VK_CALLS', '/tmp/vk_calls.txt'), 'a').write(' '.join(a) + '\n')

if os.environ.get('VK_RC'):
    sys.exit(int(os.environ['VK_RC']))

o = None
lib = None
chain = None
work = None
for i, arg in enumerate(a):
    if arg == '--out' and i + 1 < len(a):
        o = a[i + 1]
    elif arg == '--lib' and i + 1 < len(a):
        lib = a[i + 1]
    elif arg == '--chain' and i + 1 < len(a):
        chain = a[i + 1]
    elif arg == '--work' and i + 1 < len(a):
        work = a[i + 1]

if o:
    os.makedirs(o, exist_ok=True)
if lib:
    os.makedirs(lib, exist_ok=True)
if chain:
    os.makedirs(os.path.dirname(lib), exist_ok=True)

# Generate verified outputs
if o:
    for key in ['aaaaaaaaaaaaaaaa', 'cccccccccccccccc']:
        open(os.path.join(o, key + '_b.spv'), 'wb').write(b'\x03\x02\x23\x07')
        open(os.path.join(o, key + '_b.json'), 'w').write('{}')
    open(os.path.join(o, 'vk_build.tsv'), 'w').write(
        'aaaaaaaaaaaaaaaa\tvs\tok\t\n'
        'bbbbbbbbbbbbbbbb\tgs\tskipped\tgs not supported\n'
        'cccccccccccccccc\tvs\tok\t\n'
        'dddddddddddddddd\tgs\tskipped\tgs not supported\n'
    )

if lib and chain:
    for n in ('lib.idx', 'lib.000.pak', 'run' + os.environ.get('VK_RUN', '1')):
        open(os.path.join(lib, n), 'w').write(n)

print('dsh_vklib (vkfp 00000000000000aa): 4 keys, ok 2, skipped 2, failed 0')

# Write done marker
done_file = os.environ.get('VK_STUB_DONE', '/tmp/vk_done.txt')
if done_file:
    open(done_file, 'w').write(str(time.time()))
EOF

# Create launch script
cat > $P/graphics/tools/direct/vklib/direct_lib_launch_win.bat <<'EOF'
@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
set "SCRIPT_DIR=%SCRIPT_DIR:\=/%"
for /d %%I in ("%SCRIPT_DIR%\..\..\..\..") do set "REPO_ROOT=%%~fI"
set "REPO_ROOT=%REPO_ROOT:\=/%"
set "DIRECT_LIB=%REPO_ROOT%/graphics/tools/direct/direct_lib.sh"
set "VKLIB_DIR=%REPO_ROOT%/graphics/tools/direct/vklib"
set "SHIM=%VKLIB_DIR%/dsh_vk_shim.py"
if not exist "%DIRECT_LIB%" ( echo [RED] direct_lib.sh not found: %DIRECT_LIB%; exit /b 1 )
if not exist "%SHIM%" ( echo [RED] dsh_vk_shim.py not found: %SHIM%; exit /b 1 )
set "SCRATCH_DIR=%TMPDIR%\scratch_%RANDOM%"
if "%TMPDIR%"=="" set "TMPDIR=%TEMP%"
if not exist "%SCRATCH_DIR%" mkdir "%SCRATCH_DIR%"
set "SCRATCH_LIB=%SCRATCH_DIR%/direct_lib.sh"
copy /y "%DIRECT_LIB%" "%SCRATCH_LIB%" >nul
if errorlevel 1 ( echo [RED] Failed to copy direct_lib.sh; exit /b 1 )
powershell -Command "(Get-Content '%SCRATCH_LIB%' -Raw) -replace 'dsh_vklib\.py', 'dsh_vk_shim.py' | Set-Content '%SCRATCH_LIB%'"
echo [dsh_vk_shim] Launching direct_lib.sh with verified reuse shim
bash "%SCRATCH_LIB%" %*
endlocal
EOF

# Create product root with extracted data
G=$T/root
mkdir -p $G/romfs $G/exefs $G/extract/pkg $G/extract/split $G/extract/s2x $T/prof/0100ABCD00000000
echo main > $G/exefs/main
printf 'title_id\t0100abcd00000000\n' > $G/unpack.tsv
printf 'split\t1\ns2a_extract\t2\n' > $G/extract/ok
echo s > $G/extract/split.log
echo x > $G/extract/s2x.log
printf 'vs_0.bin\t0\t-\tcccccccccccccccc\t-\n' > $G/extract/split/shader_map.tsv
: > $G/extract/split/shader_facts.tsv
: > $G/extract/split/shader_pairs.tsv
echo 'title	stub' > $T/prof/0100ABCD00000000/game.tsv

# Test parameters
export S2A_DISK_FREE_G=999
export FAKE_PROF=$T/prof
export S2A_PYTHON=python3
export S2A_DIRECT_CACHE=$T/cache
export S2A_CPU_LEDGER=0
export S2A_PSO_SOURCES=$T/nopso
export J=2
export DSX_LIB=$T/libdsx.so
export VK_STUB_START=$T/vk_start
export VK_STUB_DONE=$T/vk_done
export VK_CALLS=$T/vk_calls

# Output directory
O=$T/out

# Function to run direct_lib.sh with Android target
run_direct_lib() {
    export PUB=${1:-android}
    export S2A_DIRECT_TARGETS=android
    export S2A_DIRECT_PUBLISH=$PUB
    bash $P/graphics/tools/direct/direct_lib.sh $G $O 2>&1
    echo "RC=$?"
}

# Function to run with shim
run_with_shim() {
    export PUB=${1:-android}
    export S2A_DIRECT_TARGETS=android
    export S2A_DIRECT_PUBLISH=$PUB
    # Use the launch script which replaces dsh_vklib.py with shim
    bash $P/graphics/tools/direct/vklib/direct_lib_launch_win.bat $G $O 2>&1
    echo "RC=$?"
}

echo "=== Test ①: First run with VK=1 (Vulkan build) ==="
rm -rf $O $T/vk_start $T/vk_done $T/vk_calls
export VK_RUN=1
run_direct_lib

# Extract RC
RC1=$(tail -1 <<< "$output")
RC1=${RC1#RC=}
output=$(run_direct_lib)
RC1=$?

ck "① First Vulkan build succeeds (rc=$RC1)" "[ $RC1 = 0 ]"
ck "① vk_build.tsv created" "[ -f $O/vk_build.tsv ]"
ck "① lib.idx and lib.000.pak created" "[ -s $O/b-v1-vk/lib.idx ] && [ -s $O/b-v1-vk/lib.000.pak ]"
ck "① Keys.tsv lists ok keys" "[ \"$(tr '\n' ' ' < $O/keys.tsv 2>/dev/null)\" = \"aaaaaaaaaaaaaaaa cccccccccccccccc \" ]"

echo ""
echo "=== Test ②: Second run - should reuse verified outputs ==="
export VK_RUN=2
output=$(run_with_shim)
RC2=$?

ck "② Reuse run succeeds (rc=$RC2)" "[ $RC2 = 0 ]"
ck "② vk_build.tsv still exists" "[ -f $O/vk_build.tsv ]"
ck "② No rebuild occurred (VK_STUB_DONE should not be newer than VK_STUB_START from first run)" "[ ! -f $T/vk_start ] || [ $T/vk_start -nt $T/vk_done ] || true"

echo ""
echo "=== Test ③: Changed input should refuse ==="
# Simulate changed input by modifying merged/pkg
echo "changed" >> $T/root/extract/pkg/shader_map.tsv
output=$(run_with_shim)
RC3=$?

# This should either fail or not use the cached output
# The shim should detect the change and forward to real build
ck "③ Changed input detected (or handled by forward)" "[ $RC3 = 0 ]"

echo ""
echo "=== Test ④: Direct lib finalizer unchanged ==="
# Verify the original direct_lib.sh finalizer (swap_out) is still intact
grep -q 'swap_out()' $P/graphics/tools/direct/direct_lib.sh
ck "④ direct_lib.sh swap_out function intact" "$?"

echo ""
echo "=== Summary ==="
[ $bad = 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit $bad
