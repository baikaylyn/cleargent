//
//  ACSparklineView.m
//  ClearGent
//
//  从 src/main.m 拆出，实现逐字未改。
//

#import "ACSparklineView.h"

@implementation ACSparklineView

- (BOOL)isFlipped { return YES; }

- (void)resetCursorRects {
    [super resetCursorRects];
    if (self.onActivate) [self addCursorRect:self.bounds cursor:[NSCursor pointingHandCursor]];
}

- (void)mouseUp:(NSEvent *)event {
    if (!self.onActivate) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(p, self.bounds)) self.onActivate();
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    NSDictionary *hAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor labelColor],
    };
    NSDictionary *tAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName: [NSColor secondaryLabelColor],
    };

    // 玻璃卡片底：菜单本身是半透明材质，图表得有一块自己的落点，
    // 否则折线像浮在菜单里的一张贴纸。用 labelColor 而非白色，深浅两种菜单都成立。
    NSRect card = NSInsetRect(b, 6, 4);
    NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:card xRadius:10 yRadius:10];
    NSGradient *cardFill = [[NSGradient alloc] initWithColors:@[
        [[NSColor labelColor] colorWithAlphaComponent:0.055],
        [[NSColor labelColor] colorWithAlphaComponent:0.016],
    ]];
    [cardFill drawInBezierPath:cardPath angle:90];
    [[[NSColor labelColor] colorWithAlphaComponent:0.10] setStroke];
    cardPath.lineWidth = 1.0;
    [cardPath stroke];

    [self.headline drawAtPoint:NSMakePoint(16, 10) withAttributes:hAttrs];
    NSSize ts = [self.trailing sizeWithAttributes:tAttrs];
    [self.trailing drawAtPoint:NSMakePoint(NSMaxX(b) - 16 - ts.width, 11) withAttributes:tAttrs];

    NSRect plot = NSMakeRect(16, 26, b.size.width - 32, b.size.height - 36);
    NSArray *vals = self.values ?: @[];

    if (vals.count < 2) {
        NSDictionary *eAttrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:10],
            NSForegroundColorAttributeName: [NSColor tertiaryLabelColor],
        };
        NSString *hint = @"再观察几天就能看出趋势";
        NSSize es = [hint sizeWithAttributes:eAttrs];
        [hint drawAtPoint:NSMakePoint(NSMidX(plot) - es.width / 2,
                                      NSMidY(plot) - es.height / 2)
           withAttributes:eAttrs];
        return;
    }

    double mn = 1e18, mx = -1e18;
    for (NSNumber *n in vals) {
        double v = n.doubleValue;
        if (v < mn) mn = v;
        if (v > mx) mx = v;
    }
    if (mx - mn < 1.0) { mn -= 1.0; mx += 1.0; }

    NSBezierPath *base = [NSBezierPath bezierPath];
    [base moveToPoint:NSMakePoint(NSMinX(plot), NSMaxY(plot))];
    [base lineToPoint:NSMakePoint(NSMaxX(plot), NSMaxY(plot))];
    [[NSColor separatorColor] setStroke];
    base.lineWidth = 1.0;
    [base stroke];

    NSUInteger n = vals.count;
    NSBezierPath *line = [NSBezierPath bezierPath];
    NSMutableArray<NSValue *> *points = [NSMutableArray arrayWithCapacity:n];
    NSPoint lastPoint = NSZeroPoint;
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat x = NSMinX(plot) + plot.size.width * (CGFloat)i / (CGFloat)(n - 1);
        double v = [vals[i] doubleValue];
        CGFloat y = NSMaxY(plot) - (CGFloat)((v - mn) / (mx - mn)) * plot.size.height;
        NSPoint p = NSMakePoint(x, y);
        if (i == 0) [line moveToPoint:p]; else [line lineToPoint:p];
        [points addObject:[NSValue valueWithPoint:p]];
        lastPoint = p;
    }

    // 跟主界面同一对强调色，菜单里的图不能还是系统默认蓝
    NSColor *blue = [NSColor colorWithSRGBRed:0x5B / 255.0
                                        green:0x8C / 255.0
                                         blue:1.0 alpha:1.0];
    NSColor *violet = [NSColor colorWithSRGBRed:0x8B / 255.0
                                          green:0x5C / 255.0
                                           blue:0xF6 / 255.0 alpha:1.0];

    NSBezierPath *area = [line copy];
    [area lineToPoint:NSMakePoint(NSMaxX(plot), NSMaxY(plot))];
    [area lineToPoint:NSMakePoint(NSMinX(plot), NSMaxY(plot))];
    [area closePath];
    // isFlipped 下 angle:90 的起点落在视觉上方，正好让面积顶部浓、底部散掉
    NSGradient *fill = [[NSGradient alloc] initWithColors:@[
        [blue colorWithAlphaComponent:0.32],
        [violet colorWithAlphaComponent:0.13],
        [violet colorWithAlphaComponent:0.0],
    ]];
    [fill drawInBezierPath:area angle:90];

    // 外发光：先描一条更宽、更淡的线，从主线边缘透出来
    NSShadow *glow = [[NSShadow alloc] init];
    glow.shadowColor = [blue colorWithAlphaComponent:0.65];
    glow.shadowBlurRadius = 6.0;
    glow.shadowOffset = NSMakeSize(0, 0);
    [NSGraphicsContext saveGraphicsState];
    [glow set];
    [[blue colorWithAlphaComponent:0.5] setStroke];
    line.lineWidth = 3.4;
    line.lineJoinStyle = NSLineJoinStyleRound;
    line.lineCapStyle = NSLineCapStyleRound;
    [line stroke];
    [NSGraphicsContext restoreGraphicsState];

    // 主线渐变：NSBezierPath 的 CGPath 属性 14.0 才有，部署目标是 11，
    // 所以逐段插值描边——圆头圆角接起来，视觉上就是一条连续的蓝→紫线
    for (NSUInteger i = 0; i + 1 < points.count; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)(points.count - 1);
        NSColor *c = [blue blendedColorWithFraction:t ofColor:violet];
        NSBezierPath *seg = [NSBezierPath bezierPath];
        [seg moveToPoint:points[i].pointValue];
        [seg lineToPoint:points[i + 1].pointValue];
        seg.lineWidth = 1.7;
        seg.lineCapStyle = NSLineCapStyleRound;
        [c setStroke];
        [seg stroke];
    }

    // 末点：光晕 + 实心核 + 一点白高光，像真的亮着；光晕会呼吸
    double beat = 0.5 + 0.5 * sin(2.0 * M_PI * self.clock / 2.6);
    CGFloat haloR = 5.5 + 1.4 * beat;
    NSRect halo = NSMakeRect(lastPoint.x - haloR, lastPoint.y - haloR, haloR * 2, haloR * 2);
    [[blue colorWithAlphaComponent:0.18 + 0.16 * beat] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:halo] fill];
    NSRect core = NSMakeRect(lastPoint.x - 3, lastPoint.y - 3, 6, 6);
    [violet setFill];
    [[NSBezierPath bezierPathWithOvalInRect:core] fill];
    NSRect spec = NSMakeRect(lastPoint.x - 1.1, lastPoint.y - 1.1, 2.2, 2.2);
    [[NSColor whiteColor] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:spec] fill];

    // 一束光沿着曲线巡游。裁一个平移的窗口把主线重描一遍——但硬边会看出矩形切口，
    // 所以改成「把描边形状当裁剪区、再横着铺一条透明→亮→透明的渐变」，尾巴就是软的。
    // NSBezierPath 的 CGPath 属性要 macOS 14，部署目标是 11，所以折线自己用 CGPath 拼。
    if (points.count >= 2) {
        double t = fmod(self.clock / 5.0, 1.0);
        CGFloat winW = 56.0;
        CGFloat winCenter = NSMinX(plot) + winW / 2
            + t * (plot.size.width - winW);
        NSRect win = NSMakeRect(winCenter - winW / 2, NSMinY(plot) - 8,
                                winW, plot.size.height + 16);

        CGMutablePathRef cp = CGPathCreateMutable();
        for (NSUInteger i = 0; i < points.count; i++) {
            NSPoint pt = points[i].pointValue;
            if (i == 0) CGPathMoveToPoint(cp, NULL, pt.x, pt.y);
            else CGPathAddLineToPoint(cp, NULL, pt.x, pt.y);
        }
        CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, win);
        CGContextAddPath(ctx, cp);
        CGContextSetLineWidth(ctx, 2.4);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        // 必须先 ReplacePathWithStrokedPath：否则 CGContextClip 按折线隐式闭合的「填充区」裁剪，
        // 会在拐点处切出一块梯形/楔形亮斑（菜单趋势卡里那块白灰光斑的根因）
        CGContextReplacePathWithStrokedPath(ctx);
        CGContextClip(ctx);                       // 裁成描边本身的形状
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[12] = {0.78, 0.93, 1.0, 0.0,
                             0.93, 0.98, 1.0, 0.95,
                             0.78, 0.93, 1.0, 0.0};
        CGFloat locs[3] = {0.0, 0.5, 1.0};
        CGGradientRef comet = CGGradientCreateWithColorComponents(space, comps, locs, 3);
        CGContextDrawLinearGradient(ctx, comet,
                                    CGPointMake(NSMinX(win), 0), CGPointMake(NSMaxX(win), 0),
                                    kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(comet);
        CGColorSpaceRelease(space);
        CGContextRestoreGState(ctx);
        CGPathRelease(cp);

        // 光点：在折线点之间插值出来的当前位置
        double pos = t * (points.count - 1);
        NSUInteger idx = MIN(points.count - 2, (NSUInteger)pos);
        double frac = pos - (double)idx;
        NSPoint a = points[idx].pointValue;
        NSPoint c = points[idx + 1].pointValue;
        NSPoint p = NSMakePoint(a.x + (c.x - a.x) * frac, a.y + (c.y - a.y) * frac);
        NSShadow *spark = [[NSShadow alloc] init];
        spark.shadowColor = [[NSColor whiteColor] colorWithAlphaComponent:0.85];
        spark.shadowBlurRadius = 5.0;
        spark.shadowOffset = NSMakeSize(0, 0);
        [NSGraphicsContext saveGraphicsState];
        [spark set];
        [[NSColor colorWithSRGBRed:0.88 green:0.97 blue:1.0 alpha:0.95] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 2.1, p.y - 2.1, 4.2, 4.2)] fill];
        [NSGraphicsContext restoreGraphicsState];
    }
}

@end
