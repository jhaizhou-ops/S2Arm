# Exact replacement of OpGroupNonUniformBallot with GroupNonUniformArithmetic reductions (no clustered ops needed).
# Ballot word k (lanes 32k..32k+31) == subgroupOr((pred && (lane >> 5) == k) ? 1u << (lane & 31) : 0u): a reduction counts only the
# active invocations, as the ballot does. Only the words the module actually extracts are computed, at the ballot's own position
# (same active set); the OpCompositeExtract uses become copies. A ballot used other than through OpCompositeExtract with a constant
# index gets all four words in an OpCompositeConstruct. The ballot result is then never a subgroup-uniform uvec4.
import struct

OP_CAP, OP_DECORATE, OP_TYPEBOOL, OP_TYPEINT, OP_TYPEPTR, OP_VAR, OP_CONST, OP_FUNCTION, OP_ENTRY = 17, 71, 20, 21, 32, 59, 43, 54, 15
OP_LOAD, OP_EXTRACT, OP_CONSTRUCT, OP_COPY, OP_BALLOT = 61, 81, 80, 83, 339
OP_SHR, OP_SHL, OP_AND, OP_IEQ, OP_LAND, OP_SELECT, OP_GNU_OR = 194, 196, 199, 170, 167, 169, 360
CAP_ARITH, BUILTIN, BI_LANE, REDUCE = 63, 11, 41, 0
NEGATIVE_CONTROL = False   # tests only: drop the 32-lane group condition, so the GPU test must see mismatches


def parse(blob):
    w = list(struct.unpack('<%dI' % (len(blob) // 4), blob))
    insts = []; pos = 5
    while pos < len(w):
        n = w[pos] >> 16; insts.append(list(w[pos:pos + n])); pos += n
    return w[:5], insts


def rewrite(blob):
    head, insts = parse(blob)
    if not any(i[0] & 0xffff == OP_BALLOT for i in insts):
        return blob, 0
    bound = head[3]
    uint = boolt = lane_var = None; caps = set(); consts = {}
    lane_ids = {i[1] for i in insts if i[0] & 0xffff == OP_DECORATE and len(i) > 3 and i[2] == BUILTIN and i[3] == BI_LANE}
    for i in insts:
        op = i[0] & 0xffff
        if op == OP_CAP: caps.add(i[1])
        if op == OP_TYPEINT and i[2] == 32 and i[3] == 0: uint = i[1]
        if op == OP_TYPEBOOL: boolt = i[1]
        if op == OP_VAR and i[2] in lane_ids: lane_var = i[2]
        if op == OP_CONST and uint is not None and i[1] == uint: consts.setdefault(i[3], i[2])
    assert uint is not None and boolt is not None, 'missing uint/bool type'
    ballots = {i[2] for i in insts if i[0] & 0xffff == OP_BALLOT}
    # how each ballot is used: constant-index extracts only (words needed) or anything else (all four)
    const_val = {i[2]: i[3] for i in insts if i[0] & 0xffff == OP_CONST}
    words = {b: set() for b in ballots}; full = set()
    for i in insts:
        op = i[0] & 0xffff
        operands = i[1:]
        if op == OP_EXTRACT and i[3] in ballots and len(i) == 5:
            words[i[3]].add(i[4])
            continue
        if op == OP_BALLOT:
            continue
        if op in (5, 6, OP_DECORATE, 72):   # OpName / OpMemberName / decorations do not read the value
            continue
        for b in ballots:
            if b in operands:
                full.add(b)
    new_globals = []

    def nid():
        nonlocal bound
        bound += 1
        return bound - 1

    def const(v):
        if v not in consts:
            consts[v] = nid(); new_globals.append([(4 << 16) | OP_CONST, uint, consts[v], v])
        return consts[v]
    c0, c1, c5, c31 = const(0), const(1), const(5), const(31)
    ck = {k: const(k) for k in range(4)}
    extra_head = []
    if lane_var is None:
        ptr = None
        for i in insts:
            if i[0] & 0xffff == OP_TYPEPTR and i[2] == 1 and i[3] == uint: ptr = i[1]
        if ptr is None:
            ptr = nid(); new_globals.append([(4 << 16) | OP_TYPEPTR, ptr, 1, uint])
        lane_var = nid(); new_globals.append([(4 << 16) | OP_VAR, ptr, lane_var, 1])
        extra_head.append([(4 << 16) | OP_DECORATE, lane_var, BUILTIN, BI_LANE])
        for i in insts:
            if i[0] & 0xffff == OP_ENTRY:
                i.append(lane_var); i[0] = (len(i) << 16) | OP_ENTRY
    word_id = {}   # (ballot, k) -> reduction id
    out = []; globals_done = False; count = 0
    for i in insts:
        op = i[0] & 0xffff
        if op == OP_FUNCTION and not globals_done:
            out += new_globals; globals_done = True
        if op == OP_DECORATE and extra_head:
            out += extra_head; extra_head = []
        if op == OP_BALLOT:
            rt, rid, scope, pred = i[1], i[2], i[3], i[4]
            need = sorted(range(4) if rid in full or not words[rid] else words[rid])
            l, g, m, s = nid(), nid(), nid(), nid()
            out += [[(4 << 16) | OP_LOAD, uint, l, lane_var], [(5 << 16) | OP_SHR, uint, g, l, c5],
                    [(5 << 16) | OP_AND, uint, m, l, c31], [(5 << 16) | OP_SHL, uint, s, c1, m]]
            for k in need:
                e, p2, v, r = nid(), nid(), nid(), nid()
                out += [[(5 << 16) | OP_IEQ, boolt, e, g, ck[k]], ([(4 << 16) | OP_COPY, boolt, p2, pred] if NEGATIVE_CONTROL else [(5 << 16) | OP_LAND, boolt, p2, pred, e]),
                        [(6 << 16) | OP_SELECT, uint, v, p2, s, c0], [(6 << 16) | OP_GNU_OR, uint, r, scope, REDUCE, v]]
                word_id[(rid, k)] = r
            if rid in full or not words[rid]:
                out.append([(7 << 16) | OP_CONSTRUCT, rt, rid] + [word_id[(rid, k)] for k in range(4)])
            count += 1
            continue
        if op == OP_EXTRACT and i[3] in ballots and len(i) == 5 and (i[3], i[4]) in word_id:
            out.append([(4 << 16) | OP_COPY, i[1], i[2], word_id[(i[3], i[4])]])
            continue
        out.append(i)
        if op == OP_CAP and i[1] == 1 and CAP_ARITH not in caps:
            out.append([(2 << 16) | OP_CAP, CAP_ARITH]); caps.add(CAP_ARITH)
    head[3] = bound
    flat = head + [x for i in out for x in i]
    return struct.pack('<%dI' % len(flat), *flat), count
