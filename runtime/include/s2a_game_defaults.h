// 生成文件，别手改：tools/game_defaults.py emit 按 launchers/shared/game_defaults.v1.tsv + game_settings.v1.json 的 env 映射生成（11-27 逐款缺省）。
// 宿主 runtime/src/gdefaults.c s2a_game_defaults_apply 读；Mac 启动设置页读同一份表（tools/game_defaults.py lookup）。新鲜度由单测核（game_defaults.py check）
#pragma once
#include "gdefaults.h"   // s2a_game_default_row
static const s2a_game_default_row s2a_game_default_rows[] = {
    {"0400486024DEC000", "e0f3ccfaf50065ae", "mac", "drawBarriers", "game", "DM_NVN_BARRIER", "game", "M1 Pro（GPU 14 核）实玩：GPU p50 30.4 vs 31.4 ms、p95 33.4 vs 38.0 ms、34.4 vs 31.4 fps（game 2 局 vs full 3 局），画面对照无异常；测过 e0f3ccfaf50065ae（S2Arm 0.6.11 af5c83644）"},
    {"0400486024DEC000", "e0f3ccfaf50065ae", "mac", "dispatchBarriers", "game", "DM_NVN_DISP_UNK", "game", "M1 Pro（GPU 14 核）同局交替（每 300 帧开 / 关，28 窗）：GPU p50 30.16 vs 30.98 ms（成对 −0.93 ms，14 对全快）、34.6 vs 33.4 fps，实玩画面正常；测过 e0f3ccfaf50065ae（S2Arm 0.6.12 d70161bb5）"},
    {0, 0, 0, 0, 0, 0, 0, 0}   // 表尾（空表也有这一行，C 不收零长数组）
};
