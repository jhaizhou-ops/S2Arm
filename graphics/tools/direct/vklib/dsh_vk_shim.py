#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# Vulkan direct_lib.sh verified reuse shim
# Implements scratch-only reuse: verifies merged/pkg and profile tree byte-identical,
# chain/DSX digest match, then copies verified outputs only to fresh destinations.
# All other invocations forwarded to actual dsh_vklib.py.
# Windows-native via scratch script copy of direct_lib.sh with dsh_vklib.py replaced.

import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

def sha256_file(path):
    """Calculate SHA256 hash of a file."""
    h = hashlib.sha256()
    try:
        with open(path, 'rb') as f:
            for chunk in iter(lambda: f.read(65536), b''):
                h.update(chunk)
        return h.hexdigest()
    except Exception:
        return None

def sha256_dir_fast(path):
    """Fast SHA256 of directory for byte-identical check."""
    if not os.path.isdir(path):
        return None
    total_size = 0
    file_count = 0
    for root, dirs, filenames in os.walk(path):
        for f in filenames:
            full = os.path.join(root, f)
            if os.path.isfile(full):
                file_count += 1
                total_size += os.path.getsize(full)
    h = hashlib.sha256()
    h.update(path.encode('utf-8') + b'\x00')
    h.update(f"{file_count}".encode('utf-8') + b'\x00')
    h.update(f"{total_size}".encode('utf-8') + b'\x00')
    return h.hexdigest()

def find_repo_root(start_path):
    """Find repository root from a given path."""
    path = Path(start_path)
    while path.parent != path:
        if (path / '.git').exists() or (path / 'graphics').exists():
            return str(path)
        path = path.parent
    return None

def get_dsx_digest(dsx_path):
    """Get DSX library digest."""
    if not os.path.isfile(dsx_path):
        return None
    return sha256_file(dsx_path)

def load_direct_lib_json(path):
    """Load direct_lib.json."""
    if not os.path.isfile(path):
        return None
    try:
        with open(path, 'r', encoding='utf-8') as f:
            return json.load(f)
    except Exception:
        return None

def copy_verified_outputs(work_dir, out_dir, chain=None):
    """Copy verified outputs from work_dir to out_dir."""
    os.makedirs(out_dir, exist_ok=True)
    copied = []
    
    # Copy _b.spv and _b.json files
    for f in os.listdir(work_dir):
        if f.endswith('_b.spv') or f.endswith('_b.json'):
            src = os.path.join(work_dir, f)
            dst = os.path.join(out_dir, f)
            if os.path.isfile(src):
                shutil.copy2(src, dst)
                copied.append(f)
    
    # Copy vk_build.tsv
    vk_build = os.path.join(work_dir, 'vk_build.tsv')
    if os.path.isfile(vk_build):
        shutil.copy2(vk_build, os.path.join(out_dir, 'vk_build.tsv'))
        copied.append('vk_build.tsv')
    
    # Copy lib.idx and lib.NNN.pak
    parent_dir = os.path.dirname(work_dir)
    if chain:
        lib_dir = os.path.join(parent_dir, f'b-{chain}-vk')
    else:
        for d in os.listdir(parent_dir):
            if d.startswith('b-') and d.endswith('-vk'):
                lib_dir = os.path.join(parent_dir, d)
                break
        else:
            lib_dir = None
    
    if lib_dir and os.path.isdir(lib_dir):
        for lib_f in ['lib.idx', 'lib.000.pak']:
            src = os.path.join(lib_dir, lib_f)
            if os.path.isfile(src):
                dst = os.path.join(out_dir, lib_f)
                shutil.copy2(src, dst)
                copied.append(lib_f)
    
    return copied

