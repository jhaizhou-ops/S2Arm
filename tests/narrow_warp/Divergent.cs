// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 分支、循环里的 warp 交换（S2ANarrowWarp → S2AWarpLinear）：随机小程序对拍。
//   期望：直接走程序树，每个 warp 一个 32 位活跃掩码；实际：改写后的 IR 逐线程执行，屏障处查全体是否停在同一处，
//   两个屏障之间查共享内存有没有竞争，没写过的共享字和变量填怪值。两边不共用代码。
using Ryujinx.Graphics.Shader;
using Ryujinx.Graphics.Shader.CodeGen;
using Ryujinx.Graphics.Shader.Decoders;
using Ryujinx.Graphics.Shader.IntermediateRepresentation;
using Ryujinx.Graphics.Shader.StructuredIr;
using Ryujinx.Graphics.Shader.Translation;
using Ryujinx.Graphics.Shader.Translation.Transforms;
using static Ryujinx.Graphics.Shader.IntermediateRepresentation.OperandHelper;

static partial class Program
{
    static class Divergent
    {
        enum K { Bin, Shuffle, ShuffleXor, Lanes, Ballot, Any, All, AllEqual, If, Loop, Break, Continue, Return, Memory, Barrier, SubgroupBarrier, Call }

        // D 目的，A / B 来源寄存器，C 常量，Op 变体
        sealed record S(K Kind, int Id, int D, int A, int B, int C, int Op, Cond If = null, List<S> X = null, List<S> Y = null);

        // 0：Ra 的第 C 位；1：any(…)；2：warp 号的奇偶；3：恒真；4：all(…)
        sealed record Cond(int Kind, int A, int C);

        const int Regs = 6, Words = 16;   // 每线程的输出：6 个寄存器 + 8 个读改写的字
        static readonly (int, int)[] Sizes = [(64, 1), (16, 5), (8, 8), (32, 4), (33, 1), (96, 1), (16, 16), (7, 3)];
        static int Sx, Sy, Threads;

        static uint Init(int flat, int i)
        {
            uint h = (uint)(flat * 0x9E3779B1) ^ (uint)((i + 1) * 0x85EBCA77);
            h ^= h >> 15;
            h *= 0x2C1B3C6D;
            return h ^ (h >> 13);
        }

        static int Trips(S s, int flat) => s.Op switch { 0 => 3, 1 => 1 + (int)(Init(flat, s.Id) & 3), 2 => 1 + ((flat >> 5) & 3), _ => 1 + (flat & 1) };

        // ---- 随机程序 ----
        sealed class Generator(int seed)
        {
            readonly Random _r = new(seed);
            int _budget, _ids;
            bool _returned;
            public List<S> Function;

            public List<S> Make()
            {
                _budget = 10 + _r.Next(50);
                Function = _r.Next(3) == 0 ? Block(1, false, 5, true) : null;
                return Block(0, false, 6 + _r.Next(6), false);
            }

            Cond Condition() => new(_r.Next(10) switch { < 5 => 0, 5 or 6 => 1, 7 => 2, 8 => 3, _ => 4 }, _r.Next(Regs), _r.Next(5));

            List<S> Block(int depth, bool loop, int n, bool inFunction)
            {
                List<S> list = [];
                while (n-- > 0 && _budget-- > 0)
                {
                    S s = new(K.Bin, _ids++, _r.Next(Regs), _r.Next(Regs), _r.Next(Regs), _r.Next(32), _r.Next(4));
                    s = _r.Next(100) switch
                    {
                        < 24 => s,
                        < 36 => s with { Kind = K.Shuffle },
                        < 42 => s with { Kind = K.ShuffleXor },
                        < 48 => s with { Kind = K.Ballot, If = Condition() },
                        < 50 => s with { Kind = K.Any, If = Condition() },
                        < 52 => s with { Kind = K.All, If = Condition() },
                        < 54 => s with { Kind = K.AllEqual, If = Condition() },
                        < 57 => s with { Kind = K.Lanes },
                        < 65 => s with { Kind = K.Memory },
                        < 78 when depth < 5 => s with
                        {
                            Kind = K.If, If = Condition(), X = Block(depth + 1, loop, 1 + _r.Next(5), inFunction),
                            Y = _r.Next(2) == 0 ? Block(depth + 1, loop, 1 + _r.Next(4), inFunction) : null,
                        },
                        < 86 when depth < 4 => s with { Kind = K.Loop, X = Block(depth + 1, true, 1 + _r.Next(6), inFunction) },
                        < 91 when loop => s with { Kind = _r.Next(2) == 0 ? K.Break : K.Continue, If = Condition() },
                        < 93 when depth > 0 => s with { Kind = K.Return, If = Condition() },
                        < 95 when depth == 0 && !_returned => s with { Kind = K.Barrier },
                        < 96 => s with { Kind = K.SubgroupBarrier },
                        _ when Function != null && !inFunction => s with { Kind = K.Call },
                        _ => s,
                    };
                    _returned |= s.Kind == K.Return && !inFunction;
                    list.Add(s);
                }
                return list;
            }
        }

