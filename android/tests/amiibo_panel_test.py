#!/usr/bin/env python3
"""Host-side wiring & invariant test for virtual Amiibo support (Issue #859)."""
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

LOCALES = [
    "android/app/src/main/res/values/strings.xml",
    "android/app/src/main/res/values-zh/strings.xml",
    "android/app/src/main/res/values-b+zh+Hant/strings.xml",
    "android/app/src/main/res/values-ja/strings.xml",
    "android/app/src/main/res/values-es/strings.xml",
    "android/app/src/main/res/values-fr/strings.xml",
]


def need(cond, msg):
    if not cond:
        raise AssertionError(msg)


def verify(files):
    cs = files["cs"]
    bridge = files["bridge"]
    nb = files["nb"]
    amiibo = files["amiibo"]
    catalog = files["catalog"]
    panel = files["panel"]
    ma = files["ma"]

    for ep in ("S2A_AmiiboSearching", "S2A_AmiiboScanId", "S2A_AmiiboScanBin"):
        need(f'EntryPoint = "{ep}"' in cs, f"Amiibo.cs missing export {ep}")
    need("SearchingForAmiibo(" in cs, "Amiibo.cs must check SearchingForAmiibo")
    need("ScanAmiiboFromBin(" in cs, "Amiibo.cs must support full ScanAmiiboFromBin when key_retail.bin exists")
    need("AmiiboBinReader.HasAmiiboKeyFile" in cs, "Amiibo.cs must gate ScanAmiiboFromBin on HasAmiiboKeyFile")
    need("data.Slice(0x54, 7)" in cs, "Amiibo.cs must extract plaintext model ID from offset 0x54")
    need("MinBinLength = 532" in cs and "MaxBinLength = 572" in cs, "Amiibo.cs bin size bounds must be 532..572")

    for sym in ("S2A_AmiiboSearching", "S2A_AmiiboScanId", "S2A_AmiiboScanBin"):
        need(f'extern "C" int {sym}(' in bridge, f"bridge.cpp missing extern C {sym}")
    for fn in (
        "Java_org_s2arm_android_NativeBridge_amiiboSearching(",
        "Java_org_s2arm_android_NativeBridge_scanAmiiboId(",
        "Java_org_s2arm_android_NativeBridge_scanAmiiboBin(",
    ):
        need(fn in bridge, f"bridge.cpp missing JNI function {fn}")
    need("path.find('\\0') != std::string::npos" in bridge, "scanAmiiboBin must reject embedded NUL bytes")
    need("static native boolean amiiboSearching();" in nb, "NativeBridge missing amiiboSearching")
    need("static native int scanAmiiboId(String amiiboId, boolean useRandomUuid);" in nb, "NativeBridge missing scanAmiiboId")
    need("static native int scanAmiiboBin(byte[] pathUtf8, boolean useRandomUuid);" in nb, "NativeBridge missing scanAmiiboBin")

    need("MIN_BIN_LENGTH = 532" in amiibo and "MAX_BIN_LENGTH = 572" in amiibo, "Amiibo.java bin size bounds mismatch")
    need("data[0x54 + i]" in amiibo, "Amiibo.java must read plaintext model ID at 0x54")
    entries = re.findall(r'new Entry\("([^"]+)",\s*([^,]+),\s*([^,]+),\s*"([^"]+)",\s*"([^"]+)"\)', catalog)
    need(len(entries) >= 30, f"AmiiboCatalog should contain at least 30 curated entries (got {len(entries)})")
    seen = set()
    for hex_id, _, _, name_en, name_zh in entries:
        need(re.fullmatch(r"[0-9A-F]{16}", hex_id), f"Invalid catalog ID: {hex_id}")
        need(hex_id not in seen, f"Duplicate catalog ID: {hex_id}")
        need(bool(name_en.strip()) and bool(name_zh.strip()), f"Empty catalog name for {hex_id}")
        seen.add(hex_id)

    need("getBoolean(PREF_RANDOM_UUID, false)" in panel, "Random UUID must default to false (off)")
    need("static final int PICK = 6;" in panel, "AmiiboPanel.PICK must be 6")
    need("request == AmiiboPanel.PICK" in ma, "MainActivity.onActivityResult must handle AmiiboPanel.PICK")
    need("this::showAmiibo" in ma, "MainActivity gear menu must wire showAmiibo")
    need("NativeBridge.amiiboSearching()" in ma, "MainActivity gear menu must query amiiboSearching")

    used_keys = set(re.findall(r"R\.string\.(amiibo_[a-z0-9_]+)", panel + "\n" + ma))
    need(len(used_keys) >= 20, f"Expected >= 20 amiibo_* string keys, got {len(used_keys)}")
    for loc in LOCALES:
        xml_text = files[loc]
        root = ET.fromstring(xml_text)
        defined = {el.attrib["name"] for el in root.findall("string")}
        missing = sorted(used_keys - defined)
        need(not missing, f"{loc} missing string keys: {missing}")
        for line in xml_text.splitlines():
            if 'name="amiibo_' in line:
                inner = re.sub(r'^.*?>|</string>.*$', '', line)
                need(not re.search(r"(?<!\\)'", inner), f"{loc} has unescaped apostrophe: {line.strip()}")


