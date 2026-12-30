// S2Arm：补丁 0015「GSA 请求带 Xcode 客户端身份、cpd 按 Xcode 精简」的检查（#3629，tools/plumesign_build.py 编之前跑）。
// 12-25 起 Apple 的 GsService2 对不带应用身份头的登录请求一律回 SRP -20970（换账号也一样，与邮箱密码无关）。#3629 实测：
// 带上 Xcode 的 5 个头、cpd 只留 bootstrap/icscrec/pbe/prkgen/svct + Device-Id/MD/MD-M + capp（loc=en_US），并把开通状态
// 在带新头的情况下重新开通，登录才走到 SRP complete ec=0。核：
// ① 5 个头的名字和值就是实测值
// ② cpd 字段集合 = 实测集合（旧的 MD-RINFO / MD-LU / SRL-NO / Client-Time / TimeZone / Locale / Client-Info 都不在）
// ③ 发往 gsa.apple.com 的四个入口（开通、SRP 登录、2FA、取令牌）都用这份头
// ④ 开通状态指纹带协议版本（旧状态不再沿用：旧状态 + 新头被 Apple 判 -332000）
use plume_core::auth::anisette_data::{AnisetteData, XCODE_GSA_HEADERS};
use std::collections::HashMap;

fn main() {
    let mut bad = Vec::new();
    let mut ok = |cond: bool, what: &str| {
        println!("{} {what}", if cond { "✓" } else { "✗" });
        if !cond { bad.push(what.to_string()); }
    };

    // ①
    let expect = [
        ("X-Apple-Client-App-Name", "Xcode"),
        ("X-Apple-I-Client-Bundle-Id", "com.apple.dt.Xcode"),
        ("X-Xcode-Version", "27.0 (27A5218g)"),
        ("X-Apple-App-Info", "com.apple.gs.xcode.auth"),
        ("X-Apple-I-SRL-NO", "C02000000000"),
    ];
    ok(XCODE_GSA_HEADERS == expect, "① 5 个 Xcode GSA 头的名字与值同 #3629 实测");

    // ②
    let base = [
        ("X-Mme-Client-Info", "<Mac15,7> <Mac OS X;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"),
        ("X-Apple-I-Client-Time", "2026-12-30T07:00:00Z"),
        ("X-Apple-I-SRL-NO", "C02000000000"),
        ("X-Apple-I-TimeZone", "UTC"),
        ("X-Apple-Locale", "en_US"),
        ("X-Apple-I-MD-RINFO", "17106176"),
        ("X-Apple-I-MD-LU", "0011223344556677"),
        ("X-Mme-Device-Id", "device-id"),
        ("X-Apple-I-MD", "otp"),
        ("X-Apple-I-MD-M", "mid"),
    ]
    .iter()
    .map(|(k, v)| (k.to_string(), v.to_string()))
    .collect::<HashMap<_, _>>();
    let d = AnisetteData {
        base_headers: base,
        generated_at: std::time::SystemTime::now(),
        config: omnisette::AnisetteConfiguration::new(),
    };
    let cpd = d.to_plist(true, false, false);
    let mut keys: Vec<&str> = cpd.keys().map(String::as_str).collect();
    keys.sort();
    let mut want = [
        "X-Mme-Device-Id", "X-Apple-I-MD", "X-Apple-I-MD-M",
        "bootstrap", "icscrec", "loc", "pbe", "prkgen", "svct", "capp",
    ];
    want.sort();
    ok(keys == want, "② cpd 只含 Xcode 的字段（旧的 MD-RINFO / MD-LU / SRL-NO / Client-Time / TimeZone / Locale / Client-Info 都不在）");
    let get = |k: &str| cpd.get(k).and_then(|v| v.as_string());
    ok(get("loc") == Some("en_US") && get("capp") == Some("Xcode"), "② loc=en_US、capp=Xcode");
    ok(get("bootstrap") == Some("true") && get("icscrec") == Some("true") && get("pbe") == Some("false") && get("prkgen") == Some("true") && get("svct") == Some("iCloud"), "② bootstrap / icscrec / pbe / prkgen / svct 同 Xcode");
    ok(get("X-Mme-Device-Id") == Some("device-id") && get("X-Apple-I-MD") == Some("otp") && get("X-Apple-I-MD-M") == Some("mid"), "② Device-Id / MD / MD-M 取自 anisette 数据");

    // ③
    for (name, src) in [
        ("login.rs", include_str!("../../../../crates/plume_core/src/auth/account/login.rs")),
        ("token.rs", include_str!("../../../../crates/plume_core/src/auth/account/token.rs")),
        ("two_factor_auth.rs", include_str!("../../../../crates/plume_core/src/auth/account/two_factor_auth.rs")),
        ("remote_anisette_v3.rs", include_str!("../../../../3rdparty/omnisette/src/remote_anisette_v3.rs")),
    ] {
        ok(src.contains("XCODE_GSA_HEADERS"), &format!("③ {name} 发往 gsa.apple.com 的请求带 Xcode 身份头"));
    }

    // ④
    let ident = include_str!("../../../../3rdparty/omnisette/src/identity.rs");
    ok(ident.contains("PROVISIONING_FORMAT") && ident.contains("xcode-gsa-1") && ident.contains("h.update(PROVISIONING_FORMAT.as_bytes())"),
       "④ 开通状态指纹带协议版本（旧状态自动作废、重新开通）");

    if !bad.is_empty() {
        eprintln!("✗ Xcode GSA 客户端身份检查：{} 项不通", bad.len());
        std::process::exit(1);
    }
    println!("✓ Xcode GSA 客户端身份检查全部通过（10 项）");
}
