#!/usr/bin/env python3
# 池表提示位不改变片元测试的时机（S2A.Dsh DshCompiler.EarlyHint，graphics/tools/direct/dsh/Dsh.cs，经 dsh_cmp --fn early_hint 调（dshfn.py））。期望按契约手写：
#   ① 只有提示位这一种写的片元：main0 带 early_fragment_tests，另有不带的 main0_late，函数体相同；再改一次不变
#   ② 反例逐个原样返回：没有池表 / 有会写的绑定 / 着色器自己丢弃 / 别的原子 / 写深度 / 写模板 / 写采样掩码 / 写图像 / 本来就早测
#   ③ 合编（Unity.Src）：main0_late 与 main0 共用一份函数体，两个入口都有名字前缀
#   ④ GPU（t_early_hint_run）：被挡住的像素，main0 不跑（提示位不置）、main0_late 跑；alpha 测试丢掉的像素，main0_late 不写深度（main0 会写——宿主因此不能用它）
import re, os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); R = os.path.abspath(os.path.join(HERE, '../../../..')); sys.path.insert(0, HERE); import dshfn
sys.path.insert(0, os.path.join(R, 'translator')); import dsh_batch
OR = 'atomic_fetch_or_explicit((device atomic_uint*)(reinterpret_cast<device uint*>(as_type<ulong>(cb.a))), 1u, memory_order_relaxed)'
RAW = ('#include <metal_stdlib>\nusing namespace metal;\n\nstruct CB\n{\n    uint2 a;\n    float4 c;\n};\n\nstruct main0_out\n{\n    float4 m_0 [[color(0)]];\n};\n\n'
       'fragment main0_out main0(constant CB& cb [[buffer(0)]])\n{\n    main0_out out = {};\n    uint _1 = ' + OR + ';\n    out.m_0 = cb.c;\n    return out;\n}\n\n')
fails = []
def ck(what, cond):
    print(('✓ ' if cond else '✗ ') + what)
    if not cond: fails.append(what)
SRC = dshfn.fn('fs_alpha_ms', RAW); eh = lambda s, b='gmem_map,sbuf': dshfn.fn('early_hint', s, b)
a = eh(SRC); body = lambda s, n: s.split(f'fragment main0_out {n}(', 1)[1].split('\n}\n', 1)[0]
ck('① main0 早测、main0_late 不带', a.count('early_fragment_tests') == 1 and '\n[[early_fragment_tests]] fragment main0_out main0(' in a and '\nfragment main0_out main0_late(' in a)
ck('① 两个入口参数与函数体相同、就是原来那份', body(a, 'main0') == body(a, 'main0_late') == body(SRC, 'main0'))
ck('① 再改一次不变', eh(a) == a)
B = '    out.m_0 = cb.c;\n'; O = '    float4 m_0 [[color(0)]];\n'
for what, s, b in [('没有池表', SRC, 'sbuf'), ('池表会写（游戏自己写原始内存）', SRC, 'gmem_map!'), ('存储缓冲会写', SRC, 'gmem_map,sbuf!'),
                   ('自己丢弃', SRC.replace(B, B + '    if (cb.c.x > 2.0) discard_fragment();\n'), None),
                   ('别的原子', SRC.replace(B, B + '    atomic_fetch_add_explicit((device atomic_uint*)(reinterpret_cast<device uint*>(as_type<ulong>(cb.a))), 1u, memory_order_relaxed);\n'), None),
                   ('写深度', SRC.replace(O, O + '    float d [[depth(any)]];\n'), None), ('写模板', SRC.replace(O, O + '    uint s [[stencil]];\n'), None),
                   ('写采样掩码', SRC.replace(O, O + '    uint k [[sample_mask]];\n'), None),
                   ('写图像', SRC.replace('main0(constant', 'main0(texture2d<float, access::write> t [[texture(0)]], constant'), None),
                   ('本来就早测', SRC.replace('fragment main0_out', '[[early_fragment_tests]] fragment main0_out'), None)]:
    assert s != SRC or b; ck('② ' + what + '：不改', eh(s, b or 'gmem_map,sbuf') == s)
with tempfile.TemporaryDirectory(prefix='t_early_hint_') as td:
    P = lambda n: os.path.join(td, n); open(P('a.metal'), 'w').write(a)
    r = subprocess.run([*dsh_batch.get()[0], '--unity', 'src', P('u.metal'), 'aaaaaaaaaaaaaaaa', P('a.metal')], capture_output=True, text=True)
    if r.returncode: print('✗ dsh_batch --unity src 报错：' + (r.stdout + r.stderr).strip()[-300:]); sys.exit(1)
    u = open(P('u.metal')).read()
    ck('③ 函数体只剩一份、两个入口都在', u.count('atomic_fetch_or_explicit(') == 1 and 'saaaaaaaaaaaaaaaa_main0"' in u and 'saaaaaaaaaaaaaaaa_main0_late"' in u and u.count('early_fragment_tests') == 1)
    AREF = re.search(r'\bAREF_SLOT = (\d+)', open(os.path.join(HERE, '../dsh/Dsh.cs'), encoding='utf-8').read())[1]   # alpha 参考值的槽
    c = subprocess.run(['clang', '-fobjc-arc', '-framework', 'Metal', '-framework', 'Foundation', os.path.join(HERE, 't_early_hint_run.m'), '-o', P('run')], capture_output=True, text=True)
    if c.returncode: print('✗ t_early_hint_run 编不过：' + c.stderr[-300:]); sys.exit(1)
    for n, pre in (('a.metal', ''), ('u.metal', 'saaaaaaaaaaaaaaaa_')):
        g = subprocess.run([P('run'), P(n), pre, AREF], capture_output=True, text=True, timeout=60).stdout.split()
        ck(f'④ {n} 被挡住的像素：main0 不跑、main0_late 跑（{g[:2]}）', g[:2] == ['0', '1'])
        ck(f'④ {n} alpha 丢掉的像素：main0_late 深度不变、main0 写了深度（{g[2:]}）', g[2:] == ['1.00', '0.25'])
print('✓ t_early_hint：全过' if not fails else f'✗ t_early_hint：不通 {len(fails)}'); sys.exit(bool(fails))
