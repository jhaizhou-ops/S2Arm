// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
using Ryujinx.Graphics.Shader;
using Ryujinx.Graphics.Shader.Decoders;
using Ryujinx.Graphics.Shader.IntermediateRepresentation;
using Ryujinx.Graphics.Shader.StructuredIr;
using Ryujinx.Graphics.Shader.Translation;
using static Ryujinx.Graphics.Shader.IntermediateRepresentation.OperandHelper;

// StructuredProgram（GotoElimination + AstOptimizer）对拍：小程序树走真 CFG、SSA、结构化，结果逐线程解释；
//   期望由另一份直接走树的解释器给出，不经过被测代码。屏障另查一条：全组都会到的屏障，各线程要在同一处、同一次循环里到。
// 定点用例是随机程序缩出来的最小形状，后面再扫一批随机程序。用法：[随机程序数] [v：前几个不一致的都缩小打出来]
static class Program
{
    private enum K { Set, Store, If, Loop, Break, Continue, Again, Return, Barrier, Shared }

    private sealed record S(K Kind, int D = 0, int A = 0, int B = 0, int C = 0, S[] X = null, S[] Y = null, S[] Z = null);

    private const int Regs = 4;
    private const int Inputs = 16;
    private static int _passed;
    private static int _failed;

    private static uint Init(int thread, int i)
    {
        uint h = (uint)(thread * 0x9E3779B1) ^ (uint)((i + 1) * 0x85EBCA77);
        h ^= h >> 15;
        h *= 0x2C1B3C6D;
        return h ^ (h >> 13);
    }

    private static int Trips(S loop, int thread) => 1 + (int)(Init(thread, 9 + loop.C) & 3);

    // ---- 期望：直接走树 ----
    private enum Exit { None, Break, Continue, Return }

    private static List<string> Expected(S[] program, int thread)
    {
        List<string> trace = [];
        uint[] r = [.. Enumerable.Range(0, Regs).Select(i => Init(thread, i))];
        Walk(program);
        return trace;

        bool Cond(S s) => (r[s.A] >> s.C & 1) != 0;

        Exit Walk(S[] body)
        {
            foreach (S s in body)
            {
                Exit exit = Exit.None;
                switch (s.Kind)
                {
                    case K.Set: r[s.D] = (r[s.A] ^ (r[s.B] >> 3)) + (uint)s.C; break;
                    case K.Store: trace.Add($"{s.C} = {r[s.A]:x}"); break;
                    case K.Barrier: trace.Add("barrier"); break;
                    case K.If: exit = Cond(s) ? Walk(s.X) : s.Y != null ? Walk(s.Y) : Exit.None; break;
                    case K.Shared:
                        bool first = Cond(s);
                        if (!first && (r[s.B] >> s.C & 1) == 0) break;
                        exit = Walk(first ? s.X : s.Y);
                        if (exit == Exit.None) exit = Walk(s.Z);
                        break;
                    case K.Break: exit = Cond(s) ? Exit.Break : Exit.None; break;
                    case K.Continue or K.Again: exit = Cond(s) ? Exit.Continue : Exit.None; break;
                    case K.Return: exit = Cond(s) ? Exit.Return : Exit.None; break;
                    case K.Loop:
                        for (int i = 0; i < Trips(s, thread); i++)
                        {
                            Exit e = Walk(s.X);
                            if (e == Exit.Return) return e;
                            if (e == Exit.Break) break;
                        }
                        break;
                }
                if (exit != Exit.None) return exit;
            }
            return Exit.None;
        }
    }

