using Ryujinx.Graphics.Shader.IntermediateRepresentation;
using Ryujinx.Graphics.Shader.StructuredIr;
using Ryujinx.Graphics.Shader.Translation.Optimizations;
using System;
using System.Collections.Generic;
using System.Linq;
using static Ryujinx.Graphics.Shader.IntermediateRepresentation.OperandHelper;

namespace Ryujinx.Graphics.Shader.Translation.Transforms
{
    // S2A：S2ANarrowWarp 的发散控制流部分：交换在分支或循环里时，把主函数改成「工作组全体按块序走一遍」。
    //   每个线程记着自己下一个要执行的块（pc）。块序在每处要同步的交换切开：屏障总在顶层（或全组同进同退的循环里），
    //   所有线程都过，只有 pc 指到这里的线程算活跃：只有它们进投票、取结果。两处同步之间的原控制流不变，
    //   段首按 pc 跳进、段尾记下出口。含交换的循环由全组一起转，直到没有线程的 pc 还在循环里；嵌套循环逐层如此，
    //   所以汇合的位置与 32 道 warp 上按块序汇合相同（循环里 continue 的车道等到本轮末尾，break 的等到循环结束）。
    //   含交换的辅助函数先内联；HMMA 辅助函数全体都调用，不活跃的线程不要结果。
    //   同一个值只发布一次：共享内存分几格，不活跃的线程也写；之后再取这个值的别的车道（中间没有循环边界）直接读，不用屏障。
    //   值只赋一次、赋值在发布之前，所以走到后面那处的车道发布时都已算过它，不论走没走发布的那条路。
    static class S2AWarpLinear
    {
        private const int MaxSharedWords = 8192;   // 32 KiB，maxComputeSharedMemorySize 的常见值
        private const int MaxSlots = 8;

        public static bool Run(List<Function> funcs, ShaderDefinitions definitions, ResourceManager resourceManager, int threads, bool[] exchanges)
        {
            List<BasicBlock> blocks = Inline(funcs, exchanges);

            if (blocks == null)
            {
                return false;
            }

            BasicBlock[] result = new Linearizer(funcs, definitions, resourceManager, threads, SplitExchanges(funcs, blocks)).Run();
            Function main = funcs[0];
            funcs[0] = new Function(result, main.Name, main.ReturnsValue, main.InArgumentsCount, main.OutArgumentsCount);

            for (int i = 1; i < funcs.Count; i++)
            {
                if (exchanges[i] && funcs[i].HmmaVectorScratch == null)
                {
                    // 已内联，没有调用了
                    BasicBlock empty = new(0);
                    empty.Operations.AddLast(funcs[i].ReturnsValue ? new Operation(Instruction.Return, null, Const(0)) : new Operation(Instruction.Return, (Operand)null));
                    funcs[i] = new Function([empty], funcs[i].Name, funcs[i].ReturnsValue, funcs[i].InArgumentsCount, funcs[i].OutArgumentsCount);
                }
            }

            return true;
        }

        private static bool IsHelperCall(List<Function> funcs, Operation operation)
        {
            return operation.Inst == Instruction.Call && funcs[operation.GetSource(0).Value].HmmaVectorScratch != null;
        }

        private static bool IsExchangeOrBarrier(List<Function> funcs, Operation operation)
        {
            return S2ANarrowWarp.IsExchange(operation) || operation.Inst == Instruction.Barrier || IsHelperCall(funcs, operation);
        }

        // 主函数的块，含交换的函数在每个调用处展开。块序保持「Next = 下一块」
        private static List<BasicBlock> Inline(List<Function> funcs, bool[] exchanges)
        {
            for (int i = 0; i < funcs.Count; i++)
            {
                if (i == 0 || (exchanges[i] && funcs[i].HmmaVectorScratch == null))
                {
                    PhiFunctions.Remove(funcs[i].Blocks);

                    BasicBlock[] source = funcs[i].Blocks;

                    if (source.Any(b => b.Operations.Any(op => !CanInline(funcs, exchanges, op))))
                    {
                        return null;
                    }

                    for (int b = 0; b < source.Length; b++)
                    {
                        if (source[b].Next != null && (b + 1 >= source.Length || source[b].Next != source[b + 1]))
                        {
                            return null;
                        }
                    }
                }
            }

            List<BasicBlock> blocks = [.. funcs[0].Blocks];

            for (int index = 0; index < blocks.Count; index++)
            {
                for (LinkedListNode<INode> node = blocks[index].Operations.First; node != null; node = node.Next)
                {
                    if (node.Value is not Operation { Inst: Instruction.Call } call || !exchanges[call.GetSource(0).Value] || IsHelperCall(funcs, call))
                    {
                        continue;
                    }

                    Expand(funcs[call.GetSource(0).Value], blocks, index, node, call);
                    break;   // 本块到此为止，接着看展开出来的块
                }
            }

            return blocks;
        }

