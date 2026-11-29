// SPDX-License-Identifier: Apache-2.0
using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.IO;
using System.Text;
namespace S2A.Dsh
{
    // Remove capability declarations that require device features but have no
    // corresponding types/instructions. Never lower or discard real FP64 work.
    internal static class VulkanSpirvCapabilities
    {
        internal static byte[] PruneUnused(byte[] spirv)
        {
            ArgumentNullException.ThrowIfNull(spirv);
            if (spirv.Length < 20 || (spirv.Length & 3) != 0 ||
                BinaryPrimitives.ReadUInt32LittleEndian(spirv) != 0x07230203)
                throw new InvalidDataException("Invalid SPIR-V module header");
            var instructions = new List<(int Offset, int Bytes, uint Opcode)>();
            bool float64 = false, interlock = false;
            for (int offset = 20; offset < spirv.Length;)
            {
                uint first = BinaryPrimitives.ReadUInt32LittleEndian(spirv.AsSpan(offset));
                int words = (int)(first >> 16);
                uint op = first & 65535;
                if (words == 0 || words > (spirv.Length - offset) / 4 ||
                    (op == 17 && words != 2) || (op == 22 && words != 3))
                    throw new InvalidDataException("Invalid SPIR-V instruction extent");
                if (op == 22 && BinaryPrimitives.ReadUInt32LittleEndian(spirv.AsSpan(offset + 8)) == 64)
                    float64 = true;
                if (op is 5364 or 5365) interlock = true;
                instructions.Add((offset, words * 4, op));
                offset += words * 4;
            }
            using var output = new MemoryStream(spirv.Length);
            output.Write(spirv, 0, 20);
            bool changed = false;
            foreach (var instruction in instructions)
            {
                bool remove = false;
                if (instruction.Opcode == 17)
                {
                    uint capability = BinaryPrimitives.ReadUInt32LittleEndian(spirv.AsSpan(instruction.Offset + 4));
                    remove = (!float64 && capability == 10) ||
                        (!interlock && capability is 5363 or 5372 or 5378);
                }
                else if (!interlock && instruction.Opcode == 10)
                {
                    string extension = Encoding.UTF8.GetString(spirv, instruction.Offset + 4, instruction.Bytes - 4).TrimEnd('\0');
                    remove = extension == "SPV_EXT_fragment_shader_interlock";
                }
                else if (!interlock && instruction.Opcode == 16 && instruction.Bytes >= 12)
                {
                    uint mode = BinaryPrimitives.ReadUInt32LittleEndian(spirv.AsSpan(instruction.Offset + 8));
                    remove = mode is >= 5366 and <= 5371;
                }
                if (remove) { changed = true; continue; }
                output.Write(spirv, instruction.Offset, instruction.Bytes);
            }
            return changed ? output.ToArray() : spirv;
        }
    }
}
