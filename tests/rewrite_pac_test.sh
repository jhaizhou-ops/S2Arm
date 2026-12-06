#!/bin/bash
# 门禁覆盖：runtime/rewriter/rewriter.c runtime/rewriter/rewriter.h runtime/rewriter/main.c
# 改写器「指针认证降级」单测（rewriter.c pac_strip；合成 NSO，约 1 秒）：bash tests/rewrite_pac_test.sh
# 合成 main 代码段 8 组，各组首条在下表偏移；期望全按 ARMv8 编码手算，不跑被测实现：
#   甲 0x100 retab（0xD65F0FFF，带指针认证的返回）→ ret（0xD65F03C0）
#   乙 0x140 retaa（0xD65F0BFF）→ ret
#   丙 0x180 xpaci x26（0xDAC143FA）→ nop（0xD503201F）
#   丁 0x1c0 xpacd x8（0xDAC147E8）→ nop
#   戊 0x200 pacibsp（0xD503237F，提示指令空间）→ 不动（老 CPU 当空操作）
#   己 0x240 autibsp（0xD50323FF）→ 不动
#   庚 0x280 xpacb x1（0xDAC145E1，Capstone 5.0.7 解不出、本期不做）→ 不动
#   辛 0x2c0 pacga x1,x2,x3（0x9AC13043）→ 不动（走已有的软件模拟站点）
#   负对照一：S2A_REWRITE_PAC=0 → 八组全不改
#   负对照二：S2A_TARGET=apple（Apple 平台 CPU 自带指针认证）→ 八组全不改
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PY=${S2A_PY:-$HOME/.s2arm/venv/bin/python3}
REW=${REW:-$(python3 "$H/pack/rewriter.py" c-path 2>/dev/null | tail -1)}; [ -x "$REW" ] || { echo "🔴 取不到 C 改写器（python3 pack/rewriter.py c-path）"; exit 1; }
"$PY" - "$T" "$REW" <<'PYEOF'
import os, struct, subprocess, sys
T, REW = sys.argv[1:]
bad = 0
def ck(name, ok):
    global bad; print(('通 ' if ok else '不通 ') + name); bad |= not ok
RET, NOP = 0xD65F03C0, 0xD503201F
RETAB, RETAA = 0xD65F0FFF, 0xD65F0BFF
def xpaci(rd): return 0xDAC143E0 | rd
def xpacd(rd): return 0xDAC147E0 | rd
XPACB_1 = 0xDAC145E1
PACIBSP, AUTIBSP = 0xD503237F, 0xD50323FF
PACGA = 0x9AC03000 | (1 << 16) | (2 << 5) | 3
groups = {0x100: RETAB, 0x140: RETAA, 0x180: xpaci(26), 0x1c0: xpacd(8),
          0x200: PACIBSP, 0x240: AUTIBSP, 0x280: XPACB_1, 0x2c0: PACGA}
text = bytearray(0x1000); struct.pack_into('<II', text, 0, 0x14000040, 0x1000)
for o, w in groups.items():
    struct.pack_into('<II', text, o, w, RET)          # 每组：一条 PAC 指令 + ret
ro = bytearray(0x1000); EH, EF = 0x100, 0x200; NCODE = (0x300 - 0x100) // 4
struct.pack_into('<4sIIIii', ro, 0, b'MOD0', 0, 0, 0, EH, EH + 0x20)
struct.pack_into('<BBBBiIii', ro, EH, 1, 0x1B, 0x03, 0x3B, (0x1000 + EF) - (0x1000 + EH + 4), 1, 0x100 - (0x1000 + EH), (0x1000 + EF + 0x18) - (0x1000 + EH))
cie = struct.pack('<II', 0x14, 0) + bytes([1]) + b'zR\0' + bytes([4, 0x78, 30, 1, 0x1B]) + bytes(7)
ro[EF:EF + 0x18] = cie; f = 0x1000 + EF + 0x18
struct.pack_into('<IIii', ro, EF + 0x18, 0x10, (f + 4) - (0x1000 + EF), 0x100 - (f + 8), 4 * NCODE)
h = bytearray(0x100); h[:4] = b'NSO0'; fo = 0x100; h[0x40:0x50] = bytes(range(0x11, 0x21))
for k, (mo, seg) in enumerate(((0, text), (0x1000, ro), (0x2000, bytes(0x1000)))):
    struct.pack_into('<III', h, 0x10 + 0x10 * k, fo + 0x1000 * k, mo, len(seg)); struct.pack_into('<I', h, 0x60 + 4 * k, len(seg))
