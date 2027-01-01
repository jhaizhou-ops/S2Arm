#!/usr/bin/env python3
"""裸池表快照槽沿用（rp_gmem.h gm_carry）的点变异：不沿用、不就地转可写、写过的槽也沿用、沿用不封顶，各在指定断言变红。"""
import pathlib
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[3] / "tools"))
import cc_cache  # noqa: E402

GMEM = "graphics/nvn/replay/rp_gmem.h"
DRAW = "graphics/nvn/replay/rp_draw.c"
CASES = (
    ("每次提交都换槽", "if (gm_carry(prev, epoch, writes)) {", "if (0 && gm_carry(prev, epoch, writes)) {",
     "stale == 0 && (on ? moved == 0 : moved > 0)"),
    ("要写就换槽", "(writes && !gm_arm_carried()) || s->armed", "writes || s->armed",
     "(writable == before) == (on && arm)"),
    ("写过的槽也沿用", "(writes && !gm_arm_carried()) || s->armed ||", "(writes && !gm_arm_carried()) ||",
     "next != writable && next[GM_TEST_HEADER + 128] == 0xa5"),
    ("就地转可写后不写回", "if (!why && writes) why = gm_arm_writeback(prev, sub);", "",
     "g_pmem[128] == 0xa5 && g_pmem[PG + 3] == 64"),
    ("沿用不封顶", "s->carried >= GM_CARRY_MAX", "0",
     "!on || gm_test_dispatch() != first"),
)


def main(compiler):
    if compiler.count(DRAW) != 1:
        raise ValueError("编译参数应恰含一处 rp_draw.c")
    source = pathlib.Path(GMEM).read_text(encoding="utf-8")
    with cc_cache.fixed_src_dir("gm-carry") as directory:
        for i, (name, old, new, want) in enumerate(CASES):
            if source.count(old) != 1:
                raise ValueError(f"{name}：变异锚点应恰有一处：{old}")
            work = pathlib.Path(directory) / str(i)
            work.mkdir()
            draw = work / "rp_draw.c"   # 引号包含先找同目录：换掉的只有 rp_gmem.h
            draw.write_text(pathlib.Path(DRAW).read_text(encoding="utf-8"), encoding="utf-8")
            (work / "rp_gmem.h").write_text(source.replace(old, new), encoding="utf-8")
            exe = work / "t"
            cc_cache.run([*(str(draw) if a == DRAW else a for a in compiler), "-o", str(exe)], check=True, timeout=120)
            r = subprocess.run([str(exe), "--gmem-carry"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
            red = [line for line in r.stdout.splitlines() if line.startswith("【红】")]
            if r.returncode != 1 or not any(line.endswith(want) for line in red):
                print(r.stdout, end="")
                raise RuntimeError(f"{name}：退出码 {r.returncode}，没红在「{want}」")
            print("【负对照开始】" + name)
            print("\n".join(red))
            print("【负对照结束】")
    print(f"PASS: 快照槽沿用 {len(CASES)} 个变异都在指定断言失败")


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] != "--":
        sys.exit("用法：gm_carry_mutation_test.py -- <回放宿主单测编译命令（不含 -o）>")
    main(sys.argv[2:])
