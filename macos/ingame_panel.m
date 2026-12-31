// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#import "ingame_panel.h"
#include <dlfcn.h>

typedef NSView *(*make_fn)(NSString *, NSDictionary *, NSString *(^)(NSString *, NSString *), void (^)(NSDictionary *));
static make_fn make_view;
static void (*update_view)(NSView *, NSDictionary *);
static void (*input_view)(NSView *, int);

static void load(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("@executable_path/libs2a_ingame.dylib", RTLD_NOW | RTLD_LOCAL);
        if (!lib) { fprintf(stderr, "[s2a] 游戏中面板：库装不上，金手指和 amiibo 面板打不开：%s\n", dlerror()); return; }
        update_view = (void (*)(NSView *, NSDictionary *))dlsym(lib, "s2a_ingame_update");
        input_view = (void (*)(NSView *, int))dlsym(lib, "s2a_ingame_input");
        make_fn make = (make_fn)dlsym(lib, "s2a_ingame_view");
        if (update_view && input_view) make_view = make;
        if (!make_view) fprintf(stderr, "[s2a] 游戏中面板：库和游戏窗口版本不一致，面板打不开\n");
    });
}
void s2a_ingame_preload(void) { dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ load(); }); }
NSView *s2a_ingame_make(NSString *kind, NSDictionary *config, void (^event)(NSDictionary *)) {
    load();
    return make_view ? make_view(kind, config, ^(NSString *key, NSString *fallback) { return s2a_mac_cheat_text(key, fallback); }, event) : nil;
}
void s2a_ingame_update(NSView *view, NSDictionary *state) { if (view && update_view) update_view(view, state); }

@implementation S2AInGamePanel {
    NSView *_view;
    NSDictionary *_glyphs;
    void (^_close)(void);
    S2APanelInput _held;
    NSTimeInterval _heldSince, _nextMove;
}
- (instancetype)initWithKind:(NSString *)kind config:(NSDictionary *)config close:(void (^)(void))close {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _close = [close copy];
    __weak S2AInGamePanel *weakSelf = self;
    _view = s2a_ingame_make(kind, config, ^(NSDictionary *event) {
        S2AInGamePanel *panel = weakSelf;
        if (!panel) return;
        if ([event[@"type"] isEqual:@"close"]) panel->_close(); else [panel event:event];
    });
    if (!_view) return nil;
    self.wantsLayer = YES;
    NSShadow *shadow = [NSShadow new];
    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.4]; shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSMakeSize(0, -8);
    self.shadow = shadow;
    [self addSubview:_view];
    [NSLayoutConstraint activateConstraints:@[
        [_view.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [_view.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_view.topAnchor constraintEqualToAnchor:self.topAnchor], [_view.bottomAnchor constraintEqualToAnchor:self.bottomAnchor]]];
    return self;
}
- (void)event:(NSDictionary *)event { (void)event; }
- (void)show:(NSDictionary *)state {
    if ([state isEqual:_shown]) return;
    _shown = [state copy];
    s2a_ingame_update(_view, state);
}
- (void)setGlyphs:(NSDictionary *)glyphs {
    if ([glyphs isEqual:_glyphs]) return;
    _glyphs = [glyphs copy];
    s2a_ingame_update(_view, @{@"glyphs": glyphs});
}
- (void)send:(S2APanelInput)input { if (input_view) input_view(_view, input); }
- (void)holdDirection:(S2APanelInput)direction atTime:(NSTimeInterval)now {
    if (direction != _held) {
        _held = direction;
        _heldSince = now;
        _nextMove = now + 0.26;
    } else {
        if (!direction || now < _nextMove) return;
        _nextMove = now + (now - _heldSince < 1.0 ? 0.065 : 0.035);
    }
    if (direction) [self send:direction];
}
- (BOOL)handleKeyDown:(NSEvent *)event {
    NSText *editor = [self.window.firstResponder isKindOfClass:NSText.class] ? (NSText *)self.window.firstResponder : nil;
    if (editor && [editor isDescendantOf:self]) {
        // 输入法还没选完字：上下、回车、Esc 都是给它的
        if ([editor isKindOfClass:NSTextView.class] && ((NSTextView *)editor).hasMarkedText) return NO;
        switch (event.keyCode) {
            case 53: case 36: case 48: [self.window makeFirstResponder:self.superview]; return YES;   // Esc / 回车 / Tab：打完了，回到面板
            case 125: [self.window makeFirstResponder:self.superview]; [self send:S2APanelDown]; return YES;
            default: return NO;
        }
    }
    switch (event.keyCode) {
        case 53: if (!event.isARepeat) [self send:S2APanelBack]; break;
        case 126: [self send:S2APanelUp]; break;
        case 125: [self send:S2APanelDown]; break;
        case 123: [self send:S2APanelLeft]; break;
        case 124: [self send:S2APanelRight]; break;
        case 36: case 49: if (!event.isARepeat) [self send:S2APanelAccept]; break;
    }
    return YES;
}
@end
