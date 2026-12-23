#!/usr/bin/env python3
# 池表查找换成就地的循环（S2A.Dsh DshCompiler.PoolSearchLoop，graphics/tools/direct/dsh/Dsh.cs，经 dsh_cmp --fn pool_search_loop 调（dshfn.py））：
#   ① 两种写法（t_pool_loop.metal）都认得：整个函数换成内联的，13 步二分成一个不展开的循环，函数外一字不改；再改一次不变
#   ② 反例原样返回：少一步 / 步长不对 / 多一处原子 / 有两个查找 / 本来就没有
#   ③ GPU（t_pool_loop_run）：随机池表（含未常驻的项、空表、满表）上新旧两份返回值逐个相同、通知位图逐字节相同
import os, re, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE); import dshfn
fails = []
def ck(what, cond):
    print(('✓ ' if cond else '✗ ') + what)
    if not cond: fails.append(what)
ALL = open(os.path.join(HERE, 't_pool_loop.metal'), encoding='utf-8').read(); i = ALL.index('static __attribute__((noinline))'); HEAD, (A, B) = ALL[:i], re.split(r'(?m)^(?=static __attribute__)', ALL[i:])[1:]
psl = lambda s: dshfn.fn('pool_search_loop', s); new = {}
for n, f in (('look_ps', A), ('look_cs', B)):
    r = new[n] = psl(HEAD + f + '// tail\n')
    ck(f'① {n} 换成内联循环', 'noinline' not in r and f'static inline __attribute__((always_inline))\nint {n}(' in r and r.count('for (uint step = 4096u;') == 1 and 'unroll(disable)' in r and r.count('atomic_fetch_or_explicit(') == 1)
    ck(f'① {n} 函数外不变', r.startswith(HEAD) and r.endswith('// tail\n'))
    ck(f'① {n} 再改一次不变', psl(r) == r)
one = lambda f, a, b: f.replace(a, b, 1)
for what, s in [('少一步', re.sub(r'\+ 2048;', '+ 2047;', A, count=1)), ('多一处原子', one(A, '    return -1;', '    atomic_fetch_or_explicit((device atomic_uint*)&tab._m0[0], 1u, memory_order_relaxed);\n    return -1;') if '    return -1;' in A else A + 'x'),
                ('有两个查找', A + '\n' + B), ('没有查找', '// 空\n')]:
    ck('② ' + what + '：不改', psl(HEAD + s) == HEAD + s)
with tempfile.TemporaryDirectory(prefix='t_pool_loop_') as td:
    P = lambda n: os.path.join(td, n)
    ker = lambda n: f'kernel void {n}(device Tab& t [[buffer(0)]], constant uint& z [[buffer(1)]], device const int2* q [[buffer(2)]], device int* r [[buffer(3)]], uint i [[thread_position_in_grid]]) {{ int lo = q[i].x, hi = q[i].y; r[i] = {n[2:]}(lo, hi, t, z); }}\n'
    body = lambda s, n: s[len(HEAD):-len('// tail\n')].replace(f'int {n}(', f'int new_{n}(')
    open(P('t.metal'), 'w').write(ALL + ''.join(body(new[n], n) for n in new) + ''.join(ker('k_' + p + n) for n in new for p in ('', 'new_')))
    c = subprocess.run(['clang', '-fobjc-arc', '-framework', 'Metal', '-framework', 'Foundation', os.path.join(HERE, 't_pool_loop_run.m'), '-o', P('run')], capture_output=True, text=True)
    if c.returncode: print('✗ t_pool_loop_run 编不过：' + c.stderr[-300:]); sys.exit(1)
    for n in new:
        g = subprocess.run([P('run'), P('t.metal'), 'k_' + n, 'k_new_' + n], capture_output=True, text=True, timeout=120).stdout.strip(); v = g.split()
        ck(f'③ {n} 新旧返回值与通知位相同，且命中、落空、置位都测到了（不同 位图不同 命中 落空 置位 = {g}）', len(v) == 5 and v[:2] == ['0', '0'] and all(int(x) > 0 for x in v[2:]))
print('✓ t_pool_loop：全过' if not fails else f'✗ t_pool_loop：不通 {len(fails)}'); sys.exit(bool(fails))
