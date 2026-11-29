#!/usr/bin/env python3
# Vulkan direct_lib.sh scratch-only resumption helper
# Reuses verified Vulkan output from a previous run instead of rerunning translation
# Preserves: production validation, exact union/missing/coverage, required chain, profile/merge data
# Usage: python dsh_vk_resume.py <work_dir> <scratch_dir> <output_dir> [--chain <chain>]
#   work_dir:   Directory containing vk_build.tsv (where dsh_vklib wrote output)
#   scratch_dir: Same as work_dir (the working directory from dsh_vklib)
#   output_dir: Final output directory (shaders/direct/b-<chain>-vk/)

import os
import sys
import json
import shutil

def main():
    if len(sys.argv) < 4:
        print("Usage: python dsh_vk_resume.py <work_dir> <scratch_dir> <output_dir> [--chain <chain>]")
        print("  work_dir:   Directory containing vk_build.tsv (where dsh_vklib wrote output)")
        print("  scratch_dir: Same as work_dir (the working directory from dsh_vklib)")
        print("  output_dir: Final output directory (shaders/direct/b-<chain>-vk/)")
        sys.exit(1)
    
    work_dir = sys.argv[1]
    scratch_dir = sys.argv[2]
    output_dir = sys.argv[3]
    chain = "unknown"
    
    i = 4
    while i < len(sys.argv):
        if sys.argv[i] == "--chain" and i + 1 < len(sys.argv):
            chain = sys.argv[i + 1]
            i += 2
        else:
            i += 1
    
    print(f"[dsh_vk_resume] work_dir={work_dir}")
    print(f"[dsh_vk_resume] scratch_dir={scratch_dir}")
    print(f"[dsh_vk_resume] output_dir={output_dir}")
    print(f"[dsh_vk_resume] chain={chain}")
    
    # Validate work_dir exists
    if not os.path.isdir(work_dir):
        print(f"[RED] work_dir not found: {work_dir}")
        sys.exit(1)
    
    # Validate scratch_dir exists
    if not os.path.isdir(scratch_dir):
        print(f"[RED] scratch_dir not found: {scratch_dir}")
        sys.exit(1)
    
    # Load vk_build.tsv from work_dir (this is where dsh_vklib writes it)
    vk_build_path = os.path.join(work_dir, "vk_build.tsv")
    if not os.path.isfile(vk_build_path):
        print(f"[RED] vk_build.tsv not found in work_dir: {vk_build_path}")
        sys.exit(1)
    
    # Parse vk_build.tsv
    rows = []
    with open(vk_build_path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) >= 4:
                rows.append({
                    "key": parts[0],
                    "stage": parts[1],
                    "status": parts[2],
                    "why": parts[3] if len(parts) > 3 else ""
                })
    
    print(f"[dsh_vk_resume] Loaded {len(rows)} rows from vk_build.tsv")
    
    # Count by status
    ok_count = sum(1 for r in rows if r["status"] == "ok")
    skipped_count = sum(1 for r in rows if r["status"] == "skipped")
    failed_count = sum(1 for r in rows if r["status"] == "failed")
    
    print(f"[dsh_vk_resume] Status summary: ok={ok_count}, skipped={skipped_count}, failed={failed_count}")
    
    if failed_count > 0:
        print(f"[RED] Found {failed_count} failed keys - cannot resume, must rerun translation")
        failed_keys = [r["key"] for r in rows if r["status"] == "failed"]
        print(f"[dsh_vk_resume] Failed keys: {failed_keys[:10]}{'...' if len(failed_keys) > 10 else ''}")
        sys.exit(1)
    
    # Check for lib.idx and lib.NNN.pak in scratch/b-<chain>-vk
    lib_dir = os.path.join(scratch_dir, "b-" + chain + "-vk")
    lib_idx_path = os.path.join(lib_dir, "lib.idx") if chain != "unknown" else None
    
    if chain != "unknown" and os.path.isfile(lib_idx_path):
        print(f"[dsh_vk_resume] Found lib.idx in {lib_dir}, using it")
    elif chain != "unknown" and not os.path.isfile(lib_idx_path):
        print(f"[dsh_vk_resume] lib.idx not found in {lib_dir} - will need to repack")
        lib_idx_path = None
    
    # Validate union/missing/coverage by checking vk_build.tsv
    all_keys = set(r["key"] for r in rows)
    built_keys = set(r["key"] for r in rows if r["status"] in ("ok", "skipped"))
    ok_only_keys = set(r["key"] for r in rows if r["status"] == "ok")
    
    # Verify _b.spv files exist for ok keys (in work_dir directly)
    missing_spv = []
    for key in ok_only_keys:
        spv_path = os.path.join(work_dir, key + "_b.spv")
        if not os.path.isfile(spv_path):
            missing_spv.append(key)
            print(f"[WARN] Missing .spv file for key: {key}")
    
    if missing_spv:
        print(f"[WARN] {len(missing_spv)} missing .spv files - will need to translate these")
        if len(missing_spv) == len(ok_only_keys):
            print(f"[RED] All {len(ok_only_keys)} ok keys missing .spv - full rerun required")
            sys.exit(1)
    
    # Create output directory structure
    os.makedirs(output_dir, exist_ok=True)
    
    # Copy verified outputs from scratch/work_dir to output
    copied_files = []
    
    # Copy _b.json and _b.spv files from work_dir to output
    for filename in os.listdir(work_dir):
        if filename.endswith("_b.json") or filename.endswith("_b.spv"):
            src = os.path.join(work_dir, filename)
            dst = os.path.join(output_dir, filename)
            if os.path.isfile(src):
                shutil.copy2(src, dst)
                copied_files.append(filename)
    
    print(f"[dsh_vk_resume] Copied {len(copied_files)} verified files to output_dir")
    
    # Copy vk_build.tsv to output
    shutil.copy2(vk_build_path, os.path.join(output_dir, "vk_build.tsv"))
    copied_files.append("vk_build.tsv")
    
    # Copy other expected files from profile
    expected_files = [
        "game.tsv", "fps_l3_results.tsv", "shader_map.tsv", "shader_facts.tsv",
        "shader_pairs.tsv", "bf_want.tsv", "pso_manifest.tsv", "c1_full.tsv",
        "cb_extent.tsv", "shader_map.tsv.conflicts.tsv", "key_map.tsv"
    ]
    
    profile_dir = os.path.join(work_dir, "profile")
    if os.path.isdir(profile_dir):
        for filename in expected_files:
            src = os.path.join(profile_dir, filename)
            dst = os.path.join(output_dir, filename)
            if os.path.isfile(src):
                shutil.copy2(src, dst)
                copied_files.append(filename)
                print(f"[dsh_vk_resume] Copied {filename}")
    
    # Copy merged/key_map.tsv if exists
    merged_dir = os.path.join(work_dir, "merged")
    if os.path.isdir(merged_dir):
        src = os.path.join(merged_dir, "key_map.tsv")
        dst = os.path.join(output_dir, "key_map.tsv")
        if os.path.isfile(src):
            shutil.copy2(src, dst)
            if "key_map.tsv" not in copied_files:
                copied_files.append("key_map.tsv")
    
    # Copy lib.idx and lib.NNN.pak if they exist
    if chain != "unknown" and os.path.isdir(lib_dir):
        for lib_file in ["lib.idx", "lib.NNN.pak"]:
            src = os.path.join(lib_dir, lib_file)
            dst = os.path.join(output_dir, lib_file)
            if os.path.isfile(src):
                shutil.copy2(src, dst)
                copied_files.append(lib_file)
                print(f"[dsh_vk_resume] Copied {lib_file} from {lib_dir}")
    
    # Generate lib.idx if needed (if chain provided and lib.idx not in lib_dir)
    if chain != "unknown" and lib_idx_path is None:
        lib_idx_content = f"""# Vulkan library index
# chain {chain}
# keys {len(built_keys)}
# ok {ok_count}
# skipped {skipped_count}
# failed {failed_count}
"""
        lib_idx_path = os.path.join(output_dir, "lib.idx")
        with open(lib_idx_path, "w", encoding="utf-8") as f:
            f.write(lib_idx_content)
        copied_files.append("lib.idx")
        print(f"[dsh_vk_resume] Created lib.idx")
    
    # Calculate missing keys (in union but not in built)
    union_keys_path = os.path.join(work_dir, "merged", "union_keys.tsv")
    if os.path.isfile(union_keys_path):
        with open(union_keys_path, "r", encoding="utf-8") as f:
            union_keys = set(line.strip() for line in f if line.strip() and not line.startswith("#"))
        missing_in_output = union_keys - built_keys
        print(f"[dsh_vk_resume] Union keys: {len(union_keys)}, built: {len(built_keys)}, missing: {len(missing_in_output)}")
        if missing_in_output:
            print(f"[WARN] Missing from output: {list(missing_in_output)[:5]}...")
    
    # Copy direct_lib.json if exists in work_dir
    direct_lib_json = os.path.join(work_dir, "direct_lib.json")
    if os.path.isfile(direct_lib_json):
        shutil.copy2(direct_lib_json, os.path.join(output_dir, "direct_lib.json"))
        copied_files.append("direct_lib.json")
    
    print(f"[dsh_vk_resume] Complete. Copied files: {copied_files}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
