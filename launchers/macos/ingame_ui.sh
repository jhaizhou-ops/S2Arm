#!/bin/bash
# 编游戏窗口里的面板库 libs2a_ingame.dylib（金手指、amiibo），用启动器同一套共用元件（NXLauncher）。
# 用法：bash launchers/macos/ingame_ui.sh <输出 .dylib>
# 直接调 swiftc、不经 SwiftPM：frontend/Package.swift 一读就要 Sparkle 的二进制包，这里用不到。
set -euo pipefail
cd "$(dirname "$0")/frontend/Sources"
out=$1; case "$out" in /*) ;; *) out="$OLDPWD/$out";; esac
work=$(mktemp -d "${out%/*}/ingame-ui.XXXXXX"); trap 'rm -rf "$work"' EXIT
flags=(-O -whole-module-optimization -swift-version 5 -parse-as-library -package-name nx2applefrontend -target arm64-apple-macos15.0
       -sdk "$(xcrun --sdk macosx --show-sdk-path)" -module-cache-path "$work/cache" -I "$work" -suppress-warnings)
for module in NXCore NXModel NXLauncher InGameUI; do   # 后面的用到前面的
    find "$module" -name '*.swift' -print0 | sort -z | xargs -0 xcrun swiftc "${flags[@]}" -module-name "$module" \
        -emit-module -emit-module-path "$work/$module.swiftmodule" -c -o "$work/$module.o"
done
xcrun swiftc "${flags[@]}" -emit-library "$work"/*.o -Xlinker -dead_strip -Xlinker -x \
    -Xlinker -sectcreate -Xlinker __DATA -Xlinker __amiibo -Xlinker InGameUI/amiibo.json \
    -Xlinker -install_name -Xlinker @executable_path/libs2a_ingame.dylib -o "$work/lib.dylib"
mv -f "$work/lib.dylib" "$out"
