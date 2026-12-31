// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 游戏窗口里的面板（金手指、amiibo）和提示条。画面在 libs2a_ingame.dylib（SwiftUI，用启动器同一套共用元件，
//   源码 launchers/macos/frontend/Sources/InGameUI），这里装载它、送状态、接回操作。只在主线程用。
#import <AppKit/AppKit.h>

typedef NS_ENUM(int, S2APanelInput) {   // 与 InGameUI 的 PanelInput 同值
    S2APanelNone, S2APanelUp, S2APanelDown, S2APanelLeft, S2APanelRight, S2APanelAccept, S2APanelBack, S2APanelScan
};

// 界面文字：S2ArmHost.strings，取不到用英文兜底（macos/cheat_panel.m）
NSString *s2a_mac_cheat_text(NSString *key, NSString *fallback);
NSString *s2a_mac_cheat_language(void);   // en / zh-Hans / zh-Hant / ja / es / fr

// 后台先装好库（第一次装载约 0.3 秒，等玩家打开面板才装会顿一下）
void s2a_ingame_preload(void);
// kind：cheats / amiibo / banner。库装不上返回 nil，原因记日志
NSView *s2a_ingame_make(NSString *kind, NSDictionary *config, void (^event)(NSDictionary *event));
void s2a_ingame_update(NSView *view, NSDictionary *state);

@interface S2AInGamePanel : NSView
// 库装不上时返回 nil
- (instancetype)initWithKind:(NSString *)kind config:(NSDictionary *)config close:(void (^)(void))close;
// 手柄按键图示（a / b / x → 图示名）；没接手柄给空的
- (void)setGlyphs:(NSDictionary<NSString *, NSString *> *)glyphs;
- (void)send:(S2APanelInput)input;
// 按住方向键：先走一格，0.26 秒后连续走，1 秒后加快；松开送 S2APanelNone
- (void)holdDirection:(S2APanelInput)direction atTime:(NSTimeInterval)now;
// YES = 面板收下了；NO = 正在搜索框里打字，照系统的走
- (BOOL)handleKeyDown:(NSEvent *)event;
// 子类用：内容没变就不送
- (void)show:(NSDictionary *)state;
- (void)event:(NSDictionary *)event;
@property (nonatomic, readonly) NSDictionary *shown;   // 最近一次送给画面的状态
@end