    // ---- 被测：同一棵树写成 IR，交给生产的结构化 ----
    private static AstBlock Structure(S[] program, bool ampere)
    {
        EmitterContext c = new();
        Operand thread = c.Load(StorageKind.Input, IoVariable.ThreadId, null, Const(0));
        Operand end = Label();
        int counters = 0;

        Operand R(int i) => Register(i, RegisterType.Gpr);
        Operand Hash(int i)
        {
            Operand h = c.BitwiseExclusiveOr(c.IMultiply(thread, Const(unchecked((int)0x9E3779B1))), Const(unchecked((int)((uint)((i + 1) * 0x85EBCA77)))));
            h = c.IMultiply(c.BitwiseExclusiveOr(h, c.ShiftRightU32(h, Const(15))), Const(0x2C1B3C6D));
            return c.BitwiseExclusiveOr(h, c.ShiftRightU32(h, Const(13)));
        }
        Operand Bit(int reg, int bit) => c.ICompareNotEqual(c.BitwiseAnd(c.ShiftRightU32(R(reg), Const(bit)), Const(1)), Const(0));
        Operand Cond(S s) => Bit(s.A, s.C);

        void Emit(S[] body, Operand brk, Operand next, Operand head, Operand n, Operand trips)
        {
            foreach (S s in body)
            {
                switch (s.Kind)
                {
                    case K.Set: c.Copy(R(s.D), c.IAdd(c.BitwiseExclusiveOr(R(s.A), c.ShiftRightU32(R(s.B), Const(3))), Const(s.C))); break;
                    case K.Store: c.Store(StorageKind.StorageBuffer, 0, Const(0), Const(s.C), R(s.A)); break;
                    case K.Barrier: if (s.C != 0) c.Call(1, false); else c.Barrier(); break;   // C 非 0：屏障在被调用的函数里
                    case K.Break: c.BranchIfTrue(brk, Cond(s)); break;
                    case K.Continue: c.BranchIfTrue(next, Cond(s)); break;
                    case K.Return: c.BranchIfTrue(end, Cond(s)); break;
                    case K.If:
                    {
                        Operand other = Label(), done = Label();
                        c.BranchIfFalse(other, Cond(s));
                        Emit(s.X, brk, next, head, n, trips);
                        if (s.Y != null) c.Branch(done);
                        c.MarkLabel(other);
                        if (s.Y != null) Emit(s.Y, brk, next, head, n, trips);
                        c.MarkLabel(done);
                        break;
                    }
                    case K.Shared:  // if (a) { X; goto tail; }  if (b) { Y; tail: Z }：两路共用一段尾巴，前一路跳进后一个 if 里面
                    {
                        Operand other = Label(), tail = Label(), done = Label();
                        c.BranchIfFalse(other, Cond(s));
                        Emit(s.X, brk, next, head, n, trips);
                        c.Branch(tail);
                        c.MarkLabel(other);
                        c.BranchIfFalse(done, Bit(s.B, s.C));
                        Emit(s.Y, brk, next, head, n, trips);
                        c.MarkLabel(tail);
                        Emit(s.Z, brk, next, head, n, trips);
                        c.MarkLabel(done);
                        break;
                    }
                    case K.Again:   // 就地走循环的步进，直接跳回循环头：同一个循环头的第二条回边
                    {
                        Operand skip = Label();
                        c.BranchIfFalse(skip, Cond(s));
                        c.Copy(n, c.IAdd(n, Const(1)));
                        c.BranchIfTrue(head, c.ICompareLess(n, trips));
                        c.Branch(brk);
                        c.MarkLabel(skip);
                        break;
                    }
                    case K.Loop:
                    {
                        Operand h = Label(), step = Label(), done = Label(), i = R(20 + counters++), t = R(20 + counters++);
                        c.Copy(t, c.IAdd(c.BitwiseAnd(Hash(9 + s.C), Const(3)), Const(1)));
                        c.Copy(i, Const(0));
                        c.MarkLabel(h);
                        Emit(s.X, done, step, h, i, t);
                        c.MarkLabel(step);
                        c.Copy(i, c.IAdd(i, Const(1)));
                        c.BranchIfTrue(h, c.ICompareLess(i, t));
                        c.MarkLabel(done);
                        break;
                    }
                }
            }
        }

        for (int i = 0; i < Regs; i++) c.Copy(R(i), Hash(i));
        Emit(program, null, null, null, null, null);
        c.MarkLabel(end);
        c.Return();

        ControlFlowGraph cfg = ControlFlowGraph.Create(c.GetOperations());
        Dominance.FindDominators(cfg);
        Dominance.FindDominanceFrontiers(cfg.Blocks);
        Ssa.Rename(cfg.Blocks);
        Function main = new(cfg.Blocks, "main", false, 0, 0);
        BasicBlock body = new(0);
        body.Operations.AddLast(new Operation(Instruction.Barrier, null));
        body.Operations.AddLast(new Operation(Instruction.Return, null));
        Function barrier = new([body], "barrier", false, 0, 0) { S2AWorkgroupBarrier = true };
        ShaderDefinitions definitions = new(ShaderStage.Compute, 1, 1, 1) { Ampere = ampere };
        return StructuredProgram.MakeStructuredProgram([main, barrier], null, definitions, null, TargetLanguage.Spirv, false).Functions[0].MainBlock;
    }

