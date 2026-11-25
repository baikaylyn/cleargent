//
//  ACMenuHeaderView.m
//  ClearGent
//
//  从 src/main.m 拆出，实现逐字未改。
//

#import "ACMenuHeaderView.h"
#import "ACStatusGlyph.h"

@implementation ACMenuHeaderView

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor labelColor],
    };

    double breath = 0.5 + 0.5 * sin(2.0 * M_PI * self.clock / 2.0);
    BOOL dim = !self.cleanable && !self.scanning;
    CGFloat dotR = self.scanning ? (3.1 + 1.1 * breath) : 3.4;
    NSRect dot = NSMakeRect(3.0, NSMidY(b) - dotR, dotR * 2, dotR * 2);
    NSBezierPath *dotPath = [NSBezierPath bezierPathWithOvalInRect:dot];

    if (dim) {
        [[NSColor tertiaryLabelColor] setFill];
        [dotPath fill];
    } else {
        NSShadow *glow = [[NSShadow alloc] init];
        glow.shadowColor = [GlyphTeal() colorWithAlphaComponent:
                            self.scanning ? (0.30 + 0.40 * breath) : 0.30];
        glow.shadowBlurRadius = self.scanning ? (3.0 + 2.2 * breath) : 3.0;
        glow.shadowOffset = NSMakeSize(0, 0);
        [NSGraphicsContext saveGraphicsState];
        [glow set];
        [GlyphTeal() setFill];
        [dotPath fill];
        [NSGraphicsContext restoreGraphicsState];
    }

    NSString *t = self.text ?: @"";
    NSSize ts = [t sizeWithAttributes:attrs];
    // 面板是固定宽度，文字过长时要省略号收尾而不是被边缘硬切
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *drawAttrs = [attrs mutableCopy];
    drawAttrs[NSParagraphStyleAttributeName] = ps;
    NSRect textRect = NSMakeRect(16, NSMidY(b) - ts.height / 2, NSWidth(b) - 22, ts.height);
    [t drawInRect:textRect withAttributes:drawAttrs];
}

@end