        private static bool CanInline(List<Function> funcs, bool[] exchanges, INode node)
        {
            if (node is not Operation operation)
            {
                return false;
            }

            if (operation.Inst != Instruction.Call || !exchanges[operation.GetSource(0).Value] || IsHelperCall(funcs, operation))
            {
                return true;
            }

            Function callee = funcs[operation.GetSource(0).Value];

            Operand[] arguments = GetArguments(operation);

            return arguments.Length == callee.InArgumentsCount + callee.OutArgumentsCount &&
                arguments.Skip(callee.InArgumentsCount).All(a => a == null || a.Type == OperandType.LocalVariable);
        }

        // 输出参数：hfm 的辅助函数排在源操作数末尾，程序自己的函数是第二个起的目的操作数
        private static Operand[] GetArguments(Operation call)
        {
            List<Operand> arguments = [];

            for (int i = 1; i < call.SourcesCount; i++)
            {
                arguments.Add(call.GetSource(i));
            }

            for (int i = 1; i < call.DestsCount; i++)
            {
                arguments.Add(call.GetDest(i));
            }

            return [.. arguments];
        }

        private static void Expand(Function callee, List<BasicBlock> blocks, int index, LinkedListNode<INode> node, Operation call)
        {
            BasicBlock before = blocks[index];
            BasicBlock after = new();

            while (node.Next != null)
            {
                INode moved = node.Next.Value;
                before.Operations.Remove(node.Next);
                after.Operations.AddLast(moved);
            }

            BasicBlock next = before.Next, branch = before.Branch;
            before.Next = null;
            before.Branch = null;
            after.Next = next;
            after.Branch = branch;
            before.Operations.Remove(node);

            Operand[] arguments = GetArguments(call);
            HashSet<int> written = [];

            foreach (BasicBlock block in callee.Blocks)
            {
                foreach (INode op in block.Operations)
                {
                    for (int d = 0; d < op.DestsCount; d++)
                    {
                        if (op.GetDest(d)?.Type == OperandType.Argument)
                        {
                            written.Add(op.GetDest(d).Value);
                        }
                    }
                }
            }

            for (int i = 0; i < arguments.Length; i++)
            {
                if (arguments[i] == null)
                {
                    arguments[i] = Local();
                }
                else if (i < callee.InArgumentsCount && written.Contains(i))
                {
                    Operand value = arguments[i];
                    arguments[i] = Local();
                    before.Operations.AddLast(new Operation(Instruction.Copy, arguments[i], value));
                }
            }

            Dictionary<Operand, Operand> locals = new();

            Operand Map(Operand operand)
            {
                switch (operand?.Type)
                {
                    case OperandType.Argument:
                        return arguments[operand.Value];
                    case OperandType.LocalVariable:
                        if (!locals.TryGetValue(operand, out Operand local))
                        {
                            locals.Add(operand, local = Local());
                        }

                        return local;
                    default:
                        return operand;
                }
            }

            BasicBlock[] copies = new BasicBlock[callee.Blocks.Length];

            for (int i = 0; i < copies.Length; i++)
            {
                copies[i] = new BasicBlock();
            }

            for (int i = 0; i < copies.Length; i++)
            {
                BasicBlock source = callee.Blocks[i];
                bool returns = false;

                foreach (Operation operation in source.Operations)
                {
                    if (operation.Inst == Instruction.Return)
                    {
                        if (call.Dest != null && operation.SourcesCount != 0)
                        {
                            copies[i].Operations.AddLast(new Operation(Instruction.Copy, call.Dest, Map(operation.GetSource(0))));
                        }

                        returns = true;
                        break;
                    }

                    if (operation.Inst != Instruction.Comment)
                    {
                        copies[i].Operations.AddLast(Copy(operation, Map));
                    }
                }

                if (returns || (source.Next == null && source.Branch == null))
                {
                    if (i == copies.Length - 1)
                    {
                        copies[i].Next = after;
                    }
                    else
                    {
                        copies[i].Operations.AddLast(new Operation(Instruction.Branch, Label()));
                        copies[i].Branch = after;
                    }
                }
                else
                {
                    copies[i].Next = source.Next == null ? null : copies[source.Next.Index];
                    copies[i].Branch = source.Branch == null ? null : copies[source.Branch.Index];
                }
            }

            before.Next = copies[0];
            blocks.InsertRange(index + 1, copies);
            blocks.Insert(index + 1 + copies.Length, after);
        }

        private static Operation Copy(Operation operation, Func<Operand, Operand> map)
        {
            Operand[] dests = new Operand[operation.DestsCount];
            Operand[] sources = new Operand[operation.SourcesCount];

            for (int i = 0; i < dests.Length; i++)
            {
                dests[i] = map(operation.GetDest(i));
            }

            for (int i = 0; i < sources.Length; i++)
            {
                sources[i] = map(operation.GetSource(i));
            }

            Operation copy;

            if (operation is TextureOperation texture)
            {
                TextureOperation t = new(texture.Inst, texture.Type, texture.Format, texture.Flags, texture.Set, texture.Binding, texture.Index, dests, sources);

                if (texture.SamplerBinding >= 0)
                {
                    t.TurnIntoArray(new SetBindingPair(texture.Set, texture.Binding), new SetBindingPair(texture.SamplerSet, texture.SamplerBinding));
                }

                copy = t;
            }
            else if (operation.StorageKind != StorageKind.None)
            {
                copy = new Operation(operation.Inst, operation.StorageKind, dests.Length != 0 ? dests[0] : null, sources);
            }
            else
            {
                copy = new Operation(operation.Inst, operation.Index, dests, sources);
            }

            copy.ForcePrecise = operation.ForcePrecise;

            return copy;
        }

