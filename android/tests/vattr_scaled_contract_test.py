# Regression: UI2F/I2F vertex attributes on hosts without scaled vertex formats (Adreno 640/740).
# Contract: compile facts report Uscaled/Sscaled, the translator (supportsScaledVertexFormats=false)
# declares integer inputs and converts, every vertex-input builder binds the same-width UINT/SINT
# format via nvn_vk_vattr_format, and the flag comes from the same rule as caps.formats.scaledVertex.
import re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
N = ROOT / 'android/native'

def read(p):
    return (N / p).read_text(encoding='utf8')

def main():
    nvn_h = (ROOT / 'graphics/nvn/gfx/nvn/include/nvn.h').read_text(encoding='utf8')
    enum = {m.group(1): int(m.group(2), 16) for m in re.finditer(r'NVN_FORMAT_(\w+_U?I2F)\s*=\s*0x([0-9A-Fa-f]+)', nvn_h)}
    fmt_c = read('nvn/nvn_vk_format.c')
    body = fmt_c[fmt_c.index('int nvn_vattr_scaled_kind('):]
    body = body[:body.index('\n}\n')]
    ui = set(re.findall(r'NVN_FORMAT_(\w+_UI2F)', body.split('return 1;')[0]))
    si = set(re.findall(r'NVN_FORMAT_(\w+_I2F)', body.split('return 1;')[1]))
    want_ui = {k for k in enum if k.endswith('_UI2F')}
    want_si = {k for k in enum if k.endswith('_I2F') and not k.endswith('_UI2F')}
    assert ui == want_ui, ('UI2F set', ui ^ want_ui)
    assert si == want_si, ('I2F set', si ^ want_si)
    assert len(ui) == 13 and len(si) == 13

    # substitute table == the 18 scaled/integer pairs of device_caps.c
    caps = read('direct/device_caps.c')
    pairs = set(re.findall(r'\{\s*VK_FORMAT_(\w+SCALED\w*),\s*VK_FORMAT_(\w+)\s*\}', caps))
    sub = fmt_c[fmt_c.index('VkFormat nvn_vk_vattr_int_substitute('):]
    sub = sub[:sub.index('\n}\n')]
    got = set(re.findall(r'case VK_FORMAT_(\w+): return VK_FORMAT_(\w+);', sub))
    assert len(pairs) == 18 and got == pairs, ('substitute table', got ^ pairs)

    # the caps generator publishes the same value it writes into the JSON
    assert 'const int svo = scaled_vertex_ok(d);' in caps and 'nvn_vk_set_scaled_vertex_ok(svo)' in caps and 'js_bool(svo)' in caps

    # compile facts: scaled kind first
    facts = read('nvn/nvn_vk_compile_facts.c')
    fn = facts[facts.index('static const char *nvk_attribute_type(uint32_t fmt) {'):]
    assert re.search(r'switch \(nvn_vattr_scaled_kind\(fmt\)\) \{\s*case 1: return "Uscaled";\s*case 2: return "Sscaled";', fn)

    # every vertex-input builder goes through nvn_vk_vattr_format
    fd = read('nvn/nvn_vk_first_draw.c')
    be = read('nvn/backend_vulkan.c')
    assert fd.count('nvn_vk_vattr_format(') == 2, 'first_draw builders'
    assert 'nvn_vk_vattr_format(nvn_vattr_fmt_canon(d->attr[i].fmt))' in be
    for src, name in ((fd, 'first_draw'), (be, 'backend')):
        for m in re.finditer(r'VkVertexInputAttributeDescription \w+\[16\];', src):
            seg = src[m.end():m.end() + 2500]
            assert 'nvn_vk_vattr_format(' in seg, name + ' builder without nvn_vk_vattr_format'
    # 32-bit refusal only when scaled formats are available
    assert 'nvn_vattr_must_cpu_decode(d->attr[i].fmt) && nvn_vk_scaled_vertex_ok()' in be

    # offline library is not used for scaled attributes on such hosts
    sh = read('gfx_plat/nvk_shader.c')
    assert 'return libpack_attrs_ok(g) && (!g->depth_mode' in sh

    # translator side: scaled -> integer aggregate and int->float conversion exist
    at = (ROOT / 'compat/tree/src/Ryujinx.Graphics.Shader/AttributeType.cs').read_text(encoding='utf8')
    assert 'AttributeType.Uscaled => supportsScaledFormats ? AggregateType.FP32 : AggregateType.U32' in at
    ia = (ROOT / 'compat/tree/src/Ryujinx.Graphics.Shader/Instructions/InstEmitAttribute.cs').read_text(encoding='utf8')
    assert 'IConvertU32ToFP32' in ia and 'IConvertS32ToFP32' in ia
    print('vattr_scaled_contract_test: ok')

if __name__ == '__main__':
    try:
        main()
    except AssertionError as e:
        print('vattr_scaled_contract_test: FAIL', e); sys.exit(1)
