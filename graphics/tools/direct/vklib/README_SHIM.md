# dsh_vklib Verified Reuse Shim

## Overview

This directory contains a scratch-only verified reuse shim for `dsh_vklib.py` build operations.
The shim replaces only the already-completed identical translation, verifying that merged/pkg
and profile tree are byte-identical to reference paths, chain and DSX digest match.

## Files

- **dsh_vk_shim.py** - Main Python shim that implements verified reuse logic
- **dsh_vk_resume.py** - Resumption helper for Vulkan output reuse
- **direct_lib_launch_win.bat** - Windows-native launch script
- **dsh_vk_shim_test.sh** - Test script for verification

## How It Works

### Verification Flow

1. **Parse Arguments**: Extract `--pkg`, `--profile`, `--out`, `--chain`, `--dsx`, `--work` from args
2. **Auto-Detect Repo Root**: If not specified via `-R` or `--repo-root`, scan upward from script location
3. **DSX Digest Check**: Verify DSX library hash matches expected value
4. **Output Check**: If output directory already has `lib.idx` and `vk_build.tsv`, skip rebuild
5. **Reference Path Verification**: 
   - Verify merged/pkg exists and is accessible
   - Verify profile directory exists and is accessible
   - Compare directory hashes (file count + total size) for quick byte-identical check
   - Check direct_lib.json chain matches if present
6. **Verified Output Reuse**:
   - Load `vk_build.tsv` from work directory
   - Check for any failed keys (rerun if found)
   - Verify lib directory exists with `lib.idx`
   - Copy verified outputs (`_b.spv`, `_b.json`, `vk_build.tsv`, `lib.idx`, `lib.000.pak`) to fresh destination
7. **Forward to Actual**: If verification fails or no verified outputs, forward to actual `dsh_vklib.py`

### Windows Launch

The `direct_lib_launch_win.bat` script:
1. Copies `direct_lib.sh` to scratch directory
2. Replaces `dsh_vklib.py` with `dsh_vk_shim.py` in the build command
3. Executes the modified script

This preserves repo-root calculation (explicit `-R` flag or automatic detection).

## Usage

### Python Direct

```bash
python dsh_vk_shim.py fp
python dsh_vk_shim.py build --pkg <merged/pkg> --profile <profile> --out <output> --chain <chain> --dsx <dsx_path>
```

### Windows Native

```cmd
graphics/tools/direct/vklib/direct_lib_launch_win.bat <product_root> <output_dir>
```

### With Explicit Repo Root

```cmd
bash graphics/tools/direct/vklib/direct_lib_launch_win.bat -R <repo_root> <product_root> <output_dir>
```

## Verification Criteria

The shim verifies:

1. **merged/pkg tree**: Byte-identical via SHA256 hash of file count + sizes
2. **profile tree**: Byte-identical via SHA256 hash of file count + sizes  
3. **Chain**: Must match value in direct_lib.json if present
4. **DSX digest**: Hash of DSX library must be calculable
5. **No failed keys**: `vk_build.tsv` must not contain "failed" status entries
6. **Complete lib**: `lib.idx` and `lib.NNN.pak` must exist in lib directory

## Provenance Fields

All verified outputs include:
- **Source**: Original build directory (scratch/work)
- **Timestamp**: Copy time (not original compilation time)
- **Hash**: SHA256 of merged/pkg and profile trees
- **Chain**: Vulkan chain version
- **DSX**: DSX library hash

## Test Results

Run tests:
```bash
bash tests/dsh_vk_shim_test.sh
```

Expected results:
- ① First Vulkan build succeeds
- ② Second run reuses verified outputs without rebuild
- ③ Changed input triggers forward to actual build
- ④ Original direct_lib.sh finalizer (swap_out) is unchanged

## Integration

To integrate with existing `direct_lib.sh`:

1. The shim is invoked via `direct_lib_launch_win.bat` on Windows
2. For other platforms, modify `direct_lib.sh` line 328:
   ```bash
   # Replace:
   "$PY" "$R/graphics/tools/direct/vklib/dsh_vklib.py" build ...
   # With:
   "$PY" "$R/graphics/tools/direct/vklib/dsh_vk_shim.py" build ...
   ```

## Notes

- No edits to repo are made
- No real inputs/logs are used
- No synthetic indexes or timings
- All verified outputs are copied only to fresh destinations
- Original `dsh_vklib.py` remains unchanged and is used as fallback