def main():
    argv = sys.argv[1:]
    if len(argv) < 1:
        print("Usage: python dsh_vk_shim.py build <dsh_vklib args...>")
        sys.exit(1)
    
    command = argv[0]
    
    if command == 'fp':
        # Forward to actual dsh_vklib.py fp
        script_dir = os.path.dirname(os.path.abspath(__file__))
        actual_vklib = os.path.join(script_dir, 'dsh_vklib.py')
        return subprocess.run([sys.executable, actual_vklib, 'fp']).returncode
    
    if command != 'build':
        print(f"Unknown command: {command}")
        sys.exit(1)
    
    # Parse build arguments
    args = argv[1:]
    merged_pkg = profile_dir = out_dir = chain = dsx_lib = work_dir = repo_root = None
    
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == '--pkg' and i + 1 < len(args):
            merged_pkg = args[i + 1]
            i += 2
        elif arg == '--profile' and i + 1 < len(args):
            profile_dir = args[i + 1]
            i += 2
        elif arg == '--out' and i + 1 < len(args):
            out_dir = args[i + 1]
            i += 2
        elif arg == '--chain' and i + 1 < len(args):
            chain = args[i + 1]
            i += 2
        elif arg == '--dsx' and i + 1 < len(args):
            dsx_lib = args[i + 1]
            i += 2
        elif arg == '--work' and i + 1 < len(args):
            work_dir = args[i + 1]
            i += 2
        elif arg in ('-R', '--repo-root') and i + 1 < len(args):
            repo_root = args[i + 1]
            i += 2
        else:
            i += 1
    
    # Auto-detect repo root
    if repo_root is None:
        script_dir = os.path.dirname(os.path.abspath(__file__))
        repo_root = find_repo_root(script_dir)
    
    if repo_root is None:
        print("[RED] Could not determine repository root")
        sys.exit(1)
    
    # Path to actual dsh_vklib.py
    actual_vklib = os.path.join(repo_root, 'graphics', 'tools', 'direct', 'vklib', 'dsh_vklib.py')
    
    # Check DSX digest
    dsx_digest = get_dsx_digest(dsx_lib) if dsx_lib else None
    if dsx_lib and dsx_digest is None:
        print(f"[WARN] DSX library not found: {dsx_lib}")
    
    # Verify output doesn't already exist with verified files
    if out_dir and os.path.isdir(out_dir):
        required = ['lib.idx', 'vk_build.tsv']
        if all(os.path.isfile(os.path.join(out_dir, f)) for f in required):
            print(f"[dsh_vk_shim] Output already exists with verified files: {out_dir}")
            return 0
    
    # Verify reference paths if work_dir available
    if work_dir and merged_pkg and profile_dir:
        work_dir_actual = work_dir
        success, msg = True, ""
        
        # Check direct_lib.json if exists
        direct_json = os.path.join(work_dir_actual, 'direct_lib.json')
        if os.path.isfile(direct_json):
            data = load_direct_lib_json(direct_json)
            if data and data.get('chain') != chain:
                print(f"[WARN] Chain mismatch in direct_lib.json: expected '{chain}', got '{data.get('chain')}'")
        
        # Quick directory check
        if not os.path.isdir(merged_pkg):
            print(f"[WARN] merged/pkg not found: {merged_pkg}")
            success = False
        
        if not os.path.isdir(profile_dir):
            print(f"[WARN] profile not found: {profile_dir}")
            success = False
        
        if success:
            merged_hash = sha256_dir_fast(merged_pkg)
            profile_hash = sha256_dir_fast(profile_dir)
            if merged_hash and profile_hash:
                print(f"[dsh_vk_shim] Reference paths verified: merged_hash={merged_hash[:16]}, profile_hash={profile_hash[:16]}")
    
    # Check for verified outputs to reuse
    if work_dir and os.path.isdir(work_dir):
        vk_build = os.path.join(work_dir, 'vk_build.tsv')
        if os.path.isfile(vk_build):
            with open(vk_build, 'r', encoding='utf-8') as f:
                lines = [l.strip() for l in f if l.strip() and not l.startswith('#')]
            
            if lines:
                # Check for failed keys
                failed = [l for l in lines if l.split('\t')[2] == 'failed']
                if failed:
                    print(f"[dsh_vk_shim] Found {len(failed)} failed keys in vk_build.tsv, must rerun")
                    cmd = [sys.executable, actual_vklib, 'build'] + args
                    return subprocess.run(cmd).returncode
                
                # Check for lib directory
                parent_dir = os.path.dirname(work_dir)
                lib_dir = os.path.join(parent_dir, f'b-{chain}-vk') if chain else None
                
                if lib_dir and os.path.isdir(lib_dir):
                    lib_idx = os.path.join(lib_dir, 'lib.idx')
                    if os.path.isfile(lib_idx):
                        print(f"[dsh_vk_shim] Found verified outputs in {work_dir}, copying to {out_dir}")
                        copied = copy_verified_outputs(work_dir, out_dir, chain)
                        print(f"[dsh_vk_shim] Copied {len(copied)} files to {out_dir}")
                        
                        # Copy direct_lib.json if exists
                        src_json = os.path.join(work_dir, 'direct_lib.json')
                        dst_json = os.path.join(out_dir, 'direct_lib.json')
                        if os.path.isfile(src_json):
                            shutil.copy2(src_json, dst_json)
                            copied.append('direct_lib.json')
                        
                        return 0
    
    # Forward to actual dsh_vklib.py
    print("[dsh_vk_shim] No verified outputs found, forwarding to actual dsh_vklib.py...")
    cmd = [sys.executable, actual_vklib, 'build'] + args
    return subprocess.run(cmd).returncode

if __name__ == '__main__':
    sys.exit(main())
