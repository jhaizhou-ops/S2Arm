using Ryujinx.Graphics.Shader.Decoders;
using Ryujinx.Graphics.Shader.IntermediateRepresentation;
using Ryujinx.Graphics.Shader.Translation;
using System.Collections.Generic;
using static Ryujinx.Graphics.Shader.Instructions.InstEmitHelper;
using static Ryujinx.Graphics.Shader.IntermediateRepresentation.OperandHelper;

namespace Ryujinx.Graphics.Shader.Instructions
{
    static partial class InstEmit
    {
        public static void Fswzadd(EmitterContext context)
        {
            InstFswzadd op = context.GetOp<InstFswzadd>();

            Operand srcA = GetSrcReg(context, op.SrcA);
            Operand srcB = GetSrcReg(context, op.SrcB);
            Operand dest = GetDest(op.Dest);

            context.Copy(dest, context.FPSwizzleAdd(srcA, srcB, op.PnWord));

            InstEmitAluHelper.SetFPZnFlags(context, dest, op.WriteCC);
        }

        public static void Shfl(EmitterContext context)
        {
            InstShfl op = context.GetOp<InstShfl>();

            Operand pred = Register(op.DestPred, RegisterType.Predicate);

            Operand srcA = GetSrcReg(context, op.SrcA);

            Operand srcB = op.BFixShfl ? Const(op.SrcBImm) : GetSrcReg(context, op.SrcB);
            Operand srcC = op.CFixShfl ? Const(op.SrcCImm) : GetSrcReg(context, op.SrcC);

            // Maxwell's four-lane BFLY exchange is a pixel-quad operation in a
            // fragment shader. Do not require fragment-stage subgroup support
            // for the constant horizontal/vertical quad-neighbour forms.
            if (context.TranslatorContext.Stage == ShaderStage.Fragment &&
                context.TranslatorContext.Options.TargetLanguage == TargetLanguage.Spirv &&
                op.ShflMode == ShflMode.Bfly && op.BFixShfl && op.CFixShfl &&
                op.SrcCImm == 0x1c03 && op.SrcBImm is 1 or 2 && IsQuadUniformPrefix(context))
            {
                Operand result = EmitFragmentQuadExchange(context, srcA, op.SrcBImm == 2);
                context.Copy(GetDest(op.Dest), result);
                context.Copy(pred, Const(IrConsts.True));
                return;
            }

            (Operand res, Operand valid) = op.ShflMode switch
            {
                ShflMode.Idx => context.Shuffle(srcA, srcB, srcC),
                ShflMode.Up => context.ShuffleUp(srcA, srcB, srcC),
                ShflMode.Down => context.ShuffleDown(srcA, srcB, srcC),
                ShflMode.Bfly => context.ShuffleXor(srcA, srcB, srcC),
                _ => (null, null),
            };

            context.Copy(GetDest(op.Dest), res);
            context.Copy(pred, valid);
        }

