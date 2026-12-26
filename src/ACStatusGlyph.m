//
//  ACStatusGlyph.m
//  ClearGent
//
//  从 src/main.m 拆出，实现逐字未改。
//

#import "ACStatusGlyph.h"

// 菜单栏只有 18pt，装不下装饰。整套画法只留三层：
// 单色轮廓（桶）+ 青色液位（可清理量）+ 一圈呼吸辉光（有东西可清时亮起）。
// 扫描中另有一道细线掠过桶身——静止时整枚图标是安静的，不打扰。
//
// NSStatusBarButton 按 18pt 点尺寸调用 drawInRect:，直接画贝塞尔路径就能拿到
// Retina 清晰度，不必自建 2x 位图。

const CGFloat kGlyphSize = 18.0;
static const CGRect kGlyphBody = {{4.30, 1.70}, {9.40, 10.60}};
static const CGRect kGlyphLid = {{2.10, 12.40}, {13.80, 1.80}};

// 与应用图标同一套强调色
NSColor *GlyphTeal(void) {
    return [NSColor colorWithSRGBRed:56.0 / 255.0 green:205.0 / 255.0 blue:191.0 / 255.0 alpha:1.0];
}
static NSColor *GlyphTealBright(void) {
    return [NSColor colorWithSRGBRed:96.0 / 255.0 green:234.0 / 255.0 blue:220.0 / 255.0 alpha:1.0];
}
static NSColor *GlyphTealDeep(void) {
    return [NSColor colorWithSRGBRed:22.0 / 255.0 green:140.0 / 255.0 blue:131.0 / 255.0 alpha:1.0];
}

// 液位三档配色：少 → 青绿，中 → 琥珀，多 → 橙红。
// 颜色和液位高度一起读，一眼就能判断「现在要不要清」，比只看高度快。
// 亮/暗两个变体用混合算出来，避免每个色再写三个常量。
static NSColor *GlyphAccent(double ratio) {
    if (ratio > 0.62) {
        return [NSColor colorWithSRGBRed:255.0 / 255.0 green:107.0 / 255.0
                                   blue:69.0 / 255.0 alpha:1.0];     // 橙红
    }
    if (ratio > 0.28) {
        return [NSColor colorWithSRGBRed:240.0 / 255.0 green:180.0 / 255.0
                                   blue:41.0 / 255.0 alpha:1.0];     // 琥珀
    }
    return GlyphTeal();                                              // 青绿
}

static NSColor *GlyphAccentBright(double ratio) {
    return [GlyphAccent(ratio) blendedColorWithFraction:0.32 ofColor:[NSColor whiteColor]];
}

static NSColor *GlyphAccentDeep(double ratio) {
    return [GlyphAccent(ratio) blendedColorWithFraction:0.42 ofColor:[NSColor blackColor]];
}

@implementation ACStatusGlyph

// 统一用 labelColor：在状态栏的绘制上下文里它就是「菜单栏前景色」，
// 深色菜单栏取白、浅色菜单栏取黑，开不开菜单都一致。
// 原先 menuOpen 时强行翻成 0.13 近黑，是假设系统一定会给状态项垫高亮底；
// macOS 15 上多数情况并不垫，结果就是「点一下图标多出一圈黑描边」。
- (NSColor *)monoColor {
    if (self.monoColorOverride) return self.monoColorOverride;
    return [NSColor labelColor];
}

- (NSBezierPath *)bodyPath {
    return [NSBezierPath bezierPathWithRoundedRect:kGlyphBody xRadius:2.4 yRadius:2.4];
}

// 液体裁在桶身内侧，不能压到描边上
- (NSBezierPath *)innerBodyPath {
    return [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(kGlyphBody, 1.05, 1.05)
                                           xRadius:1.7 yRadius:1.7];
}

- (NSBezierPath *)lidPath {
    return [NSBezierPath bezierPathWithRoundedRect:kGlyphLid xRadius:0.9 yRadius:0.9];
}

// 提手是一段拱，不是方块——方块会显得笨重
- (NSBezierPath *)handlePath {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(7.05, 14.35)];
    [p curveToPoint:NSMakePoint(10.95, 14.35)
       controlPoint1:NSMakePoint(7.05, 16.75)
       controlPoint2:NSMakePoint(10.95, 16.75)];
    return p;
}