        // ---- 期望：一次一个 warp，活跃掩码 ----
        sealed class Reference(uint[][] output, int warp, List<S> function)
        {
            sealed class Frame { public uint Return, Break, Continue; }

            uint[][] _reg;

            public static uint[][] Run(List<S> main, List<S> function)
            {
                uint[][] output = [.. Enumerable.Range(0, Threads).Select(_ => new uint[Words])];
                for (int first = 0; first < Threads; first += 32)
                {
                    int lanes = Math.Min(32, Threads - first);
                    Reference r = new(output, first >> 5, function) { _reg = [.. Enumerable.Range(first, 32).Select(f => Enumerable.Range(0, Regs).Select(i => Init(f, i)).ToArray())] };
                    r.Execute(main, lanes == 32 ? uint.MaxValue : (1u << lanes) - 1, new Frame());
                    for (int l = 0; l < lanes; l++) Array.Copy(r._reg[l], output[first + l], Regs);
                }
                return output;
            }

            static uint Mask(uint among, Func<int, bool> test)
            {
                uint mask = 0;
                for (int l = 0; l < 32; l++) if ((among >> l & 1) != 0 && test(l)) mask |= 1u << l;
                return mask;
            }

            uint Test(Cond c, uint now)
            {
                uint p = Mask(now, l => (_reg[l][c.A] >> c.C & 1) != 0);
                return c.Kind switch { 0 => p, 1 => p != 0 ? now : 0, 2 => (warp & 1) != 0 ? now : 0, 3 => now, _ => p == now ? now : 0 };
            }

            void Execute(List<S> body, uint mask, Frame f)
            {
                foreach (S s in body)
                {
                    uint now = mask & ~(f.Return | f.Break | f.Continue);
                    if (now == 0) return;

                    void Each(Func<int, uint> value)
                    {
                        uint[] all = [.. Enumerable.Range(0, 32).Select(l => (now >> l & 1) != 0 ? value(l) : _reg[l][s.D])];
                        for (int l = 0; l < 32; l++) _reg[l][s.D] = all[l];
                    }
                    uint From(int lane) => (now >> lane & 1) != 0 ? _reg[lane][s.A] : (uint)s.C;   // 不活跃车道的值没有定义：两边都改取常量
                    uint p = s.If != null ? Test(s.If, now) : 0;

                    switch (s.Kind)
                    {
                        case K.Bin:
                            Each(l => s.Op switch
                            {
                                0 => _reg[l][s.A] + _reg[l][s.B],
                                1 => _reg[l][s.A] ^ (_reg[l][s.B] + (uint)s.C),
                                2 => _reg[l][s.A] * (_reg[l][s.B] | 1),
                                _ => (_reg[l][s.A] >> 3) - _reg[l][s.B],
                            });
                            break;
                        case K.Shuffle: Each(l => From(s.Op == 0 ? (int)(_reg[l][s.B] & 31) : s.C)); break;
                        case K.ShuffleXor: Each(l => From(l ^ s.C)); break;
                        case K.Lanes: Each(_ => now); break;
                        case K.Ballot: Each(_ => p); break;
                        case K.Any: Each(_ => p != 0 ? 7u : 9u); break;
                        case K.All: Each(_ => p == now ? 7u : 9u); break;
                        case K.AllEqual: Each(_ => p == now || p == 0 ? 7u : 9u); break;
                        case K.Break: f.Break |= p; break;
                        case K.Continue: f.Continue |= p; break;
                        case K.Return: f.Return |= p; break;
                        case K.If:
                            Execute(s.X, now & p, f);
                            if (s.Y != null) Execute(s.Y, now & ~p, f);
                            break;
                        case K.Loop:
                            Frame inner = new() { Return = f.Return };
                            uint live = now;
                            for (int turn = 1; live != 0; turn++)
                            {
                                inner.Continue = 0;
                                Execute(s.X, live, inner);
                                live = Mask(live & ~(inner.Return | inner.Break), l => turn < Trips(s, warp * 32 + l));
                            }
                            f.Return = inner.Return;
                            break;
                        case K.Memory:
                            Mask(now, l =>
                            {
                                ref uint word = ref output[warp * 32 + l][Regs + (s.C & 7)];
                                word = word * 31 + _reg[l][s.A];
                                return true;
                            });
                            break;
                        case K.Call:   // 函数有自己的寄存器：R0…R5 = Ra、Rb、线程号、Ra ^ Rb、5、6；R0、R1 传回
                            uint[][] mine = _reg;
                            _reg = [.. Enumerable.Range(0, 32).Select(l => new[] { mine[l][s.A], mine[l][s.B], (uint)(warp * 32 + l), mine[l][s.A] ^ mine[l][s.B], 5u, 6u })];
                            Execute(function, now, new Frame());
                            uint[][] theirs = _reg;
                            _reg = mine;
                            Each(l => theirs[l][0]);
                            Mask(now, l => { _reg[l][(s.D + 1) % Regs] = theirs[l][1]; return true; });
                            break;
                    }
                }
            }
        }