        private static bool IsQuadUniformPrefix(EmitterContext context)
        {
            // Derivatives are undefined under non-uniform control flow. Do not
            // change a legal divergent SHFL into a derivative. Prove all control
            // decisions in the emitted prefix uniform, rather than guessing from
            // a constant shuffle mask. Reject calls and relevant loops conservatively.
            if (context.IsNonMain || context.CurrBlock == null) return false;

            // A loop elsewhere in the function does not make this exchange
            // divergent. Reject a cycle that can revisit the current block;
            // already-emitted backedges are independently rejected by Route.
            HashSet<Block> visitedBlocks = new() { context.CurrBlock };
            Stack<Block> pendingBlocks = new(context.CurrBlock.Successors);
            while (pendingBlocks.TryPop(out Block block))
            {
                if (block == context.CurrBlock) return false;
                if (!visitedBlocks.Add(block)) continue;
                foreach (Block successor in block.Successors) pendingBlocks.Push(successor);
            }

            HashSet<object> state = new();
            Dictionary<Operand, HashSet<object>> incoming = new();
            HashSet<Operand> labels = new();
            object Key(Operand value) => value.Type == OperandType.Register ? value.Value : value;
            bool Uniform(Operand value) => value.Type is OperandType.Constant or OperandType.ConstantBuffer || state.Contains(Key(value));
            bool Route(Operand label)
            {
                if (label == null || labels.Contains(label)) return false;
                if (incoming.TryGetValue(label, out HashSet<object> previous)) previous.IntersectWith(state);
                else incoming.Add(label, new HashSet<object>(state));
                return true;
            }

            for (int index = 0; index < context.OperationsCount; index++)
            {
                Operation operation = context.GetOperation(index);
                Instruction inst = operation.Inst & Instruction.Mask;
                if (inst == Instruction.MarkLabel)
                {
                    labels.Add(operation.Dest);
                    if (incoming.TryGetValue(operation.Dest, out HashSet<object> joined))
                    {
                        if (state == null) state = new HashSet<object>(joined);
                        else state.IntersectWith(joined);
                    }
                    continue;
                }
                if (state == null) continue;
                if (inst is Instruction.BranchIfFalse or Instruction.BranchIfTrue)
                {
                    if (!Uniform(operation.GetSource(0)))
                    {
                        // A completed predicated straight-line region has
                        // reconverged before this exchange. Do not infer this
                        // for nested control flow, calls, exits or open regions.
                        int join = -1;
                        for (int next = index + 1; next < context.OperationsCount; next++)
                        {
                            Operation candidate = context.GetOperation(next);
                            Instruction candidateInst = candidate.Inst & Instruction.Mask;
                            if (candidateInst == Instruction.MarkLabel && candidate.Dest == operation.Dest)
                            {
                                join = next;
                                break;
                            }
                            if (candidateInst is Instruction.MarkLabel or Instruction.Branch or
                                Instruction.BranchIfFalse or Instruction.BranchIfTrue or Instruction.Call or
                                Instruction.Return or Instruction.Discard or Instruction.LoopBreak or Instruction.LoopContinue)
                                return false;
                        }
                        if (join < 0) return false;

                        // Even a constant written in only some lanes is not
                        // uniform after the join. Preserve only untouched facts.
                        for (int next = index + 1; next < join; next++)
                        {
                            Operation candidate = context.GetOperation(next);
                            for (int dest = 0; dest < candidate.DestsCount; dest++)
                                state.Remove(Key(candidate.GetDest(dest)));
                        }
                        index = join - 1;
                        continue;
                    }
                    if (!Route(operation.Dest)) return false;
                    continue;
                }
                if (inst == Instruction.Branch)
                {
                    if (!Route(operation.Dest)) return false;
                    state = null;
                    continue;
                }
                if (inst is Instruction.Call or Instruction.Discard or Instruction.LoopBreak or Instruction.LoopContinue) return false;
                if (inst == Instruction.Return) { state = null; continue; }

                bool uniform = inst == Instruction.Load
                    ? operation.StorageKind == StorageKind.ConstantBuffer
                    : inst is Instruction.Copy or Instruction.Add or Instruction.Subtract or Instruction.Multiply or
                        Instruction.BitwiseAnd or Instruction.BitwiseOr or Instruction.BitwiseExclusiveOr or Instruction.BitwiseNot or
                        Instruction.ShiftLeft or Instruction.ShiftRightS32 or Instruction.ShiftRightU32 or
                        Instruction.BitfieldExtractS32 or Instruction.BitfieldExtractU32 or Instruction.BitfieldInsert or
                        Instruction.CompareEqual or Instruction.CompareNotEqual or Instruction.CompareLess or Instruction.CompareLessOrEqual or
                        Instruction.CompareGreater or Instruction.CompareGreaterOrEqual or Instruction.CompareLessU32 or
                        Instruction.CompareLessOrEqualU32 or Instruction.CompareGreaterU32 or Instruction.CompareGreaterOrEqualU32 or
                        Instruction.LogicalAnd or Instruction.LogicalOr or Instruction.LogicalExclusiveOr or Instruction.LogicalNot or
                        Instruction.ConditionalSelect or Instruction.Negate or Instruction.Absolute or Instruction.Floor or
                        Instruction.ConvertFP32ToS32 or Instruction.ConvertFP32ToU32 or Instruction.ConvertS32ToFP32 or Instruction.ConvertU32ToFP32;
                for (int source = 0; uniform && source < operation.SourcesCount; source++) uniform &= Uniform(operation.GetSource(source));
                for (int dest = 0; dest < operation.DestsCount; dest++)
                {
                    object key = Key(operation.GetDest(dest));
                    if (uniform) state.Add(key);
                    else state.Remove(key);
                }
            }
            return state != null;
        }