        // 每处交换、工作组屏障单独一块
        private static List<BasicBlock> SplitExchanges(List<Function> funcs, List<BasicBlock> blocks)
        {
            List<BasicBlock> result = [];

            foreach (BasicBlock block in blocks)
            {
                BasicBlock current = block;
                result.Add(current);

                LinkedListNode<INode> node = current.Operations.First;

                while (node != null)
                {
                    if (node.Value is not Operation operation || !IsExchangeOrBarrier(funcs, operation) || (current.Operations.Count == 1 && current.Next != null))
                    {
                        node = node.Next;
                        continue;
                    }

                    // node 前的留在 current，node 单独一块，其后的另一块
                    BasicBlock rest = new();
                    bool first = node.Previous == null;

                    for (LinkedListNode<INode> moved = first ? node.Next : node; moved != null;)
                    {
                        LinkedListNode<INode> following = moved.Next;
                        current.Operations.Remove(moved);
                        rest.Operations.AddLast(moved);
                        moved = following;
                    }

                    BasicBlock next = current.Next, branch = current.Branch;
                    current.Next = null;
                    current.Branch = null;
                    rest.Next = next;
                    rest.Branch = branch;
                    current.Next = rest;
                    result.Add(rest);
                    current = rest;
                    node = current.Operations.First;
                }
            }

            for (int i = 0; i < result.Count; i++)
            {
                result[i].Index = i;
            }

            return result;
        }

        private sealed class Region
        {
            public int Start, End;
            public readonly List<Region> Children = [];
        }

        private sealed class Linearizer
        {
            private readonly List<Function> _funcs;
            private readonly ShaderDefinitions _definitions;
            private readonly ResourceManager _resourceManager;
            private readonly int _threads;
            private readonly int _paddedThreads;
            private readonly int _warps;
            private readonly BasicBlock[] _source;
            private readonly Operation[] _exchange;   // 块里唯一的交换 / 屏障，没有为空
            private readonly bool[] _reachable;
            private readonly int _end;                // 程序结束的 pc

            private readonly HashSet<int> _regionStarts = [];
            private readonly List<BasicBlock> _out = [];
            private readonly Operand _pc = Local();
            private readonly Operand _flat = Local(), _lane = Local(), _warp = Local(), _warpBase = Local();

            private readonly HashSet<Operand> _assigned = [];
            private readonly HashSet<Operand> _reassigned = [];   // 不止一处赋值（拆 phi、内联留下的）：发布过的可能已不是现在的值

            // 同步处不活跃的线程也算交换的输入、结果只给活跃的线程：这些变量开头先赋 0。没算过的读到 0；有两处赋值，
            // AstOptimizer 就不会把输入的算式（可能是一次读内存）搬到同步处让人人都算，也不会拿每轮盖写的中间值代替结果
            private readonly List<Operand> _zeroed = [];
            private readonly HashSet<Operand> _isZeroed = [];
            private readonly int _slots;
            private readonly Operand[] _slotValue;
            private readonly bool[] _slotRead;        // 上一个屏障之后读过：直接盖写会与别的线程的读竞争
            private int _nextSlot;
            private int _valueMemory = -1;

            // 投票：每个 warp 两个字（条件、活跃），三份轮换：或进第 n 份、屏障、读第 n 份、清第 n + 2 份（上一次读的那份，隔着这次的屏障）
            private readonly Operand _voteTurn = Local();
            private int _voteMemory = -1;

            // 循环里还有没有线程：两个字轮换存「第几次问」，不用清零
            private readonly Operand _aliveTurn = Local();
            private int _aliveMemory = -1;

            public Linearizer(List<Function> funcs, ShaderDefinitions definitions, ResourceManager resourceManager, int threads, List<BasicBlock> blocks)
            {
                _funcs = funcs;
                _definitions = definitions;
                _resourceManager = resourceManager;
                _threads = threads;
                _paddedThreads = Math.Max(32, (threads + 31) & ~31);
                _warps = _paddedThreads / 32;
                _source = [.. blocks];
                _end = blocks.Count;
                _exchange = new Operation[blocks.Count];

                for (int i = 0; i < _source.Length; i++)
                {
                    if (_source[i].Operations.Count == 1 && _source[i].Operations.First.Value is Operation operation && IsExchangeOrBarrier(funcs, operation))
                    {
                        _exchange[i] = operation;
                    }
                }

                foreach (BasicBlock block in _source)
                {
                    foreach (INode node in block.Operations)
                    {
                        for (int d = 0; d < node.DestsCount; d++)
                        {
                            if (node.GetDest(d) != null && !_assigned.Add(node.GetDest(d)))
                            {
                                _reassigned.Add(node.GetDest(d));
                            }
                        }
                    }
                }

                int used = 0;

                foreach (MemoryDefinition memory in resourceManager.Properties.SharedMemories.Values)
                {
                    used += memory.ArrayLength;
                }

                _slots = Math.Clamp((MaxSharedWords - used - _warps * 6 - 2) / _paddedThreads, 1, MaxSlots);
                _slotValue = new Operand[_slots];
                _slotRead = new bool[_slots];

                _reachable = FindReachable(_source);
            }

