# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Shared Git executable resolution for Windows ARM64 portable-git fallback and PATH candidates.

This module provides a single entry point that both roots.py and package.py can use
to find a Git executable that is actually launchable by the current Python process.

Key design decisions:
- No circular imports: this module does not import pack.git (it IS the shared module)
- Cache git executable resolution by environment to avoid re-probing on every call
- Repairs git skeleton (refs/ dirs) when needed
"""

import subprocess
from pathlib import Path
import shutil
import os


# Cache for resolved git executable to avoid re-probing on every call
# Keyed by environment-relevant inputs (PATH, S2A_GIT, HOME, LOCALAPPDATA)
_GIT_EXECUTABLE_CACHE = {}


def _env_key(env):
    """Generate a cache key from environment variables that affect git discovery."""
    if env is None:
        env = os.environ
    return (
        env.get('S2A_GIT'),
        env.get('PATH', os.defpath),
        env.get('HOME'),
        env.get('LOCALAPPDATA'),
    )


def git_executable(env=None):
    """Find a Git executable that is actually launchable by this Python process.
    
    This resolver addresses WinError 5 (PermissionError) on Windows ARM64 when
    subprocess.run(['git', ...]) fails even though git is on PATH. The issue is
    that shutil.which('git') may find a git.exe that fails to launch due to
    Windows security policies or path resolution issues.
    
    The fallback chain is:
      1. S2A_GIT environment variable (if set)
      2. Hermes portable-git (LOCALAPPDATA variant, then HOME variant)
      3. PATH candidates via shutil.which (git.exe, git)
      
    Returns the absolute path to a working git executable.
    Raises ValueError if no working Git is found.
    """
    if env is None:
        env = os.environ
    
    key = _env_key(env)
    cached = _GIT_EXECUTABLE_CACHE.get(key)
    if cached is not None:
        return cached
    
    candidates = []
    
    # 1. Explicit S2A_GIT override
    if env.get('S2A_GIT'):
        candidates.append(env['S2A_GIT'])
    
    # 2. Hermes portable-git fallback (Windows ARM64 specific)
    local = env.get('LOCALAPPDATA')
    home = Path(env.get('HOME') or Path.home())
    
    if local:
        portable_git = Path(local) / 'hermes/cache/scratch/portable-git-arm64/cmd/git.exe'
        candidates.append(str(portable_git))
    
    # HOME variant (fallback if LOCALAPPDATA not set or doesn't exist)
    portable_git_home = home / 'AppData/Local/hermes/cache/scratch/portable-git-arm64/cmd/git.exe'
    candidates.append(str(portable_git_home))
    
    # 3. PATH-based candidates
    for name in ('git.exe', 'git'):
        which = shutil.which(name, path=env.get('PATH', os.defpath))
        if which:
            candidates.append(which)
    
    seen = set()
    for candidate in candidates:
        if not candidate or candidate in seen:
            continue
        seen.add(candidate)
        
        try:
            subprocess.run(
                [candidate, '--version'],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
                check=True
            )
            # Cache successful result
            _GIT_EXECUTABLE_CACHE[key] = candidate
            return candidate
        except (OSError, subprocess.SubprocessError):
            continue
    
    raise ValueError('找不到当前进程可执行的 Git，无法执行 Git 操作。')


def _repair_git_skeleton(git_dir):
    """Git 认一个目录是仓库要 HEAD、objects/、refs/ 都在。发出去的引擎快照里 refs/ 下只有空目录（引用都在 packed-refs），
    安装 / 拷贝时空目录可能丢（11-11 维护者 Windows 覆盖安装后 Engine\\.git 只剩 info / logs / objects）→ Git 不认这个仓库。
    HEAD 与 objects/ 都在、只缺这几个空目录时补上（不改任何内容）；→ 补了哪些
    """
    git_dir = Path(git_dir)
    if not (git_dir / 'HEAD').is_file() or not (git_dir / 'objects').is_dir():
        return []
    made = []
    for d in ('refs', 'refs/heads', 'refs/tags'):
        if not (git_dir / d).is_dir():
            (git_dir / d).mkdir(parents=True, exist_ok=True)
            made.append(d)
    return made


def git(*args, repo=None, check=True, env=None):
    """Run a Git command with the resolved Git executable.
    
    Args:
        *args: Git command arguments (e.g., 'rev-parse', 'HEAD')
        repo: Repository path (defaults to S2Arm repo root)
        check: Whether to raise on non-zero exit
        env: Environment dict (defaults to os.environ)
    
    Returns:
        Command output string if check=True, otherwise boolean success
    """
    if env is None:
        env = os.environ
    
    git_exe = git_executable(env)
    
    if repo is None:
        repo = Path(__file__).resolve().parents[2]
    
    repo = Path(repo)
    
    # Pin to exact repo: use --git-dir/--work-tree for repos with .git dir,
    # --git-dir/--work-tree avoids认到玩家自己的仓库
    pin = []
    if (repo / '.git').is_dir():
        _repair_git_skeleton(repo / '.git')
        pin = ['--git-dir', str((repo / '.git').resolve()), '--work-tree', str(repo.resolve())]
    
    cmd_env = dict(env, GIT_CEILING_DIRECTORIES=str(repo.resolve().parent))
    result = subprocess.run(
        [git_exe, '-C', str(repo), *pin, *args],
        capture_output=True,
        check=check,
        env=cmd_env
    )
    
    if check:
        return result.stdout.decode('utf-8').strip()
    return result.returncode == 0