        private static Operand EmitFragmentQuadExchange(EmitterContext context, Operand value, bool vertical)
        {
            // A raw float derivative is not a bitwise shuffle: cancellation,
            // denormals, infinities and NaN payloads would corrupt register bits.
            // Exchange two unsigned 16-bit halves instead. Their conversion,
            // difference and reconstruction are exact in binary32 (<= 65535).
            Operand coord = context.Load(StorageKind.Input, IoVariable.FragmentCoord, null, Const(vertical ? 1 : 0));
            Operand parity = context.BitwiseAnd(context.FP32ConvertToS32(context.FPFloor(coord)), Const(1));
            Operand sign = context.ConditionalSelect(parity, ConstF(-1f), ConstF(1f));

            Operand ExchangeHalf(Operand half)
            {
                Operand floating = context.IConvertU32ToFP32(half);
                Operand difference = context.Add(vertical ? Instruction.Ddy : Instruction.Ddx, Local(), floating);
                Operand exchanged = context.FPAdd(floating, context.FPMultiply(sign, difference));
                return context.FP32ConvertToU32(exchanged);
            }

            Operand low = ExchangeHalf(context.BitwiseAnd(value, Const(0xffff)));
            Operand high = ExchangeHalf(context.ShiftRightU32(value, Const(16)));
            return context.BitwiseOr(low, context.ShiftLeft(high, Const(16)));
        }

        public static void Vote(EmitterContext context)
        {
            InstVote op = context.GetOp<InstVote>();

            Operand pred = GetPredicate(context, op.SrcPred, op.SrcPredInv);
            Operand res = EmitVote(context, op.VoteMode, pred);

            if (res != null)
            {
                context.Copy(Register(op.VpDest, RegisterType.Predicate), res);
            }
            else
            {
                context.TranslatorContext.GpuAccessor.Log($"Invalid vote operation: {op.VoteMode}.");
            }

            if (op.Dest != RegisterConsts.RegisterZeroIndex)
            {
                context.Copy(GetDest(op.Dest), EmitBallot(context, pred));
            }
        }

        private static Operand EmitVote(EmitterContext context, VoteMode voteMode, Operand pred)
        {
            int subgroupSize = context.TranslatorContext.GpuAccessor.QueryHostSubgroupSize();

            if (subgroupSize <= 32)
            {
                return voteMode switch
                {
                    VoteMode.All => context.VoteAll(pred),
                    VoteMode.Any => context.VoteAny(pred),
                    VoteMode.Eq => context.VoteAllEqual(pred),
                    _ => null,
                };
            }

            // Emulate vote with ballot masks.
            // We do that when the GPU thread count is not 32,
            // since the shader code assumes it is 32.
            // allInvocations => ballot(pred) == ballot(true),
            // anyInvocation => ballot(pred) != 0,
            // allInvocationsEqual => ballot(pred) == balot(true) || ballot(pred) == 0
            Operand ballotMask = EmitBallot(context, pred);

            Operand AllTrue() => context.ICompareEqual(ballotMask, EmitBallot(context, Const(IrConsts.True)));

            return voteMode switch
            {
                VoteMode.All => AllTrue(),
                VoteMode.Any => context.ICompareNotEqual(ballotMask, Const(0)),
                VoteMode.Eq => context.BitwiseOr(AllTrue(), context.ICompareEqual(ballotMask, Const(0))),
                _ => null,
            };
        }

        private static Operand EmitBallot(EmitterContext context, Operand pred)
        {
            int subgroupSize = context.TranslatorContext.GpuAccessor.QueryHostSubgroupSize();

            if (subgroupSize <= 32)
            {
                return context.Ballot(pred, 0);
            }
            else if (subgroupSize == 64)
            {
                // TODO: Add support for vector destination and do that with a single operation.

                Operand laneId = context.Load(StorageKind.Input, IoVariable.SubgroupLaneId);
                Operand low = context.Ballot(pred, 0);
                Operand high = context.Ballot(pred, 1);

                return context.ConditionalSelect(context.BitwiseAnd(laneId, Const(32)), high, low);
            }
            else
            {
                // TODO: Add support for vector destination and do that with a single operation.

                Operand laneId = context.Load(StorageKind.Input, IoVariable.SubgroupLaneId);
                Operand element = context.ShiftRightU32(laneId, Const(5));

                Operand res = context.Ballot(pred, 0);
                res = context.ConditionalSelect(
                    context.ICompareEqual(element, Const(1)),
                    context.Ballot(pred, 1), res);
                res = context.ConditionalSelect(
                    context.ICompareEqual(element, Const(2)),
                    context.Ballot(pred, 2), res);
                res = context.ConditionalSelect(
                    context.ICompareEqual(element, Const(3)),
                    context.Ballot(pred, 3), res);

                return res;
            }
        }
    }
}