open(T + '/main', 'wb').write(bytes(h) + bytes(text) + bytes(ro) + bytes(0x1000))
open(T + '/sites.tsv', 'w').write('模块\t偏移\t种类\t证据\n')
def run(name, env):
    out = f'{T}/{name}'; os.makedirs(out)
    r = subprocess.run([REW, T + '/main', out, 'main', T + '/sites.tsv'], env=dict(os.environ, **env), capture_output=True, text=True)
    img = open(out + '/main.patched.bin', 'rb').read() if os.path.exists(out + '/main.patched.bin') else b''
    sites = open(out + '/main.sites.tsv', encoding='utf-8', errors='replace').read() if os.path.exists(out + '/main.sites.tsv') else ''
    return r.returncode, (lambda o: struct.unpack_from('<I', img, o)[0] if len(img) >= o + 4 else None), r.stdout + r.stderr, sites
env = {k: v for k, v in os.environ.items() if not k.startswith('S2A_')}
os.environ.clear(); os.environ.update(env)
want = {0x100: RET, 0x140: RET, 0x180: NOP, 0x1c0: NOP, 0x200: PACIBSP, 0x240: AUTIBSP, 0x280: XPACB_1, 0x2c0: PACGA}
name = {0x100: '甲 retab → ret', 0x140: '乙 retaa → ret', 0x180: '丙 xpaci → nop', 0x1c0: '丁 xpacd → nop',
        0x200: '戊 pacibsp（提示指令空间）→ 不动', 0x240: '己 autibsp（提示指令空间）→ 不动',
        0x280: '庚 xpacb（本期不做）→ 不动', 0x2c0: '辛 pacga（已有软件模拟）→ 不动'}
rc, w, log, sites = run('on', {'S2A_TARGET': 'android', 'S2A_REWRITE_PAC': '1'})
ck(f'开（安卓目标）：改写退出 0（rc={rc}）', rc == 0)
for g, exp in want.items():
    got = w(g)
    if g == 0x2c0:   # pacga 走软件模拟站点：原位改成跳岛分支，不是原值
        ck(f'开：{name[g]}（{g:#x}：原位不是原值 {got and format(got, "08x")}）', got != PACGA)
        continue
    ck(f'开：{name[g]}（{g:#x}：期望 {exp:08x} → 真结果 {got and format(got, "08x")}）', got == exp)
ck('开：pacga 走了已有的软件模拟站点（sites.tsv 有 pacga）', 'pacga' in sites)
ck('开：日志写明共 4 处', '指针认证降级：共 4 处' in log)
ck('开：统计键 pac_strip 出现在日志里', 'pac_strip' in log)
rc, w, log, sites = run('off', {'S2A_TARGET': 'android'})
same = all(w(g) == groups[g] for g in groups if g != 0x2c0)   # pacga 那组本来就走软件模拟站点，与本开关无关
ck(f'关（S2A_REWRITE_PAC 不设）：七组都不改（rc={rc}）', rc == 0 and same and '指针认证降级：共' not in log)
rc, w, log, sites = run('apple', {'S2A_TARGET': 'apple', 'S2A_REWRITE_PAC': '1'})
same = all(w(g) == groups[g] for g in groups if g != 0x2c0)
ck(f'负对照（S2A_TARGET=apple）：七组都不改（rc={rc}）', rc == 0 and same and '指针认证降级：共' not in log)
print(f"{'🟢' if not bad else '🔴'} 改写器指针认证降级：{'全通' if not bad else '有不通'}")
sys.exit(1 if bad else 0)
PYEOF