        // ---- 同一棵树写成 IR ----
        sealed class Build
        {
            readonly EmitterContext c = new();
            readonly Operand _flat, _return = Label();
            int _loops;
            (Operand Count, Operand Trips, Operand Head) _loop;

            static Operand R(int i) => Register(i, RegisterType.Gpr);

            Build() => _flat = c.IAdd(c.Load(StorageKind.Input, IoVariable.ThreadId, null, Const(0)), c.IMultiply(c.Load(StorageKind.Input, IoVariable.ThreadId, null, Const(1)), Const(Sx)));

            public static Function Make(List<S> body, bool main) => new Build().Function(body, main);

            Function Function(List<S> body, bool main)
            {
                Operand[] start = main ? [.. Enumerable.Range(0, Regs).Select(InitIr)] :
                    [Argument(0), Argument(1), _flat, c.BitwiseExclusiveOr(Argument(0), Argument(1)), Const(5), Const(6)];
                for (int i = 0; i < Regs; i++) c.Copy(R(i), start[i]);
                Emit(body, null, null);
                c.MarkLabel(_return);
                if (main)
                {
                    for (int i = 0; i < Regs; i++) c.Store(StorageKind.StorageBuffer, 0, Const(0), Word(i), R(i));
                    c.Return();
                }
                else
                {
                    c.Copy(Argument(2), R(1));
                    c.Return(R(0));
                }
                ControlFlowGraph cfg = ControlFlowGraph.Create(c.GetOperations());
                Dominance.FindDominators(cfg);
                Dominance.FindDominanceFrontiers(cfg.Blocks);
                Ssa.Rename(cfg.Blocks);
                return new Function(cfg.Blocks, main ? "main" : "function", !main, main ? 0 : 2, main ? 0 : 1);
            }

            Operand InitIr(int i)
            {
                Operand h = c.BitwiseExclusiveOr(c.IMultiply(_flat, Const(unchecked((int)0x9E3779B1))), Const(unchecked((int)((uint)((i + 1) * 0x85EBCA77)))));
                h = c.IMultiply(c.BitwiseExclusiveOr(h, c.ShiftRightU32(h, Const(15))), Const(0x2C1B3C6D));
                return c.BitwiseExclusiveOr(h, c.ShiftRightU32(h, Const(13)));
            }

            Operand Word(int i) => c.IAdd(c.IMultiply(_flat, Const(Words)), Const(i));
            Operand Bit(Operand value, Operand bit) => c.ICompareNotEqual(c.BitwiseAnd(c.ShiftRightU32(value, bit), Const(1)), Const(0));

            Operand Test(Cond k) => k.Kind switch
            {
                0 => Bit(R(k.A), Const(k.C)),
                1 => c.VoteAny(Bit(R(k.A), Const(k.C))),
                2 => Bit(_flat, Const(5)),
                3 => c.ICompareEqual(R(0), R(0)),
                _ => c.VoteAll(Bit(R(k.A), Const(k.C))),
            };