    // ---- 解释结构化之后的树 ----
    private sealed class Machine(int thread)
    {
        public readonly List<string> Trace = [];
        public readonly List<string> Barriers = [];   // 每次到屏障时：哪一个、外层循环各走到第几次
        private readonly Dictionary<AstOperand, int> _locals = [];
        private readonly List<int> _iterations = [];
        private int _steps;

        public Exit Block(AstBlock block)
        {
            bool taken = false;
            foreach (IAstNode node in block)
            {
                if (++_steps > 200000) throw new Exception("endless loop");
                Exit exit = Exit.None;
                switch (node)
                {
                    case AstBlock { Type: AstBlockType.If } b:
                        taken = Eval(b.Condition) != 0;
                        if (taken) exit = Block(b);
                        break;
                    case AstBlock { Type: AstBlockType.Else } b:
                        if (!taken) exit = Block(b);
                        break;
                    case AstBlock { Type: AstBlockType.DoWhile } b:
                        _iterations.Add(0);
                        do
                        {
                            if (++_steps > 200000) throw new Exception("endless loop");
                            exit = Block(b);
                            _iterations[^1]++;
                        }
                        while (exit is Exit.None or Exit.Continue && Eval(b.Condition) != 0);
                        _iterations.RemoveAt(_iterations.Count - 1);
                        if (exit != Exit.Return) exit = Exit.None;
                        break;
                    case AstBlock b: throw new Exception($"interpreter: block {b.Type}");
                    case AstComment: break;
                    case AstAssignment a: _locals[(AstOperand)a.Destination] = Eval(a.Source); break;
                    case AstOperation { Inst: Instruction.LoopBreak }: return Exit.Break;
                    case AstOperation { Inst: Instruction.LoopContinue }: return Exit.Continue;
                    case AstOperation { Inst: Instruction.Return }: return Exit.Return;
                    case AstOperation { Inst: Instruction.Store } o: Trace.Add($"{((AstOperand)o.GetSource(2)).Value} = {Eval(o.GetSource(3)):x}"); break;
                    case AstOperation { Inst: Instruction.Barrier or Instruction.Call } o:
                        Trace.Add("barrier");
                        Barriers.Add($"{System.Runtime.CompilerServices.RuntimeHelpers.GetHashCode(o)}@{string.Join(',', _iterations)}");
                        break;
                    default: throw new Exception($"interpreter: {(node as AstOperation)?.Inst}");
                }
                if (exit != Exit.None) return exit;
            }
            return Exit.None;
        }

        private int Eval(IAstNode node)
        {
            if (node is AstOperand { Type: OperandType.Constant } k) return k.Value;
            if (node is AstOperand local) return _locals.TryGetValue(local, out int value) ? value : (int)Init(thread, 1000 + _steps);   // 没赋过值：随便给一个，结果不许受它影响
            AstOperation o = (AstOperation)node;
            int A(int i) => Eval(o.GetSource(i));
            return unchecked((o.Inst & Instruction.Mask) switch
            {
                Instruction.Load => thread,
                Instruction.Add => A(0) + A(1),
                Instruction.Multiply => A(0) * A(1),
                Instruction.BitwiseAnd => A(0) & A(1),
                Instruction.BitwiseExclusiveOr => A(0) ^ A(1),
                Instruction.ShiftRightU32 => (int)((uint)A(0) >> A(1)),
                Instruction.CompareLess => A(0) < A(1) ? -1 : 0,
                Instruction.CompareNotEqual => A(0) != A(1) ? -1 : 0,
                Instruction.LogicalNot => A(0) == 0 ? -1 : 0,
                Instruction.LogicalAnd => A(0) != 0 && A(1) != 0 ? -1 : 0,
                Instruction.LogicalOr => A(0) != 0 || A(1) != 0 ? -1 : 0,
                _ => throw new Exception($"interpreter: {o.Inst}"),
            });
        }
    }