            public BasicBlock[] Run()
            {
                List<Region> regions = FindRegions();

                BasicBlock prologue = Append();
                EmitRange(0, _source.Length - 1, regions, true);
                Append().Operations.AddLast(new Operation(Instruction.Return, (Operand)null));
                EmitPrologue(prologue);

                for (int i = 0; i < _out.Count; i++)
                {
                    _out[i].Index = i;
                }

                return [.. _out];
            }

            private BasicBlock Append()
            {
                BasicBlock block = new();

                if (_out.Count != 0 && !EndsWithJump(_out[^1]))
                {
                    _out[^1].Next = block;
                }

                _out.Add(block);

                return block;
            }

            private static bool EndsWithJump(BasicBlock block)
            {
                return block.GetLastOp() is Operation { Inst: Instruction.Branch or Instruction.Return };
            }

            private BasicBlock Current => _out[^1];

            private void Add(Operation operation)
            {
                Current.Operations.AddLast(operation);
            }

            private Operand Emit(Instruction inst, params Operand[] sources)
            {
                Operand dest = Local();
                Add(new Operation(inst, dest, sources));

                return dest;
            }

            private void Set(Operand dest, Operand value)
            {
                Add(new Operation(Instruction.Copy, dest, value));
            }

            private void Jump(Instruction inst, BasicBlock target, Operand condition = null)
            {
                Add(condition == null ? new Operation(inst, Label()) : new Operation(inst, Label(), condition));
                Current.Branch = target;
            }

            private void Barrier()
            {
                Add(new Operation(Instruction.Barrier, (Operand)null));
                Array.Clear(_slotRead);
            }

            private Operand LoadShared(int memory, Operand index)
            {
                Operand dest = Local();
                Add(new Operation(Instruction.Load, StorageKind.SharedMemory, dest, Const(memory), index));

                return dest;
            }

            private void StoreShared(int memory, Operand index, Operand value)
            {
                Add(new Operation(Instruction.Store, StorageKind.SharedMemory, null, Const(memory), index, value));
            }

            private int Memory(ref int id, string name, int words)
            {
                if (id < 0)
                {
                    id = _resourceManager.Properties.AddSharedMemory(new MemoryDefinition(name, AggregateType.Array | AggregateType.U32, words));
                }

                return id;
            }

            private void EmitPrologue(BasicBlock block)
            {
                Operand Input(int axis)
                {
                    Operand dest = Local();
                    block.Operations.AddLast(new Operation(Instruction.Load, StorageKind.Input, dest, Const((int)IoVariable.ThreadId), Const(axis)));

                    return dest;
                }

                Operand Op(Instruction inst, Operand dest, Operand a, Operand b)
                {
                    block.Operations.AddLast(new Operation(inst, dest, a, b));

                    return dest;
                }

                Operand x = Input(0), y = Input(1), z = Input(2);
                Op(Instruction.Add, _flat, x, Op(Instruction.Add, Local(), Op(Instruction.Multiply, Local(), y, Const(_definitions.ComputeLocalSizeX)),
                    Op(Instruction.Multiply, Local(), z, Const(_definitions.ComputeLocalSizeX * _definitions.ComputeLocalSizeY))));
                Op(Instruction.BitwiseAnd, _lane, _flat, Const(31));
                Op(Instruction.BitwiseAnd, _warpBase, _flat, Const(~31));
                Op(Instruction.ShiftRightU32, _warp, _flat, Const(5));
                block.Operations.AddLast(new Operation(Instruction.Copy, _pc, Const(0)));

                foreach (Operand operand in _zeroed)
                {
                    block.Operations.AddLast(new Operation(Instruction.Copy, operand, Const(0)));
                }

                // 清零：每个字由写得到它的第一个线程写，多余的线程写自己的那份也只是同值
                void Clear(int memory, Operand index)
                {
                    block.Operations.AddLast(new Operation(Instruction.Store, StorageKind.SharedMemory, null, Const(memory), index, Const(0)));
                }

                if (_voteMemory >= 0)
                {
                    block.Operations.AddLast(new Operation(Instruction.Copy, _voteTurn, Const(0)));
                    Operand first = Op(Instruction.Multiply, Local(), _warp, Const(6));

                    for (int i = 0; i < 6; i++)
                    {
                        Clear(_voteMemory, Op(Instruction.Add, Local(), first, Const(i)));
                    }
                }

                if (_aliveMemory >= 0)
                {
                    block.Operations.AddLast(new Operation(Instruction.Copy, _aliveTurn, Const(0)));
                    Clear(_aliveMemory, Const(0));
                    Clear(_aliveMemory, Const(1));
                }

                if (_voteMemory >= 0 || _aliveMemory >= 0)
                {
                    block.Operations.AddLast(new Operation(Instruction.Barrier, (Operand)null));
                }
            }

            // ---- 循环 ----

