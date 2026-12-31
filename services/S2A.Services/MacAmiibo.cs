using Ryujinx.HLE.HOS.Services.Nfc.AmiiboDecryption;
using Ryujinx.HLE.HOS.Services.Nfc.Nfp.NfpManager;
using System;
using System.IO;
using System.Runtime.InteropServices;

namespace S2A.Services
{
    /// <summary>
    /// Mac 游戏中 amiibo 面板（macos/amiibo_panel.m）用的两个入口：问读卡状态、放一张卡上去。任意线程可调、不阻塞；宿主按 dlsym 取，没链服务层时为空。
    /// </summary>
    static unsafe class MacAmiibo
    {
        internal enum Reader { None, Waiting, Placed, Read, Idle }
        internal enum Scan { Ok, NotWaiting, BadFile, Failed }

        /// <summary>0 = 没有读卡设备；1 = 游戏在等卡；2 = 卡放上了、游戏还没读；3 = 游戏读了；4 = 有设备但没在等</summary>
        [UnmanagedCallersOnly(EntryPoint = "S2A_MacAmiiboState")]
        public static int State()
        {
            try { return (int)State(Host.Device?.System?.NfpDevices); }
            catch (Exception) { return 0; }   // 列表正在变：下一拍再问
        }

        internal static Reader State(System.Collections.Generic.IList<NfpDevice> devices)
        {
            if (devices == null || devices.Count == 0) return Reader.None;
            bool placed = false, read = false;
            for (int i = 0; i < devices.Count; i++)
            {
                NfpDevice device = devices[i];
                if (device.State == NfpDeviceState.SearchingForTag) return Reader.Waiting;
                placed |= device.State == NfpDeviceState.TagFound;
                read |= device.State == NfpDeviceState.TagMounted;
            }
            return read ? Reader.Read : placed ? Reader.Placed : Reader.Idle;
        }

        /// <summary>id = 16 位十六进制型号；path 非空 = 玩家导入的 .bin（有 key_retail.bin 时整张解开，写入也回到这份；没有就只用明文区的型号）。
        /// 0 = 放上了；1 = 游戏没在等；2 = 文件读不了；3 = 出错</summary>
        [UnmanagedCallersOnly(EntryPoint = "S2A_MacAmiiboScan")]
        public static int ScanTag(byte* idUtf8, byte* pathUtf8)
        {
            try
            {
                string id = Marshal.PtrToStringUTF8((nint)idUtf8), path = Marshal.PtrToStringUTF8((nint)pathUtf8);
                var system = Host.Device?.System;
                if (system == null) return (int)Scan.NotWaiting;
                // 上一张放上了、游戏一直没读：拿起来重放
                foreach (NfpDevice stuck in system.NfpDevices)
                    if (stuck.State == NfpDeviceState.TagFound) stuck.State = NfpDeviceState.SearchingForTag;
                if (!system.SearchingForAmiibo(out int device)) return (int)Scan.NotWaiting;
                if (!string.IsNullOrEmpty(path))
                {
                    if (!File.Exists(path)) return (int)Scan.BadFile;
                    id = IdOf(File.ReadAllBytes(path));
                    if (id == null) return (int)Scan.BadFile;
                    if (AmiiboBinReader.HasAmiiboKeyFile)
                    {
                        try { system.ScanAmiiboFromBin(path); return (int)Scan.Ok; }
                        catch (Exception e) { Console.Error.WriteLine($"[S2A amiibo] 备份解不开，改用它的型号：{e.Message}"); }
                    }
                }
                if (id is not { Length: 16 }) return (int)Scan.BadFile;
                system.ScanAmiibo(device, id, false);
                return (int)Scan.Ok;
            }
            catch (Exception e)
            {
                Console.Error.WriteLine($"[S2A amiibo] 放卡出错：{e}");
                return (int)Scan.Failed;
            }
        }

        /// <summary>NTAG215 备份里的型号：第 21、22 页明文（0x54 起 7 字节，末字节固定 02）。长度不对或型号全 0 → null</summary>
        internal static string IdOf(byte[] dump)
        {
            if (dump.Length is < 532 or > 572) return null;
            string id = Convert.ToHexString(dump, 0x54, 7) + "02";
            return id == "0000000000000002" ? null : id.ToLowerInvariant();
        }
    }
}