    private static void Same(S[] program)
    {
        foreach (bool ampere in new[] { false, true })
        {
            AstBlock main = Structure(program, ampere);
            List<string> barriers = null;
            for (int thread = 0; thread < Inputs; thread++)
            {
                List<string> expected = Expected(program, thread);
                Machine m = new(thread);
                m.Block(main);
                if (!expected.SequenceEqual(m.Trace))
                {
                    throw new Exception($"thread {thread}, ampere {ampere}: expected [{string.Join("; ", expected)}], got [{string.Join("; ", m.Trace)}]");
                }
                barriers ??= m.Barriers;
                if (!barriers.SequenceEqual(m.Barriers)) throw new Exception($"thread {thread}, ampere {ampere}: threads meet the same barrier in different places");
            }
        }
    }

    // ---- 随机程序；屏障只放在每个线程都会到的地方（顶层、前面没有 Return） ----
    private sealed class Generator(int seed)
    {
        private readonly Random _r = new(seed);
        private int _budget;
        private bool _returned;

        public S[] Make()
        {
            _budget = 6 + _r.Next(24);
            return [.. Block(0, false, 9), .. Enumerable.Range(0, Regs).Select(i => new S(K.Store, A: i, C: 100 + i))];
        }

        private S[] Block(int depth, bool loop, int n)
        {
            List<S> body = [];
            for (int i = 0; i < n && _budget-- > 0; i++)
            {
                int a = _r.Next(Regs), c = _r.Next(8);
                body.Add(_r.Next(100) switch
                {
                    < 20 when depth < 4 => new S(K.If, A: a, C: c, X: Block(depth + 1, loop, 1 + _r.Next(4)), Y: _r.Next(2) == 0 ? Block(depth + 1, loop, 1 + _r.Next(3)) : null),
                    < 25 when depth < 4 => new S(K.Shared, A: a, B: _r.Next(Regs), C: c, X: Block(depth + 1, loop, 1 + _r.Next(2)), Y: Block(depth + 1, loop, 1 + _r.Next(2)), Z: Block(depth + 1, loop, 1 + _r.Next(2))),
                    < 36 when depth < 3 => new S(K.Loop, C: c, X: Block(depth + 1, true, 1 + _r.Next(5))),
                    < 48 when loop => new S(_r.Next(3) switch { 0 => K.Break, 1 => K.Continue, _ => K.Again }, A: a, C: c),
                    < 52 when depth > 0 => Return(a, c),
                    < 60 when depth == 0 && !_returned => new S(K.Barrier, C: c & 1),
                    < 68 => new S(K.Store, A: a, C: c),
                    _ => new S(K.Set, _r.Next(Regs), a, _r.Next(Regs), 1 + c),
                });
            }
            return [.. body];
        }

        private S Return(int a, int c)
        {
            _returned = true;
            return new S(K.Return, A: a, C: c);
        }
    }

    private static S[] Shrink(S[] p, Func<S[], bool> bad)
    {
        for (bool again = true; again;)
        {
            again = false;
            foreach (S[] q in Smaller(p)) if (bad(q)) { p = q; again = true; break; }
        }
        return p;

        static IEnumerable<S[]> Smaller(S[] body)
        {
            for (int i = 0; i < body.Length; i++)
            {
                S[] With(params S[] put) => [.. body[..i], .. put, .. body[(i + 1)..]];
                yield return With();
                S s = body[i];
                if (s.Kind == K.If) { yield return With(s.X); if (s.Y != null) { yield return With(s with { Y = null }); foreach (S[] y in Smaller(s.Y)) yield return With(s with { Y = y }); } }
                if (s.X != null) foreach (S[] x in Smaller(s.X)) yield return With(s with { X = x });
                if (s.Kind == K.Shared)
                {
                    foreach (S[] y in Smaller(s.Y)) yield return With(s with { Y = y });
                    foreach (S[] z in Smaller(s.Z)) yield return With(s with { Z = z });
                }
            }
        }
    }

