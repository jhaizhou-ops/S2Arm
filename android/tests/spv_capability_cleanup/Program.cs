using System.Buffers.Binary;
using System.Text.Json;
using S2A.Dsh;

static class Program
{
    internal static byte[] Fixture(bool actualFloat64 = false, bool interlock = false, bool actualInterlock = true)
    {
        var w = new List<uint> {0x07230203, 0x00010300, 0, 20, 0};
        void I(uint op, params uint[] operands) { w.Add(((uint)operands.Length + 1) << 16 | op); w.AddRange(operands); }
        I(17, 1); I(17, 10); // Shader, deliberately unused Float64 capability.
        if (interlock) {
            I(17, 5378);
            var bytes = System.Text.Encoding.UTF8.GetBytes("SPV_EXT_fragment_shader_interlock\0");
            Array.Resize(ref bytes, (bytes.Length + 3) / 4 * 4);
            var words = new uint[bytes.Length / 4];
            for (int i=0;i<words.Length;i++) words[i]=BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(i*4));
            I(10, words);
        }
        I(14, 0, 1); I(15, 4, 1, 0x6e69616d, 0, 6); I(16, 1, 7);
        if (interlock) I(16, 1, 5366);
        I(71, 6, 30, 0); I(19, 2); I(33, 3, 2); I(22, 4, 32);
        if (actualFloat64) I(22, 11, 64);
        I(23, 5, 4, 4); I(32, 7, 3, 5); I(59, 7, 6, 3);
        I(43, 4, 8, 0x3f800000); I(44, 5, 9, 8, 8, 8, 8);
        I(54, 2, 1, 0, 3); I(248, 10);
        if (interlock && actualInterlock) I(5364);
        I(62, 6, 9);
        if (interlock && actualInterlock) I(5365);
        I(253); I(56);
        var result = new byte[w.Count*4];
        for (int i=0;i<w.Count;i++) BinaryPrimitives.WriteUInt32LittleEndian(result.AsSpan(i*4),w[i]);
        return result;
    }
    static bool Capability(byte[] b, uint cap)
    {
        for (int i=20;i<b.Length;) {
            uint h=BinaryPrimitives.ReadUInt32LittleEndian(b.AsSpan(i));
            if ((h&65535)==17 && BinaryPrimitives.ReadUInt32LittleEndian(b.AsSpan(i+4))==cap) return true;
            i+=checked((int)(h>>16)*4);
        }
        return false;
    }
    static int Main(string[] args)
    {
        if (args.Length==3 && args[0]=="--clean-file") {
            var data=File.ReadAllBytes(args[1]);
            File.WriteAllBytes(args[2],VulkanSpirvCapabilities.PruneUnused(data));
        }
        if (args.Length==2 && args[0]=="--clean-list") {
            using var plan=JsonDocument.Parse(File.ReadAllText(args[1]));
            foreach (var item in plan.RootElement.EnumerateArray()) {
                var data=File.ReadAllBytes(item.GetProperty("input").GetString()!);
                File.WriteAllBytes(item.GetProperty("output").GetString()!,VulkanSpirvCapabilities.PruneUnused(data));
            }
        }
        var input=Fixture();
        var output=VulkanSpirvCapabilities.PruneUnused(input);
        if (args.Length==2 && args[0]=="--fixture-output") File.WriteAllBytes(args[1],output);
        var failures=new List<string>();
        if (Capability(output,10)) failures.Add("unused_float64_capability_retained");
        if (!Capability(output,1)) failures.Add("required_shader_capability_removed");
        var unusedInterlock = VulkanSpirvCapabilities.PruneUnused(Fixture(interlock:true,actualInterlock:false));
        if (Capability(unusedInterlock,5378)) failures.Add("unused_pixel_interlock_capability_retained");
        if (System.Text.Encoding.UTF8.GetString(unusedInterlock).Contains("SPV_EXT_fragment_shader_interlock")) failures.Add("unused_interlock_extension_retained");
        var realInterlock=VulkanSpirvCapabilities.PruneUnused(Fixture(interlock:true));
        if (!Capability(realInterlock,5378)) failures.Add("real_interlock_capability_removed");
        var realDouble=VulkanSpirvCapabilities.PruneUnused(Fixture(actualFloat64:true));
        if (!Capability(realDouble,10)) failures.Add("real_float64_requirement_removed");
        if (!output.SequenceEqual(VulkanSpirvCapabilities.PruneUnused(output))) failures.Add("cleanup_not_idempotent");
        bool malformedRejected=false;
        try { VulkanSpirvCapabilities.PruneUnused(new byte[24]); }
        catch (InvalidDataException) { malformedRejected=true; }
        if (!malformedRejected) failures.Add("malformed_module_accepted");
        if (args.Length==2 && args[0]=="--fixture-directory") {
            Directory.CreateDirectory(args[1]);
            foreach (var pair in new[] {
                ("unused-float64",Fixture()),
                ("unused-interlock",Fixture(interlock:true,actualInterlock:false)),
                ("required-float64",Fixture(actualFloat64:true)),
                ("required-interlock",Fixture(interlock:true)) }) {
                File.WriteAllBytes(Path.Combine(args[1],pair.Item1+"-before.spv"),pair.Item2);
                File.WriteAllBytes(Path.Combine(args[1],pair.Item1+"-after.spv"),VulkanSpirvCapabilities.PruneUnused(pair.Item2));
            }
        }
        Console.WriteLine(JsonSerializer.Serialize(new {cases=8, failures}));
        return failures.Count==0?0:1;
    }
}