            // 含交换的回边区间。同一个头的并成一个（continue 的车道等到本轮末尾）；交叉的并到一起，剩下的互不相交或嵌套
            private List<Region> FindRegions()
            {
                int[] exchangesBefore = new int[_source.Length + 1];

                for (int i = 0; i < _source.Length; i++)
                {
                    exchangesBefore[i + 1] = exchangesBefore[i] + (_exchange[i] != null ? 1 : 0);
                }

                SortedDictionary<int, int> ends = new();

                for (int i = 0; i < _source.Length; i++)
                {
                    foreach (BasicBlock target in new[] { _source[i].Next, _source[i].Branch })
                    {
                        if (_reachable[i] && target != null && target.Index <= i)
                        {
                            ends[target.Index] = Math.Max(i, ends.GetValueOrDefault(target.Index, -1));
                        }
                    }
                }

                List<Region> list = [];

                foreach ((int start, int end) in ends)
                {
                    list.Add(new Region { Start = start, End = end });
                }

                bool changed = true;

                while (changed)
                {
                    changed = false;

                    // 只有要全组一起转的区间才需要对齐
                    for (int i = 0; i < list.Count && !changed; i++)
                    {
                        for (int j = 0; j < list.Count; j++)
                        {
                            Region a = list[i], b = list[j];

                            if (i != j && a.Start <= b.Start && b.Start <= a.End && a.End < b.End && (Synchronized(a) || Synchronized(b)))
                            {
                                a.End = b.End;

                                if (a.Start == b.Start)
                                {
                                    list.RemoveAt(j);
                                }

                                changed = true;
                                break;
                            }
                        }
                    }
                }

                bool Synchronized(Region r) => exchangesBefore[r.End + 1] != exchangesBefore[r.Start];

                List<Region> roots = [];
                Stack<Region> open = new();

                foreach (Region region in list.Where(Synchronized).OrderBy(r => r.Start).ThenByDescending(r => r.End))
                {
                    while (open.Count != 0 && open.Peek().End < region.Start)
                    {
                        open.Pop();
                    }

                    (open.Count != 0 ? open.Peek().Children : roots).Add(region);
                    _regionStarts.Add(region.Start);
                    open.Push(region);
                }

                return roots;
            }

            private void EmitRegion(Region region)
            {
                Array.Clear(_slotValue);

                BasicBlock head = Append();
                EmitRange(region.Start, region.End, region.Children, false);

                // 有线程的 pc 还在循环里就再来一轮
                Operand inside = Emit(Instruction.LogicalAnd, Emit(Instruction.CompareGreaterOrEqual, _pc, Const(region.Start)), Emit(Instruction.CompareLessOrEqual, _pc, Const(region.End)));
                Jump(Instruction.BranchIfTrue, head, EmitAlive(inside));
                Append();
                Array.Clear(_slotValue);
            }

            private Operand EmitAlive(Operand mine)
            {
                int memory = Memory(ref _aliveMemory, "s2a_warp_alive", 2);

                Set(_aliveTurn, Emit(Instruction.Add, _aliveTurn, Const(1)));
                Operand index = Emit(Instruction.BitwiseAnd, _aliveTurn, Const(1));
                BasicBlock from = Current;
                Append();
                StoreShared(memory, index, _aliveTurn);
                BasicBlock join = Append();
                SkipUnless(from, mine, join);
                Barrier();

                return Emit(Instruction.CompareEqual, LoadShared(memory, index), _aliveTurn);
            }

            private static void SkipUnless(BasicBlock from, Operand condition, BasicBlock target)
            {
                from.Operations.AddLast(new Operation(Instruction.BranchIfFalse, Label(), condition));
                from.Branch = target;
            }

            // ---- 块序 ----

            private void EmitRange(int start, int end, List<Region> regions, bool topLevel)
            {
                int region = 0;

                for (int i = start; i <= end;)
                {
                    if (region < regions.Count && regions[region].Start == i)
                    {
                        EmitRegion(regions[region]);
                        i = regions[region++].End + 1;
                        continue;
                    }

                    if (!_reachable[i])
                    {
                        i++;
                        continue;
                    }

                    bool all = topLevel && IsEveryoneAt(i);
                    int limit = region < regions.Count ? regions[region].Start - 1 : end;

                    if (_exchange[i] != null && !CanStayInSegment(i, all))
                    {
                        EmitSite(i, all);
                        i++;
                        continue;
                    }

                    int last = i;
                    ReserveInSegment(i);

                    while (last + 1 <= limit && (_exchange[last + 1] == null || !_reachable[last + 1] || CanStayInSegment(last + 1, topLevel && IsEveryoneAt(last + 1))))
                    {
                        ReserveInSegment(++last);
                    }

                    EmitSegment(i, last, all, topLevel);
                    i = last + 1;
                }
            }

            // 顶层：没有哪条边从 i 前面跳过 i，就是人人都在这里
            private bool IsEveryoneAt(int i)
            {
                _crossed ??= FindCrossed();

                return !_crossed[i];
            }

            private bool[] _crossed;

