// ClearGent 图标生成器
//
// 与 CatGent / TockGent 保持同一套视觉语言：
// 白色 squircle 底板（824/1024，四周 100px 安全区）+ 极淡发丝边，
// 图形统一占 620×620 的外接盒；桶身为品牌蓝 #0A84FF，竖槽留白。
// 用法: makeicon <输出.png> [尺寸]

#import <Cocoa/Cocoa.h>
#import <math.h>

// macOS 图标栅格：底板 824，超椭圆指数 5（与另外两个 app 一致）
static const CGFloat kCanvas = 1024.0;
static const CGFloat kBody = 824.0;
static const CGFloat kGlyph = 620.0;
static const CGFloat kInk[3] = {10.0 / 255.0, 132.0 / 255.0, 255.0 / 255.0};
static const CGFloat kHair[3] = {227.0 / 255.0, 228.0 / 255.0, 232.0 / 255.0};

static void AddSquircle(CGMutablePathRef path) {
    const CGFloat half = kBody / 2.0, center = kCanvas / 2.0, n = 5.0;
    const int steps = 720;
    CGMutablePathRef p = path;
    for (int i = 0; i <= steps; i++) {
        CGFloat t = 2.0 * M_PI * i / steps;
        CGFloat ct = cos(t), st = sin(t);
        CGFloat x = copysign(pow(fabs(ct), 2.0 / n), ct) * half + center;
        CGFloat y = copysign(pow(fabs(st), 2.0 / n), st) * half + center;
        if (i == 0) CGPathMoveToPoint(p, NULL, x, y);
        else CGPathAddLineToPoint(p, NULL, x, y);
    }
    CGPathCloseSubpath(p);
}

static void FillTrash(CGContextRef ctx) {
    // 坐标按 1024 设计稿、y 向上；先整体缩放并居中到 620 的图形盒
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, kCanvas / 2.0, kCanvas / 2.0);
    CGFloat s = kGlyph / 594.0;                 // 原图形高 594（提手顶 → 桶底）
    CGContextScaleCTM(ctx, s, s);
    CGContextTranslateCTM(ctx, -512.0, -502.0); // 原图形中心
    CGContextSetRGBFillColor(ctx, kInk[0], kInk[1], kInk[2], 1.0);

    // 桶身（两条竖槽用偶数规则留白）
    CGMutablePathRef body = CGPathCreateMutable();
    CGRect bodyRect = CGRectMake(1024 * 0.272, 1024 * 0.200, 1024 * 0.456, 1024 * 0.440);
    CGPathAddRoundedRect(body, NULL, bodyRect, 1024 * 0.060, 1024 * 0.060);
    for (int i = 0; i < 2; i++) {
        CGFloat x = 1024 * (i == 0 ? 0.393 : 0.555);
        CGRect slit = CGRectMake(x, 1024 * 0.258, 1024 * 0.052, 1024 * 0.286);
        CGPathAddRoundedRect(body, NULL, slit, 1024 * 0.026, 1024 * 0.026);
    }
    CGContextAddPath(ctx, body);
    CGContextEOFillPath(ctx);
    CGPathRelease(body);

    // 桶盖
    CGPathRef lid = CGPathCreateWithRoundedRect(
        CGRectMake(1024 * 0.212, 1024 * 0.640, 1024 * 0.576, 1024 * 0.078),
        1024 * 0.039, 1024 * 0.039, NULL);
    CGContextAddPath(ctx, lid);
    CGContextFillPath(ctx);
    CGPathRelease(lid);

    // 提手
    CGPathRef handle = CGPathCreateWithRoundedRect(
        CGRectMake(1024 * 0.372, 1024 * 0.718, 1024 * 0.256, 1024 * 0.062),
        1024 * 0.031, 1024 * 0.031, NULL);
    CGContextAddPath(ctx, handle);
    CGContextFillPath(ctx);
    CGPathRelease(handle);

    CGContextRestoreGState(ctx);
}

static void DrawIcon(CGContextRef ctx, CGFloat S) {
    CGContextScaleCTM(ctx, S / kCanvas, S / kCanvas);

    // 白底 squircle + 一圈极淡描边
    CGMutablePathRef bg = CGPathCreateMutable();
    AddSquircle(bg);
    CGContextAddPath(ctx, bg);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillPath(ctx);
    CGContextAddPath(ctx, bg);
    CGContextSetRGBStrokeColor(ctx, kHair[0], kHair[1], kHair[2], 1.0);
    CGContextSetLineWidth(ctx, 3.0);
    CGContextStrokePath(ctx);
    CGPathRelease(bg);

    FillTrash(ctx);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *out = argc > 1 ? @(argv[1]) : @"icon.png";
        CGFloat size = argc > 2 ? atof(argv[2]) : 1024.0;

        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)size, (size_t)size, 8, 0,
                                                 space, kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        if (!ctx) { fprintf(stderr, "无法创建画布\n"); return 1; }

        CGContextSetShouldAntialias(ctx, true);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextClearRect(ctx, CGRectMake(0, 0, size, size));
        DrawIcon(ctx, size);

        CGImageRef img = CGBitmapContextCreateImage(ctx);
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (![png writeToFile:out atomically:YES]) { fprintf(stderr, "写入失败\n"); return 1; }

        CGImageRelease(img);
        CGContextRelease(ctx);
        printf("%s (%dx%d)\n", out.UTF8String, (int)size, (int)size);
    }
    return 0;
}
