#!/usr/bin/env python3
"""rp_xqueue.inc 重扫沿用尾段（xq_seq_exec / xq_rescan，开关 nvk_xq_suffix）的点变异负对照：每个变异体撤掉一处，t_rp_xqueue 必须红在指定断言。
源码树不动：变异体复制到 build/ 下重编（编译命令与 runtime/tests/mk/nvn_replay.mk 的 native-test-rp_xqueue 同款）。
用法：python3 graphics/nvn/tests/rp_xq_suffix_mutation_test.py"""
import pathlib
import shutil
import subprocess
import sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[3] / 'tools'))
import cc_cache  # noqa: E402

REPO = pathlib.Path(__file__).resolve().parents[3]
REPLAY = 'graphics/nvn/replay/'
INC = REPLAY + 'rp_xqueue.inc'
CORE = [REPLAY + x for x in (
    'rp_exec.c', 'rp_copy_t2b.c', 'rp_clear_tex.c', 'rp_draw_tex.c', 'rp_state.c', 'rp_entry.c', 'rp_res.c', 'rp_buf.c',
    'rp_pass.c', 'rp_present.c', 'rp_draw.c', 'rp_split.c', 'nvn_unimpl.c')]
CORE += ['graphics/nvn/gfx/nvn/nvn_tex.c', 'graphics/nvn/gfx/tex/nvn_deswizzle.c']
TEST = ['graphics/nvn/tests/t_rp_xqueue.c', 'graphics/nvn/tests/nvn_clear_view_unused.c']
FLAGS = ['-DS2A_REPLAY_LINKED=1', '-DS2A_TEST_ALIAS_POOL', '-DS2A_TEST_REPLAY_PERF', '-DS2A_TEST_ANDROID_SPLIT', '-DS2A_TEST_TS_ALLOC', '-DS2A_GPU_LAND_TEST',
         '-DS2A_TEST_TREG_SCRUB', '-DS2A_TEST_SEL_MEMO', '-DS2A_TEST_LRW', '-DS2A_RP_PREFIX_TEST', '-O1', '-g', '-std=c11', '-D_DEFAULT_SOURCE', '-Wall', '-Wextra',
         '-I.', '-Igraphics/nvn/gfx/nvn', '-Igraphics/nvn/gfx/nvn/include', '-Igraphics/nvn/gfx/tex', '-Igraphics/nvn/replay']

WEAK = subprocess.run([sys.executable, str(REPO / 'tools/weak_link_decl.py'), 'flags', 'replay'],
                      check=True, capture_output=True, text=True).stdout.split() if sys.platform == 'darwin' else []

MUTANTS = [
    ('回放执行信号 / 栅栏不累计已执行条数（沿用的尾段带着已执行的）',
     'c->work->seq[c->done].p == p) c->done++;', 'c->work->seq[c->done].p == p) (void)0;', 's[2] == 0'),
    ('执行顺序和预扫对不上也不记 seq_bad（再停靠沿用旧尾段）',
     'else c->seq_bad = 1;', 'else (void)0;', 's1[1] - s0[1] == 0'),
    ('重扫忽略 seq_bad（顺序对不上仍沿用旧尾段）',
     'if (!mode || !o || !o->seq_ok || c->seq_bad) {', 'if (!mode || !o || !o->seq_ok) {', 's1[1] - s0[1] == 0'),
]


def build(work: pathlib.Path, exec_src: pathlib.Path, out: pathlib.Path):
    srcs = [str(exec_src) if p == REPLAY + 'rp_exec.c' else p for p in CORE]
    cmd = ['cc', *FLAGS, '-w', f'-I{work}', '-o', str(out), *TEST, *srcs, *WEAK, '-lm']
    return cc_cache.run(cmd, cwd=REPO, capture_output=True, text=True)


def main() -> int:
    fails = []
    with cc_cache.fixed_src_dir('rp_xq_suffix_mut') as td:
        work = pathlib.Path(td)
        hle = subprocess.run(['awk', '/^NVN\\(nvn(QueueWaitSync|SyncWait|SyncFinalize|QueueFinalize),/{body=1} body{print} /^}|^NVN\\(.*}$/{body=0}',
                              'graphics/nvn/gfx/nvn/hle_nvn.c'], check=True, capture_output=True, text=True, cwd=REPO).stdout
        (work / 'rp_xqueue_hle.inc').write_text(hle, encoding='utf-8')
        # 变异体的 rp_xqueue.inc 放在与复制出的 rp_exec.c 同一目录（引号包含先找包含者所在目录）
        base = work / 'base'
        base.mkdir()
        shutil.copy(REPO / INC, base / 'rp_xqueue.inc')
        shutil.copy(REPO / REPLAY / 'rp_exec.c', base / 'rp_exec.c')
        bin_base = work / 't_base'
        r = build(work, base / 'rp_exec.c', bin_base)
        if r.returncode:
            print('RED 本体编译失败', r.stderr[-800:])
            return 1
        r = subprocess.run([str(bin_base)], capture_output=True, text=True, cwd=REPO)
        if r.returncode or '0 项不通' not in r.stdout:
            print('RED 本体未全绿：', r.stdout.strip()[-200:])
            return 1
        print('本体全绿：', [l for l in r.stdout.splitlines() if '项检查' in l][-1])
        print('【负对照开始】')

        text = (REPO / INC).read_text(encoding='utf-8')
        for i, (why, old, new, expect) in enumerate(MUTANTS):
            if text.count(old) != 1:
                fails.append(f'{why}：变异锚点不唯一或缺失（出现 {text.count(old)} 次）')
                continue
            d = work / f'm{i}'
            d.mkdir()
            (d / 'rp_xqueue.inc').write_text(text.replace(old, new), encoding='utf-8')
            shutil.copy(REPO / REPLAY / 'rp_exec.c', d / 'rp_exec.c')
            bin_mut = work / f't_mut{i}'
            r = build(work, d / 'rp_exec.c', bin_mut)
            if r.returncode:
                fails.append(f'{why}：变异体编译失败（编译失败不算有效的红）')
                continue
            r = subprocess.run([str(bin_mut)], capture_output=True, text=True, cwd=REPO, timeout=60)
            if r.returncode == 0 or expect not in r.stdout:
                fails.append(f'{why}：期望红在 {expect}，实得退出 {r.returncode} / 输出 {r.stdout.strip()[-160:]}')
            else:
                print(f'变异{i} 红在 {expect}（{why}）')
    if fails:
        for f in fails:
            print('RED', f)
        return 1
    print('【负对照结束】')
    print(f'rp_xq_suffix_mutation：{len(MUTANTS)} 个变异体全部红在指定断言')
    return 0


if __name__ == '__main__':
    sys.exit(main())
