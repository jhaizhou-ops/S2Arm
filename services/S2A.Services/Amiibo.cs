using Ryujinx.HLE.HOS.Services.Nfc.AmiiboDecryption;
using System;
using System.IO;
using System.Runtime.InteropServices;

namespace S2A.Services
{
    /// <summary>
    /// 虚拟 amiibo 扫描的共享服务层导出（Issue #859）：安卓 / iOS / Mac 共用同一套 C ABI，不写平台分支。
    /// <ul>
    /// <li><c>S2A_AmiiboSearching()</c>：非阻塞查询当前运行中的游戏是否正在等待扫描 amiibo（1 = 等待中，0 = 未在等待或未开局）。</li>
    /// <li><c>S2A_AmiiboScanId(utf8Id, useRandomUuid)</c>：按 16 位十六进制型号 ID 触发一次虚拟 amiibo 扫描。</li>
    /// <li><c>S2A_AmiiboScanBin(utf8Path, useRandomUuid)</c>：读取本地 NTAG215 <c>.bin</c> 备份触发扫描。
    ///     未开随机序列号且本地存在 <c>key_retail.bin</c> 时走 <c>ScanAmiiboFromBin</c> 保留完整应用区数据；
    ///     开启随机序列号或缺少 <c>key_retail.bin</c> 时，直接从明文区（页 21–22，偏移 <c>0x54..0x5A</c>）提取型号 ID 走 <c>ScanAmiibo</c>，不改原文件。</li>
    /// </ul>
    /// </summary>
    static unsafe class AmiiboExports
    {
        internal const int StatusOk = 0;
        internal const int StatusNotRunning = 1;
        internal const int StatusNotSearching = 2;
        internal const int StatusInvalidArgument = 3;
        internal const int StatusFileError = 4;
        internal const int StatusInternalError = 5;

        internal const int MinBinLength = 532;
        internal const int MaxBinLength = 572;

        [UnmanagedCallersOnly(EntryPoint = "S2A_AmiiboSearching")]
        public static int Searching()
        {
            try
            {
                var system = Host.Device?.System;
                return system != null && system.SearchingForAmiibo(out _) ? 1 : 0;
            }
            catch (Exception)
            {
                return 0;
            }
        }

        [UnmanagedCallersOnly(EntryPoint = "S2A_AmiiboScanId")]
        public static int ScanId(byte* amiiboIdUtf8, int useRandomUuid)
        {
            try
            {
                string raw = amiiboIdUtf8 == null ? null : Marshal.PtrToStringUTF8((nint)amiiboIdUtf8);
                string amiiboId = NormalizeId(raw);
                if (amiiboId == null)
                {
                    return StatusInvalidArgument;
                }

                var system = Host.Device?.System;
                if (system == null)
                {
                    return StatusNotRunning;
                }

                if (!system.SearchingForAmiibo(out int nfpDeviceId))
                {
                    return StatusNotSearching;
                }

                system.ScanAmiibo(nfpDeviceId, amiiboId, useRandomUuid != 0);
                Console.Error.WriteLine($"[S2A amiibo] 已扫描型号 {amiiboId}（随机序列号={(useRandomUuid != 0 ? "开" : "关")}）");
                return StatusOk;
            }
            catch (Exception e)
            {
                Console.Error.WriteLine($"[S2A amiibo] 按型号扫描出错：{e.Message}");
                return StatusInternalError;
            }
        }

        [UnmanagedCallersOnly(EntryPoint = "S2A_AmiiboScanBin")]
        public static int ScanBin(byte* pathUtf8, int useRandomUuid)
        {
            try
            {
                string path = pathUtf8 == null ? null : Marshal.PtrToStringUTF8((nint)pathUtf8);
                if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
                {
                    return StatusFileError;
                }

                byte[] bytes;
                try
                {
                    FileInfo info = new(path);
                    if (info.Length < MinBinLength || info.Length > MaxBinLength)
                    {
                        return StatusFileError;
                    }

                    bytes = File.ReadAllBytes(path);
                }
                catch (Exception)
                {
                    return StatusFileError;
                }

                string fallbackId = ExtractIdFromBin(bytes);
                if (fallbackId == null)
                {
                    return StatusFileError;
                }

                var system = Host.Device?.System;
                if (system == null)
                {
                    return StatusNotRunning;
                }

                if (!system.SearchingForAmiibo(out int nfpDeviceId))
                {
                    return StatusNotSearching;
                }

                bool random = useRandomUuid != 0;
                if (!random && AmiiboBinReader.HasAmiiboKeyFile)
                {
                    try
                    {
                        system.ScanAmiiboFromBin(path);
                        Console.Error.WriteLine($"[S2A amiibo] 已从 .bin 完整解密扫描：{Path.GetFileName(path)}（型号 {fallbackId}）");
                        return StatusOk;
                    }
                    catch (Exception e)
                    {
                        Console.Error.WriteLine($"[S2A amiibo] .bin 完整解密失败，退回明文型号扫描：{e.Message}");
                    }
                }

                system.ScanAmiibo(nfpDeviceId, fallbackId, random);
                Console.Error.WriteLine($"[S2A amiibo] 已从 .bin 提取型号扫描：{Path.GetFileName(path)}（型号 {fallbackId}，随机序列号={(random ? "开" : "关")}）");
                return StatusOk;
            }
            catch (Exception e)
            {
                Console.Error.WriteLine($"[S2A amiibo] .bin 扫描出错：{e.Message}");
                return StatusInternalError;
            }
        }

        internal static string NormalizeId(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return null;
            }

            ReadOnlySpan<char> span = raw.AsSpan().Trim();
            if (span.Length >= 2 && span[0] == '0' && (span[1] == 'x' || span[1] == 'X'))
            {
                span = span[2..];
            }

            Span<char> hex = stackalloc char[16];
            int count = 0;
            for (int i = 0; i < span.Length; i++)
            {
                char c = span[i];
                if (c == '-' || c == '_' || c == ' ')
                {
                    continue;
                }

                if (count >= 16)
                {
                    return null;
                }

                if (c is >= '0' and <= '9')
                {
                    hex[count++] = c;
                }
                else if (c is >= 'a' and <= 'f')
                {
                    hex[count++] = (char)(c - 'a' + 'A');
                }
                else if (c is >= 'A' and <= 'F')
                {
                    hex[count++] = c;
                }
                else
                {
                    return null;
                }
            }

            return count == 16 ? new string(hex) : null;
        }

        /// <summary>
        /// 从标准 NTAG215 amiibo 备份（532–572 字节）的明文页 21–22（偏移 0x54..0x5A）提取 16 位大写型号 ID，
        /// 与 Ryujinx <c>AmiiboBinReader.ReadBinFile</c> 的拼法逐字节一致，不依赖 <c>key_retail.bin</c>。
        /// </summary>
        internal static string ExtractIdFromBin(ReadOnlySpan<byte> data)
        {
            if (data.Length < MinBinLength || data.Length > MaxBinLength)
            {
                return null;
            }

            // 页 21（0x54..0x57）：character(2) + variation(2)
            // 页 22（0x58..0x5B）：amiiboId(2) + setId(1) + form(1，固定按 "02" 对齐 AmiiboBinReader)
            ReadOnlySpan<byte> headAndTail = data.Slice(0x54, 7);
            bool anyNonZero = false;
            for (int i = 0; i < headAndTail.Length; i++)
            {
                if (headAndTail[i] != 0)
                {
                    anyNonZero = true;
                    break;
                }
            }

            if (!anyNonZero)
            {
                return null;
            }

            return string.Concat(Convert.ToHexString(headAndTail), "02");
        }
    }
}