            private bool[] FindCrossed()
            {
                int[] delta = new int[_source.Length + 2];

                for (int i = 0; i < _source.Length; i++)
                {
                    if (!_reachable[i])
                    {
                        continue;
                    }

                    bool exits = _source[i].Next == null && _source[i].Branch == null;

                    foreach (int target in new[] { _source[i].Next?.Index ?? -1, _source[i].Branch?.Index ?? -1, exits ? _end : -1 })
                    {
                        if (target > i + 1)
                        {
                            delta[i + 1]++;
                            delta[target]--;
                        }
                    }
                }

                bool[] crossed = new bool[_source.Length];
                int depth = 0;

                for (int i = 0; i < crossed.Length; i++)
                {
                    depth += delta[i];
                    crossed[i] = depth != 0;
                }

                return crossed;
            }

            // 不用同步的交换：人人都在时的活跃车道、常数、已经发布过的值
            private bool CanStayInSegment(int i, bool all)
            {
                Operation operation = _exchange[i];

                return operation.Inst switch
                {
                    Instruction.Ballot => operation.Index != 0 || (all && IsTrue(operation.GetSource(0))),
                    Instruction.Shuffle or Instruction.ShuffleXor or Instruction.ShuffleDown or Instruction.ShuffleUp =>
                        operation.GetSource(0).Type == OperandType.Constant || FindSlot(operation.GetSource(0)) >= 0,
                    _ => false,
                };
            }

            private static bool IsTrue(Operand operand)
            {
                return operand.Type == OperandType.Constant && operand.Value != 0;
            }

            private readonly Dictionary<int, int> _segmentSlots = new();

            private void ReserveInSegment(int i)
            {
                Operation operation = _exchange[i];

                if (operation != null && _reachable[i] && operation.Inst != Instruction.Ballot && operation.GetSource(0).Type != OperandType.Constant)
                {
                    int slot = FindSlot(operation.GetSource(0));
                    _segmentSlots[i] = slot;
                    _slotRead[slot] = true;
                }
            }

            private int FindSlot(Operand value)
            {
                if (_reassigned.Contains(value))
                {
                    return -1;
                }

                for (int slot = 0; slot < _slots; slot++)
                {
                    if (_slotValue[slot] != null && IsSame(_slotValue[slot], value))
                    {
                        return slot;
                    }
                }

                return -1;
            }

            private static bool IsSame(Operand a, Operand b)
            {
                return a == b || (a.Type == OperandType.ConstantBuffer && b.Type == OperandType.ConstantBuffer && a.Value == b.Value);
            }

            // [start, end] 里没有要同步的地方：原样，只改进口和出口
            private void EmitSegment(int start, int end, bool all, bool topLevel)
            {
                BasicBlock[] copies = new BasicBlock[end - start + 1];

                for (int i = 0; i < copies.Length; i++)
                {
                    copies[i] = new BasicBlock();
                }

                BasicBlock exit = new();

                if (!all)
                {
                    List<int> entries = [];

                    for (int i = start; i <= end; i++)
                    {
                        if (_reachable[i] && (i == 0 || _source[i].Predecessors.Any(p => _reachable[p.Index] && (p.Index < start || p.Index > end || (p.Index >= i && _regionStarts.Contains(i))))))
                        {
                            entries.Add(i);
                        }
                    }

                    if (entries.Count == 0)
                    {
                        return;   // 到不了
                    }

                    Append();
                    Operand here = null;
                    Operand[] at = new Operand[entries.Count];

                    for (int e = 0; e < entries.Count; e++)
                    {
                        at[e] = Emit(Instruction.CompareEqual, _pc, Const(entries[e]));
                        here = here == null ? at[e] : Emit(Instruction.LogicalOr, here, at[e]);
                    }

                    Jump(Instruction.BranchIfFalse, exit, here);

                    for (int e = entries.Count - 1; e >= 0; e--)
                    {
                        if (e == 0 && entries[0] == start)
                        {
                            break;
                        }

                        Append();

                        if (e == 0)
                        {
                            Jump(Instruction.Branch, copies[entries[0] - start]);
                        }
                        else
                        {
                            Jump(Instruction.BranchIfTrue, copies[entries[e] - start], at[e]);
                        }
                    }
                }

                for (int i = start; i <= end; i++)
                {
                    BasicBlock copy = copies[i - start];

                    if (_out.Count != 0 && !EndsWithJump(Current))
                    {
                        Current.Next = copy;
                    }

                    _out.Add(copy);

                    BasicBlock source = _source[i];

                    if (_exchange[i] != null)
                    {
                        if (_reachable[i])
                        {
                            EmitInSegment(i);
                        }
                    }
                    else
                    {
                        while (source.Operations.First != null)
                        {
                            LinkedListNode<INode> node = source.Operations.First;
                            source.Operations.RemoveFirst();

                            if (node.Value is Operation { Inst: Instruction.Comment })
                            {
                                continue;
                            }

                            copy.Operations.AddLast(node);
                        }
                    }

                    Operation last = Current.GetLastOp() as Operation;
                    Operand condition = null;
                    bool whenTrue = false;

                    if (last?.Inst is Instruction.Branch or Instruction.BranchIfTrue or Instruction.BranchIfFalse or Instruction.Return or Instruction.Discard)
                    {
                        Current.Operations.RemoveLast();

                        if (last.Inst is Instruction.BranchIfTrue or Instruction.BranchIfFalse)
                        {
                            condition = last.GetSource(0);
                            whenTrue = last.Inst == Instruction.BranchIfTrue;
                        }
                    }

                    int next = source.Next?.Index ?? -1;
                    int branch = source.Branch?.Index ?? -1;

                    if (next < 0 && branch < 0)
                    {
                        branch = _end;
                    }

                    if (condition == null && branch >= 0)
                    {
                        next = -1;
                    }

                    // 全组一起转的循环，回头的边都等到本轮末尾，哪怕头就在本段里
                    bool branchInside = branch >= start && branch <= end && !(branch <= i && _regionStarts.Contains(branch));
                    bool nextInside = next >= start && next <= end;

                    if (condition != null && !branchInside && !nextInside)
                    {
                        Set(_pc, Emit(Instruction.ConditionalSelect, condition, Const(whenTrue ? branch : next), Const(whenTrue ? next : branch)));
                    }
                    else
                    {
                        if (branch >= 0 && !branchInside)
                        {
                            Set(_pc, Const(branch));   // 不跳的线程还在段里，出段时会重记
                        }
                        else if (next >= 0 && !nextInside)
                        {
                            Set(_pc, Const(next));
                        }

                        BasicBlock target = branch < 0 ? null : branchInside ? copies[branch - start] : exit;

                        if (target != null && !(condition == null && (branch == i + 1 || (target == exit && i == end))))
                        {
                            Jump(condition == null ? Instruction.Branch : last.Inst, target, condition);
                        }
                    }
                }

                if (!EndsWithJump(Current))
                {
                    Current.Next = exit;
                }

                _out.Add(exit);
            }

