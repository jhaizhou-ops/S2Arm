#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁只看：tools/mutate.py android/tests/vk/*.sh android/tests/vk/*.py android/tests/vk/standalone/*.sh
# 全仓共用的变异锚点检查（tools/mutate.py）：bash tests/mutate_test.sh
#   ① 本仓库：已接入目录（tools/mutate.py LINT_DIRS）下对源码的 .replace( 全部先过 need()
#   ② need()：锚点出现 0 次 / 2 次 → 打「变异未打入」、退 3；恰好 1 次（或写明的 times 次）→ 通过
#   ③ 检查器：临时仓库里裸 .replace（没过 need）→ 报红点名那一行；补上 need 后 → 绿
# 12-26 起因：vk/run.sh 5 个负对照的锚点随源码漂移，变异没打进去，又没人跑，没人发现
set -uo pipefail
cd "$(dirname "$0")/.."
H=$PWD; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

o=$(python3 tools/mutate.py --lint . 2>&1); r=$?
ck "① 本仓库 vk 变异全部先过 need()（rc=${r}）" '[ $r = 0 ]'
[ $r = 0 ] || echo "$o" | head -20

echo "【负对照开始】锚点不存在 / 出现两次：need 必须报「变异未打入」、退 3"
o=$(PYTHONPATH=tools python3 -c 'from mutate import need; need("int a;\n", "int b;", "缺锚点")' 2>&1); r=$?
ck "② 锚点 0 次 → 退 3（rc=${r}）" '[ $r = 3 ]'
ck "② 锚点 0 次 → 打「变异未打入：缺锚点：锚点出现 0 次」" 'grep -Fq "变异未打入：缺锚点：锚点出现 0 次" <<< "$o"'
o=$(PYTHONPATH=tools python3 -c 'from mutate import need; need("x;x;", "x;", "两处")' 2>&1); r=$?
ck "② 锚点 2 次 → 退 3、打「锚点出现 2 次」（rc=${r}）" '[ $r = 3 ] && grep -Fq "锚点出现 2 次" <<< "$o"'
echo "【负对照结束】"
o=$(PYTHONPATH=tools python3 -c 'from mutate import need; need("x;x;", "x;", "写明两处", times=2); print("ok")' 2>&1); r=$?
ck "② 写明 times=2 且恰好两处 → 照常通过（rc=${r}）" '[ $r = 0 ] && [ "$o" = ok ]'
o=$(PYTHONPATH=tools python3 -c 'from mutate import swap; print(swap("a1b", [("1", "2")], "一处"))' 2>&1); r=$?
ck "② 锚点 1 次 → 照常替换（rc=${r}，输出 ${o}）" '[ $r = 0 ] && [ "$o" = a2b ]'

R=$T/repo; mkdir -p "$R/android/tests/vk/standalone"; git -C "$R" init -q
cat > "$R/android/tests/vk/standalone/bare.sh" <<'X'
python3 - "$src" "$dst" <<'PY'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
pathlib.Path(sys.argv[2]).write_text(s.replace('if (ok)', 'if (0)'))
PY
X
git -C "$R" add -A
echo "【负对照开始】临时仓库里裸 .replace（没过 need）：检查器必须报红"
o=$(python3 tools/mutate.py --lint "$R" 2>&1); r=$?
ck "③ 裸 .replace → 退 1（rc=${r}）" '[ $r = 1 ]'
ck "③ 点名 bare.sh 第 4 行" 'grep -Fq "android/tests/vk/standalone/bare.sh:4: s.replace(" <<< "$o"'
echo "【负对照结束】"
sed -i.bak "s|^pathlib.Path(sys.argv\[2\])|from mutate import need\nneed(s, 'if (ok)', 'bare')\npathlib.Path(sys.argv[2])|" "$R/android/tests/vk/standalone/bare.sh"
rm -f "$R/android/tests/vk/standalone/bare.sh.bak"
o=$(python3 tools/mutate.py --lint "$R" 2>&1); r=$?
ck "③ 补上 need 后 → 退 0（rc=${r}）" '[ $r = 0 ]'

[ $bad = 0 ] && echo "mutate 单测全过" || echo "mutate 单测有不通"
exit $bad
