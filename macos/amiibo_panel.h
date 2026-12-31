// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#import "ingame_panel.h"

// 扫描走到哪了；面板关着也照样往下走（扫到一半关掉，结果改用提示条说）
typedef NS_ENUM(int, S2AAmiiboPhase) { S2AAmiiboIdle, S2AAmiiboWaiting, S2AAmiiboScanning, S2AAmiiboDone, S2AAmiiboFailed };

@interface S2AAmiiboReader : NSObject
// folder：导入的备份和用过的记录（<库>/amiibo）；没给就放在 App 自己的资料目录
- (instancetype)initWithFolder:(NSString *)folder game:(NSString *)game;
// 按主循环每拍调：没在扫时 1 秒问一次，扫描中每拍问
- (void)tick:(NSTimeInterval)now;
- (void)refresh;   // 马上问一次（打开面板时）
- (void)scan:(NSDictionary *)event;
- (void)clearUsed;
@property (nonatomic, readonly) S2AAmiiboPhase phase;
@property (nonatomic, readonly) NSArray<NSString *> *used;   // 新的在前，最多 5 个
@property (nonatomic, readonly) NSString *folder, *game;
@property (nonatomic, readonly) NSString *name;   // 正在扫 / 刚扫完的那个
@property (nonatomic, copy) void (^changed)(void);
@end

@interface S2AAmiiboPanel : S2AInGamePanel
- (instancetype)initWithReader:(S2AAmiiboReader *)reader close:(void (^)(void))close;
- (void)readerChanged;
@end
