#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""网格交换缓冲切片方向（rp_mesh.inc mx_alloc、开关 nvk_mesh_slice_down）的点变异：
每个变异体改一处，t_nvn_replay --mesh-slice 必须红在点名的断言上。
rp_mesh.inc 被 rp_draw.c 按引号收进来：变异时把 rp_draw.c 与变异过的 .inc 一起拷进副本目录，副本里的 rp_draw.c 先找到同目录的 .inc。"""
import pathlib
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[3] / "tools"))
import cc_cache  # noqa: E402
from mutate import need  # noqa: E402

DRAW = "graphics/nvn/replay/rp_draw.c"
INC = "graphics/nvn/replay/rp_mesh.inc"
FLAG = 'g_mxr.down = nvn_plat_flag("nvk_mesh_slice_down", 1) != 0;'
ALL = {"slice_matches_model", "slice_aligned", "slice_inside_chunk", "slice_decreasing", "slice_ascending", "slice_starts_high",
       "slice_starts_low", "flush_fill_same_chunk", "flush_fill_offsets", "new_chunk_offset", "default_is_down", "swaps >= 2"}

# (名字, 锚点, 替换, 必须红的断言)。允许红的是 ALL 里的任何一条，别的红一律算错
CASES = (
    ("开关不读：一律上切", FLAG, "g_mxr.down = 0;", {"slice_decreasing", "default_is_down", "flush_fill_offsets", "slice_starts_high"}),
    ("开关不读：一律下切（=0 也下切）", FLAG, "g_mxr.down = 1;", {"slice_ascending", "flush_fill_offsets", "slice_starts_low"}),
    ("缺省改成 0", 'nvn_plat_flag("nvk_mesh_slice_down", 1)', 'nvn_plat_flag("nvk_mesh_slice_down", 0)', {"default_is_down"}),
    ("下切放不下判成刚好也放不下（< 改 <=）", "g_mxr.size - g_mxr.used < bytes", "g_mxr.size - g_mxr.used <= bytes",
     {"flush_fill_same_chunk", "slice_matches_model"}),
    ("下切不按对齐取整", "(g_mxr.size - g_mxr.used - bytes) / al * al", "(g_mxr.size - g_mxr.used - bytes)", {"slice_aligned"}),
    ("下切总从块尾起（不减已用）", "(g_mxr.size - g_mxr.used - bytes) / al * al", "(g_mxr.size - bytes) / al * al", {"slice_decreasing"}),
    ("下切记账按上切算（已用 = 偏移 + 长度）", "g_mxr.down ? g_mxr.size - off : off + bytes", "off + bytes", {"slice_decreasing"}),
    ("上切不按对齐取整", "(g_mxr.used + al - 1) / al * al;\n    g_mx.xo.buf", "g_mxr.used;\n    g_mx.xo.buf", {"slice_aligned"}),
    ("换块不清已用", "g_mxr.used = 0; g_mxr.size = size;", "g_mxr.size = size;", {"slice_matches_model"}),
)


def main(compiler):
    if compiler.count(DRAW) != 1:
        raise ValueError(f"编译参数应恰含一处 {DRAW}")
    draw = pathlib.Path(DRAW).read_text(encoding="utf-8")
    inc = pathlib.Path(INC).read_text(encoding="utf-8")
    with cc_cache.fixed_src_dir("mesh-slice") as directory:
        work = pathlib.Path(directory)
        (work / "rp_draw.c").write_text(draw, encoding="utf-8")
        exe = work / "mesh_slice"
        for name, old, new, required in CASES:
            need(inc, old, name)
            (work / "rp_mesh.inc").write_text(inc.replace(old, new), encoding="utf-8")
            command = [str(work / "rp_draw.c") if arg == DRAW else arg for arg in compiler]
            cc_cache.run([*command, "-o", str(exe)], check=True, timeout=180)
            result = subprocess.run([str(exe), "--mesh-slice"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
            reds = [line for line in result.stdout.splitlines() if line.startswith("【红】")]
            hit = {m for m in ALL if any(m in line for line in reds)}
            stray = [line for line in reds if not any(m in line for m in ALL)]
            if result.returncode != 1 or not required <= hit or stray:
                print(result.stdout, end="")
                raise RuntimeError(f"{name}：退出码或红的断言与预期不符（要红 {sorted(required)}，红了 {sorted(hit)}，别处红 {len(stray)} 条）")
            print(f"【负对照开始】{name}")
            print("\n".join(sorted(set(reds))))
            print("【负对照结束】")
    print(f"PASS: 网格交换缓冲切片方向 {len(CASES)} 个变异全部红在点名的断言上")


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] != "--":
        sys.exit("用法：mesh_slice_mutation_test.py -- <回放宿主单测编译命令（不含 -o）>")
    main(sys.argv[2:])
