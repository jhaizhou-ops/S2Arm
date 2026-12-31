// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#import "cheat_panel.h"
#import "../ios/cheats_parse.h"
#import "../ios/s2a_l10n.h"
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

NSString *s2a_mac_cheat_language(void) { return @(s2a_ui_lang_pick(getenv("S2A_UI_LANGUAGE"), NSLocale.preferredLanguages.firstObject.UTF8String)); }
NSString *s2a_mac_cheat_text(NSString *key, NSString *fallback) {
    static NSBundle *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:s2a_mac_cheat_language() withExtension:@"lproj"];
        if (url) table = [NSBundle bundleWithURL:url];
    });
    return [table localizedStringForKey:key value:fallback table:@"S2ArmHost"] ?: fallback;
}

// 引擎写在 status.txt 里的状态 → 面板上的字、颜色、下一步
static NSDictionary *statusLine(NSString *status) {
    NSString *otherFile = s2a_mac_cheat_text(@"ingame.cheats.hint.otherFile", @"Try another cheat file");
    if ([status hasPrefix:@"生效中"]) return @{@"tone": @"good", @"state": s2a_mac_cheat_text(@"cheats.status.active", @"Active")};
    if ([status isEqual:@"地址未就绪"])
        return @{@"tone": @"warning", @"state": s2a_mac_cheat_text(@"cheats.status.addressNotReady", @"Address not ready"),
                 @"hint": s2a_mac_cheat_text(@"ingame.cheats.hint.address", @"Starts by itself once the game is ready")};
    if ([status isEqual:@"改代码，没编进包"])
        return @{@"tone": @"warning", @"state": s2a_mac_cheat_text(@"ingame.cheats.notPacked", @"Not in this build"),
                 @"hint": s2a_mac_cheat_text(@"ingame.cheats.hint.rebuild", @"Build the game again, then try")};
    if ([status isEqual:@"改代码，不支持"])
        return @{@"tone": @"bad", @"state": s2a_mac_cheat_text(@"ingame.cheats.unsupported", @"Not supported"), @"hint": otherFile};
    if ([status isEqual:@"指令有误"])
        return @{@"tone": @"bad", @"state": s2a_mac_cheat_text(@"cheats.status.badInstruction", @"Invalid instruction"), @"hint": otherFile};
    if ([status isEqual:@"执行出错"])
        return @{@"tone": @"bad", @"state": s2a_mac_cheat_text(@"cheats.status.execError", @"Execution error"), @"hint": otherFile};
    // 引擎还没读到这次的开关，或游戏还没装载完
    if (!status || [status isEqual:@"关"] || [status hasPrefix:@"关（"] || [status isEqual:@"游戏未装载"])
        return @{@"tone": @"plain", @"state": s2a_mac_cheat_text(@"cheats.status.pending", @"Waiting to take effect…")};
    return @{@"tone": @"warning", @"state": status};
}