            void Emit(List<S> body, Operand brk, Operand next)
            {
                foreach (S s in body)
                {
                    void Take(Operand value, Operand lane) => c.Copy(R(s.D), c.ConditionalSelect(Bit(c.Ballot(Const(-1), 0), lane), value, Const(s.C)));
                    void Pick(Operand p) => c.Copy(R(s.D), c.ConditionalSelect(p, Const(7), Const(9)));

                    switch (s.Kind)
                    {
                        case K.Bin:
                            c.Copy(R(s.D), s.Op switch
                            {
                                0 => c.IAdd(R(s.A), R(s.B)),
                                1 => c.BitwiseExclusiveOr(R(s.A), c.IAdd(R(s.B), Const(s.C))),
                                2 => c.IMultiply(R(s.A), c.BitwiseOr(R(s.B), Const(1))),
                                _ => c.ISubtract(c.ShiftRightU32(R(s.A), Const(3)), R(s.B)),
                            });
                            break;
                        case K.Shuffle:
                            Operand from = s.Op == 0 ? c.BitwiseAnd(R(s.B), Const(31)) : Const(s.C);
                            Take(c.Shuffle(R(s.A), from), from);
                            break;
                        case K.ShuffleXor:
                            Operand other = c.BitwiseExclusiveOr(c.Load(StorageKind.Input, IoVariable.SubgroupLaneId), Const(s.C));
                            Take(c.Shuffle(R(s.A), other), other);
                            break;
                        case K.Lanes: c.Copy(R(s.D), c.Ballot(Const(-1), 0)); break;
                        case K.Ballot: c.Copy(R(s.D), c.Ballot(Test(s.If), 0)); break;
                        case K.Any: Pick(c.VoteAny(Test(s.If))); break;
                        case K.All: Pick(c.VoteAll(Test(s.If))); break;
                        case K.AllEqual: Pick(c.VoteAllEqual(Test(s.If))); break;
                        case K.Barrier: c.Barrier(); break;
                        case K.SubgroupBarrier: c.SubgroupBarrier(); break;
                        case K.Break: c.BranchIfTrue(brk, Test(s.If)); break;
                        case K.Return: c.BranchIfTrue(_return, Test(s.If)); break;
                        case K.Continue when (s.Op & 1) == 0: c.BranchIfTrue(next, Test(s.If)); break;
                        case K.Continue:   // 就地走循环的步进，直接跳回循环头：同一个循环头的第二条回边
                        {
                            Operand skip = Label();
                            c.BranchIfFalse(skip, Test(s.If));
                            c.Copy(_loop.Count, c.IAdd(_loop.Count, Const(1)));
                            c.BranchIfTrue(_loop.Head, c.ICompareLess(_loop.Count, _loop.Trips));
                            c.Branch(brk);
                            c.MarkLabel(skip);
                            break;
                        }
                        case K.If:
                        {
                            Operand els = Label(), end = Label();
                            c.BranchIfFalse(els, Test(s.If));
                            Emit(s.X, brk, next);
                            if (s.Y != null) c.Branch(end);
                            c.MarkLabel(els);
                            if (s.Y != null) Emit(s.Y, brk, next);
                            c.MarkLabel(end);
                            break;
                        }
                        case K.Loop:
                        {
                            var outer = _loop;
                            Operand step = Label(), end = Label();
                            _loop = (R(20 + _loops++), R(20 + _loops++), Label());
                            var (count, trips, head) = _loop;
                            c.Copy(trips, s.Op switch
                            {
                                0 => Const(3),
                                1 => c.IAdd(c.BitwiseAnd(InitIr(s.Id), Const(3)), Const(1)),
                                2 => c.IAdd(c.BitwiseAnd(c.ShiftRightU32(_flat, Const(5)), Const(3)), Const(1)),
                                _ => c.IAdd(c.BitwiseAnd(_flat, Const(1)), Const(1)),
                            });
                            c.Copy(count, Const(0));
                            c.MarkLabel(head);
                            Emit(s.X, end, step);
                            c.MarkLabel(step);
                            c.Copy(count, c.IAdd(count, Const(1)));
                            c.BranchIfTrue(head, c.ICompareLess(count, trips));
                            c.MarkLabel(end);
                            _loop = outer;
                            break;
                        }
                        case K.Memory:
                            Operand at = Word(Regs + (s.C & 7));
                            c.Store(StorageKind.StorageBuffer, 0, Const(0), at, c.IAdd(c.IMultiply(c.Load(StorageKind.StorageBuffer, 0, Const(0), at), Const(31)), R(s.A)));
                            break;
                        case K.Call:
                            Operand r0 = Local(), r1 = Local();
                            c.Add(new Operation(Instruction.Call, 0, [r0, r1], [Const(1), R(s.A), R(s.B)]));
                            c.Copy(R(s.D), r0);
                            c.Copy(R((s.D + 1) % Regs), r1);
                            break;
                    }
                }
            }
        }

