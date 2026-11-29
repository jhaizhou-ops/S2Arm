using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using S2A.DirectCompiler;

internal static class VaryingRegression
{
    private static readonly Type Fixtures = Assembly.Load("S2A.DirectCompiler.Tests").GetType("Program", throwOnError:true)!;
    private static object Invoke(string name, params (string name, object value)[] values)
    {
        var method = Fixtures.GetMethod(name, BindingFlags.NonPublic | BindingFlags.Static)!;
        var given = values.ToDictionary(x => x.name, x => x.value);
        var arguments = method.GetParameters().Select(p => given.TryGetValue(p.Name!, out var value) ? value : p.HasDefaultValue ? p.DefaultValue : throw new InvalidOperationException("missing fixture argument " + p.Name)).ToArray();
        try { return method.Invoke(null, arguments)!; }
        catch (TargetInvocationException e) { throw e.InnerException!; }
    }
    private static Dictionary<uint,string> CompileInterface(int written, int consumed, out Dictionary<uint,string> fragmentInputs)
    {
        var profile = (byte[])Invoke("ProfileJson");
        ulong store = (ulong)Invoke("Ast", ("location", written));
        ulong load = (ulong)Invoke("Ald", ("location", consumed));
        var vs = (byte[])Invoke("Guest", ("fragment", false), ("ops", new[] {store}));
        var fs = (byte[])Invoke("Guest", ("fragment", true), ("ops", new[] {load}), ("reads", new[] {consumed}));
        var request = (byte[])Invoke("RequestJson", ("profile", profile), ("kind", "graphics"), ("session", 1UL), ("generation", 1UL), ("requestId", "actual-linked-varying-regression"), ("vs", vs), ("fs", fs));
        using var envelope = JsonDocument.Parse(DirectShaderCompiler.Compile(request));
        using var content = JsonDocument.Parse((byte[])Invoke("Content", ("document", envelope)));
        var stages = content.RootElement.GetProperty("stages").EnumerateArray().ToArray();
        JsonElement vertex = stages.Single(x => x.GetProperty("stage").GetString() == "vs");
        JsonElement fragment = stages.Single(x => x.GetProperty("stage").GetString() == "fs");
        fragmentInputs = (Dictionary<uint,string>)Invoke("ShaderInterface", ("stage", fragment), ("storage", 1U));
        return (Dictionary<uint,string>)Invoke("ShaderInterface", ("stage", vertex), ("storage", 3U));
    }
    public static int Main()
    {
        var failures = new List<string>();
        var normal = CompileInterface(0, 0, out var normalInput);
        if (normal.ContainsKey(31)) failures.Add("runtime_pair_adds_unconsumed_location31");
        if (!normal.ContainsKey(0) || !normalInput.TryGetValue(0, out var inputType) || normal[0] != inputType) failures.Add("actual_consumed_varying_lost_or_mismatched");
        var defaults = CompileInterface(0, 7, out var defaultInput);
        if (defaults.ContainsKey(31) || !defaults.ContainsKey(7) || !defaultInput.ContainsKey(7) || defaults[7] != defaultInput[7]) failures.Add("unwritten_consumed_varying_default_contract_lost");
        var high = CompileInterface(31, 31, out var highInput);
        if (!high.ContainsKey(31) || !highInput.ContainsKey(31) || high[31] != highInput[31]) failures.Add("real_location31_was_silently_removed");
        Console.WriteLine(JsonSerializer.Serialize(new {cases=4, failures}));
        return failures.Count == 0 ? 0 : 1;
    }
}