static BOOL noSuchFile(NSError *error) {
    return [error.domain isEqual:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError;
}

static NSString *readText(NSURL *url, NSError **error) {
    return [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:error];
}

static NSMutableSet *enabledEntries(NSURL *dir, NSError **error) {
    NSError *failure = nil;
    NSString *text = readText([dir URLByAppendingPathComponent:@"enabled.txt"], &failure);
    if (!text && !noSuchFile(failure)) {
        if (error) *error = failure;
        return nil;
    }
    NSMutableSet *entries = [NSMutableSet set];
    for (NSString *key in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
        if (key.length) [entries addObject:key];
    return entries;
}

// 启动器的 pack/jobs/cheats.py 也锁这个文件，再读、改一条并原子替换 enabled.txt。
static NSError *saveEnabled(NSURL *dir, NSString *key, BOOL on) {
    NSURL *lock = [dir URLByAppendingPathComponent:@".enabled.lock"];
    int fd = open(lock.fileSystemRepresentation, O_CREAT | O_WRONLY | O_CLOEXEC, 0600);
    if (fd < 0) return [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    NSError *error = nil;
    // 最多等待半秒；在后台队列上，避免设置窗口和游戏输入等待磁盘。
    int rc, attempts = 0;
    do {
        rc = flock(fd, LOCK_EX | LOCK_NB);
        if (rc == 0 || (errno != EWOULDBLOCK && errno != EINTR)) break;
        usleep(10000);
    } while (++attempts < 50);
    if (rc != 0) error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    else {
        NSMutableSet *entries = enabledEntries(dir, &error);
        if (entries) {
            if (on) [entries addObject:key];
            else [entries removeObject:key];
            NSArray *sorted = [[entries allObjects] sortedArrayUsingSelector:@selector(compare:)];
            NSString *body = [sorted componentsJoinedByString:@"\n"];
            if (body.length) body = [body stringByAppendingString:@"\n"];
            [body writeToURL:[dir URLByAppendingPathComponent:@"enabled.txt"] atomically:YES encoding:NSUTF8StringEncoding error:&error];
        }
    }
    close(fd);
    return error;
}

static NSString *fileBuild(NSString *name, NSString *text) {
    static NSRegularExpression *headerBuild;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        headerBuild = [NSRegularExpression regularExpressionWithPattern:@"BID\\s*=\\s*([0-9A-F]{16})"
                                                               options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSString *first = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] firstObject];
    NSTextCheckingResult *match = [headerBuild firstMatchInString:first options:0 range:NSMakeRange(0, first.length)];
    if (match) return [first substringWithRange:[match rangeAtIndex:1]].uppercaseString;
    NSString *bid = [name componentsSeparatedByString:@"."].firstObject.uppercaseString;
    if (bid.length != 16) return nil;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEF"] invertedSet];
    return [bid rangeOfCharacterFromSet:invalid].location == NSNotFound ? bid : nil;
}

@implementation S2ACheatPanel {
    NSURL *_dir;
    NSString *_bid;
    NSArray<NSDictionary *> *_groups;   // {title, error?, rows: [{key, name, mismatch}]}
    NSDictionary *_statuses, *_toast;
    NSSet *_enabled;
    BOOL _failed;
    NSTimer *_timer;
    NSMutableDictionary<NSString *, NSNumber *> *_pending;
    dispatch_queue_t _writes;
}

- (instancetype)initWithDirectory:(NSURL *)directory buildID:(NSString *)buildID close:(void (^)(void))close {
    if (!(self = [super initWithKind:@"cheats" config:@{} close:close])) return nil;
    _dir = directory;
    _bid = buildID.uppercaseString;
    _pending = [NSMutableDictionary dictionary];
    _writes = dispatch_queue_create("s2arm.mac.cheats", DISPATCH_QUEUE_SERIAL);
    self.accessibilityIdentifier = @"cheats.panel";
    [self loadEntries];
    [self refreshStatus];
    return self;
}

- (void)viewDidMoveToSuperview {
    [super viewDidMoveToSuperview];
    [_timer invalidate]; _timer = nil;
    if (!self.superview) return;
    __weak S2ACheatPanel *weakSelf = self;
    _timer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *t) { [weakSelf refreshStatus]; }];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)loadEntries {
    NSMutableArray *groups = [NSMutableArray array];
    NSError *error = nil;
    NSArray *files = _dir ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:_dir.path error:&error] : nil;
    NSData *data = files ? [NSData dataWithContentsOfURL:[_dir URLByAppendingPathComponent:@"sources.json"]] : nil;
    id metadata = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *sources = [metadata isKindOfClass:NSDictionary.class] ? metadata : nil;
    NSString *bid = _bid.length >= 16 ? [_bid substringToIndex:16] : nil;
    for (NSString *file in [files sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        if (![file.pathExtension.lowercaseString isEqual:@"txt"] || [file hasPrefix:@"."] ||
            [file isEqual:@"enabled.txt"] || [file isEqual:@"status.txt"]) continue;
        NSString *text = readText([_dir URLByAppendingPathComponent:file], NULL);
        if (!text) continue;
        NSString *want = fileBuild(file, text);
        BOOL mismatch = want && bid && ![bid isEqualToString:want];
        // 与启动器 listing() 同口径：隐藏公开库的错版本文件，玩家导入的保留并显示原因。
        id source = sources[file];
        if (mismatch && [source isKindOfClass:NSDictionary.class] && [source[@"from"] isEqual:@"library"]) continue;
        NSArray *entries = s2a_cheats_parse(text);
        if (!entries) {
            [groups addObject:@{@"title": file, @"error": s2a_mac_cheat_text(@"cheats.status.badFormat", @"Invalid format"), @"rows": @[]}];
            continue;
        }
        if (!entries.count) continue;
        NSMutableArray *rows = [NSMutableArray array];
        [groups addObject:@{@"title": file, @"rows": rows}];
        NSMutableSet *seen = [NSMutableSet set];
        BOOL folderEnded = NO;
        for (NSDictionary *entry in entries) {
            if ([entry[@"master"] boolValue]) continue;
            NSString *name = entry[@"name"];
            NSInteger folder = [entry[@"folder"] integerValue];
            if (folder == 1) { rows = [NSMutableArray array]; [groups addObject:@{@"title": name, @"rows": rows}]; folderEnded = NO; }
            if (folder == 2) folderEnded = YES;
            if (folder || [seen containsObject:name]) continue;
            if (folderEnded) { rows = [NSMutableArray array]; [groups addObject:@{@"title": file, @"rows": rows}]; folderEnded = NO; }   // 分组结束后又回到文件这一层
            [seen addObject:name];
            [rows addObject:@{@"name": name, @"key": [NSString stringWithFormat:@"%@/%@", file, name], @"mismatch": @(mismatch)}];
        }
    }
    _groups = groups;
    _failed = error && !noSuchFile(error);
}