        // ---- 执行改写后的 IR：每个线程各走各的，到屏障停下等全体 ----
        static uint[][] Interpret(BasicBlock[] blocks, ResourceManager rm)
        {
            uint[][] output = [.. Enumerable.Range(0, Threads).Select(_ => new uint[Words])];
            Operation[][] ops = [.. blocks.Select(b => b.Operations.Cast<Operation>().ToArray())];
            var values = Enumerable.Range(0, Threads).Select(_ => new Dictionary<Operand, uint>()).ToArray();
            var shared = rm.Properties.SharedMemories.ToDictionary(m => m.Key, m => Enumerable.Repeat(0xDEADBEEFu, m.Value.ArrayLength).ToArray());
            // 上一个屏障以来的共享读写：别的线程写过的字不许读，别的线程读过、写过的字不许改（写同一个值、都是原子除外）
            var wrote = new Dictionary<(int, uint), (int Thread, uint Value, bool Atomic)>();
            var read = new Dictionary<(int, uint), int>();
            var position = new (int Block, int Index)[Threads];
            long steps = 0;

            while (true)
            {
                var stops = new HashSet<(int, int)>();
                for (int t = 0; t < Threads; t++) stops.Add(RunToBarrier(t));
                if (stops.Count != 1) throw new Exception("threads stop at different barriers: " + string.Join(" ", stops));
                if (stops.Contains((-1, 0))) return output;
                wrote.Clear();
                read.Clear();
            }

            (int, int) RunToBarrier(int t)
            {
                (int b, int i) = position[t];
                while (true)
                {
                    if (++steps > 100_000_000) throw new Exception("does not end");
                    if (i >= ops[b].Length)
                    {
                        if (blocks[b].Next == null) return (-1, 0);
                        (b, i) = (blocks[b].Next.Index, 0);
                        continue;
                    }
                    Operation p = ops[b][i++];
                    uint X(int k) => p.GetSource(k) is { Type: OperandType.Constant } k0 ? (uint)k0.Value : values[t].GetValueOrDefault(p.GetSource(k), 0xBAD0BAD0u);
                    switch (p.Inst)
                    {
                        case Instruction.Barrier: position[t] = (b, i); return (b, i);
                        case Instruction.Return: return (-1, 0);
                        case Instruction.Branch: (b, i) = (blocks[b].Branch.Index, 0); continue;
                        case Instruction.BranchIfTrue or Instruction.BranchIfFalse:
                            if ((X(0) != 0) == (p.Inst == Instruction.BranchIfTrue)) (b, i) = (blocks[b].Branch.Index, 0);
                            continue;
                    }
                    uint? result = p.StorageKind == StorageKind.SharedMemory ? Shared(t, p, X) : Value(t, p, X);
                    if (p.Dest != null && result is { } r) values[t][p.Dest] = r;
                }
            }

            uint? Shared(int t, Operation p, Func<int, uint> x)
            {
                uint[] memory = shared[p.GetSource(0).Value];
                var key = (p.GetSource(0).Value, x(1));
                string name = $"{rm.Properties.SharedMemories[key.Value].Name}[{key.Item2}]";
                if (key.Item2 >= memory.Length) throw new Exception($"shared access outside {name} of {memory.Length}");
                uint old = memory[key.Item2];
                bool others = wrote.TryGetValue(key, out var w) && w.Thread != t;
                if (p.Inst == Instruction.Load)
                {
                    if (others) throw new Exception($"race: {name} read after another thread's write");
                    read[key] = read.TryGetValue(key, out int first) && first != t ? -1 : t;
                    return old;
                }
                uint value = x(2);
                bool atomic = p.Inst == Instruction.AtomicOr;
                if (!atomic && p.Inst != Instruction.Store) throw new Exception("unsupported shared access " + p.Inst);
                if (read.TryGetValue(key, out int reader) && reader != t && old != value) throw new Exception($"race: {name} written after another thread's read");
                if (others && !(atomic && w.Atomic) && w.Value != value) throw new Exception($"race: {name} written by two threads");
                memory[key.Item2] = atomic ? old | value : value;
                wrote[key] = (t, value, atomic);
                return atomic ? old : null;
            }

            uint? Value(int t, Operation p, Func<int, uint> x)
            {
                static uint B(bool z) => z ? uint.MaxValue : 0;
                switch (p.Inst)
                {
                    case Instruction.Load when p.StorageKind == StorageKind.Input && p.GetSource(0).Value == (int)IoVariable.ThreadId:
                        return (uint)(p.GetSource(1).Value switch { 0 => t % Sx, 1 => t / Sx, _ => 0 });
                    case Instruction.Load or Instruction.Store when p.StorageKind == StorageKind.StorageBuffer:
                        if (x(2) / Words != t) throw new Exception("output of another thread");
                        if (p.Inst == Instruction.Load) return output[t][x(2) % Words];
                        output[t][x(2) % Words] = x(3);
                        return null;
                }
                return p.Inst switch
                {
                    Instruction.Copy => x(0),
                    Instruction.Add => x(0) + x(1),
                    Instruction.Subtract => x(0) - x(1),
                    Instruction.Multiply => x(0) * x(1),
                    Instruction.BitwiseAnd => x(0) & x(1),
                    Instruction.BitwiseOr => x(0) | x(1),
                    Instruction.BitwiseExclusiveOr => x(0) ^ x(1),
                    Instruction.BitwiseNot => ~x(0),
                    Instruction.ShiftLeft => x(0) << (int)(x(1) & 31),
                    Instruction.ShiftRightU32 => x(0) >> (int)(x(1) & 31),
                    Instruction.CompareEqual => B(x(0) == x(1)),
                    Instruction.CompareNotEqual => B(x(0) != x(1)),
                    Instruction.CompareLess => B((int)x(0) < (int)x(1)),
                    Instruction.CompareGreaterOrEqual => B((int)x(0) >= (int)x(1)),
                    Instruction.CompareLessOrEqual => B((int)x(0) <= (int)x(1)),
                    Instruction.CompareLessOrEqualU32 => B(x(0) <= x(1)),
                    Instruction.LogicalOr => B((x(0) | x(1)) != 0),
                    Instruction.LogicalAnd => B(x(0) != 0 && x(1) != 0),
                    Instruction.ConditionalSelect => x(0) != 0 ? x(1) : x(2),
                    _ => throw new Exception($"left after the rewrite: {p.Inst} {p.StorageKind}"),
                };
            }
        }

