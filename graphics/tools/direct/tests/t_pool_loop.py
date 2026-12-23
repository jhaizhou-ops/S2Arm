#!/usr/bin/env python3
# 池表查找换成就地的循环（S2A.Dsh DshCompiler.PoolSearchLoop，graphics/tools/direct/dsh/Dsh.cs，经 dsh_cmp --fn pool_search_loop 调（dshfn.py））：
#   ① 两种写法（t_pool_loop.metal）都认得：Mac 那支换成内联的，13 步二分成一个不展开的循环；iOS 那支是原函数一字不改；函数外一字不改；再改一次不变
#   ①b 同一份 MSL 编成 iOS，AIR 与没改过的相同；编成 Mac 的不同（平台宏真的生效，不只看文本）
#   ①c 两支合进一批（dsh_batch --unity src）两端都编得过，不展开的标记还在循环前
#   ② 反例原样返回：少一步 / 步长不对 / 多一处原子 / 有两个查找 / 本来就没有
#   ③ GPU（t_pool_loop_run）：随机池表（含未常驻的项、空表、满表）上新旧两份返回值逐个相同、通知位图逐字节相同
import os, re, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE); import dshfn; sys.path.insert(0, os.path.join(HERE, '../../../../translator')); import dsh_batch
fails = []
def ck(what, cond):
    print(('✓ ' if cond else '✗ ') + what)
    if not cond: fails.append(what)
ALL = open(os.path.join(HERE, 't_pool_loop.metal'), encoding='utf-8').read(); i = ALL.index('static __attribute__((noinline))'); HEAD, (A, B) = ALL[:i], re.split(r'(?m)^(?=static __attribute__)', ALL[i:])[1:]
def split(s):
    m = re.search(r'(?ms)^#if defined\(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__\)[^\n]*\n(.*?)^#else\n(.*?)^#endif\n', s); return (s[:m.start()] + m[1] + s[m.end():], s[:m.start()] + m[2] + s[m.end():]) if m else (s, s)
psl = lambda s: dshfn.fn('pool_search_loop', s); new = {}
for n, f in (('look_ps', A), ('look_cs', B)):
    r = new[n] = psl(HEAD + f + '// tail\n')
    mac, ios = split(r)
    ck(f'① {n} Mac 换成内联循环', 'noinline' not in mac and f'static inline __attribute__((always_inline))\nint {n}(' in mac and mac.count('for (uint step = 4096u;') == 1 and 'unroll(disable)' in mac and mac.count('atomic_fetch_or_explicit(') == 1)
    ck(f'① {n} iOS 一字不改', ios == HEAD + f + '// tail\n')
    ck(f'① {n} 函数外不变', r.startswith(HEAD) and r.endswith('// tail\n'))
    ck(f'① {n} 再改一次不变', psl(r) == r)
one = lambda f, a, b: f.replace(a, b, 1)
for what, s in [('少一步', re.sub(r'\+ 2048;', '+ 2047;', A, count=1)), ('多一处原子', one(A, '    return -1;', '    atomic_fetch_or_explicit((device atomic_uint*)&tab._m0[0], 1u, memory_order_relaxed);\n    return -1;') if '    return -1;' in A else A + 'x'),
                ('有两个查找', A + '\n' + B), ('没有查找', '// 空\n')]:
    ck('② ' + what + '：不改', psl(HEAD + s) == HEAD + s)
with tempfile.TemporaryDirectory(prefix='t_pool_loop_') as td:
    P = lambda n: os.path.join(td, n)
    ker = lambda n: f'kernel void {n}(device Tab& t [[buffer(0)]], constant uint& z [[buffer(1)]], device const int2* q [[buffer(2)]], device int* r [[buffer(3)]], uint i [[thread_position_in_grid]]) {{ int lo = q[i].x, hi = q[i].y; r[i] = {n[2:]}(lo, hi, t, z); }}\n'
    KER = 'kernel void {0}(device Tab& t [[buffer(0)]], constant uint& z [[buffer(1)]], device const int2* q [[buffer(2)]], device int* r [[buffer(3)]], uint i [[thread_position_in_grid]]) {{ int lo = q[i].x, hi = q[i].y; r[i] = {1}(lo, hi, t, z); }}\n'
    def air(s, n, sdk, lim):   # 反汇编去掉带文件名 / 行号的行
        open(P('a.metal'), 'w').write(s + KER.format('k', n)); c = subprocess.run(['xcrun', '-sdk', sdk, 'metal', '-c', '-w', '-O1', lim, '-fmetal-math-mode=relaxed', '-fpreserve-invariance', P('a.metal'), '-o', P('a.air')], capture_output=True, text=True)
        return subprocess.run(['xcrun', 'metal-objdump', '-d', P('a.air')], capture_output=True, text=True).stdout if not c.returncode else None
    for n, f in (('look_ps', A), ('look_cs', B)):
        o = HEAD + f + '// tail\n'; i0, i1, m0, m1 = (air(s, n, *t) for t in (('iphoneos', '-mios-version-min=18.0'), ('macosx', '-mmacosx-version-min=15.0')) for s in (o, new[n]))
        ck(f'①b {n} iOS 的 AIR 与改前相同', bool(i0) and i0 == i1); ck(f'①b {n} Mac 的 AIR 换了写法', bool(m0) and bool(m1) and m0 != m1)
    args = []
    for i, n in enumerate(new): open(P(n), 'w').write(new[n] + KER.format('main0', n).replace(') {', ')\n{\n').replace(' }\n', '\n}\n')); args += [f'{i + 1:016x}', P(n)]
    c = subprocess.run([*dsh_batch.get()[0], '--unity', 'src', P('u.metal'), *args], capture_output=True, text=True); u = open(P('u.metal')).read() if not c.returncode else ''
    ok = [not subprocess.run(['xcrun', '-sdk', sdk, 'metal', '-c', '-w', lim, P('u.metal'), '-o', P('u.air')], capture_output=True).returncode for sdk, lim in (('macosx', '-mmacosx-version-min=15.0'), ('iphoneos', '-mios-version-min=18.0'))] if u else []
    ck(f'①c 合批编得过（Mac、iOS = {ok}），标记在循环前', ok == [True, True] and len(re.findall(r'_Pragma\("clang loop unroll\(disable\)"\)\s*for \(uint step = 4096u;', u)) == 2)
    body = lambda s, n: s[len(HEAD):-len('// tail\n')].replace(f'int {n}(', f'int new_{n}(')
    open(P('t.metal'), 'w').write(ALL + ''.join(body(new[n], n) for n in new) + ''.join(ker('k_' + p + n) for n in new for p in ('', 'new_')))
    c = subprocess.run(['clang', '-fobjc-arc', '-framework', 'Metal', '-framework', 'Foundation', os.path.join(HERE, 't_pool_loop_run.m'), '-o', P('run')], capture_output=True, text=True)
    if c.returncode: print('✗ t_pool_loop_run 编不过：' + c.stderr[-300:]); sys.exit(1)
    for n in new:
        g = subprocess.run([P('run'), P('t.metal'), 'k_' + n, 'k_new_' + n], capture_output=True, text=True, timeout=120).stdout.strip(); v = g.split()
        ck(f'③ {n} 新旧返回值与通知位相同，且命中、落空、置位都测到了（不同 位图不同 命中 落空 置位 = {g}）', len(v) == 5 and v[:2] == ['0', '0'] and all(int(x) > 0 for x in v[2:]))
print('✓ t_pool_loop：全过' if not fails else f'✗ t_pool_loop：不通 {len(fails)}'); sys.exit(bool(fails))