// 呼吸辉光：径向渐变，比阴影干净，不会糊成一团
- (void)drawHalo {
    double breath = 0.5 + 0.5 * sin(2.0 * M_PI * self.clock / 2.8);
    CGFloat intensity = (self.cleanable ? 0.18 + 0.24 * breath : 0.0)
                      + (self.scanning ? 0.14 : 0.0);
    if (intensity <= 0.01) return;

    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    NSColor *accent = GlyphAccent(self.fillRatio);
    NSArray *cols = @[(id)[accent colorWithAlphaComponent:intensity].CGColor,
                      (id)[accent colorWithAlphaComponent:0.0].CGColor];
    CGGradientRef grad = CGGradientCreateWithColors(space, (__bridge CFArrayRef)cols, NULL);
    CGContextDrawRadialGradient(ctx, grad, CGPointMake(9.0, 8.3), 0,
                                CGPointMake(9.0, 8.3), 10.0,
                                kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(grad);
    CGColorSpaceRelease(space);
}

// 桶内液位：波浪面 + 竖向渐变 + 一道亮的弯月线
- (void)drawLiquid {
    if (self.fillRatio <= 0.002) return;
    NSRect inner = NSInsetRect(kGlyphBody, 1.05, 1.05);
    CGFloat baseY = NSMinY(inner) + 0.35;
    CGFloat topY = NSMaxY(inner) - 0.35;
    CGFloat surface = baseY + (topY - baseY) * (CGFloat)self.fillRatio;
    CGFloat amp = self.scanning ? 0.60 : 0.40;
    CGFloat waveLen = 7.0;
    double phase = 2.0 * M_PI * (self.clock / 3.6);

    NSBezierPath *liquid = [NSBezierPath bezierPath];
    NSBezierPath *top = [NSBezierPath bezierPath];
    const int steps = 26;
    for (int i = 0; i <= steps; i++) {
        CGFloat x = NSMinX(inner) + (NSMaxX(inner) - NSMinX(inner)) * i / (CGFloat)steps;
        CGFloat y = surface + amp * sin(2.0 * M_PI * (x - NSMinX(inner)) / waveLen + phase);
        NSPoint pt = NSMakePoint(x, y);
        if (i == 0) [liquid moveToPoint:NSMakePoint(x, baseY)];
        [liquid lineToPoint:pt];
        if (i == 0) [top moveToPoint:pt]; else [top lineToPoint:pt];
    }
    [liquid lineToPoint:NSMakePoint(NSMaxX(inner), baseY)];
    [liquid closePath];

    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    NSArray *cols = @[(id)GlyphAccentBright(self.fillRatio).CGColor,
                      (id)GlyphAccentDeep(self.fillRatio).CGColor];
    CGGradientRef grad = CGGradientCreateWithColors(space, (__bridge CFArrayRef)cols, NULL);

    [NSGraphicsContext saveGraphicsState];
    [[self innerBodyPath] addClip];
    [liquid addClip];
    CGContextDrawLinearGradient(ctx, grad, CGPointMake(0, surface), CGPointMake(0, baseY),
                                 kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    [NSGraphicsContext restoreGraphicsState];

    // 弯月线：液面上一道亮边，玻璃感的关键
    top.lineWidth = 0.7;
    top.lineJoinStyle = NSLineJoinStyleRound;
    [[GlyphAccentBright(self.fillRatio) colorWithAlphaComponent:0.95] setStroke];
    [top stroke];

    CGGradientRelease(grad);
    CGColorSpaceRelease(space);
}

// 扫描时一道细亮线掠过桶身
- (void)drawSweep {
    if (!self.scanning) return;
    NSRect inner = NSInsetRect(kGlyphBody, 1.05, 1.05);
    double t = fmod(self.clock / 1.5, 1.0);
    CGFloat y = NSMaxY(inner) - t * inner.size.height;

    [NSGraphicsContext saveGraphicsState];
    [[self innerBodyPath] addClip];
    NSShadow *glow = [[NSShadow alloc] init];
    glow.shadowColor = [GlyphAccentBright(self.fillRatio) colorWithAlphaComponent:0.9];
    glow.shadowBlurRadius = 3.0;
    glow.shadowOffset = NSMakeSize(0, 0);
    [NSGraphicsContext saveGraphicsState];
    [glow set];
    [[GlyphAccentBright(self.fillRatio) colorWithAlphaComponent:0.95] setFill];
    NSRectFill(NSMakeRect(NSMinX(inner), y - 0.35, inner.size.width, 0.7));
    [NSGraphicsContext restoreGraphicsState];
    [NSGraphicsContext restoreGraphicsState];
}

/// 每帧真正生成一张带 rep 的 NSImage；只覆盖 NSImage 的 -drawInRect: 不会被状态栏调用
- (NSImage *)renderedImage {
    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(kGlyphSize, kGlyphSize)];

    // 颜色按「状态项按钮所在的外观」解析，而不是 App 的 effectiveAppearance：
    // 在 lockFocus 的离屏上下文里直接取 labelColor 跟的是 App 外观，菜单栏样式
    // 一旦和系统深浅色脱钩（macOS 26 透明菜单栏 / 图标样式），就会出现「系统图标
    // 是黑的、这枚是白的」。传入的 appearance 为 nil 时沿用当前绘制外观。
    NSAppearance *appearance = self.appearance ?: [NSAppearance currentDrawingAppearance];
    if (!appearance) appearance = [NSApp effectiveAppearance];

    void (^draw)(void) = ^{
        [img lockFocus];
        [NSGraphicsContext saveGraphicsState];

        // 辉光是径向渐变，必须切在 18pt 以内，否则会糊到图标旁边的文字上
        NSRectClip(NSMakeRect(0, 0, kGlyphSize, kGlyphSize));

        [self drawHalo];
        [self drawLiquid];
        [self drawSweep];

        NSColor *mono = [self monoColor];
        [mono setStroke];
        NSBezierPath *b = [self bodyPath];
        b.lineWidth = 1.15;
        [b stroke];
        NSBezierPath *l = [self lidPath];
        l.lineWidth = 1.05;
        [l stroke];
        NSBezierPath *h = [self handlePath];
        h.lineWidth = 1.05;
        h.lineCapStyle = NSLineCapStyleRound;
        [h stroke];

        [NSGraphicsContext restoreGraphicsState];
        [img unlockFocus];
    };
    if (appearance) [appearance performAsCurrentDrawingAppearance:draw];
    else draw();

    // 纯单色态（无液位、无辉光、无扫描线）交给系统 template 着色：
    // NSStatusBarButton 文档明确保证 template image 会以「正确的菜单栏样式」渲染，
    // 这是对菜单栏前景色最稳的一条路。有液位/扫描线时保留自绘彩色。
    img.template = (self.monoColorOverride == nil &&
                    self.fillRatio <= 0.002 && !self.cleanable && !self.scanning);
    return img;
}

@end
