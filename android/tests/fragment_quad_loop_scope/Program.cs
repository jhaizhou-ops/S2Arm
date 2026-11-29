using System;
using System.Linq;
using System.Reflection;
using System.Collections.Generic;
using System.Text.Json;
using S2A.DirectCompiler;
static class LoopScopeRegression
{
 static readonly Type Fixtures=Assembly.Load("S2A.DirectCompiler.Tests").GetType("Program",true)!;
 static object Call(string name,params (string name,object value)[] pairs){var m=Fixtures.GetMethod(name,BindingFlags.NonPublic|BindingFlags.Static)!;var map=pairs.ToDictionary(x=>x.name,x=>x.value);try{return m.Invoke(null,m.GetParameters().Select(p=>map.TryGetValue(p.Name!,out var v)?v:p.HasDefaultValue?p.DefaultValue:throw new Exception("missing fixture parameter")).ToArray())!;}catch(TargetInvocationException e){throw e.InnerException!;}}
 static int Slot(int oi)=>oi/3*4+oi%3+1;
 static ulong Bra(int from,int to,int pred)=>0xE240000000000000UL|((ulong)((Slot(to)-Slot(from)-1)*8&0xFFFFFF)<<20)|((ulong)pred<<16)|0xFUL;
 static ulong Shfl(int index)=>0xef10000000000000UL|(7UL<<48)|(0x1c03UL<<34)|(3UL<<30)|(1UL<<29)|(1UL<<28)|((ulong)index<<20)|(7UL<<16);
 static byte[] Compile(bool loop,bool encloses,bool predicated,bool priorPredicatedWrite=false,bool taintedShufflePredicate=false,int exchangeIndex=1){
  var profile=(byte[])Call("ProfileJson");
  var vs=(byte[])Call("Guest",("fragment",false),("ops",new[]{(ulong)Call("Ald",("location",0)),(ulong)Call("Ast",("location",0))}));
  var ops=new List<ulong>{(ulong)Call("Ald",("location",0))};
  const ulong PredFromR0=0x3660000000000000UL|(5UL<<49)|(7UL<<39)|(7UL<<16)|7UL;
  if(priorPredicatedWrite){
   ops.Add((ulong)Call("Fadd32i",("dest",1),("value",0f)));
   ops.Add(PredFromR0);
   ops.Add((ulong)Call("Fadd32i",("dest",1),("value",1f))&~(7UL<<16));
   if(taintedShufflePredicate)ops.Add(PredFromR0|(1UL<<8));
  }
  if(predicated)ops.Add(PredFromR0);
  int shuffle=ops.Count;ops.Add(predicated||taintedShufflePredicate?Shfl(exchangeIndex)&~(7UL<<16):Shfl(exchangeIndex));
  ops.Add((ulong)Call("Fadd32i",("dest",1),("value",0f)));ops.Add((ulong)Call("Fadd32i",("dest",2),("value",0f)));ops.Add((ulong)Call("Fadd32i",("dest",3),("value",1f)));
  if(loop){int condition=ops.Count;ops.Add(PredFromR0);ops.Add(Bra(ops.Count,encloses?shuffle:condition,0));}
  var fs=(byte[])Call("Guest",("fragment",true),("ops",ops.ToArray()),("reads",new[]{0}));
  var request=(byte[])Call("RequestJson",("profile",profile),("kind","graphics"),("session",1UL),("generation",1UL),("requestId","neutral-quad-loop-scope"),("vs",vs),("fs",fs));
  using var envelope=JsonDocument.Parse(DirectShaderCompiler.Compile(request));using var content=JsonDocument.Parse((byte[])Call("Content",("document",envelope)));
  return content.RootElement.GetProperty("stages").EnumerateArray().Single(s=>s.GetProperty("stage").GetString()=="fs").GetProperty("spirv").GetBytesFromBase64();
 }
 static HashSet<uint> Opcodes(byte[] data){var w=System.Runtime.InteropServices.MemoryMarshal.Cast<byte,uint>(data);var ops=new HashSet<uint>();for(int i=5;i<w.Length;){uint n=w[i]>>16;if(n==0||i+n>w.Length)throw new Exception("invalid SPIR-V");ops.Add(w[i]&65535);i+=(int)n;}return ops;}
 static bool HasGroup(HashSet<uint> ops)=>ops.Any(x=>x>=333&&x<=366);
 public static int Main(string[] args){var failures=new List<string>();
  var future=Compile(true,false,false);var ops=Opcodes(future);if(HasGroup(ops)||!ops.Contains(210))failures.Add("unrelated_future_loop_blocks_quad_lowering");
  if(!HasGroup(Opcodes(Compile(true,true,false))))failures.Add("enclosing_loop_was_unsafely_lowered");
  if(!HasGroup(Opcodes(Compile(true,false,true))))failures.Add("varying_predicate_was_unsafely_lowered");
  if(HasGroup(Opcodes(Compile(false,false,false))))failures.Add("straightline_quad_not_lowered");
  var reconverged=new[]{Compile(false,false,false,true,false,1),Compile(false,false,false,true,false,2)};
  if(reconverged.Any(code=>HasGroup(Opcodes(code))))failures.Add("closed_predicated_write_blocks_quad_lowering");
  if(!HasGroup(Opcodes(Compile(false,false,false,true,true))))failures.Add("divergent_write_was_incorrectly_marked_uniform");
  if(args.Length==2&&args[0]=="--output"){System.IO.Directory.CreateDirectory(args[1]);System.IO.File.WriteAllBytes(System.IO.Path.Combine(args[1],"future-loop.spv"),future);for(int i=0;i<2;i++)System.IO.File.WriteAllBytes(System.IO.Path.Combine(args[1],"reconverged-"+(i+1)+".spv"),reconverged[i]);}
  Console.WriteLine(JsonSerializer.Serialize(new{cases=6,failures}));return failures.Count==0?0:1;
 }
}
