//
//  ACMenuViews.m
//  ClearGent
//
//  自绘下拉面板的实现与 SF Symbol 上色辅助。从 src/main.m 拆出，实现逐字未改。
//

#import "ACMenuViews.h"

/* ---------------- 自绘下拉面板（替代 NSMenu） ---------------- */

// 原生 NSMenu 在 macOS 上永远是 NSVisualEffectView 材质：身后的文档、壁纸都会透出来，
// 公开 API 里没有任何开关能关掉。要「彻底不透」只能自己开一个无边框 NSPanel 来画。
// 好处是样式控制权全收回来了：圆角、描边、悬停、强调色都能和主界面同一套。
//
// 另一个副作用是必须自己处理「点空白处收起」和 Esc：原生菜单由系统托管，
// 自绘面板得靠事件监视器 + resignKey 来补齐，见 AppController 里的 open/close 两个方法。

// SF Symbol 上色：NSImage 没有 contentTintColor，只能自己画一遍再用 SourceAtop 填色
static NSImage *ACSymbolImage(NSString *name, CGFloat pt, NSColor *color) {
    NSImage *base = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    if (!base) return nil;
    NSImage *scaled = [base imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithPointSize:pt weight:NSFontWeightMedium]];
    if (!scaled) scaled = base;
    NSSize sz = scaled.size;
    return [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect r) {
        [scaled drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                 fraction:1.0 respectFlipped:YES hints:nil];
        [color set];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceAtop);
        return YES;
    }];
}

static NSColor *ACAccentBlue(void) {
    return [NSColor colorWithSRGBRed:0x5B / 255.0 green:0x8C / 255.0 blue:1.0 alpha:1.0];
}

static NSColor *ACAccentOrange(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0x6B / 255.0 blue:0x45 / 255.0 alpha:1.0];
}

// 一行菜单项：图标 + 标题 + 右侧补充信息，悬停高亮，点一下执行 block。
// 用 block 而不是 target/action，省掉 performSelector 在 ARC 下的告警。
// @interface ACMenuRowView 见 ACMenuViews.h

@implementation ACMenuRowView {
    BOOL _hovered;
    NSTrackingArea *_tracking;
}

- (BOOL)isFlipped { return YES; }

- (void)setHoveredForTest:(BOOL)hovered {
    _hovered = hovered;
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingMouseEnteredAndExited |
                                                      NSTrackingActiveAlways |
                                                      NSTrackingInVisibleRect)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event {
    if (!self.enabled) return;
    _hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    _hovered = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (!self.enabled || !self.onActivate) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, self.bounds)) return;
    self.onActivate();
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    BOOL hot = _hovered && self.enabled;
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 4, 1)
                                                        xRadius:7 yRadius:7];

    if (hot) {
        [[[NSColor whiteColor] colorWithAlphaComponent:0.085] setFill];
        [pill fill];
    }

    NSColor *titleColor = self.enabled
        ? (hot && self.destructive ? ACAccentOrange()
                                   : [NSColor colorWithWhite:0.93 alpha:1.0])
        : [NSColor colorWithWhite:0.32 alpha:1.0];
    NSColor *iconColor = hot ? (self.destructive ? ACAccentOrange() : ACAccentBlue())
                             : [titleColor colorWithAlphaComponent:0.85];

    // 悬停时左侧一道强调色短线，沿用主界面「选中」的视觉语言
    if (hot) {
        NSRect bar = NSMakeRect(NSMinX(b) + 4, NSMidY(b) - 7, 2, 14);
        [(self.destructive ? ACAccentOrange() : ACAccentBlue()) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1 yRadius:1] fill];
    }

    if (self.symbol.length) {
        NSImage *icon = ACSymbolImage(self.symbol, 12.5, iconColor);
        if (icon) {
            NSSize is = icon.size;
            [icon drawInRect:NSMakeRect(15, NSMidY(b) - is.height / 2, is.width, is.height)
                    fromRect:NSZeroRect
                   operation:NSCompositingOperationSourceOver
                    fraction:1.0
              respectFlipped:YES
                       hints:nil];
        }
    }

    NSDictionary *tAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: titleColor,
    };
    NSString *title = self.title ?: @"";
    NSSize ts = [title sizeWithAttributes:tAttrs];
    [title drawAtPoint:NSMakePoint(40, NSMidY(b) - ts.height / 2)
        withAttributes:tAttrs];

    if (self.detail.length) {
        NSDictionary *dAttrs = @{
            NSFontAttributeName:
                [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName:
                [NSColor colorWithWhite:1.0 alpha:self.enabled ? 0.45 : 0.22],
        };
        NSSize ds = [self.detail sizeWithAttributes:dAttrs];
        [self.detail drawAtPoint:NSMakePoint(NSMaxX(b) - 15 - ds.width,
                                             NSMidY(b) - ds.height / 2)
                  withAttributes:dAttrs];
    }

    if (self.accentDot && self.enabled) {
        const CGFloat r = 3.5;
        NSRect dot = NSMakeRect(NSMaxX(b) - 15 - r * 2,
                                NSMidY(b) - r, r * 2, r * 2);
        [[NSColor systemOrangeColor] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }
}

@end

// 面板里的一条分隔线
// @interface ACMenuSeparatorView 见 ACMenuViews.h

@implementation ACMenuSeparatorView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = NSInsetRect(self.bounds, 14, 0);
    [[[NSColor whiteColor] colorWithAlphaComponent:0.075] setFill];
    NSRectFill(NSMakeRect(NSMinX(b), NSMidY(b), b.size.width, 1));
}
@end

// 无边框窗口默认 canBecomeKeyWindow=NO，那样面板拿不到键盘事件：
// Esc 关不掉、resignKey 也不会回调（点外面的窗口收不起来）。重写一下放开。
// @interface ACMenuPanel 见 ACMenuViews.h

@implementation ACMenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

// 面板底：不透明深色卡片 + 细描边。窗口本身是透明的（好让圆角外有真实阴影），
// 但这块矩形是实心的 —— 所以「透」这件事到这里就彻底结束了。
// @interface ACMenuPanelView 见 ACMenuViews.h

@implementation ACMenuPanelView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:13 yRadius:13];

    // 上浅下深，两色都是 alpha=1，不叠任何半透明材质
    NSGradient *fill = [[NSGradient alloc]
        initWithStartingColor:[NSColor colorWithSRGBRed:0.086 green:0.090 blue:0.106 alpha:1.0]
                  endingColor:[NSColor colorWithSRGBRed:0.043 green:0.047 blue:0.059 alpha:1.0]];
    [NSGraphicsContext saveGraphicsState];
    [card addClip];
    [fill drawFromPoint:NSMakePoint(NSMidX(b), NSMinY(b))
                toPoint:NSMakePoint(NSMidX(b), NSMaxY(b))
                options:0];
    [NSGraphicsContext restoreGraphicsState];

    [[[NSColor whiteColor] colorWithAlphaComponent:0.12] setStroke];
    card.lineWidth = 1.0;
    [card stroke];
}
@end