    private static string Show(S[] body) => string.Join(" ", body.Select(s => s.Kind switch
    {
        K.If => $"If(r{s.A}.{s.C}) {{ {Show(s.X)} }}" + (s.Y != null ? $" Else {{ {Show(s.Y)} }}" : ""),
        K.Shared => $"Shared(r{s.A}.{s.C}, r{s.B}.{s.C}) {{ {Show(s.X)} }} {{ {Show(s.Y)} }} {{ {Show(s.Z)} }}",
        K.Loop => $"Loop({s.C}) {{ {Show(s.X)} }}",
        K.Set => $"r{s.D}=r{s.A},r{s.B},{s.C}",
        K.Store => $"Store({s.C}, r{s.A})",
        K.Barrier => "Barrier",
        _ => $"{s.Kind}(r{s.A}.{s.C})",
    }));

    private static void Run(string name, Action test)
    {
        try { test(); _passed++; Console.WriteLine($"PASS {name}"); }
        catch (Exception error) { _failed++; Console.Error.WriteLine($"FAIL {name}: {error.Message}"); }
    }

    private static int Main(string[] args)
    {
        int count = args.Length > 0 ? int.Parse(args[0]) : 4000;
        // 循环 { x = f(p); p = 新值; } 之后用 x：f(p) 不能搬到循环外面去算
        Run("value read before its input is reassigned", () => Same(
            [new(K.Loop, C: 6, X: [new(K.Set, 1, 2, 0, 3), new(K.Set, 2, 0, 0, 5)]), new(K.Store, A: 1, C: 101)]));
        // 循环体里第二处跳回循环头、或 continue 越过里层循环：消 goto 时新套的循环不能截住外层的 break / continue
        Run("second back edge inside nested ifs", () => Same(
            [new(K.Loop, X: [new(K.Loop, X: [new(K.If, A: 2, C: 1, X: [new(K.If, A: 1, C: 5, X: [], Y: [new(K.Again, A: 2, C: 3)])]), new(K.Store, A: 0, C: 7)])])]));
        Run("continue and break around an inner loop", () => Same(
            [new(K.Loop, C: 7, X: [new(K.Loop, C: 1, X: [new(K.Store, A: 0, C: 6)]), new(K.If, A: 2, C: 2, X: [], Y: [new(K.Continue, A: 1, C: 7)]), new(K.Break, A: 2, C: 7)])]));
        // 两路共用一段尾巴，后面是全组屏障：不能收进只有一部分线程先走的 else
        Run("barrier after a shared tail", () => Same([new(K.Shared, A: 0, B: 1, C: 3, X: [], Y: [], Z: []), new(K.Barrier)]));
        Run("called barrier after a shared tail", () => Same([new(K.Shared, A: 0, B: 1, C: 3, X: [], Y: [], Z: []), new(K.Barrier, C: 1)]));
        Run($"random programs x{count}", () =>
        {
            int bad = 0;
            string first = null;
            for (int seed = 0; seed < count; seed++)
            {
                S[] p = new Generator(seed).Make();
                static string Error(S[] q) { try { Same(q); return null; } catch (Exception e) { return e.Message; } }
                if (Error(p) == null) continue;
                if (bad++ < 1 || args.Length > 1 && bad < 12)
                {
                    S[] small = Shrink(p, q => Error(q) != null);
                    first ??= $"seed {seed}: {Show(small)}: {Error(small)}";
                    if (args.Length > 1) Console.WriteLine($"seed {seed}: {Show(small)}: {Error(small)}");
                }
            }
            if (bad != 0) throw new Exception($"{bad} of {count} differ; {first}");
        });
        Console.WriteLine($"structurizer: {_passed} passed, {_failed} failed");
        return _failed == 0 ? 0 : 1;
    }
}