def main():
    files = {
        "cs": (REPO / "services/S2A.Services/Amiibo.cs").read_text(encoding="utf-8"),
        "bridge": (REPO / "android/native/bridge.cpp").read_text(encoding="utf-8"),
        "nb": (REPO / "android/app/src/main/java/org/s2arm/android/NativeBridge.java").read_text(encoding="utf-8"),
        "amiibo": (REPO / "android/app/src/main/java/org/s2arm/android/Amiibo.java").read_text(encoding="utf-8"),
        "catalog": (REPO / "android/app/src/main/java/org/s2arm/android/AmiiboCatalog.java").read_text(encoding="utf-8"),
        "panel": (REPO / "android/app/src/main/java/org/s2arm/android/AmiiboPanel.java").read_text(encoding="utf-8"),
        "ma": (REPO / "android/app/src/main/java/org/s2arm/android/MainActivity.java").read_text(encoding="utf-8"),
    }
    for loc in LOCALES:
        files[loc] = (REPO / loc).read_text(encoding="utf-8")

    verify(files)

    proc = subprocess.run(
        [
            sys.executable,
            str(REPO / "android/native/jni_abi.py"),
            str(REPO / "android/app/src/main/java/org/s2arm/android/NativeBridge.java"),
            str(REPO / "android/app/src/main/java/org/s2arm/android/TouchInputBridge.java"),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    out = proc.stdout
    need("NativeBridge.amiiboSearching()boolean" in out, "jni_abi missing amiiboSearching")
    need("NativeBridge.scanAmiiboId(String,boolean)int" in out, "jni_abi missing scanAmiiboId")
    need("NativeBridge.scanAmiiboBin(byte[],boolean)int" in out, "jni_abi missing scanAmiiboBin")

    mutations = [
        ("cs", 'EntryPoint = "S2A_AmiiboScanBin"', 'EntryPoint = "S2A_Broken"', "missing service export"),
        ("bridge", "path.find('\\0') != std::string::npos", "false", "missing NUL check"),
        ("panel", "getBoolean(PREF_RANDOM_UUID, false)", "getBoolean(PREF_RANDOM_UUID, true)", "random UUID default on"),
        ("catalog", "01030000024F0902", "01030000024F090Z", "non-hex catalog ID"),
        ("android/app/src/main/res/values-fr/strings.xml", "Lancez d\\'abord", "Lancez d'abord", "unescaped French apostrophe"),
    ]
    for key, old, new, desc in mutations:
        mutated = dict(files)
        need(old in mutated[key], f"Mutation anchor not found for {desc}")
        mutated[key] = mutated[key].replace(old, new, 1)
        try:
            verify(mutated)
        except AssertionError:
            continue
        raise SystemExit(f"Negative control FAILED to catch: {desc}")

    print("PASS: amiibo_panel_test (service exports, JNI bridge, jni_abi, catalog, UI wiring, 6 locales, 5 negative controls)")


if __name__ == "__main__":
    main()
