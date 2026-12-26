//
//  ACSelfTest.m
//  ClearGent
//
//  期 0 自检：只读、离屏、不弹窗。用固定内容画一块菜单画板，
//  再按逐像素 FNV-1a 签名与金标比对；同时跑若干纯逻辑断言。
//

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import "ACMenuViews.h"
#import "ACStatusGlyph.h"
#import "ACMenuHeaderView.h"
#import "ACSparklineView.h"
#import "ACFormat.h"
#import "ACSupport.h"
#import "ACSelfTest.h"

#pragma mark - 期 0 自检（只读、离屏、不弹窗）

static NSBitmapImageRep *ACRepFromView(NSView *view, NSSize size) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)size.width
                      pixelsHigh:(NSInteger)size.height bitsPerSample:8
                   samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [view setFrame:NSMakeRect(0, 0, size.width, size.height)];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    return rep;
}

static NSBitmapImageRep *ACRepFromImage(NSImage *image, NSSize size) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)size.width
                      pixelsHigh:(NSInteger)size.height bitsPerSample:8
                   samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];
    [image drawInRect:NSMakeRect(0, 0, size.width, size.height)
              fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}

static double ACInkRatioAbove(NSBitmapImageRep *rep, int minAlpha) {
    if (!rep) return 0.0;
    NSInteger w = rep.pixelsWide, h = rep.pixelsHigh;
    unsigned char *px = rep.bitmapData;
    NSInteger bpr = rep.bytesPerRow;
    long inked = 0, total = (long)w * h;
    for (NSInteger y = 0; y < h; y++) {
        unsigned char *row = px + y * bpr;
        for (NSInteger x = 0; x < w; x++) {
            if (row[x * 4 + 3] > minAlpha) inked++;
        }
    }
    return total ? (double)inked / (double)total : 0.0;
}

static NSString *ACRepSignature(NSBitmapImageRep *rep) {
    if (!rep) return @"nil";
    NSInteger w = rep.pixelsWide, h = rep.pixelsHigh;
    unsigned char *px = rep.bitmapData;
    NSInteger bpr = rep.bytesPerRow;
    uint64_t hash = 1469598103934665603ULL;   // FNV-1a，逐像素，避免「长度相同」误判
    for (NSInteger y = 0; y < h; y++) {
        unsigned char *row = px + y * bpr;
        for (NSInteger x = 0; x < w * 4; x++) {
            hash ^= row[x];
            hash *= 1099511628211ULL;
        }
    }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)hash];
}

static ACMenuRowView *ACMakeRow(CGFloat width, NSString *title, NSString *symbol,
                                NSString *detail, BOOL enabled, BOOL destructive) {
    ACMenuRowView *row = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(0, 0, width, 32)];
    row.title = title;
    row.symbol = symbol;
    row.detail = detail;
    row.enabled = enabled;
    row.destructive = destructive;
    return row;
}

// 金标画板：深色底、翻转坐标，贴近真实菜单面板的观感
@interface ACSheetCanvas : NSView
@end
@implementation ACSheetCanvas
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    [[NSColor colorWithSRGBRed:0.105 green:0.105 blue:0.118 alpha:1.0] setFill];
    NSRectFill(self.bounds);
}
@end

