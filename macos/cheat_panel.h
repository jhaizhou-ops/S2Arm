// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#import "ingame_panel.h"

// 金手指面板：读写这款游戏的 cheats 目录（与启动器、引擎共用同一组文件），画面在 InGameUI 的 CheatsPanel
@interface S2ACheatPanel : S2AInGamePanel
- (instancetype)initWithDirectory:(NSURL *)directory buildID:(NSString *)buildID close:(void (^)(void))close;
@end