        static string One(int seed, out bool linear)
        {
            (Sx, Sy) = Sizes[seed % Sizes.Length];
            Threads = Sx * Sy;
            linear = false;
            Generator g = new(seed);
            List<S> main = g.Make();
            uint[][] want = Reference.Run(main, g.Function);
            ResourceManager rm = new(ShaderStage.Compute, new Accessor(16));
            // 程序自己占着大半共享内存时，放交换的地方不够，走省着用的路
            if (seed % 3 != 0) rm.Properties.AddSharedMemory(new MemoryDefinition("own", AggregateType.Array | AggregateType.U32, 8192 - (Threads + 31) / 32 * (seed % 3 == 1 ? 39 : 75)));
            List<Function> funcs = [Build.Make(main, true)];
            if (g.Function != null) funcs.Add(Build.Make(g.Function, false));
            try
            {
                if (!S2ANarrowWarp.Run(funcs, new ShaderDefinitions(ShaderStage.Compute, Sx, Sy, 1), rm, 16)) return "not emulated";
                if (funcs[0].Blocks.Any(b => b.Operations.Any(o => o is Operation { Inst: Instruction.Call }))) return null;   // 函数里没有交换：留着调用，这里不解释
                linear = rm.Properties.SharedMemories.Values.Any(m => m.Name is "s2a_warp_vote" or "s2a_warp_alive");
                PhiFunctions.Remove(funcs[0].Blocks);
                uint[][] got = Interpret(funcs[0].Blocks, rm);
                for (int t = 0; t < Threads; t++)
                    for (int i = 0; i < Words; i++)
                        if (got[t][i] != want[t][i]) return $"thread {t} word {i}: got 0x{got[t][i]:x8} want 0x{want[t][i]:x8}";
                return null;
            }
            catch (Exception e) { return e.Message; }
        }

        public static void Run(int count)
        {
            int bad = 0, linear = 0;
            string first = null;
            for (int seed = 0; seed < count; seed++)
            {
                string error = One(seed, out bool rewritten);
                linear += rewritten ? 1 : 0;
                if (error != null && bad++ == 0) first = $"seed {seed} ({Sx}x{Sy}): {error}";
            }
            Check(bad == 0, $"random divergent programs: {bad} of {count}, {first}");
            Check(linear * 2 > count, $"random divergent programs: only {linear} of {count} go through the divergent path");
            Console.WriteLine($"random divergent programs: {count} against 32-lane masks, {linear} with votes or loops, {bad} differ");
        }
    }
}