int ACRunSelfTest(NSString *sheetPath) {
    @autoreleasepool {
        int failures = 0;
#define AC_CHECK(cond, label) do { \
    if (!(cond)) { printf("✗ %s\n", label); failures++; } \
    else { printf("✓ %s\n", label); } \
} while (0)

        // 1) 状态图标：尺寸与墨量
        ACStatusGlyph *g1 = [[ACStatusGlyph alloc] init];
        g1.fillRatio = 0.18;
        NSBitmapImageRep *r1 = ACRepFromImage([g1 renderedImage], NSMakeSize(kGlyphSize, kGlyphSize));
        AC_CHECK((NSInteger)kGlyphSize == 18, "图标基准尺寸 18pt");
        AC_CHECK(r1.pixelsWide == 18 && r1.pixelsHigh == 18, "图标渲染为 18×18");
        AC_CHECK(ACInkRatioAbove(r1, 12) > 0.02 && ACInkRatioAbove(r1, 12) < 0.80, "图标墨量在合理区间");

        ACStatusGlyph *g2 = [[ACStatusGlyph alloc] init];
        g2.fillRatio = 0.62;
        g2.cleanable = YES;
        g2.clock = 1.25;
        NSBitmapImageRep *r2 = ACRepFromImage([g2 renderedImage], NSMakeSize(kGlyphSize, kGlyphSize));
        AC_CHECK(![ACRepSignature(r1) isEqualToString:ACRepSignature(r2)], "液位 0.18 与 0.62 画面不同");

        ACStatusGlyph *g3 = [[ACStatusGlyph alloc] init];
        g3.menuOpen = YES;
        NSBitmapImageRep *r3 = ACRepFromImage([g3 renderedImage], NSMakeSize(kGlyphSize, kGlyphSize));
        AC_CHECK(![ACRepSignature(r2) isEqualToString:ACRepSignature(r3)], "菜单展开态与清洁able 态不同");

        // 1b) 外观取色：按传入的状态项外观（而非 App 外观）解析单色轮廓；
        //     纯单色态交给系统 template 着色，有液位/扫描的彩色态保持自绘
        ACStatusGlyph *g4 = [[ACStatusGlyph alloc] init];
        g4.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        NSBitmapImageRep *r4 = ACRepFromImage([g4 renderedImage], NSMakeSize(kGlyphSize, kGlyphSize));
        g4.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        NSBitmapImageRep *r5 = ACRepFromImage([g4 renderedImage], NSMakeSize(kGlyphSize, kGlyphSize));
        AC_CHECK(![ACRepSignature(r4) isEqualToString:ACRepSignature(r5)], "深/浅外观下图标取色不同");
        AC_CHECK([g4 renderedImage].template == YES, "无液位单色态设为 template 交给系统着色");
        g4.fillRatio = 0.18;
        AC_CHECK([g4 renderedImage].template == NO, "有液位的彩色态不设为 template");

        // 1c) 菜单栏颜色自定义：十六进制解析 / 图标主色覆盖（不再走 template）
        NSColor *hexCol = ACColorFromHexString(@"#FF8800");
        AC_CHECK(hexCol != nil && fabs(hexCol.redComponent - 1.0) < 0.01
                 && fabs(hexCol.greenComponent - 136.0 / 255.0) < 0.01
                 && fabs(hexCol.blueComponent) < 0.01, "十六进制颜色解析 #RRGGBB");
        AC_CHECK(ACColorFromHexString(@"#abc") != nil, "三位十六进制颜色解析 #RGB");
        AC_CHECK(ACColorFromHexString(@"not-a-color") == nil, "非法颜色串被拒绝");
        AC_CHECK([ACColorHexString([NSColor colorWithSRGBRed:1.0 green:136.0 / 255.0
                                                      blue:0 alpha:1]) isEqualToString:@"#FF8800"],
                 "NSColor 转十六进制");
        ACStatusGlyph *g6 = [[ACStatusGlyph alloc] init];
        g6.monoColorOverride = [NSColor colorWithSRGBRed:0.9 green:0.2 blue:0.1 alpha:1.0];
        NSImage *g6img = [g6 renderedImage];
        AC_CHECK(g6img.template == NO, "自定义图标颜色时不走 template");
        NSBitmapImageRep *r6 = ACRepFromImage(g6img, NSMakeSize(kGlyphSize, kGlyphSize));
        AC_CHECK(![ACRepSignature(r4) isEqualToString:ACRepSignature(r6)], "自定义图标颜色改变渲染结果");

        // 2) 行视图：四种状态必须彼此可辨
        CGFloat rowW = 292;
        ACMenuRowView *normal = ACMakeRow(rowW, @"清理 12.3 MB", @"trash", @"12.3 MB", YES, NO);
        ACMenuRowView *hover = ACMakeRow(rowW, @"清理 12.3 MB", @"trash", @"12.3 MB", YES, NO);
        [hover setHoveredForTest:YES];
        ACMenuRowView *quit = ACMakeRow(rowW, @"退出 ClearGent", @"power", nil, YES, YES);
        ACMenuRowView *disabled = ACMakeRow(rowW, @"正在扫描…", @"magnifyingglass", nil, NO, NO);

        NSBitmapImageRep *rn = ACRepFromView(normal, NSMakeSize(rowW, 32));
        NSBitmapImageRep *rh = ACRepFromView(hover, NSMakeSize(rowW, 32));
        NSBitmapImageRep *rq = ACRepFromView(quit, NSMakeSize(rowW, 32));
        NSBitmapImageRep *rd = ACRepFromView(disabled, NSMakeSize(rowW, 32));

        AC_CHECK(ACInkRatioAbove(rn, 12) > 0.02, "普通行有内容");
        AC_CHECK(![ACRepSignature(rn) isEqualToString:ACRepSignature(rh)], "悬停态与普通态不同");
        AC_CHECK(![ACRepSignature(rn) isEqualToString:ACRepSignature(rq)], "危险行与普通行不同");
        AC_CHECK(![ACRepSignature(rn) isEqualToString:ACRepSignature(rd)], "禁用行与普通行不同");

        // 2b) 菜单栏颜色行：有内容，选中态与跟随态可辨
        ACMenuColorRowView *crow = [[ACMenuColorRowView alloc] initWithFrame:NSMakeRect(0, 0, 264, 28)];
        crow.title = @"文字";
        NSBitmapImageRep *rc1 = ACRepFromView(crow, NSMakeSize(264, 28));
        AC_CHECK(ACInkRatioAbove(rc1, 12) > 0.02, "菜单栏颜色行有内容");
        crow.selectedHex = @"#FF9F0A";
        [crow setNeedsDisplay:YES];
        NSBitmapImageRep *rc2 = ACRepFromView(crow, NSMakeSize(264, 28));
        AC_CHECK(![ACRepSignature(rc1) isEqualToString:ACRepSignature(rc2)], "颜色行选中态与跟随态不同");

        // 3) 分隔线
        ACMenuSeparatorView *sep = [[ACMenuSeparatorView alloc] initWithFrame:NSMakeRect(0, 0, rowW, 17)];
        NSBitmapImageRep *rs = ACRepFromView(sep, NSMakeSize(rowW, 17));
        AC_CHECK([rs bitmapData] != NULL && ACInkRatioAbove(rs, 3) > 0.0004, "分隔线有绘制");

        // 4) 金标画板（可选写盘）
        if (sheetPath.length > 0) {
            NSView *canvas = [[ACSheetCanvas alloc] initWithFrame:NSMakeRect(0, 0, rowW + 16, 190)];
            CGFloat y = 8;
            for (NSView *v in @[normal, hover, quit, sep, disabled]) {
                NSRect f = v.frame;
                f.origin = NSMakePoint(8, y);
                v.frame = f;
                [canvas addSubview:v];
                y += NSHeight(f);
            }
            NSBitmapImageRep *rc = ACRepFromView(canvas, NSMakeSize(rowW + 16, 190));
            NSData *png = [rc representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            BOOL wrote = [png writeToFile:sheetPath atomically:YES];
            AC_CHECK(wrote, "金标画板写盘成功");
        }

        // 5) 临时目录路径放行口径（与 app/junk.py 的 _scan_tmp 保持一致）
        AC_CHECK(ACTmpChildNameAllowed(@"mg-tour-frames"), "放行抓帧目录 *-frames");
        AC_CHECK(ACTmpChildNameAllowed(@"cleargent-qa-frames"), "放行带前缀的 *-frames 目录");
        AC_CHECK(ACTmpChildNameAllowed(@"mg-promo-profile-9333"), "放行抓图 profile *-profile-*");
        AC_CHECK(ACTmpChildNameAllowed(@"mg-light-720-silent.mp4"), "放行静音中间视频 *-silent.mp4");
        AC_CHECK(ACTmpChildNameAllowed(@"pip-unpack-abc"), "放行旧安装包残渣前缀");
        AC_CHECK(!ACTmpChildNameAllowed(@"aha_sbox_ipc_160a6_x"), "拒绝 IPC 目录");
        AC_CHECK(!ACTmpChildNameAllowed(@"workbuddy-sandbox-center-x.lock"), "拒绝锁文件");
        AC_CHECK(!ACTmpChildNameAllowed(@".wine-501"), "拒绝隐藏目录");
        AC_CHECK(!ACTmpChildNameAllowed(@"random-other.txt"), "拒绝无关临时文件");

        // 6) 扫描器已列出的路径必须被原生护栏信任（含 /tmp 别名、卸载 residuals）
        NSArray *states = @[
            @{@"items": @[@{@"path": @"/private/tmp/mg-speed"}]},
            @{@"items": @[@{@"path": @"/Users/x/Downloads/foo.app"},
                          @{@"path": @"/Users/x/.zsh_history"}]},
            @{@"items": @[@{@"path": @"/Applications/A.app",
                            @"residuals": @[@{@"path": @"/Users/x/Library/Prefs/a.plist"}]}]},
        ];
        AC_CHECK(ACPathMatchesStateItems(@"/tmp/mg-speed", states), "信任缓存扫描条目（/tmp 别名）");
        AC_CHECK(ACPathMatchesStateItems(@"/Users/x/Downloads/foo.app", states), "信任大文件 .app 条目");
        AC_CHECK(ACPathMatchesStateItems(@"/Users/x/.zsh_history", states), "信任隐私扫描隐藏文件");
        AC_CHECK(ACPathMatchesStateItems(@"/Users/x/Library/Prefs/a.plist", states), "信任卸载 residuals 路径");
        AC_CHECK(!ACPathMatchesStateItems(@"/Users/x/Documents/other", states), "不信任未列出的路径");
        NSArray *compositeStates = @[
            @{@"items": @[@{@"path": @"virtual://large/workbuddy/sessions/github",
                            @"memberPaths": @[@"/Users/x/.workbuddy/workspace/sessions/a/1.d.abc.ClearGent-1.6.8.dmg",
                                              @"/Users/x/.workbuddy/workspace/sessions/a/2.d.def.UcGent-1.6.0.dmg"]},
                          @{@"path": @"/Users/x/.workbuddy/workspace/sessions",
                            @"summaryOnly": @YES}]},
        ];
        AC_CHECK(ACPathMatchesStateItems(@"/Users/x/.workbuddy/workspace/sessions/a/1.d.abc.ClearGent-1.6.8.dmg", compositeStates),
                 "信任复合目录拆分的 memberPaths 成员");
        AC_CHECK(!ACPathMatchesStateItems(@"/Users/x/.workbuddy/workspace/sessions", compositeStates),
                 "不信任 summaryOnly 汇总项路径");
        AC_CHECK(!ACPathMatchesStateItems(@"virtual://large/workbuddy/sessions/github", compositeStates),
                 "不信任虚拟项路径本身");
        NSArray *log = @[@{@"items": @[@{@"original": @"/private/tmp/mg-speed"}]}];
        AC_CHECK(ACPathMatchesTrashLog(@"/tmp/mg-speed", log), "撤销信任清理记录原路径");
        AC_CHECK(!ACPathMatchesTrashLog(@"/Users/x/Documents/other", log), "撤销不信任伪装路径");

        // 7) 后台体积统计用的 POSIX 递归求和
        NSString *sizeDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"acselftest-size-%d", getpid()]];
        NSFileManager *sfm = [NSFileManager defaultManager];
        [sfm removeItemAtPath:sizeDir error:NULL];
        [sfm createDirectoryAtPath:[sizeDir stringByAppendingPathComponent:@"sub"]
       withIntermediateDirectories:YES attributes:nil error:NULL];
        [[NSMutableData dataWithLength:123] writeToFile:[sizeDir stringByAppendingPathComponent:@"a.bin"] atomically:YES];
        [[NSMutableData dataWithLength:456] writeToFile:[[sizeDir stringByAppendingPathComponent:@"sub"] stringByAppendingPathComponent:@"b.bin"] atomically:YES];
        AC_CHECK(ACPathSizeBytes(sizeDir) == 579, "ACPathSizeBytes 递归统计目录体积");
        AC_CHECK(ACPathSizeBytes([sizeDir stringByAppendingPathComponent:@"a.bin"]) == 123, "ACPathSizeBytes 统计单文件");
        AC_CHECK(ACPathSizeBytes(@"/nonexistent-acselftest-path") == 0, "ACPathSizeBytes 不存在路径返回 0");
        [sfm removeItemAtPath:sizeDir error:NULL];

        printf("== %s：%d 项失败 ==\n", failures == 0 ? "通过" : "失败", failures);
        return failures == 0 ? 0 : 1;
    }
}