            private void EmitInSegment(int i)
            {
                Operation operation = _exchange[i];
                Operand dest = operation.Dest;

                if (dest == null)
                {
                    return;
                }

                if (operation.Inst == Instruction.Ballot)
                {
                    Set(dest, operation.Index != 0 ? Const(0) : EmitExistingLanes());
                }
                else if (operation.GetSource(0).Type == OperandType.Constant)
                {
                    Set(dest, operation.GetSource(0));
                }
                else
                {
                    Set(dest, LoadShared(_valueMemory, EmitSlotIndex(_segmentSlots[i], operation)));
                }

                Release(operation);
            }

            private Operand EmitSlotIndex(int slot, Operation operation)
            {
                Operand index = operation.GetSource(1);
                Operand from = operation.Inst switch
                {
                    Instruction.ShuffleXor => Emit(Instruction.BitwiseExclusiveOr, _lane, index),
                    Instruction.ShuffleDown => Emit(Instruction.Add, _lane, index),
                    Instruction.ShuffleUp => Emit(Instruction.Subtract, _lane, index),
                    _ => index,
                };

                Operand word = Emit(Instruction.BitwiseOr, _warpBase, Emit(Instruction.BitwiseAnd, from, Const(31)));

                return slot == 0 ? word : Emit(Instruction.Add, word, Const(slot * _paddedThreads));
            }

            // 末尾不满的 warp 只有前几道存在
            private Operand EmitExistingLanes()
            {
                if ((_threads & 31) == 0)
                {
                    return Const(-1);
                }

                return Emit(Instruction.ConditionalSelect, Emit(Instruction.CompareEqual, _warp, Const(_warps - 1)), Const((1 << (_threads & 31)) - 1), Const(-1));
            }

            // ---- 同步处 ----

            private static void Release(Operation operation)
            {
                for (int s = 0; s < operation.SourcesCount; s++)
                {
                    operation.SetSource(s, Const(0));
                }
            }

            private void Zero(Operand operand)
            {
                if (operand?.Type == OperandType.LocalVariable && _isZeroed.Add(operand))
                {
                    _zeroed.Add(operand);
                }
            }

