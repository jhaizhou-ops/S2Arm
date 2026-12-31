// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#import "amiibo_panel.h"
#include <dlfcn.h>

// services/S2A.Services/MacAmiibo.cs 的读卡状态
enum { READER_NONE, READER_WAITING, READER_PLACED, READER_READ, READER_IDLE };
static const NSTimeInterval kUnread = 5, kDone = 1;   // 放上去多久没读算没读到；扫到之后停多久
static const NSUInteger kUsed = 5;

@implementation S2AAmiiboReader {
    int (*_state)(void);
    int (*_scan)(const char *, const char *);
    NSTimeInterval _next, _since;
    NSString *_key;
}
- (instancetype)initWithFolder:(NSString *)folder game:(NSString *)game {
    if (!(self = [super init])) return nil;
    if (!folder.length) folder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"S2Arm/amiibo"];
    _folder = [folder copy];
    _game = [game copy];
    // 按名取：输入单测只链面板，不链服务层
    _state = (int (*)(void))dlsym(RTLD_DEFAULT, "S2A_MacAmiiboState");
    _scan = (int (*)(const char *, const char *))dlsym(RTLD_DEFAULT, "S2A_MacAmiiboScan");
    NSData *data = [NSData dataWithContentsOfFile:self.record];
    id list = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSMutableArray *used = [NSMutableArray array];
    if ([list isKindOfClass:NSArray.class]) for (id key in list) if ([key isKindOfClass:NSString.class] && used.count < kUsed) [used addObject:key];
    _used = used;
    return self;
}
- (NSString *)record { return [_folder stringByAppendingPathComponent:[NSString stringWithFormat:@"used-%@.json", _game]]; }
- (void)keep:(NSArray *)used {
    _used = [used copy];
    NSError *error = nil;
    [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:nil error:nil];
    if (![[NSJSONSerialization dataWithJSONObject:used options:0 error:nil] writeToFile:self.record options:NSDataWritingAtomic error:&error])
        fprintf(stderr, "[s2a] amiibo：用过的记录没存下：%s\n", error.localizedDescription.UTF8String);
}
- (void)clearUsed { [self keep:@[]]; if (_changed) _changed(); }
- (void)go:(S2AAmiiboPhase)phase at:(NSTimeInterval)now {
    if (phase == _phase) return;
    _phase = phase;
    _since = now;
    if (phase == S2AAmiiboDone) {
        NSMutableArray *used = [NSMutableArray arrayWithObject:_key];
        for (NSString *key in _used) if (![key isEqual:_key] && used.count < kUsed) [used addObject:key];
        [self keep:used];
        fprintf(stderr, "[s2a] amiibo：游戏读到了\n");
    } else if (phase == S2AAmiiboFailed) fprintf(stderr, "[s2a] amiibo：放上去 %.0f 秒，游戏没有读\n", kUnread);
    if (_changed) _changed();
}
- (void)refresh { _next = 0; [self tick:NSProcessInfo.processInfo.systemUptime]; }
- (void)tick:(NSTimeInterval)now {
    if (now < _next || !_state) return;
    _next = _phase == S2AAmiiboScanning ? 0 : now + (_phase == S2AAmiiboDone ? 0.1 : 1);
    int reader = _state();
    switch (_phase) {
        case S2AAmiiboScanning:
            // 游戏读完可能马上收起读卡（一拍之内），所以离开「放着」就算读到
            if (reader != READER_PLACED) [self go:S2AAmiiboDone at:now];
            else if (now - _since >= kUnread) [self go:S2AAmiiboFailed at:now];
            return;
        case S2AAmiiboDone:
            if (now - _since < kDone) return;
            break;
        case S2AAmiiboFailed:
            if (reader == READER_READ) { [self go:S2AAmiiboDone at:now]; return; }   // 过了才读
            if (reader == READER_PLACED || reader == READER_WAITING) return;
            break;
        default: break;
    }
    [self go:reader == READER_WAITING ? S2AAmiiboWaiting : S2AAmiiboIdle at:now];
}
- (void)scan:(NSDictionary *)event {
    if (!_scan || _phase == S2AAmiiboScanning || _phase == S2AAmiiboDone) return;
    NSString *file = event[@"file"], *path = file.length ? [_folder stringByAppendingPathComponent:file] : @"";
    int result = _scan([event[@"id"] UTF8String], path.UTF8String);
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    _key = [event[@"key"] copy];
    _name = [event[@"name"] copy];
    _next = 0;
    fprintf(stderr, "[s2a] amiibo：放上 %s → %d\n", [event[@"id"] UTF8String], result);
    if (result == 0) [self go:S2AAmiiboScanning at:now];
    else if (result == 1) [self go:S2AAmiiboIdle at:now];
    else [self go:S2AAmiiboFailed at:now];
}
@end

@implementation S2AAmiiboPanel { S2AAmiiboReader *_reader; }
- (instancetype)initWithReader:(S2AAmiiboReader *)reader close:(void (^)(void))close {
    if (!(self = [super initWithKind:@"amiibo" config:@{@"folder": reader.folder, @"game": reader.game, @"used": reader.used, @"language": s2a_mac_cheat_language()} close:close])) return nil;
    _reader = reader;
    [self readerChanged];
    return self;
}
- (void)readerChanged {
    static NSString *const names[] = {@"idle", @"waiting", @"scanning", @"done", @"failed"};
    [self show:@{@"phase": names[_reader.phase], @"used": _reader.used}];
}
- (void)event:(NSDictionary *)event {
    if ([event[@"type"] isEqual:@"scan"]) [_reader scan:event];
    else if ([event[@"type"] isEqual:@"clear"]) [_reader clearUsed];
}
@end
