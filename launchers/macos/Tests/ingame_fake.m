// 输入单测用的假面板库（顶替 libs2a_ingame.dylib）：不画，只记下收到的操作，并让测试替面板发事件
#import <AppKit/AppKit.h>
int ingame_fake_inputs[256], ingame_fake_count;
void (^ingame_fake_event)(NSDictionary *);
NSView *s2a_ingame_view(NSString *kind, NSDictionary *config, NSString *(^text)(NSString *, NSString *), void (^event)(NSDictionary *)) {
    (void)config; (void)text;
    if (![kind isEqual:@"banner"]) ingame_fake_event = [event copy];
    NSView *view = [NSView new];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    return view;
}
void s2a_ingame_update(NSView *view, NSDictionary *state) { (void)view; (void)state; }
void s2a_ingame_input(NSView *view, int input) { (void)view; if (ingame_fake_count < 256) ingame_fake_inputs[ingame_fake_count++] = input; }