            private void EmitSite(int i, bool all)
            {
                Operation operation = _exchange[i];
                Operand dest = operation.Dest;

                if (!all)
                {
                    Zero(dest);

                    for (int s = 0; s < operation.SourcesCount; s++)
                    {
                        Zero(operation.GetSource(s));
                    }
                }

                Append();
                Operand here = all ? null : Emit(Instruction.CompareEqual, _pc, Const(i));
                List<Action> results = [];

                if (IsHelperCall(_funcs, operation))
                {
                    Operand[] sources = new Operand[operation.SourcesCount];
                    Operand first = Local(), second = Local();

                    for (int s = 0; s < sources.Length; s++)
                    {
                        sources[s] = operation.GetSource(s);
                    }

                    // 车道号与 warp 的块起点（InstEmitAmpereTensor.AHmma：线程序号 >> 5 << 8）重算：不活跃的线程没算过
                    sources[1] = _lane;
                    sources[2] = Emit(Instruction.ShiftLeft, _warp, Const(8));
                    Operand secondDest = sources[^1];
                    sources[^1] = second;
                    _funcs[sources[0].Value].S2AWorkgroupBarrier = true;
                    Add(new Operation(Instruction.Call, 0, first, sources));
                    Array.Clear(_slotRead);   // 里面有屏障
                    results.Add(() => { if (dest != null) { Set(dest, first); } Set(secondDest, second); });
                }
                else if (operation.Inst is Instruction.Barrier or Instruction.SubgroupBarrier)
                {
                    Barrier();
                }
                else if (operation.Inst is Instruction.Ballot or Instruction.VoteAny or Instruction.VoteAll or Instruction.VoteAllEqual)
                {
                    EmitVote(operation, here, results);
                }
                else
                {
                    int slot = -1;

                    for (int s = 0; s < _slots && slot < 0; s++)
                    {
                        int candidate = (_nextSlot + s) % _slots;
                        slot = _slotRead[candidate] ? -1 : candidate;
                    }

                    if (slot < 0)
                    {
                        slot = _nextSlot;
                        Barrier();
                    }

                    _nextSlot = (slot + 1) % _slots;
                    _slotValue[slot] = operation.GetSource(0);

                    int memory = Memory(ref _valueMemory, "s2a_warp_xchg", _slots * _paddedThreads);
                    StoreShared(memory, slot == 0 ? _flat : Emit(Instruction.Add, _flat, Const(slot * _paddedThreads)), operation.GetSource(0));
                    Barrier();
                    _slotRead[slot] = true;
                    results.Add(() => { if (dest != null) { Set(dest, LoadShared(memory, EmitSlotIndex(slot, operation))); } });
                }

                // 只有活跃的线程要结果：别的线程可能还留着上一轮的
                if (here != null)
                {
                    BasicBlock from = Current;
                    Append();
                    results.ForEach(r => r());
                    Set(_pc, Const(i + 1));
                    SkipUnless(from, here, Append());
                }
                else
                {
                    results.ForEach(r => r());
                    Set(_pc, Const(i + 1));
                }

                Release(operation);
            }

            private void EmitVote(Operation operation, Operand here, List<Action> results)
            {
                int memory = Memory(ref _voteMemory, "s2a_warp_vote", _warps * 6);
                Operand condition = operation.GetSource(0);
                bool isTrue = IsTrue(condition);
                bool needsActive = operation.Inst is Instruction.VoteAll or Instruction.VoteAllEqual;
                Operand bit = Emit(Instruction.ShiftLeft, Const(1), _lane);
                Operand first = Emit(Instruction.Multiply, _warp, Const(6));

                Operand Word(Operand turn, int which)
                {
                    Operand index = Emit(Instruction.Add, first, Emit(Instruction.ShiftLeft, turn, Const(1)));

                    return which == 0 ? index : Emit(Instruction.Add, index, Const(which));
                }

                Operand Contribution(Operand value)
                {
                    Operand mine = value == null ? bit : Emit(Instruction.ConditionalSelect, value, bit, Const(0));

                    return here == null ? mine : Emit(Instruction.ConditionalSelect, here, mine, Const(0));
                }

                void Or(Operand index, Operand value)
                {
                    Add(new Operation(Instruction.AtomicOr, StorageKind.SharedMemory, Local(), Const(memory), index, value));
                }

                Operand votes = Word(_voteTurn, 0);
                Or(votes, Contribution(isTrue ? null : condition));
                Operand active = null;

                if (needsActive && here != null)
                {
                    active = Word(_voteTurn, 1);
                    Or(active, Contribution(null));
                }

                Barrier();
                Operand mask = LoadShared(memory, votes);
                Operand activeMask = needsActive ? (active != null ? LoadShared(memory, active) : EmitExistingLanes()) : null;

                Operand previous = Emit(Instruction.ConditionalSelect, Emit(Instruction.CompareEqual, _voteTurn, Const(0)), Const(2), Emit(Instruction.Subtract, _voteTurn, Const(1)));
                BasicBlock from = Current;
                Operand isFirstLane = Emit(Instruction.CompareEqual, _lane, Const(0));
                Append();
                StoreShared(memory, Word(previous, 0), Const(0));
                StoreShared(memory, Word(previous, 1), Const(0));
                SkipUnless(from, isFirstLane, Append());
                Set(_voteTurn, Emit(Instruction.ConditionalSelect, Emit(Instruction.CompareEqual, _voteTurn, Const(2)), Const(0), Emit(Instruction.Add, _voteTurn, Const(1))));

                Operand dest = operation.Dest;

                if (dest != null)
                {
                    results.Add(() => Set(dest, operation.Inst switch
                    {
                        Instruction.Ballot => mask,
                        Instruction.VoteAny => Emit(Instruction.CompareNotEqual, mask, Const(0)),
                        Instruction.VoteAll => Emit(Instruction.CompareEqual, mask, activeMask),
                        _ => Emit(Instruction.LogicalOr, Emit(Instruction.CompareEqual, mask, activeMask), Emit(Instruction.CompareEqual, mask, Const(0))),
                    }));
                }
            }

            private static bool[] FindReachable(BasicBlock[] blocks)
            {
                bool[] reachable = new bool[blocks.Length];
                Stack<BasicBlock> stack = new();
                stack.Push(blocks[0]);
                reachable[0] = true;

                while (stack.TryPop(out BasicBlock block))
                {
                    foreach (BasicBlock target in new[] { block.Next, block.Branch })
                    {
                        if (target != null && !reachable[target.Index])
                        {
                            reachable[target.Index] = true;
                            stack.Push(target);
                        }
                    }
                }

                return reachable;
            }
        }
    }
}