- (void)refreshStatus {
    NSError *error = nil;
    NSSet *enabled = _dir ? enabledEntries(_dir, &error) : [NSSet set];
    if (enabled) {
        NSMutableDictionary *status = [NSMutableDictionary dictionary];
        NSString *text = readText([_dir URLByAppendingPathComponent:@"status.txt"], NULL);
        for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSRange tab = [line rangeOfString:@"\t"];
            if (tab.location != NSNotFound) status[[line substringToIndex:tab.location]] = [line substringFromIndex:NSMaxRange(tab)];
        }
        _enabled = enabled; _statuses = status;
    } else if (!_enabled) _failed = YES;   // 打开时就读不到；中途一次没读到就留着上一次的，下一拍再读
    [self publish];
}

- (void)publish {
    NSMutableArray *groups = [NSMutableArray array];
    NSInteger on = 0, broken = 0;
    for (NSDictionary *group in _groups) {
        NSMutableArray *rows = [NSMutableArray array];
        for (NSDictionary *entry in group[@"rows"]) {
            NSString *key = entry[@"key"];
            BOOL mismatch = [entry[@"mismatch"] boolValue], busy = _pending[key] != nil;
            BOOL enabled = busy ? _pending[key].boolValue : [_enabled containsObject:key];
            NSMutableDictionary *row = [@{@"key": key, @"name": entry[@"name"], @"on": @(enabled), @"busy": @(busy),
                                          @"enabled": @(enabled || !mismatch)} mutableCopy];
            if (mismatch) [row addEntriesFromDictionary:@{@"tone": @"plain", @"state": s2a_mac_cheat_text(@"ingame.cheats.mismatch", @"Wrong version"),
                               @"hint": s2a_mac_cheat_text(@"ingame.cheats.hint.version", @"This file is for another version of the game")}];
            else if (enabled) [row addEntriesFromDictionary:statusLine(_statuses[key])];
            else if ([_statuses[key] hasPrefix:@"生效中"]) [row addEntriesFromDictionary:statusLine(nil)];   // 关了，引擎还没停下
            if (enabled) { on++; if (mismatch || row[@"hint"]) broken++; }
            [rows addObject:row];
        }
        NSMutableDictionary *shown = [@{@"title": group[@"title"], @"rows": rows} mutableCopy];
        shown[@"error"] = group[@"error"];
        if (rows.count) shown[@"count"] = @(rows.count);
        [groups addObject:shown];
    }
    NSString *status = @"", *tone = @"plain";
    if (_failed) { status = s2a_mac_cheat_text(@"ingame.readFailed", @"Couldn’t read"); tone = @"bad"; }
    else if (broken) { status = [s2a_mac_cheat_text(@"ingame.cheats.broken", @"%@ not working") stringByReplacingOccurrencesOfString:@"%@" withString:@(broken).stringValue]; tone = @"warning"; }
    else if (on) status = [s2a_mac_cheat_text(@"ingame.cheats.on", @"%@ on") stringByReplacingOccurrencesOfString:@"%@" withString:@(on).stringValue];
    NSMutableDictionary *state = [@{@"groups": groups, @"failed": @(_failed), @"status": status, @"tone": tone} mutableCopy];
    state[@"toast"] = _toast;
    [self show:state];
}

- (void)event:(NSDictionary *)event {
    if ([event[@"type"] isEqual:@"toggle"]) [self setEntry:event[@"key"] enabled:[event[@"on"] boolValue]];
}
- (void)setEntry:(NSString *)key enabled:(BOOL)on {
    NSDictionary *entry = nil;
    for (NSDictionary *group in _groups) for (NSDictionary *row in group[@"rows"]) if ([row[@"key"] isEqual:key]) entry = row;
    if (!entry || _pending[key] || (on && [entry[@"mismatch"] boolValue])) return;
    _pending[key] = @(on);
    _toast = nil;
    [self publish];
    NSURL *dir = _dir;
    dispatch_async(_writes, ^{
        NSError *error = saveEnabled(dir, key, on);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_pending removeObjectForKey:key];
            if (error) {
                fprintf(stderr, "[s2a] 金手指开关没存下：%s\n", error.localizedDescription.UTF8String);
                NSString *back = on ? s2a_mac_cheat_text(@"ingame.cheats.backOff", @"%@ is off again. Try once more")
                                    : s2a_mac_cheat_text(@"ingame.cheats.backOn", @"%@ is on again. Try once more");
                self->_toast = @{@"title": s2a_mac_cheat_text(@"ingame.cheats.notSaved", @"Couldn’t save the switch"),
                                 @"detail": [back stringByReplacingOccurrencesOfString:@"%@" withString:entry[@"name"]]};
            }
            [self refreshStatus];
        });
    });
}
@end
