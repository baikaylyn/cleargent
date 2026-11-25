// ClearGent 原生外壳
//
// 单进程：NSWindow + WKWebView，界面资源通过自定义 cleargent:// 协议从包内读取，
// 不再启动 HTTP 服务，也不再需要 bash 启动器。
// 扫描交给一次性的 python 子进程，进度写入状态文件，由本进程轮询。

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <CoreServices/CoreServices.h>
#import <QuartzCore/QuartzCore.h>
// 由 LaunchAgent 以 --background 启动：不显示主窗口、不占 Dock，只保留菜单栏入口
static BOOL gBackgroundMode = NO;
static NSString *const kShowWindowNotification = @"com.wilkins.cleargent.showWindow";

// 本应用自己的数据目录：扫描缓存、白名单、清理记录都放这里
static NSString *AppSupportDir(void) {
    NSString *dir = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Application Support/ClearGent"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir
  withIntermediateDirectories:YES
                   attributes:nil
                        error:NULL];

    // 从旧名 AgentClear 迁移一次：扫描缓存、白名单、清理记录都保留
    static BOOL migrated = NO;
    if (!migrated) {
        migrated = YES;
        NSString *legacy = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Library/Application Support/AgentClear"];
        if ([fm fileExistsAtPath:legacy]) {
            for (NSString *name in [fm contentsOfDirectoryAtPath:legacy error:NULL]) {
                NSString *src = [legacy stringByAppendingPathComponent:name];
                NSString *dst = [dir stringByAppendingPathComponent:name];
                if (![fm fileExistsAtPath:dst]) {
                    [fm moveItemAtPath:src toPath:dst error:NULL];
                }
            }
            if ([fm contentsOfDirectoryAtPath:legacy error:NULL].count == 0) {
                [fm removeItemAtPath:legacy error:NULL];
            }
        }
    }
    return dir;
}

// 扫描结果缓存：避免每次打开主界面都重新扫描受 TCC 保护的目录
static NSString *ScanCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-scan.json"];
}

static NSString *JunkCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-junk-scan.json"];
}

static NSString *UninstallCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-uninstall-scan.json"];
}

static NSString *UsageCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-usage-scan.json"];
}

static NSString *WhitelistPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"whitelist.json"];
}

static NSString *TrashLogPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"trash-log.json"];
}

// 废纸篓体积的每日采样：{"2026-11-24": 3221225472, ...}
// 菜单栏的趋势小折线读它；每 10 分钟最多落一次盘，只留最近 60 天。
static NSString *TrashHistoryPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"trash-history.json"];
}

static NSString *MimeForPath(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"html"] || [ext isEqualToString:@"htm"]) return @"text/html";
    if ([ext isEqualToString:@"css"]) return @"text/css";
    if ([ext isEqualToString:@"js"]) return @"text/javascript";
    if ([ext isEqualToString:@"svg"]) return @"image/svg+xml";
    if ([ext isEqualToString:@"png"]) return @"image/png";
    if ([ext isEqualToString:@"json"]) return @"application/json";
    return @"application/octet-stream";
}

@interface AppController : NSObject <NSApplicationDelegate, WKScriptMessageHandler,
                                     WKURLSchemeHandler, WKUIDelegate, NSMenuDelegate,
                                     NSWindowDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSMutableDictionary *state;
@property (nonatomic, strong) NSMutableDictionary *orphanState;
@property (nonatomic, strong) NSMutableDictionary *junkState;
@property (nonatomic, strong) NSMutableDictionary *uninstallState;
@property (nonatomic, strong) NSMutableDictionary *usageState;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *iconCache;
@property (nonatomic, copy) NSString *mode;          // 当前界面模式：orphan / junk / uninstall
@property (nonatomic, copy) NSString *scanMode;      // 正在跑的那次扫描属于哪个模式
@property (nonatomic, strong) NSTask *scanTask;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, strong) NSTimer *pendingTimer;
@property (nonatomic, strong) NSTimer *menuRefreshTimer;   // 菜单栏缓存总量的定时刷新
@property (nonatomic, copy) NSString *statePath;
@property (nonatomic, copy) NSString *webDir;
@property (nonatomic, copy) NSString *scanScript;
// 应用运行期间自己盯着 ~/.Trash，不依赖 LaunchAgent
@property (nonatomic, assign) FSEventStreamRef trashStream;
@property (nonatomic, strong) NSMutableArray<NSString *> *liveEvents;
@property (nonatomic, strong) NSTimer *liveDebounce;
@property (nonatomic, copy) NSString *lastNotifiedPath;
@property (nonatomic, assign) NSTimeInterval lastNotifiedAt;
// 废纸篓状态跟踪
@property (nonatomic, strong) NSMutableSet<NSString *> *trashItems;
@property (nonatomic, strong) NSTimer *trashSweepTimer;
@property (nonatomic, assign) NSInteger lastKnownCount;
@property (nonatomic, assign) unsigned long long lastKnownSize;
@property (nonatomic, assign) BOOL trashCountExact;   // 能否真正列目录（需完全磁盘访问权限）
@property (nonatomic, assign) NSTimeInterval launchedAt;
@property (nonatomic, strong) NSStatusItem *statusItem;   // 菜单栏：缓存总量 + 一键清理
// 自绘下拉面板：原生 NSMenu 必然是半透明材质，只有自己画才能不透
@property (nonatomic, strong) NSPanel *menuPanel;
@property (nonatomic, strong) id cleanRow;                // ACMenuRowView（一键清理那行）
@property (nonatomic, assign) BOOL menuPanelOpen;
@property (nonatomic, strong) id panelGlobalMonitor;      // 点别的 App 时收起
@property (nonatomic, strong) id panelLocalMonitor;       // Esc / 点自家窗口时收起
// 废纸篓体积趋势：菜单里的自绘小折线 + 每日采样
@property (nonatomic, strong) id trendView;               // ACSparklineView
@property (nonatomic, strong) NSMutableDictionary *trashHistory;
@property (nonatomic, assign) NSTimeInterval lastTrashSampleAt;
@property (nonatomic, assign) BOOL initialScanStarted;
// 菜单栏动态化：状态项图标 + 菜单里的状态行
@property (nonatomic, strong) id statusGlyph;             // ACStatusGlyph
@property (nonatomic, strong) id headerView;              // ACMenuHeaderView
@property (nonatomic, strong) NSTimer *animTimer;         // 动画时钟
@property (nonatomic, assign) NSTimeInterval animClock;
@property (nonatomic, strong) NSAttributedString *lastShownTitle;  // 归零期间顶住菜单栏文字的上一份值
// 左上角废纸篓悬浮窗
@property (nonatomic, strong) NSPanel *trashWidget;
@property (nonatomic, strong) NSTextField *widgetSub;
@property (nonatomic, assign) BOOL widgetDismissed;   // 手动关掉后先不弹，废纸篓内容变化再出现
- (void)maybeInitialScan;
- (void)showMainWindow;
- (void)setupStatusItem;
- (void)setupMenuPanel;
- (void)toggleMenuPanel:(id)sender;
- (void)openMenuPanel;
- (void)closeMenuPanel;
- (void)updateStatusItem;
- (void)loadTrashHistory;
- (void)recordTrashSample:(unsigned long long)size;
- (NSArray<NSNumber *> *)trashSeries:(NSInteger)days;
- (NSString *)trendSummary:(NSArray<NSNumber *> *)series;
- (void)updateTrendItem;
- (void)startMenuRefreshTimer;
- (void)silentlyRefreshJunkIfStale;
- (void)menuQuickClean:(id)sender;
- (void)menuRescanJunk:(id)sender;
- (NSDictionary *)trashPathsSync:(NSArray *)paths mode:(NSString *)mode;
- (void)startScan:(NSNumber *)ident mode:(NSString *)mode;
- (void)saveScanCache;
- (void)saveScanCacheForMode:(NSString *)mode;
- (NSMutableDictionary *)defaultStateForMode:(NSString *)mode;
- (NSMutableDictionary *)stateForMode:(NSString *)mode;
- (NSMutableDictionary *)loadStateAtPath:(NSString *)path mode:(NSString *)mode;
- (void)switchMode:(NSString *)mode;
- (void)handleUninstall:(NSDictionary *)payload ident:(NSNumber *)ident;
- (void)handleAppIcon:(NSString *)path ident:(NSNumber *)ident;
- (void)quitApplicationWithBundleId:(NSString *)bundleId;
- (BOOL)waitUntilAppExits:(NSString *)bundleId timeout:(NSTimeInterval)seconds;
- (NSString *)cachePathForMode:(NSString *)mode;
- (NSArray *)whitelist;
- (void)writeWhitelist:(NSArray *)list;
- (NSArray *)readTrashLog;
- (void)writeTrashLog:(NSArray *)log;
- (NSString *)appendTrashBatch:(NSArray *)items mode:(NSString *)mode;
- (void)handleTrashInfo:(NSNumber *)ident;
- (void)handleEmptyTrash:(NSNumber *)ident;
- (void)handleUndo:(NSString *)batchId ident:(NSNumber *)ident;
- (void)handleHistory:(NSNumber *)ident;
- (void)handleWhitelist:(NSDictionary *)payload ident:(NSNumber *)ident;
- (BOOL)isStartupReplay;
- (void)noteTrashPaths:(NSArray *)paths;
- (void)notifyTrashed:(NSDictionary *)payload;
- (void)startTrashSweep;
- (void)refreshTrashState;
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths;
- (void)emptyTrash:(id)sender;
- (BOOL)emptyTrashDirectly;
- (void)afterEmptyTrash;
- (void)setupTrashWidget;
- (void)updateTrashWidgetCount:(NSInteger)count size:(unsigned long long)size;
- (void)widgetEmptyTrash:(id)sender;
- (void)hideTrashWidget:(id)sender;
@end

/* ---------------- 废纸篓监控 ---------------- */

// 监控进程与主界面之间的交接文件
static NSString *PendingPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"pending.json"];
}

// --trash-changed 模式：用 FSEvents 回放刚发生的事件拿到精确路径
// （~/.Trash 不允许枚举，只能靠事件流拿路径，再直接读该路径）
static NSMutableArray<NSString *> *gTrashEvents = nil;

static void TrashEventCallback(ConstFSEventStreamRef stream, void *info, size_t count,
                               void *paths, const FSEventStreamEventFlags flags[],
                               const FSEventStreamEventId ids[]) {
    for (id path in (__bridge NSArray *)paths) {
        if ([path isKindOfClass:[NSString class]]) [gTrashEvents addObject:path];
    }
}

static void HandleTrashChanged(void) {
    gTrashEvents = [NSMutableArray array];
    NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];

    FSEventStreamRef stream = FSEventStreamCreate(NULL, TrashEventCallback, NULL,
        (__bridge CFArrayRef)@[trash],
        FSEventsGetCurrentEventId() - 2000,   // 回放最近若干事件
        0.05,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer |
        kFSEventStreamCreateFlagUseCFTypes);
    if (!stream) return;

    FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
    if (!FSEventStreamStart(stream)) {
        FSEventStreamRelease(stream);
        return;
    }
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
    FSEventStreamStop(stream);
    FSEventStreamInvalidate(stream);
    FSEventStreamRelease(stream);

    // 事件按时间顺序返回，取最后一个符合条件的 .app
    NSString *candidate = nil;
    for (NSString *path in gTrashEvents) {
        NSString *name = path.lastPathComponent;
        if (![name.lowercaseString hasSuffix:@".app"]) continue;
        if ([name.lowercaseString containsString:@"agentclear"]) continue;
        if ([name.lowercaseString containsString:@"cleargent"]) continue;
        if ([name.lowercaseString containsString:@"orphansweep"]) continue;
        candidate = path;
    }
    if (!candidate) return;

    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [candidate stringByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *display = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"]
                        ?: [candidate.lastPathComponent stringByDeletingPathExtension];
    NSString *bundleId = info[@"CFBundleIdentifier"] ?: @"";

    NSDictionary *payload = @{
        @"name": display,
        @"bundleId": bundleId,
        @"path": candidate,
        @"ts": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    [data writeToFile:PendingPath() atomically:YES];

    // 事件已落盘，后台常驻实例会自己读到；不再把主界面叫到前台
}

/* ---------------- 悬浮窗按钮：悬停 / 按压 / 回弹 / 涟漪 ---------------- */

@interface ACFeedbackButton : NSButton
@property (nonatomic, strong) NSTrackingArea *feedbackArea;
@property (nonatomic, assign) BOOL hovering;
@end

@implementation ACFeedbackButton

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.feedbackArea) [self removeTrackingArea:self.feedbackArea];
    self.feedbackArea = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                      NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:self.feedbackArea];
}

// 用 Core Animation 改 scale，不触发 AppKit 重排，动效更顺
- (void)animateScaleTo:(CGFloat)scale spring:(BOOL)spring {
    if (!self.layer) return;
    CGFloat current = 1.0;
    CALayer *shown = self.layer.presentationLayer;
    if (shown) current = [[shown valueForKeyPath:@"transform.scale"] doubleValue];

    CABasicAnimation *anim;
    if (spring) {
        CASpringAnimation *s = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
        s.mass = 1.0;
        s.stiffness = 340;
        s.damping = 17;
        s.initialVelocity = 0;
        s.duration = s.settlingDuration;
        anim = s;
    } else {
        anim = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        anim.duration = 0.12;
        anim.timingFunction = [CAMediaTimingFunction functionWithName:
                                kCAMediaTimingFunctionEaseOut];
    }
    anim.fromValue = @(current);
    anim.toValue = @(scale);
    [self.layer addAnimation:anim forKey:@"feedback.scale"];
    self.layer.transform = CATransform3DMakeScale(scale, scale, 1);
}

- (void)playRipple {
    if (!self.layer) return;
    CGFloat side = MAX(self.bounds.size.width, self.bounds.size.height) * 0.6;
    CAShapeLayer *ring = [CAShapeLayer layer];
    ring.frame = CGRectMake((self.bounds.size.width - side) / 2.0,
                            (self.bounds.size.height - side) / 2.0, side, side);
    ring.path = CGPathCreateWithEllipseInRect(ring.bounds, NULL);
    ring.fillColor = [NSColor colorWithWhite:1.0 alpha:0.35].CGColor;
    ring.opacity = 0;
    [self.layer addSublayer:ring];

    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @(0.4);
    scale.toValue = @(2.4);
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(0.5);
    fade.toValue = @(0.0);
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[scale, fade];
    group.duration = 0.45;
    group.timingFunction = [CAMediaTimingFunction functionWithName:
                            kCAMediaTimingFunctionEaseOut];
    [ring addAnimation:group forKey:@"ripple"];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [ring removeFromSuperlayer]; });
}

- (void)mouseEntered:(NSEvent *)event {
    self.hovering = YES;
    [[NSCursor pointingHandCursor] set];
    [self animateScaleTo:1.04 spring:NO];
}

- (void)mouseExited:(NSEvent *)event {
    self.hovering = NO;
    [self animateScaleTo:1.0 spring:NO];
}

- (void)mouseDown:(NSEvent *)event {
    [self animateScaleTo:0.94 spring:NO];
    [self playRipple];
    [super mouseDown:event];
    [self animateScaleTo:self.hovering ? 1.04 : 1.0 spring:YES];
}
@end

/* ---------------- 菜单栏动态图标 ---------------- */

// 菜单栏只有 18pt，装不下装饰。整套画法只留三层：
// 单色轮廓（桶）+ 青色液位（可清理量）+ 一圈呼吸辉光（有东西可清时亮起）。
// 扫描中另有一道细线掠过桶身——静止时整枚图标是安静的，不打扰。
//
// NSStatusBarButton 按 18pt 点尺寸调用 drawInRect:，直接画贝塞尔路径就能拿到
// Retina 清晰度，不必自建 2x 位图。

static const CGFloat kGlyphSize = 18.0;
static const CGRect kGlyphBody = {{4.30, 1.70}, {9.40, 10.60}};
static const CGRect kGlyphLid = {{2.10, 12.40}, {13.80, 1.80}};

// 与应用图标同一套强调色
static NSColor *GlyphTeal(void) {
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

// 注意：不要继承 NSImage 只覆盖 -drawInRect:。NSStatusBarButton 画 image 时走的是
// NSImageRep 路径，没有 rep 的自定义 NSImage 根本不会调用 -drawInRect:（表现为图标整个消失）。
@interface ACStatusGlyph : NSObject
@property (nonatomic, assign) double fillRatio;      // 桶内液位 0..1（可清理量）
@property (nonatomic, assign) BOOL cleanable;        // 有可清理项 → 呼吸辉光
@property (nonatomic, assign) BOOL scanning;         // 扫描中 → 掠过细线
@property (nonatomic, assign) BOOL menuOpen;         // 菜单展开 → 跟随系统反色
@property (nonatomic, assign) NSTimeInterval clock;  // 动画时钟（秒）
@end

@implementation ACStatusGlyph

// 统一用 labelColor：在状态栏的绘制上下文里它就是「菜单栏前景色」，
// 深色菜单栏取白、浅色菜单栏取黑，开不开菜单都一致。
// 原先 menuOpen 时强行翻成 0.13 近黑，是假设系统一定会给状态项垫高亮底；
// macOS 15 上多数情况并不垫，结果就是「点一下图标多出一圈黑描边」。
- (NSColor *)monoColor {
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
    return img;
}

@end

/* ---------------- 菜单里的状态行 ---------------- */

// 原来是一行纯文字。改成「一颗会呼吸的圆点 + 文字」：
// 扫描时圆点脉冲、平时常亮、一切干净时暗掉——不点开菜单也知道系统在干什么。

@interface ACMenuHeaderView : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) BOOL cleanable;
@property (nonatomic, assign) BOOL scanning;
@property (nonatomic, assign) NSTimeInterval clock;
@end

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

/* ---------------- 废纸篓趋势小折线 ---------------- */

// 菜单里的自绘折线：面积 + 折线 + 末点，一眼看出"在涨还是在清"。
// 不做坐标轴和刻度 —— 菜单项高度只有 46pt，刻度只会变成噪音。
@interface ACSparklineView : NSView
@property (nonatomic, copy) NSArray<NSNumber *> *values;
@property (nonatomic, copy) NSString *headline;
@property (nonatomic, copy) NSString *trailing;
@property (nonatomic, assign) NSTimeInterval clock;
@property (nonatomic, copy) void (^onActivate)(void);   // 点一下打开废纸篓
@end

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
@interface ACMenuRowView : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbol;      // SF Symbol 名
@property (nonatomic, copy) NSString *detail;      // 右侧小字，可为 nil
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL destructive;    // 退出这种：悬停时走橙红
@property (nonatomic, copy) void (^onActivate)(void);
/// 测试专用：强制进入悬停态，供离屏渲染金标
- (void)setHoveredForTest:(BOOL)hovered;
@end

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
}

@end

// 面板里的一条分隔线
@interface ACMenuSeparatorView : NSView
@end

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
@interface ACMenuPanel : NSPanel
@end

@implementation ACMenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

// 面板底：不透明深色卡片 + 细描边。窗口本身是透明的（好让圆角外有真实阴影），
// 但这块矩形是实心的 —— 所以「透」这件事到这里就彻底结束了。
@interface ACMenuPanelView : NSView
@end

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

@implementation AppController

/* ---------------- 启动 ---------------- */

- (void)applicationWillFinishLaunching:(NSNotification *)note {
    // 接管 pear:// 协议：系统里其他组件（历史遗留的深度卸载联动）
    // 把被删除的 App 路径用这个协议发过来，我们直接接住，不再让系统弹「未设定用来打开URL」
    [[NSAppleEventManager sharedAppleEventManager]
        setEventHandler:self
            andSelector:@selector(handleGetURL:withReply:)
          forEventClass:kInternetEventClass
             andEventID:kAEGetURL];
}

- (void)handleGetURL:(NSAppleEventDescriptor *)event withReply:(NSAppleEventDescriptor *)reply {
    NSString *urlString = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
    if (!urlString.length) return;

    NSURLComponents *comps = [NSURLComponents componentsWithString:urlString];
    NSString *target = nil;
    for (NSURLQueryItem *item in comps.queryItems) {
        if ([item.name isEqualToString:@"path"]) {
            target = item.value;
            break;
        }
    }
    if (!target.length) return;

    [self setPendingForPath:target];
    [NSApp activateIgnoringOtherApps:YES];
}

// 把一个被删除的 App 路径变成界面上的提示条
- (void)setPendingForPath:(NSString *)path {
    if (!path.length) return;
    NSString *name = path.lastPathComponent;
    if ([name.lowercaseString containsString:@"agentclear"]) return;
    if ([name.lowercaseString containsString:@"cleargent"]) return;
    if ([name.lowercaseString containsString:@"orphansweep"]) return;

    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [path stringByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *display = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"]
                        ?: [name stringByDeletingPathExtension];
    NSString *bundleId = info[@"CFBundleIdentifier"] ?: @"";

    NSDictionary *payload = @{
        @"name": display,
        @"bundleId": bundleId,
        @"path": path,
        @"ts": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    [data writeToFile:PendingPath() atomically:YES];   // 落盘，下次启动还能补上

    // 同时直接进内存状态，界面立刻能拿到（不必等 1.2s 轮询）
    if (self.state) self.state[@"pending"] = payload;

    [self notifyTrashed:payload];
}

/* ---------------- 尺寸格式化 ---------------- */

static NSString *HumanSize(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    double v = bytes / 1024.0;
    NSArray *units = @[@"KB", @"MB", @"GB", @"TB"];
    NSUInteger i = 0;
    while (v >= 1024.0 && i < units.count - 1) { v /= 1024.0; i++; }
    return [NSString stringWithFormat:@"%.1f %@", v, units[i]];
}

// 菜单栏文字要短：774 MB / 2.1 GB，避免在状态栏里被挤掉
static NSString *MenuBarSizeText(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    double v = bytes / 1024.0;
    NSArray *units = @[@"KB", @"MB", @"GB", @"TB"];
    NSUInteger i = 0;
    while (v >= 1024.0 && i < units.count - 1) { v /= 1024.0; i++; }
    NSString *num = v >= 100.0 ? [NSString stringWithFormat:@"%.0f", v]
                               : [NSString stringWithFormat:@"%.1f", v];
    return [NSString stringWithFormat:@"%@ %@", num, units[i]];
}

// 通知链路的诊断日志：默认关闭。
// 在 ~/Library/Application Support/ClearGent/DEBUG 放一个文件即可打开（open 不传环境变量，只能用文件开关）
static BOOL DebugEnabled(void) {
    static int cached = -1;
    if (cached < 0) {
        NSString *flag = [AppSupportDir() stringByAppendingPathComponent:@"DEBUG"];
        cached = [[NSFileManager defaultManager] fileExistsAtPath:flag] ? 1 : 0;
    }
    return cached == 1;
}

static void NotifyLog(NSString *fmt, ...) {
    if (!DebugEnabled()) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *file = [AppSupportDir() stringByAppendingPathComponent:@"notify.log"];
    NSString *stamp = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                    dateStyle:NSDateFormatterNoStyle
                                                    timeStyle:NSDateFormatterMediumStyle];
    NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", stamp, line];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:file];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    } else {
        [entry writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}

- (void)notifyTrashed:(NSDictionary *)payload {
    self.lastNotifiedPath = payload[@"path"];
    self.lastNotifiedAt = [[NSDate date] timeIntervalSince1970];
    [self refreshTrashState];
}

/* ---------------- 菜单栏：缓存总量 + 一键清理 ---------------- */

- (void)setupStatusItem {
    self.statusItem = [[NSStatusBar systemStatusBar]
        statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = self.statusItem.button;
    ACStatusGlyph *glyph = [[ACStatusGlyph alloc] init];
    self.statusGlyph = glyph;
    button.image = [glyph renderedImage];
    button.imagePosition = NSImageLeft;
    button.imageScaling = NSImageScaleNone;
    button.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium];
    // 不再挂 NSMenu：面板由我们自己弹，左右键都走同一个 action（点一下开、再点一下关）
    button.target = self;
    button.action = @selector(toggleMenuPanel:);
    [button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

    [self setupMenuPanel];

    // 深浅外观切换时自绘图标要重新取色。AppKit 没有对外的通知常量，
    // 官方路径是观察 NSApplication 的 effectiveAppearance（菜单栏整体重绘本身
    // 也会顺带触发重画，这里只是把「不点开菜单就刷新」也补上）。
    [NSApp addObserver:self
            forKeyPath:@"effectiveAppearance"
               options:NSKeyValueObservingOptionNew
               context:NULL];
    [self updateStatusItem];
}

// 面板结构：状态行 / 三个动作 / 趋势卡 / 两个动作。高度是算出来的，不写死。
- (void)setupMenuPanel {
    if (self.menuPanel) return;

    const CGFloat W = 288, pad = 12, inner = W - pad * 2;
    const CGFloat headerH = 26, rowH = 32, sepH = 17, sparkH = 66, topPad = 12, botPad = 10;
    const CGFloat H = topPad + headerH + sepH + rowH * 3 + sepH + sparkH + sepH
                    + rowH * 2 + botPad;

    NSPanel *panel = [[ACMenuPanel alloc] initWithContentRect:NSMakeRect(0, 0, W, H)
                                                   styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    panel.opaque = NO;                       // 窗口透明，卡片自己画实心
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.level = NSPopUpMenuWindowLevel;    // 高于普通窗口与状态栏
    panel.hidesOnDeactivate = YES;
    panel.movableByWindowBackground = NO;
    panel.releasedWhenClosed = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary;
    panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel.delegate = self;

    ACMenuPanelView *root = [[ACMenuPanelView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    panel.contentView = root;

    __weak typeof(self) weakSelf = self;
    CGFloat y = topPad;

    ACMenuHeaderView *header = [[ACMenuHeaderView alloc]
        initWithFrame:NSMakeRect(pad, y, inner, headerH)];
    header.text = @"正在统计…";
    [root addSubview:header];
    self.headerView = header;
    y += headerH;

    [root addSubview:[[ACMenuSeparatorView alloc] initWithFrame:NSMakeRect(pad, y, inner, sepH)]];
    y += sepH;

    ACMenuRowView *clean = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
    clean.title = @"一键清理安全缓存";
    clean.symbol = @"sparkles";
    clean.enabled = NO;
    clean.onActivate = ^{
        [weakSelf closeMenuPanel];
        [weakSelf menuQuickClean:nil];
    };
    [root addSubview:clean];
    self.cleanRow = clean;
    y += rowH;

    ACMenuRowView *rescan = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
    rescan.title = @"重新扫描缓存";
    rescan.symbol = @"arrow.clockwise";
    rescan.enabled = YES;
    rescan.onActivate = ^{
        [weakSelf closeMenuPanel];
        [weakSelf menuRescanJunk:nil];
    };
    [root addSubview:rescan];
    y += rowH;

    ACMenuRowView *open = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
    open.title = @"打开主界面";
    open.symbol = @"macwindow";
    open.enabled = YES;
    open.onActivate = ^{
        [weakSelf closeMenuPanel];
        [weakSelf showMainWindow];
    };
    [root addSubview:open];
    y += rowH;

    [root addSubview:[[ACMenuSeparatorView alloc] initWithFrame:NSMakeRect(pad, y, inner, sepH)]];
    y += sepH;

    ACSparklineView *spark = [[ACSparklineView alloc]
        initWithFrame:NSMakeRect(pad, y, inner, sparkH)];
    spark.onActivate = ^{
        [weakSelf closeMenuPanel];
        [weakSelf openTrash:nil];
    };
    [root addSubview:spark];
    self.trendView = spark;
    y += sparkH;

    [root addSubview:[[ACMenuSeparatorView alloc] initWithFrame:NSMakeRect(pad, y, inner, sepH)]];
    y += sepH;

    ACMenuRowView *trash = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
    trash.title = @"清空废纸篓…";
    trash.symbol = @"trash";
    trash.enabled = YES;
    trash.onActivate = ^{
        [weakSelf closeMenuPanel];
        [weakSelf emptyTrash:nil];
    };
    [root addSubview:trash];
    y += rowH;

    ACMenuRowView *quit = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
    quit.title = @"退出 ClearGent";
    quit.symbol = @"power";
    quit.destructive = YES;
    quit.enabled = YES;
    quit.onActivate = ^{ [NSApp terminate:nil]; };
    [root addSubview:quit];

    self.menuPanel = panel;
}

/* ---------------- 面板的开与关 ---------------- */

- (void)toggleMenuPanel:(id)sender {
    if (self.menuPanelOpen) [self closeMenuPanel];
    else [self openMenuPanel];
}

- (void)openMenuPanel {
    if (self.menuPanelOpen) return;
    self.menuPanelOpen = YES;

    // 面板贴在状态项正下方，并按屏幕可视区域夹住
    NSWindow *btnWin = self.statusItem.button.window;
    NSRect btn = btnWin ? btnWin.frame : NSMakeRect(NSMaxX([NSScreen mainScreen].frame) - 40, 0, 24, 24);
    NSSize sz = self.menuPanel.frame.size;
    NSScreen *screen = btnWin.screen ?: [NSScreen mainScreen];
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat x = NSMidX(btn) - sz.width / 2;
    CGFloat yTop = NSMinY(btn) - 5;
    x = MAX(NSMinX(vis) + 8, MIN(x, NSMaxX(vis) - sz.width - 8));
    CGFloat y = MAX(NSMinY(vis) + 8, yTop - sz.height);
    [self.menuPanel setFrameOrigin:NSMakePoint(x, y)];

    [self updateStatusItem];            // 弹之前先把数字刷新一遍
    [self updateTrendItem];

    // 面板要成为 key window 才能吃到 Esc 和「点外部」的对焦事件，
    // 这需要 App 是活动状态；本 App 是 LSUIElement，激活不会抢走菜单栏。
    [NSApp activateIgnoringOtherApps:YES];
    [self.menuPanel makeKeyAndOrderFront:nil];

    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    glyph.menuOpen = YES;
    self.statusItem.button.image = [glyph renderedImage];
    [self.statusItem.button setNeedsDisplay:YES];

    [self startAnimTimer];
    [self installMenuPanelMonitors];
    [self silentlyRefreshJunkIfStale];
}

- (void)closeMenuPanel {
    if (!self.menuPanelOpen) return;
    self.menuPanelOpen = NO;
    [self removeMenuPanelMonitors];
    [self.menuPanel orderOut:nil];

    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    glyph.menuOpen = NO;
    self.statusItem.button.image = [glyph renderedImage];
    [self.statusItem.button setNeedsDisplay:YES];
    [self updateStatusItem];            // 顺带刷新液位与「是否值得动」
}

// 点别的 App（全局监视器）或点本 App 其他窗口（局部监视器）都收起；
// 点状态项本身不在这里处理 —— 那次点击会走到按钮的 action，由它 toggle。
- (void)installMenuPanelMonitors {
    if (self.panelGlobalMonitor) return;
    __weak typeof(self) weakSelf = self;
    self.panelGlobalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)
        handler:^(NSEvent *event) {
            [weakSelf closeMenuPanel];
        }];
    self.panelLocalMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskKeyDown)
        handler:^NSEvent *(NSEvent *event) {
            if (event.type == NSEventTypeKeyDown) {
                if (event.keyCode == 53) {          // Esc
                    [weakSelf closeMenuPanel];
                    return nil;
                }
                return event;
            }
            if (!weakSelf.menuPanelOpen) return event;
            NSPoint p = [NSEvent mouseLocation];
            if (NSPointInRect(p, weakSelf.menuPanel.frame)) return event;
            NSWindow *w = weakSelf.statusItem.button.window;
            if (w && NSPointInRect(p, w.frame)) return event;
            [weakSelf closeMenuPanel];
            return event;
        }];
}

- (void)removeMenuPanelMonitors {
    if (self.panelGlobalMonitor) {
        [NSEvent removeMonitor:self.panelGlobalMonitor];
        self.panelGlobalMonitor = nil;
    }
    if (self.panelLocalMonitor) {
        [NSEvent removeMonitor:self.panelLocalMonitor];
        self.panelLocalMonitor = nil;
    }
}

// 点到别的窗口 / 切走 App，面板自然收起
- (void)windowDidResignKey:(NSNotification *)note {
    if (note.object == self.menuPanel) [self closeMenuPanel];
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    if ([keyPath isEqualToString:@"effectiveAppearance"]) {
        [self effectiveAppearanceChanged:nil];
    }
}

- (void)effectiveAppearanceChanged:(NSNotification *)note {
    [self.statusItem.button setNeedsDisplay:YES];
    ACMenuHeaderView *header = (ACMenuHeaderView *)self.headerView;
    [header setNeedsDisplay:YES];
    ACSparklineView *spark = (ACSparklineView *)self.trendView;
    [spark setNeedsDisplay:YES];
}

/* ---------------- 菜单栏动画时钟 ---------------- */

// 只有「有东西可清」「正在扫描」「菜单开着」三种情况需要动，其余时间图标就该是安静的。
// 定时器挂在 common modes 上，菜单展开追踪期间也能继续走。
- (void)startAnimTimer {
    if (self.animTimer) return;
    self.animTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30.0
                                                     repeats:YES
                                                       block:^(NSTimer *timer) {
        [self tickAnimation];
    }];
    [[NSRunLoop mainRunLoop] addTimer:self.animTimer forMode:NSRunLoopCommonModes];
}

- (void)stopAnimTimer {
    [self.animTimer invalidate];
    self.animTimer = nil;
}

- (void)tickAnimation {
    self.animClock += 1.0 / 30.0;

    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    glyph.clock = self.animClock;
    self.statusItem.button.image = [glyph renderedImage];
    [self.statusItem.button setNeedsDisplay:YES];

    ACMenuHeaderView *header = (ACMenuHeaderView *)self.headerView;
    header.clock = self.animClock;
    [header setNeedsDisplay:YES];

    ACSparklineView *spark = (ACSparklineView *)self.trendView;
    spark.clock = self.animClock;
    [spark setNeedsDisplay:YES];
}

// 有没有东西值得动起来
- (BOOL)shouldAnimate {
    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    if (!glyph) return NO;
    if (glyph.cleanable || glyph.scanning || glyph.menuOpen) return YES;
    return NO;
}

// 状态行文字：面板顶部那一行的圆点 + 文案
- (void)setCleanHeaderText:(NSString *)text {
    ACMenuHeaderView *header = (ACMenuHeaderView *)self.headerView;
    header.text = text;
    [header setNeedsDisplay:YES];
}

- (void)updateStatusItem {
    if (!self.statusItem) return;
    unsigned long long safeBytes = 0;
    unsigned long long totalBytes = 0;
    NSInteger safeCount = 0;
    for (NSDictionary *it in self.junkState[@"items"]) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        totalBytes += [it[@"sizeBytes"] unsignedLongLongValue];
        if ([it[@"defaultSelect"] boolValue] && ![it[@"running"] boolValue]) {
            safeBytes += [it[@"sizeBytes"] unsignedLongLongValue];
            safeCount++;
        }
    }
    if (safeCount) {
        [self setCleanHeaderText:[NSString stringWithFormat:@"可清理 %@ · %ld 项",
                                  HumanSize(safeBytes), (long)safeCount]];
    } else if (totalBytes) {
        // 面板宽度固定，文案要能一行放下；超长由 ACMenuHeaderView 用省略号收尾
        [self setCleanHeaderText:[NSString stringWithFormat:
            @"有 %@ 缓存被运行中的应用占用", HumanSize(totalBytes)]];
    } else {
        [self setCleanHeaderText:@"缓存都很干净"];
    }
    // 「一键清理」只有在真有安全可清项时才亮，否则是灰的（点了也只会 beep）
    ACMenuRowView *cleanRow = (ACMenuRowView *)self.cleanRow;
    if (cleanRow) {
        cleanRow.enabled = safeCount > 0;
        cleanRow.detail = safeCount ? MenuBarSizeText(safeBytes) : @"";
        [cleanRow setNeedsDisplay:YES];
    }

    // 状态项图标的动态状态：液位＝可清理量（对数刻度），扫描中另有一道掠过的细线
    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    if (glyph) {
        glyph.cleanable = safeCount > 0;
        glyph.scanning = (self.scanTask && self.scanTask.isRunning);
        double ratio = 0.0;
        if (safeBytes > 0) {
            // 对数刻度：10MB 约两成、100MB 约五成、2GB 满格。
            // 线性刻度的话，几十 MB 和几 GB 都会贴在底部看不出差别。
            double unit = 10.0 * 1024 * 1024;
            double num = log10(1.0 + (double)safeBytes / unit);
            double den = log10(1.0 + (2.0 * 1024 * 1024 * 1024) / unit);
            ratio = num / den;
        }
        glyph.fillRatio = MAX(0.0, MIN(1.0, ratio));
        self.statusItem.button.image = [glyph renderedImage];

        ACMenuHeaderView *header = (ACMenuHeaderView *)self.headerView;
        header.cleanable = safeCount > 0;
        header.scanning = glyph.scanning;
        [header setNeedsDisplay:YES];
    }
    if ([self shouldAnimate]) [self startAnimTimer]; else [self stopAnimTimer];

    // 趋势与缓存总量无关：即使没有可清理项也要刷新
    [self updateTrendItem];

    // 菜单栏始终显示一个体积：优先「可清理」；没有可清理项时退回缓存总量，
    // 并用灰色表示这些缓存属于运行中的应用、当前不能一键清理。
    unsigned long long shown = safeCount ? safeBytes : totalBytes;
    if (!shown) {
        // 扫描/刷新期间 junkState 会短暂归零，此时把菜单栏文字抹掉，
        // 用户看到的就是「点一下，旁边的 xx M 凭空消失」。扫描中顶住上一份文字，
        // 只有扫描结束且确实一干二净时才留空。
        if (self.scanTask.isRunning && self.lastShownTitle) {
            self.statusItem.button.attributedTitle = self.lastShownTitle;
        } else {
            self.lastShownTitle = nil;
            self.statusItem.button.attributedTitle =
                [[NSAttributedString alloc] initWithString:@""];
        }
        return;
    }
    // 可清理用 labelColor；运行中缓存用浅灰，避免在深色菜单栏上看不清
    NSColor *color = safeCount ? [NSColor labelColor]
        : [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
            NSAppearanceName name = [appearance bestMatchFromAppearancesWithNames:
                @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
            return [name isEqualToString:NSAppearanceNameDarkAqua]
                ? [NSColor colorWithWhite:0.78 alpha:1.0]
                : [NSColor colorWithWhite:0.45 alpha:1.0];
          }];
    NSAttributedString *title = [[NSAttributedString alloc]
        initWithString:[NSString stringWithFormat:@" %@", MenuBarSizeText(shown)]
            attributes:@{
                NSFontAttributeName:
                    [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium],
                NSForegroundColorAttributeName: color,
            }];
    self.lastShownTitle = title;
    self.statusItem.button.attributedTitle = title;
}

/* ---------------- 废纸篓体积趋势 ---------------- */

- (void)loadTrashHistory {
    NSData *data = [NSData dataWithContentsOfFile:TrashHistoryPath()];
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    self.trashHistory = [obj isKindOfClass:[NSDictionary class]]
        ? [obj mutableCopy] : [NSMutableDictionary dictionary];
}

// 每天最多记一个点，且 10 分钟内不重复落盘：这是菜单栏小工具，不该为了统计去打扰磁盘
- (void)recordTrashSample:(unsigned long long)size {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (self.lastTrashSampleAt > 0 && now - self.lastTrashSampleAt < 600) return;
    self.lastTrashSampleAt = now;
    if (!self.trashHistory) [self loadTrashHistory];

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *key = [df stringFromDate:[NSDate date]];

    NSNumber *prev = self.trashHistory[key];
    if (prev && prev.unsignedLongLongValue == size) return;   // 今天没变化就不写

    self.trashHistory[key] = @(size);

    if (self.trashHistory.count > 60) {
        NSArray *keys = [self.trashHistory.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (NSUInteger i = 0; i + 60 < keys.count; i++) {
            [self.trashHistory removeObjectForKey:keys[i]];
        }
    }

    NSData *data = [NSJSONSerialization dataWithJSONObject:self.trashHistory
                                                  options:0 error:NULL];
    [data writeToFile:TrashHistoryPath() atomically:YES];
}

- (NSArray<NSNumber *> *)trashSeries:(NSInteger)days {
    if (!self.trashHistory) [self loadTrashHistory];
    NSArray *keys = [self.trashHistory.allKeys sortedArrayUsingSelector:@selector(compare:)];
    if (days > 0 && (NSInteger)keys.count > days) {
        keys = [keys subarrayWithRange:NSMakeRange(keys.count - days, days)];
    }
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *k in keys) {
        id v = self.trashHistory[k];
        if ([v isKindOfClass:[NSNumber class]]) [out addObject:v];
    }
    return out;
}

// 用一句话说清趋势：涨了多少、掉了多少，比画坐标轴好读
- (NSString *)trendSummary:(NSArray<NSNumber *> *)series {
    if (series.count < 2) return @"积累中";
    double first = series.firstObject.doubleValue;
    double last = series.lastObject.doubleValue;
    if (first <= 0) return last > 0 ? @"今日有新增" : @"空";
    double d = (last - first) / first * 100.0;
    if (fabs(d) < 1.0) return @"基本持平";
    return [NSString stringWithFormat:@"较首日 %@%.0f%%", d > 0 ? @"+" : @"", d];
}

- (void)updateTrendItem {
    ACSparklineView *view = (ACSparklineView *)self.trendView;
    if (!view) return;

    NSArray<NSNumber *> *series = [self trashSeries:14];
    NSString *summary = [self trendSummary:series];
    view.values = series;
    view.headline = [NSString stringWithFormat:@"废纸篓 %@",
                     self.lastKnownSize ? MenuBarSizeText(self.lastKnownSize) : @"—"];
    view.trailing = series.count >= 2
        ? [NSString stringWithFormat:@"近 %lu 天 · %@", (unsigned long)series.count, summary]
        : summary;
    view.toolTip = [NSString stringWithFormat:
        @"废纸篓体积的每日采样\n最新：%@\n%@\n共 %lu 个采样点",
        self.lastKnownSize ? HumanSize(self.lastKnownSize) : @"未知",
        summary, (unsigned long)series.count];
    [view setNeedsDisplay:YES];

    // 状态项上也挂一句趋势，鼠标停在菜单栏图标上就能看到
    if (self.statusItem) {
        self.statusItem.button.toolTip = [NSString stringWithFormat:
            @"废纸篓 %@ · %@",
            self.lastKnownSize ? HumanSize(self.lastKnownSize) : @"未知", summary];
    }
}

// 缓存体积不是每秒统计出来的（全量重算很重），但也不该一直停在启动时那份结果：
// 定时静默重扫 + 每次打开菜单时按需重扫，让菜单栏维持“接近实时”。
- (void)startMenuRefreshTimer {
    __weak typeof(self) weakSelf = self;
    self.menuRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:15 * 60
                                                           repeats:YES
                                                             block:^(NSTimer *timer) {
        [weakSelf silentlyRefreshJunkIfStale];
    }];
}

- (void)silentlyRefreshJunkIfStale {
    if (!self.statusItem || self.scanTask.isRunning) return;
    NSTimeInterval ts = [self.junkState[@"finishedAt"] doubleValue];
    if ([[NSDate date] timeIntervalSince1970] - ts < 60) return;

    NSString *keepMode = self.mode ?: @"orphan";
    [self setCleanHeaderText:@"正在刷新缓存…"];
    [self startScan:nil mode:@"junk"];
    // startScan 会把界面切到缓存页；后台刷新不打断用户当前所在的页签
    self.mode = keepMode;
    self.state = [self stateForMode:keepMode];
}

- (void)menuRescanJunk:(id)sender {
    [self startScan:nil mode:@"junk"];
    [self updateStatusItem];
}

- (void)menuQuickClean:(id)sender {
    if (self.scanTask.isRunning) return;
    NSMutableArray *paths = [NSMutableArray array];
    for (NSDictionary *it in self.junkState[@"items"]) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSString *p = it[@"path"];
        if (![p isKindOfClass:[NSString class]] || !p.length) continue;
        if (![it[@"defaultSelect"] boolValue] || [it[@"running"] boolValue]) continue;
        [paths addObject:p];
    }
    if (!paths.count) {
        NSBeep();
        return;
    }

    NSArray *targets = paths;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *out = [self trashPathsSync:targets mode:@"junk"];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableArray *kept = [NSMutableArray array];
            for (NSDictionary *it in self.junkState[@"items"]) {
                if (![out[@"removed"] containsObject:it[@"path"]]) [kept addObject:it];
            }
            self.junkState[@"items"] = kept;
            self.junkState[@"count"] = @(kept.count);
            self.junkState[@"status"] = [NSString stringWithFormat:
                @"已一键清理 %lu 项，移入废纸篓后可撤销",
                (unsigned long)[out[@"removed"] count]];
            [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
            [self saveScanCacheForMode:@"junk"];
            [self updateStatusItem];
        });
    });
}

// 同步执行删除，返回 {results, removed, batchId}。
// 主界面与菜单栏共用，避免两套删除逻辑各自演化。
- (NSDictionary *)trashPathsSync:(NSArray *)paths mode:(NSString *)mode {
    NSMutableArray *results = [NSMutableArray array];
    NSMutableArray *removed = [NSMutableArray array];
    NSMutableArray *logItems = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    for (id raw in paths) {
        if (![raw isKindOfClass:[NSString class]]) continue;
        NSString *p = raw;
        if (![fm fileExistsAtPath:p]) {
            [results addObject:@{@"path": p, @"ok": @NO, @"error": @"路径不存在"}];
            continue;
        }
        if (![self isAllowedPath:p]) {
            [results addObject:@{@"path": p, @"ok": @NO, @"error": @"不在允许范围内"}];
            continue;
        }
        NSError *err = nil;
        NSURL *resulting = nil;
        if ([fm trashItemAtURL:[NSURL fileURLWithPath:p]
             resultingItemURL:&resulting
                        error:&err] &&
            ![fm fileExistsAtPath:p]) {
            [results addObject:@{@"path": p, @"ok": @YES}];
            [removed addObject:p];
            NSMutableDictionary *entry = [@{@"original": p} mutableCopy];
            if (resulting.path.length) entry[@"trashed"] = resulting.path;
            [logItems addObject:entry];
        } else {
            NSString *msg = err.localizedDescription ?: @"移入废纸篓失败";
            [results addObject:@{@"path": p, @"ok": @NO, @"error": msg}];
        }
    }

    NSString *batchId = [self appendTrashBatch:logItems mode:mode];
    return @{@"results": results,
             @"removed": removed,
             @"batchId": batchId ?: [NSNull null]};
}


/* ---------------- 废纸篓状态 + 菜单栏常驻指示 ---------------- */

// ~/.Trash 默认不允许枚举；有「完全磁盘访问权限」时才能列目录。
// 列不出来就退回到「已知路径 + 逐个 fileExistsAtPath」——已知路径是可以读的。
- (NSArray<NSString *> *)trashContents {
    NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    NSError *error = nil;
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:trash error:&error];
    if (names) {
        self.trashCountExact = YES;
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *n in names) {
            if ([n hasPrefix:@"."]) continue;
            [out addObject:[trash stringByAppendingPathComponent:n]];
        }
        return out;
    }

    // 没有「完全磁盘访问权限」，直接列目录会被拒。
    // 退一步用事件流里见过的路径，剔除已经不存在的。
    // 注意：不走 AppleScript 问 Finder —— 那会触发「想访问其他 App 的数据」授权弹窗，
    // 而 ad-hoc 签名每次重建都变，系统记不住授权，等于每次启动都弹一次。
    // 这份清单只覆盖「本应用见过的」，不是真实总数。
    self.trashCountExact = NO;
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *p in [self.trashItems copy]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) [out addObject:p];
        else [self.trashItems removeObject:p];
    }
    return out;
}

- (void)refreshTrashState {
    NSArray *items = [self trashContents];
    NSInteger count = (NSInteger)items.count;
    unsigned long long size = [self totalSizeOf:items];
    NSInteger previousCount = self.lastKnownCount;
    BOOL changed = (count != previousCount) || (size != self.lastKnownSize);
    self.lastKnownCount = count;
    self.lastKnownSize = size;

    if (changed) {
        // 内容变了：之前手动关掉的悬浮窗重新出现
        self.widgetDismissed = NO;
        NotifyLog(@"废纸篓 %ld 项 / %@（精确=%d）", (long)count,
                  HumanSize(size), self.trashCountExact);
    }

    // 只要废纸篓里有东西就显示悬浮窗
    [self updateTrashWidgetCount:count size:size];

    // 顺手记一个每日采样，菜单栏的趋势折线用它（内部有节流，不会频繁写盘）
    [self recordTrashSample:size];
}

// 递归统计体积；目录要逐层走，attributesOfItem 只给目录自身的大小
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths {    unsigned long long total = 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:p error:NULL];
        if (!attrs) continue;
        if ([attrs[NSFileType] isEqualToString:NSFileTypeDirectory]) {
            NSDirectoryEnumerator *e = [fm enumeratorAtPath:p];
            for (NSString *rel in e) {
                (void)rel;   // 只为遍历；文件属性直接从枚举器取
                NSDictionary *a = [e fileAttributes];
                total += [a[NSFileSize] unsignedLongLongValue];
            }
        } else {
            total += [attrs[NSFileSize] unsignedLongLongValue];
        }
    }
    return total;
}

/* ---------------- 左上角废纸篓悬浮窗（一键清空） ---------------- */

- (void)setupTrashWidget {
    if (self.trashWidget) return;

    CGFloat w = 378, h = 80;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                               styleMask:(NSWindowStyleMaskBorderless |
                                                          NSWindowStyleMaskNonactivatingPanel)
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.level = NSFloatingWindowLevel;
    panel.movableByWindowBackground = YES;
    panel.hidesOnDeactivate = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary;

    // 深色半透明磨砂卡片：透出后面的桌面
    NSView *bg = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
    bg.wantsLayer = YES;
    bg.layer.cornerRadius = 20;
    bg.layer.masksToBounds = YES;
    // 磨砂层外扩 2pt，它自带的一圈亮边被容器裁掉，卡片就不会有描边
    NSVisualEffectView *fx = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(-2, -2, w + 4, h + 4)];
    fx.material = NSVisualEffectMaterialHUDWindow;
    fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    fx.state = NSVisualEffectStateActive;
    fx.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [bg addSubview:fx];
    [panel setContentView:bg];

    // 卡片顶边一道内高光，把"玻璃片"的厚度做出来
    NSView *cardHi = [[NSView alloc] initWithFrame:NSMakeRect(1, h - 1, w - 2, 1)];
    cardHi.wantsLayer = YES;
    cardHi.layer.backgroundColor = [NSColor colorWithWhite:1.0 alpha:0.16].CGColor;
    [bg addSubview:cardHi];

    // 跟主界面同一对强调色
    NSColor *blue = [NSColor colorWithSRGBRed:0x5B / 255.0
                                        green:0x8C / 255.0
                                         blue:1.0 alpha:1.0];
    NSColor *violet = [NSColor colorWithSRGBRed:0x8B / 255.0
                                          green:0x5C / 255.0
                                           blue:0xF6 / 255.0 alpha:1.0];

    // 左侧图标块：玻璃渐变 + 外发光，不再是一块死灰
    NSView *tile = [[NSView alloc] initWithFrame:NSMakeRect(16, 19, 42, 42)];
    tile.wantsLayer = YES;
    tile.layer.cornerRadius = 11;
    tile.layer.masksToBounds = NO;
    tile.layer.shadowColor = blue.CGColor;
    tile.layer.shadowOpacity = 0.55;
    tile.layer.shadowRadius = 12;
    tile.layer.shadowOffset = CGSizeMake(0, 2);
    [bg addSubview:tile];

    NSView *tileFill = [[NSView alloc] initWithFrame:tile.bounds];
    tileFill.wantsLayer = YES;
    tileFill.layer.cornerRadius = 11;
    tileFill.layer.masksToBounds = YES;
    CAGradientLayer *tileGrad = [CAGradientLayer layer];
    tileGrad.frame = tileFill.bounds;
    tileGrad.startPoint = CGPointMake(0, 0);
    tileGrad.endPoint = CGPointMake(1, 1);
    tileGrad.colors = @[
        (id)[blue colorWithAlphaComponent:0.42].CGColor,
        (id)[violet colorWithAlphaComponent:0.30].CGColor,
    ];
    [tileFill.layer addSublayer:tileGrad];
    NSView *tileHi = [[NSView alloc] initWithFrame:NSMakeRect(0, 41, 42, 1)];
    tileHi.wantsLayer = YES;
    tileHi.layer.backgroundColor = [NSColor colorWithWhite:1.0 alpha:0.24].CGColor;
    [tileFill addSubview:tileHi];
    [tile addSubview:tileFill];

    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(9, 9, 24, 24)];
    icon.image = [NSImage imageWithSystemSymbolName:@"trash.fill"
                           accessibilityDescription:@"废纸篓"];
    icon.contentTintColor = [NSColor colorWithWhite:0.95 alpha:1.0];
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:20
                                                                             weight:NSFontWeightSemibold];
    [tile addSubview:icon];

    NSTextField *title = [NSTextField labelWithString:@"废纸篓"];
    title.frame = NSMakeRect(72, 43, 190, 15);
    title.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    title.textColor = [NSColor colorWithWhite:1.0 alpha:0.58];
    [bg addSubview:title];

    NSTextField *sub = [NSTextField labelWithString:@"读取中…"];
    sub.frame = NSMakeRect(72, 21, 190, 21);
    sub.font = [NSFont systemFontOfSize:16.5 weight:NSFontWeightSemibold];
    sub.textColor = [NSColor colorWithWhite:1.0 alpha:0.97];
    sub.lineBreakMode = NSLineBreakByTruncatingTail;
    [bg addSubview:sub];
    self.widgetSub = sub;

    // 蓝→紫渐变胶囊「清空」按钮，带一层外发光
    ACFeedbackButton *empty = [[ACFeedbackButton alloc] initWithFrame:NSMakeRect(w - 78, 25, 62, 30)];
    empty.bordered = NO;
    empty.wantsLayer = YES;
    empty.layer.cornerRadius = 15;
    empty.layer.masksToBounds = NO;
    empty.layer.shadowColor = blue.CGColor;
    empty.layer.shadowOpacity = 0.8;
    empty.layer.shadowRadius = 12;
    empty.layer.shadowOffset = CGSizeMake(0, 3);
    CAGradientLayer *btnGrad = [CAGradientLayer layer];
    btnGrad.frame = empty.bounds;
    btnGrad.cornerRadius = 15;
    btnGrad.startPoint = CGPointMake(0, 0);
    btnGrad.endPoint = CGPointMake(1, 1);
    btnGrad.colors = @[(id)blue.CGColor, (id)violet.CGColor];
    [empty.layer insertSublayer:btnGrad atIndex:0];
    empty.attributedTitle = [[NSAttributedString alloc] initWithString:@"清空" attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor whiteColor],
    }];
    empty.target = self;
    empty.action = @selector(widgetEmptyTrash:);
    [bg addSubview:empty];

    // 右上角关闭：灰色实心圆 + 镂空 ✕
    ACFeedbackButton *close = [[ACFeedbackButton alloc] initWithFrame:NSMakeRect(w - 26, h - 26, 18, 18)];
    close.bordered = NO;
    close.image = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill"
                            accessibilityDescription:@"关闭"];
    close.imageScaling = NSImageScaleProportionallyDown;
    close.contentTintColor = [NSColor colorWithWhite:1.0 alpha:0.45];
    close.target = self;
    close.action = @selector(hideTrashWidget:);
    [bg addSubview:close];

    self.trashWidget = panel;

    NSScreen *screen = [NSScreen mainScreen];
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    [panel setFrameOrigin:NSMakePoint(NSMinX(visible) + 20,
                                      NSMaxY(visible) - h - 14)];
}

// 只要废纸篓里有东西就显示；清空或手动关掉后收起
- (void)updateTrashWidgetCount:(NSInteger)count size:(unsigned long long)size {
    if (count <= 0 || self.widgetDismissed) {
        [self hideTrashWidgetAnimated];
        return;
    }
    [self setupTrashWidget];
    self.widgetSub.stringValue = [NSString stringWithFormat:@"%ld 项 · %@",
                                  (long)count, HumanSize(size)];
    if (!self.trashWidget.isVisible) {
        self.trashWidget.alphaValue = 0.0;
        [self.trashWidget orderFrontRegardless];   // 显示但不抢焦点
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.30;
            ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            self.trashWidget.animator.alphaValue = 1.0;
        } completionHandler:nil];
    }
}

- (void)hideTrashWidgetAnimated {
    if (!self.trashWidget || !self.trashWidget.isVisible) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.18;
        ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        self.trashWidget.animator.alphaValue = 0.0;
    } completionHandler:^{
        // 淡出期间废纸篓可能又有东西了，只有确实还透明才真正收起
        if (self.trashWidget.alphaValue < 0.05) [self.trashWidget orderOut:nil];
    }];
}

- (void)widgetEmptyTrash:(id)sender {
    [self emptyTrash:sender];
}

- (void)hideTrashWidget:(id)sender {
    // 只收起当前这次；废纸篓内容再变化时会重新出现
    self.widgetDismissed = YES;
    [self hideTrashWidgetAnimated];
}

// 每 20 秒对一次账：用户在 Finder 里清空了，菜单栏数字要跟上
- (void)startTrashSweep {
    if (!self.trashItems) self.trashItems = [NSMutableSet set];
    __weak typeof(self) weakSelf = self;
    self.trashSweepTimer = [NSTimer scheduledTimerWithTimeInterval:20.0
                                                           repeats:YES
                                                             block:^(NSTimer *t) {
        [weakSelf refreshTrashState];
    }];
}

- (void)openTrash:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:
        [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]]];
}

// 一键清空：直接删掉 ~/.Trash 的直接子项。
// 不走 AppleScript —— 那会触发「想访问其他 App 的数据」授权弹窗，
// 而 ad-hoc 签名每次重建都变，系统记不住授权，等于每次都要重新点一遍。
- (void)emptyTrash:(id)sender {
    NotifyLog(@"请求清空废纸篓");

    if ([self emptyTrashDirectly]) {
        [self afterEmptyTrash];
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"还差一步权限";
    alert.informativeText = @"ClearGent 需要「完全磁盘访问权限」才能清空废纸篓。\n\n"
                             "到「系统设置 › 隐私与安全性 › 完全磁盘访问权限」里勾选 ClearGent，"
                             "然后重新打开它。";
    [alert addButtonWithTitle:@"打开设置"];
    [alert addButtonWithTitle:@"打开废纸篓"];
    [alert addButtonWithTitle:@"取消"];
    NSModalResponse r = [alert runModal];
    if (r == NSAlertFirstButtonReturn) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]];
    } else if (r == NSAlertSecondButtonReturn) {
        [self openTrash:nil];
    }
}

// 直接删除废纸篓内容；列不出目录就返回 NO，交回上层处理
- (BOOL)emptyTrashDirectly {
    NSArray *items = [self trashContents];
    if (!self.trashCountExact) return NO;   // 没有权限，别乱删

    NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    NSString *prefix = [trash stringByAppendingString:@"/"];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSInteger removed = 0;
    for (NSString *p in items) {
        // 护栏：只动 ~/.Trash 的直接子项
        if (![p hasPrefix:prefix]) continue;
        if ([[p substringFromIndex:prefix.length] containsString:@"/"]) continue;
        if ([fm removeItemAtPath:p error:NULL]) removed++;
    }
    NotifyLog(@"直接清空：删除 %ld 项", (long)removed);
    return removed > 0 || items.count == 0;
}

- (void)afterEmptyTrash {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf refreshTrashState];
    });
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    // 单实例：后台常驻进程是唯一权威。正常启动时把「显示主窗口」请求转给它，自己退出。
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    for (NSRunningApplication *other in
         [NSRunningApplication runningApplicationsWithBundleIdentifier:bid]) {
        if (other.processIdentifier != getpid()) {
            if (!gBackgroundMode) {
                [[NSDistributedNotificationCenter defaultCenter]
                    postNotificationName:kShowWindowNotification
                                  object:nil userInfo:nil deliverImmediately:YES];
            }
            [NSApp terminate:nil];
            return;
        }
    }

    // 常驻形态只有菜单栏：无论用哪种方式启动都不占 Dock
    [[NSDistributedNotificationCenter defaultCenter]
        addObserver:self selector:@selector(showMainWindow)
               name:kShowWindowNotification object:nil];

    NSString *res = [[NSBundle mainBundle] resourcePath];
    self.webDir = [res stringByAppendingPathComponent:@"app/web"];
    self.scanScript = [res stringByAppendingPathComponent:@"app/scan.py"];

    // 优先展示上次扫描结果，避免每次打开都重新扫描受 TCC 保护的目录
    self.orphanState = [self loadStateAtPath:ScanCachePath() mode:@"orphan"];
    self.junkState = [self loadStateAtPath:JunkCachePath() mode:@"junk"];
    self.uninstallState = [self loadStateAtPath:UninstallCachePath() mode:@"uninstall"];
    self.usageState = [self loadStateAtPath:UsageCachePath() mode:@"usage"];
    self.iconCache = [NSMutableDictionary dictionary];
    self.mode = @"orphan";
    self.state = self.orphanState;

    [self buildMenu];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    [cfg setURLSchemeHandler:self forURLScheme:@"cleargent"];
    [cfg.userContentController addScriptMessageHandler:self name:@"os"];

    NSRect frame = NSMakeRect(0, 0, 1220, 820);
    // 去掉那一整条原生标题栏：红绿灯保留，标题隐藏，内容一直铺到窗口顶部
    NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable |
                             NSWindowStyleMaskFullSizeContentView;
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:mask
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"ClearGent";
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.opaque = NO;
    self.window.backgroundColor = [NSColor clearColor];
    self.window.minSize = NSMakeSize(940, 560);
    self.window.releasedWhenClosed = NO;
    self.window.contentView.wantsLayer = YES;
    self.window.contentView.layer.cornerRadius = 14;
    self.window.contentView.layer.masksToBounds = YES;
    [self.window center];

    // 窗口背后一层系统毛玻璃。HTML 里的半透明层得有东西可透，
    // 不然「玻璃感」只是几层半透明灰。
    NSVisualEffectView *vibrancy = [[NSVisualEffectView alloc] initWithFrame:frame];
    vibrancy.material = NSVisualEffectMaterialUnderWindowBackground;
    vibrancy.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    vibrancy.state = NSVisualEffectStateActive;
    vibrancy.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    vibrancy.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.window.contentView addSubview:vibrancy];

    self.web = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
    // WKWebView 默认画不透明背景，关掉才能透出后面那层毛玻璃
    [self.web setValue:@NO forKey:@"drawsBackground"];
    self.web.UIDelegate = self;
    self.web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.window.contentView addSubview:self.web];

    // 后台常驻：创建窗口但不显示、不抢焦点，只保留菜单栏入口
    if (!gBackgroundMode) {
        [self.window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }

    [self.web loadRequest:[NSURLRequest requestWithURL:
        [NSURL URLWithString:@"cleargent://app/index.html"]]];

    [self startPendingWatch];
    [self startTrashWatch];
    [self loadTrashHistory];
    [self setupStatusItem];
    [self startMenuRefreshTimer];
    [self startTrashSweep];
    [self refreshTrashState];

    // 后台常驻模式不扫描；正常启动时（用户主动打开）才补首次扫描
    if (!gBackgroundMode) [self maybeInitialScan];

    // 菜单栏需要缓存总量：后台实例启动时若缓存过期或规则版本变旧就静默重扫一次
    if (gBackgroundMode) {
        NSTimeInterval ts = [self.junkState[@"finishedAt"] doubleValue];
        NSInteger rules = [self.junkState[@"rulesVersion"] integerValue];
        if ([[NSDate date] timeIntervalSince1970] - ts > 6 * 3600 || rules != 2) {
            [self startScan:nil mode:@"junk"];
            // startScan 会切界面模式，后台实例没有窗口，切回去避免下次开窗默认停在缓存页
            self.mode = @"orphan";
            self.state = self.orphanState;
        }
    }
}

/* ---------------- 运行期实时监听 ~/.Trash ---------------- */

static void LiveTrashCallback(ConstFSEventStreamRef stream, void *info, size_t count,
                              void *paths, const FSEventStreamEventFlags flags[],
                              const FSEventStreamEventId ids[]) {
    AppController *ctrl = (__bridge AppController *)info;
    NSArray *arr = (__bridge NSArray *)paths;
    // FSEvents 回调线程不固定，统一回主线程处理
    dispatch_async(dispatch_get_main_queue(), ^{
        [ctrl noteTrashPaths:arr];
    });
}

- (void)startTrashWatch {
    self.liveEvents = [NSMutableArray array];
    self.launchedAt = [[NSDate date] timeIntervalSince1970];
    NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    FSEventStreamContext ctx = {0, (__bridge void *)self, NULL, NULL, NULL};

    // 从「当前事件 ID 往回退一段」开始：启动瞬间会把最近的变更回放一遍，
    // 这样已经躺在废纸篓里的东西也能被统计到（SinceNow 只看未来，会漏掉）
    FSEventStreamRef stream = FSEventStreamCreate(NULL, LiveTrashCallback, &ctx,
        (__bridge CFArrayRef)@[trash],
        FSEventsGetCurrentEventId() - 5000,
        0.3,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
        kFSEventStreamCreateFlagWatchRoot);
    if (!stream) {
        NotifyLog(@"FSEventStreamCreate 失败");
        return;
    }

    FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
    if (!FSEventStreamStart(stream)) {
        NotifyLog(@"FSEventStreamStart 失败（%s）", strerror(errno));
        FSEventStreamRelease(stream);
        return;
    }
    self.trashStream = stream;
    NotifyLog(@"废纸篓事件流已启动: %@", trash);
}

- (void)noteTrashPaths:(NSArray *)paths {
    NotifyLog(@"收到 %lu 个事件", (unsigned long)paths.count);
    if (!self.liveEvents) self.liveEvents = [NSMutableArray array];
    if (!self.trashItems) self.trashItems = [NSMutableSet set];
    for (id p in paths) {
        if (![p isKindOfClass:[NSString class]]) continue;
        [self.liveEvents addObject:p];
        // 记下来，没权限枚举废纸篓时靠这份清单估算剩余项数
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) [self.trashItems addObject:p];
    }
    // 拖动一批文件会连发很多事件，等安静下来再取最后一个
    [self.liveDebounce invalidate];
    __weak typeof(self) weakSelf = self;
    self.liveDebounce = [NSTimer scheduledTimerWithTimeInterval:0.35
                                                        repeats:NO
                                                          block:^(NSTimer *t) {
        [weakSelf flushLiveEvents];
    }];
}

- (void)flushLiveEvents {
    NSArray *events = [self.liveEvents copy];
    [self.liveEvents removeAllObjects];
    if (!events.count) return;

    // 事件按时间顺序返回，取最后一个真正的 .app
    NSString *candidate = nil;
    for (NSString *path in events) {
        NSString *name = path.lastPathComponent;
        if (![name.lowercaseString hasSuffix:@".app"]) continue;
        if ([name.lowercaseString containsString:@"agentclear"]) continue;
        if ([name.lowercaseString containsString:@"cleargent"]) continue;
        if ([name.lowercaseString containsString:@"orphansweep"]) continue;
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) continue;
        candidate = path;
    }
    if (!candidate) {
        // 不是 App（照片、文档、文件夹等），只要刷新废纸篓统计
        [self refreshTrashState];
        return;
    }

    if ([self isStartupReplay]) {
        // 启动回放：只补状态，不弹提示条
        [self refreshTrashState];
        return;
    }

    [self setPendingForPath:candidate];
    [self.web evaluateJavaScript:@"window.__onPending && window.__onPending()"
               completionHandler:nil];
}

// 启动后头 6 秒内收到的事件，是事件流回放的历史记录，不当成「刚刚发生」
- (BOOL)isStartupReplay {
    return ([[NSDate date] timeIntervalSince1970] - self.launchedAt) < 6.0;
}

- (void)stopTrashWatch {    if (!self.trashStream) return;
    FSEventStreamStop(self.trashStream);
    FSEventStreamInvalidate(self.trashStream);
    FSEventStreamRelease(self.trashStream);
    self.trashStream = NULL;
}

/* ---------------- 废纸篓事件接收 ---------------- */

- (void)startPendingWatch {
    __weak typeof(self) weakSelf = self;
    self.pendingTimer = [NSTimer scheduledTimerWithTimeInterval:1.2
                                                       repeats:YES
                                                         block:^(NSTimer *timer) {
        [weakSelf checkPending];
    }];
}

- (void)checkPending {
    NSString *path = PendingPath();
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return;

    NSData *data = [NSData dataWithContentsOfFile:path];
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    if (!data.length) return;

    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return;

    // 超过 3 分钟的旧事件直接丢弃
    double ts = [obj[@"ts"] doubleValue];
    if (fabs([[NSDate date] timeIntervalSince1970] - ts) > 180) return;

    self.state[@"pending"] = obj;
    [self.web evaluateJavaScript:@"window.__onPending && window.__onPending()"
               completionHandler:nil];
}

- (void)buildMenu {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] init];
    appItem.submenu = appMenu;
    [appMenu addItemWithTitle:@"关于 ClearGent" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"隐藏 ClearGent" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItemWithTitle:@"隐藏其他" action:@selector(hideOtherApplications:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"退出 ClearGent" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenuItem *editItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:editItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"编辑"];
    editItem.submenu = editMenu;
    [editMenu addItemWithTitle:@"撤销" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"拷贝" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenuItem *winItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:winItem];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"窗口"];
    winItem.submenu = winMenu;
    [winMenu addItemWithTitle:@"最小化" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"缩放" action:@selector(performZoom:) keyEquivalent:@""];

    [NSApp setMainMenu:mainMenu];
}

// 只有「还没有任何缓存」且用户真的要看主界面时，才做一次扫描。
// 后台常驻启动本身绝不触发扫描，避免登录时莫名弹出系统授权。
- (void)maybeInitialScan {
    if (self.initialScanStarted) return;
    // 缓存扫描开销大，只应在用户主动点「重新扫描」时触发
    if (![self.mode isEqualToString:@"orphan"]) return;
    if ([self.state[@"hasCache"] boolValue]) return;
    if ([self.state[@"running"] boolValue]) return;
    self.initialScanStarted = YES;
    [self startScan:nil mode:@"orphan"];
}

// 用户从启动台 / 菜单栏点开时，把主窗口叫出来
- (void)showMainWindow {
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self maybeInitialScan];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender
                    hasVisibleWindows:(BOOL)hasVisibleWindows {
    [self showMainWindow];
    return YES;
}

// 关掉主窗口不等于退出：后台常驻进程要继续盯着废纸篓
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [self.pollTimer invalidate];
    [self.pendingTimer invalidate];
    [self.liveDebounce invalidate];
    [self stopTrashWatch];
    if (self.scanTask && self.scanTask.isRunning) [self.scanTask terminate];
    if (self.statePath) [[NSFileManager defaultManager] removeItemAtPath:self.statePath error:NULL];
}

/* ---------------- 界面资源：cleargent:// ---------------- */

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSURL *url = task.request.URL;
    NSString *rel = url.path;
    if (rel.length <= 1) rel = @"/index.html";
    if ([rel containsString:@".."]) {
        [task didFailWithError:[NSError errorWithDomain:@"cleargent" code:403 userInfo:nil]];
        return;
    }
    NSString *file = [self.webDir stringByAppendingPathComponent:rel];
    NSData *data = [NSData dataWithContentsOfFile:file];
    if (!data) {
        [task didFailWithError:[NSError errorWithDomain:@"cleargent" code:404 userInfo:nil]];
        return;
    }
    NSURLResponse *resp = [[NSURLResponse alloc] initWithURL:url
                                                    MIMEType:MimeForPath(file)
                                       expectedContentLength:(NSInteger)data.length
                                            textEncodingName:@"utf-8"];
    [task didReceiveResponse:resp];
    [task didReceiveData:data];
    [task didFinish];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {
    // 无需处理
}

/* ---------------- 原生对话框（JS 的 alert/confirm 兜底） ---------------- */

- (void)webView:(WKWebView *)webView
    runJavaScriptConfirmPanelWithMessage:(NSString *)message
                        initiatedByFrame:(WKFrameInfo *)frame
                       completionHandler:(void (^)(BOOL))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"ClearGent";
    alert.informativeText = message;
    [alert addButtonWithTitle:@"确定"];
    [alert addButtonWithTitle:@"取消"];
    completionHandler([alert runModal] == NSAlertFirstButtonReturn);
}

- (void)webView:(WKWebView *)webView
    runJavaScriptAlertPanelWithMessage:(NSString *)message
                      initiatedByFrame:(WKFrameInfo *)frame
                     completionHandler:(void (^)(void))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"ClearGent";
    alert.informativeText = message;
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
    completionHandler();
}

/* ---------------- JS ↔ 原生 ---------------- */

- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *body = [message.body isKindOfClass:[NSDictionary class]] ? message.body : @{};
    NSNumber *ident = body[@"id"];
    NSString *path = body[@"path"] ?: @"";
    NSDictionary *payload = [body[@"body"] isKindOfClass:[NSDictionary class]] ? body[@"body"] : @{};

    if ([path isEqualToString:@"/api/state"]) {
        NSString *want = payload[@"mode"];
        if ([want isKindOfClass:[NSString class]] && ![want isEqualToString:self.mode] &&
            !(self.scanTask && self.scanTask.isRunning)) {
            [self switchMode:want];
        }
        NSMutableDictionary *out = [self.state mutableCopy];
        out[@"whitelist"] = [self whitelist];
        [self reply:ident payload:out];
    } else if ([path isEqualToString:@"/api/mode"]) {
        NSString *want = payload[@"mode"];
        if (self.scanTask && self.scanTask.isRunning) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，暂不能切换"}];
        } else {
            [self switchMode:want];
            NSMutableDictionary *out = [self.state mutableCopy];
            out[@"whitelist"] = [self whitelist];
            [self reply:ident payload:out];
        }
    } else if ([path isEqualToString:@"/api/scan"]) {
        [self startScan:ident mode:payload[@"mode"] ?: self.mode];
    } else if ([path isEqualToString:@"/api/trash"]) {
        [self handleTrash:payload[@"paths"] ident:ident];
    } else if ([path isEqualToString:@"/api/uninstall"]) {
        [self handleUninstall:payload ident:ident];
    } else if ([path isEqualToString:@"/api/appicon"]) {
        [self handleAppIcon:payload[@"path"] ident:ident];
    } else if ([path isEqualToString:@"/api/reveal"]) {
        [self handleReveal:payload[@"path"] ident:ident];
    } else if ([path isEqualToString:@"/api/trashInfo"]) {
        [self handleTrashInfo:ident];
    } else if ([path isEqualToString:@"/api/emptyTrash"]) {
        [self handleEmptyTrash:ident];
    } else if ([path isEqualToString:@"/api/undo"]) {
        [self handleUndo:payload[@"batchId"] ident:ident];
    } else if ([path isEqualToString:@"/api/history"]) {
        [self handleHistory:ident];
    } else if ([path isEqualToString:@"/api/whitelist"]) {
        [self handleWhitelist:payload ident:ident];
    } else if ([path isEqualToString:@"/api/openSettings"]) {
        NSURL *url = [NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"];
        if (url) [[NSWorkspace sharedWorkspace] openURL:url];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/openTrash"]) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:
            [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]]];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/quit"]) {
        [self reply:ident payload:@{@"ok": @YES}];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    } else if ([path isEqualToString:@"/api/clearPending"]) {
        [self.state removeObjectForKey:@"pending"];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/ping"]) {
        [self reply:ident payload:@{@"ok": @YES}];
    } else {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"未知接口"}];
    }
}

- (void)reply:(NSNumber *)ident payload:(id)payload {
    if (!ident) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!data) data = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSString *js = [NSString stringWithFormat:@"window.__nativeResolve(%@, %@)", ident, json];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.web evaluateJavaScript:js completionHandler:nil];
    });
}

/* ---------------- 扫描 ---------------- */

- (void)startScan:(NSNumber *)ident mode:(NSString *)mode {
    if (self.scanTask && self.scanTask.isRunning) {
        [self reply:ident payload:@{@"ok": @YES, @"started": @NO}];
        return;
    }
    if (![mode isEqualToString:@"junk"] && ![mode isEqualToString:@"uninstall"] &&
        ![mode isEqualToString:@"usage"]) {
        mode = @"orphan";
    }

    self.scanMode = mode;
    self.mode = mode;
    self.state = [self stateForMode:mode];

    self.statePath = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"cleargent-%d-%@.state",
                                        getpid(), mode]];
    [[NSFileManager defaultManager] removeItemAtPath:self.statePath error:NULL];

    // 把当前正在运行的应用传给 Python，用于保守勾选（运行中的应用缓存默认不选）
    NSMutableArray *runningIDs = [NSMutableArray array];
    NSMutableArray *runningNames = [NSMutableArray array];
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        if (app.bundleIdentifier.length) [runningIDs addObject:app.bundleIdentifier];
        if (app.localizedName.length) [runningNames addObject:app.localizedName];
    }

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/python3";
    task.arguments = @[self.scanScript, self.statePath, @"--mode", mode];
    task.environment = @{
        @"PATH": @"/usr/bin:/bin:/usr/sbin:/sbin",
        @"HOME": NSHomeDirectory(),
        @"LANG": @"en_US.UTF-8",
        @"PYTHONDONTWRITEBYTECODE": @"1",
        @"AGENTCLEAR_RUNNING_BUNDLE_IDS": [runningIDs componentsJoinedByString:@","],
        @"AGENTCLEAR_RUNNING_NAMES": [runningNames componentsJoinedByString:@","],
    };
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];

    @try {
        [task launch];
    } @catch (NSException *exc) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"无法启动扫描进程"}];
        return;
    }

    self.scanTask = task;
    self.state[@"running"] = @YES;
    self.state[@"status"] = [mode isEqualToString:@"usage"] ? @"正在读取本机使用记录…"
        : ([mode isEqualToString:@"uninstall"] ? @"正在读取已安装应用…" : @"正在扫描…");
    self.state[@"progress"] = @0;
    self.state[@"items"] = @[];
    self.state[@"count"] = @0;
    self.state[@"error"] = [NSNull null];

    [self startPolling];
    [self updateStatusItem];   // 扫描一开始，状态项图标就该出现那道掠过的细线
    [self reply:ident payload:@{@"ok": @YES, @"started": @YES, @"mode": mode}];
}

- (void)startPolling {
    if (self.pollTimer) return;
    __weak typeof(self) weakSelf = self;
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.3
                                                     repeats:YES
                                                       block:^(NSTimer *timer) {
        [weakSelf pollState];
    }];
}

- (void)pollState {
    NSData *data = [NSData dataWithContentsOfFile:self.statePath];
    NSMutableDictionary *target = [self stateForMode:self.scanMode];
    if (data.length) {
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *snap = [obj mutableCopy];
            snap[@"running"] = @(self.scanTask.isRunning);
            snap[@"mode"] = self.scanMode;
            [target removeAllObjects];
            [target addEntriesFromDictionary:snap];
            if ([self.mode isEqualToString:self.scanMode]) self.state = target;
        }
    }
    if (!self.scanTask.isRunning) {
        [self.pollTimer invalidate];
        self.pollTimer = nil;
        target[@"running"] = @NO;
        self.scanTask = nil;
        [self saveScanCache];
        [self updateStatusItem];
        // 扫描完成后自动刷新菜单栏文字（后台常驻进程也会走到这里）
        [self refreshTrashState];
    }
}

// 把结果落盘。下次启动（含后台常驻进程重启）直接读缓存，不再触发系统授权弹窗。
- (void)saveScanCache {
    [self saveScanCacheForMode:self.scanMode ?: self.mode ?: @"orphan"];
}

- (NSMutableDictionary *)defaultStateForMode:(NSString *)mode {
    BOOL junk = [mode isEqualToString:@"junk"];
    BOOL un = [mode isEqualToString:@"uninstall"];
    BOOL usage = [mode isEqualToString:@"usage"];
    NSString *status = un ? @"还没有扫描过应用 · 点「重新扫描」开始"
                          : (junk ? @"还没有扫描过缓存 · 点「重新扫描」开始"
                                  : (usage ? @"还没有扫描过使用记录 · 点「重新扫描」开始"
                                           : @"准备就绪"));
    return [@{
        @"mode": mode,
        @"running": @NO,
        @"status": status,
        @"progress": @0,
        @"installedCount": @0,
        @"count": @0,
        @"items": @[],
        @"error": [NSNull null],
        @"hasCache": @NO,
    } mutableCopy];
}

- (NSMutableDictionary *)stateForMode:(NSString *)mode {
    if ([mode isEqualToString:@"junk"]) return self.junkState;
    if ([mode isEqualToString:@"uninstall"]) return self.uninstallState;
    if ([mode isEqualToString:@"usage"]) return self.usageState;
    return self.orphanState;
}

- (NSString *)cachePathForMode:(NSString *)mode {
    if ([mode isEqualToString:@"junk"]) return JunkCachePath();
    if ([mode isEqualToString:@"uninstall"]) return UninstallCachePath();
    if ([mode isEqualToString:@"usage"]) return UsageCachePath();
    return ScanCachePath();
}

- (NSMutableDictionary *)loadStateAtPath:(NSString *)path mode:(NSString *)mode {
    NSMutableDictionary *st = [self defaultStateForMode:mode];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return st;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]] || ![obj count]) return st;
    [st addEntriesFromDictionary:obj];
    st[@"mode"] = mode;
    st[@"running"] = @NO;
    st[@"hasCache"] = @YES;
    if ([mode isEqualToString:@"junk"]) {
        st[@"status"] = @"显示上次缓存扫描结果 · 点「重新扫描」更新";
    } else if ([mode isEqualToString:@"uninstall"]) {
        st[@"status"] = @"显示上次应用列表 · 点「重新扫描」更新";
    } else if ([mode isEqualToString:@"usage"]) {
        st[@"status"] = @"显示上次使用记录 · 点「重新扫描」更新";
    } else {
        st[@"status"] = @"显示上次扫描结果 · 点「重新扫描」更新";
    }
    return st;
}

- (void)saveScanCacheForMode:(NSString *)mode {
    NSMutableDictionary *st = [self stateForMode:mode];
    if (!st) return;
    NSMutableDictionary *snap = [st mutableCopy];
    snap[@"mode"] = mode;
    snap[@"running"] = @NO;
    snap[@"hasCache"] = @YES;
    [snap removeObjectForKey:@"pending"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:snap options:0 error:NULL];
    if (data) [data writeToFile:[self cachePathForMode:mode] atomically:YES];
}

- (void)switchMode:(NSString *)mode {
    if (![mode isEqualToString:@"junk"] && ![mode isEqualToString:@"orphan"] &&
        ![mode isEqualToString:@"uninstall"] && ![mode isEqualToString:@"usage"]) return;
    if ([mode isEqualToString:self.mode]) return;
    self.mode = mode;
    self.state = [self stateForMode:mode];
}

- (NSArray *)whitelist {
    NSData *data = [NSData dataWithContentsOfFile:WhitelistPath()];
    if (!data.length) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:[NSArray class]] ? obj : @[];
}

- (void)writeWhitelist:(NSArray *)list {
    NSData *data = [NSJSONSerialization dataWithJSONObject:list options:0 error:NULL];
    if (data) [data writeToFile:WhitelistPath() atomically:YES];
}

- (NSArray *)readTrashLog {
    NSData *data = [NSData dataWithContentsOfFile:TrashLogPath()];
    if (!data.length) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:[NSArray class]] ? obj : @[];
}

- (void)writeTrashLog:(NSArray *)log {
    NSData *data = [NSJSONSerialization dataWithJSONObject:log options:0 error:NULL];
    if (data) [data writeToFile:TrashLogPath() atomically:YES];
}

- (NSString *)appendTrashBatch:(NSArray *)items mode:(NSString *)mode {
    if (!items.count) return nil;
    NSMutableArray *log = [[self readTrashLog] mutableCopy];
    NSString *batchId = [NSString stringWithFormat:@"%.0f-%u",
                         [[NSDate date] timeIntervalSince1970] * 1000,
                         arc4random_uniform(1000000)];
    NSDictionary *batch = @{
        @"id": batchId,
        @"at": @([[NSDate date] timeIntervalSince1970]),
        @"mode": mode ?: @"orphan",
        @"items": items,
    };
    [log insertObject:batch atIndex:0];
    if (log.count > 100) {
        [log removeObjectsInRange:NSMakeRange(100, log.count - 100)];
    }
    [self writeTrashLog:log];
    return batchId;
}

- (BOOL)isWhitelistablePath:(NSString *)path {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    if (![self isAllowedPath:path]) return NO;
    NSString *base = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library"]
                      stringByResolvingSymlinksInPath];
    NSString *real = [path stringByResolvingSymlinksInPath];
    return real.length > base.length + 1 && ![real isEqualToString:base];
}

- (void)handleTrashInfo:(NSNumber *)ident {
    [self refreshTrashState];
    [self reply:ident payload:@{
        @"ok": @YES,
        @"count": @(self.lastKnownCount),
        @"size": @(self.lastKnownSize),
        @"exact": @(self.trashCountExact),
        @"needsPermission": @(!self.trashCountExact),
    }];
}

- (void)handleEmptyTrash:(NSNumber *)ident {
    BOOL ok = [self emptyTrashDirectly];
    [self refreshTrashState];
    [self reply:ident payload:@{
        @"ok": @(ok),
        @"needsPermission": @(!self.trashCountExact),
        @"count": @(self.lastKnownCount),
        @"size": @(self.lastKnownSize),
    }];
}

- (void)handleHistory:(NSNumber *)ident {
    NSArray *log = [self readTrashLog];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *batch in log) {
        if (![batch isKindOfClass:[NSDictionary class]]) continue;
        NSArray *items = batch[@"items"];
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *entry in items) {
            NSString *p = entry[@"original"];
            if ([p isKindOfClass:[NSString class]]) [names addObject:p.lastPathComponent];
        }
        [out addObject:@{
            @"id": batch[@"id"] ?: @"",
            @"at": batch[@"at"] ?: @0,
            @"mode": batch[@"mode"] ?: @"orphan",
            @"count": @(items.count),
            @"names": names,
            @"undone": @(batch[@"undoneAt"] != nil),
        }];
        if (out.count >= 20) break;
    }
    [self reply:ident payload:@{@"ok": @YES, @"batches": out}];
}

- (void)handleWhitelist:(NSDictionary *)payload ident:(NSNumber *)ident {
    NSString *action = payload[@"action"];
    NSString *path = payload[@"path"];
    NSMutableArray *list = [[self whitelist] mutableCopy];

    if ([action isEqualToString:@"add"]) {
        if (![self isWhitelistablePath:path]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"路径不在允许范围内"}];
            return;
        }
        NSString *real = [path stringByResolvingSymlinksInPath];
        if (![list containsObject:real]) [list addObject:real];
        [self writeWhitelist:list];

        // 立刻从当前结果里拿掉，避免界面还留着已加白的项
        for (NSMutableDictionary *st in @[self.orphanState, self.junkState]) {
            NSMutableArray *kept = [NSMutableArray array];
            for (NSDictionary *item in st[@"items"]) {
                if (![item[@"path"] isEqualToString:real]) [kept addObject:item];
            }
            st[@"items"] = kept;
            st[@"count"] = @(kept.count);
        }
    } else if ([action isEqualToString:@"remove"]) {
        if ([path isKindOfClass:[NSString class]]) {
            [list removeObject:path];
            [list removeObject:[path stringByResolvingSymlinksInPath]];
        }
        [self writeWhitelist:list];
    }

    [self reply:ident payload:@{@"ok": @YES, @"whitelist": list}];
}

- (void)handleUndo:(NSString *)batchId ident:(NSNumber *)ident {
    if (![batchId isKindOfClass:[NSString class]] || batchId.length == 0) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"缺少批次号"}];
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *log = [[self readTrashLog] mutableCopy];
        NSInteger index = NSNotFound;
        for (NSInteger i = 0; i < (NSInteger)log.count; i++) {
            if ([log[i][@"id"] isEqualToString:batchId]) { index = i; break; }
        }
        if (index == NSNotFound) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self reply:ident payload:@{@"ok": @NO, @"error": @"找不到这条清理记录"}];
            });
            return;
        }

        NSMutableDictionary *batch = [log[index] mutableCopy];
        if (batch[@"undoneAt"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self reply:ident payload:@{@"ok": @NO, @"error": @"这条记录已经撤销过"}];
            });
            return;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *trashBase = [[NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]
                               stringByResolvingSymlinksInPath];
        NSMutableArray *results = [NSMutableArray array];
        NSInteger restored = 0;

        for (NSDictionary *entry in batch[@"items"]) {
            NSString *original = entry[@"original"];
            NSString *trashed = entry[@"trashed"];
            if (![original isKindOfClass:[NSString class]] ||
                ![trashed isKindOfClass:[NSString class]]) {
                [results addObject:@{@"path": original ?: @"", @"ok": @NO,
                                     @"error": @"记录缺少路径"}];
                continue;
            }
            if (![self isAllowedPath:original]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"原路径不在允许范围内"}];
                continue;
            }
            NSString *trashReal = [trashed stringByResolvingSymlinksInPath];
            if (![trashReal hasPrefix:[trashBase stringByAppendingString:@"/"]]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"废纸篓路径校验失败"}];
                continue;
            }
            if (![fm fileExistsAtPath:trashed]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"废纸篓中已不存在（可能已清空）"}];
                continue;
            }
            if ([fm fileExistsAtPath:original]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"原路径已存在，未覆盖"}];
                continue;
            }
            [fm createDirectoryAtPath:[original stringByDeletingLastPathComponent]
          withIntermediateDirectories:YES attributes:nil error:NULL];
            NSError *err = nil;
            if ([fm moveItemAtPath:trashed toPath:original error:&err]) {
                restored++;
                [results addObject:@{@"path": original, @"ok": @YES}];
            } else {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": err.localizedDescription ?: @"恢复失败"}];
            }
        }

        if (restored > 0) {
            batch[@"undoneAt"] = @([[NSDate date] timeIntervalSince1970]);
            batch[@"undoneCount"] = @(restored);
            log[index] = batch;
            [self writeTrashLog:log];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self reply:ident payload:@{
                @"ok": @(restored > 0),
                @"restored": @(restored),
                @"results": results,
                @"error": restored > 0 ? [NSNull null] : @"没有文件被恢复",
            }];
        });
    });
}

/* ---------------- 删除 ---------------- */

- (BOOL)isAllowedPath:(NSString *)path {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    NSString *real = [path stringByResolvingSymlinksInPath];
    NSString *base = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library"]
                      stringByResolvingSymlinksInPath];
    if ([real hasPrefix:[base stringByAppendingString:@"/"]]) return YES;

    // 卸载：只允许应用程序包本体（/Applications 与 ~/Applications）
    if (![real.lowercaseString hasSuffix:@".app"]) return NO;
    NSString *systemApps = [@"/Applications" stringByAppendingString:@"/"];
    NSString *userApps = [[[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]
                           stringByResolvingSymlinksInPath] stringByAppendingString:@"/"];
    if (![real hasPrefix:systemApps] && ![real hasPrefix:userApps]) return NO;

    // 绝不把本应用自己移进废纸篓
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [real stringByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *bid = info[@"CFBundleIdentifier"];
    if ([bid isKindOfClass:[NSString class]] &&
        [bid isEqualToString:[[NSBundle mainBundle] bundleIdentifier]]) {
        return NO;
    }
    return YES;
}

- (void)handleTrash:(NSArray *)paths ident:(NSNumber *)ident {
    if (![paths isKindOfClass:[NSArray class]] || paths.count == 0) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"没有选中项"}];
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *out = [self trashPathsSync:paths
                                            mode:self.scanMode ?: self.mode ?: @"orphan"];
        NSArray *results = out[@"results"];
        NSArray *removed = out[@"removed"];
        NSNumber *batchId = out[@"batchId"];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (removed.count) {
                NSMutableArray *kept = [NSMutableArray array];
                for (NSDictionary *item in self.state[@"items"]) {
                    if (![removed containsObject:item[@"path"]]) [kept addObject:item];
                }
                self.state[@"items"] = kept;
                self.state[@"count"] = @(kept.count);
                // 自己删的东西不该再弹「刚被删除」提示
                [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
                [self saveScanCacheForMode:self.scanMode ?: self.mode ?: @"orphan"];
            }
            [self reply:ident payload:@{@"ok": @YES,
                                        @"results": results,
                                        @"removed": @(removed.count),
                                        @"batchId": batchId}];
            [self updateStatusItem];
        });
    });
}

/* ---------------- 应用图标 ---------------- */

// 按需把 .app 的图标渲染成 64px PNG（data URL）：状态文件里不塞二进制，
// 前端取回后自己缓存，切回列表时不再请求。
- (void)handleAppIcon:(NSString *)path ident:(NSNumber *)ident {
    if (![path isKindOfClass:[NSString class]] || path.length == 0 ||
        ![path.lowercaseString hasSuffix:@".app"]) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }
    NSString *cached = self.iconCache[path];
    if (cached.length) {
        [self reply:ident payload:@{@"ok": @YES, @"dataURL": cached}];
        return;
    }

    NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:path];
    if (!icon) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:64
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *ctx = rep ? [NSGraphicsContext graphicsContextWithBitmapImageRep:rep] : nil;
    if (!ctx) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }

    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];
    [icon drawInRect:NSMakeRect(0, 0, 64, 64)
            fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver
            fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];

    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png.length) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }
    NSString *dataURL = [@"data:image/png;base64,"
        stringByAppendingString:[png base64EncodedStringWithOptions:0]];
    self.iconCache[path] = dataURL;
    [self reply:ident payload:@{@"ok": @YES, @"dataURL": dataURL}];
}

/* ---------------- 卸载 ---------------- */

// 正常退出；超时后再强制结束，避免删掉仍在运行的 .app 后留下孤儿进程
- (void)quitApplicationWithBundleId:(NSString *)bundleId {
    if (![bundleId isKindOfClass:[NSString class]] || bundleId.length == 0) return;
    NSArray *running = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleId];
    if (!running.count) return;
    for (NSRunningApplication *app in running) {
        if (!app.terminated) [app terminate];
    }
    if ([self waitUntilAppExits:bundleId timeout:4.0]) return;
    for (NSRunningApplication *app in
         [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleId]) {
        [app forceTerminate];
    }
    [self waitUntilAppExits:bundleId timeout:3.0];
}

- (BOOL)waitUntilAppExits:(NSString *)bundleId timeout:(NSTimeInterval)seconds {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        BOOL alive = NO;
        for (NSRunningApplication *app in
             [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleId]) {
            if (!app.terminated) { alive = YES; break; }
        }
        if (!alive) return YES;
        usleep(120 * 1000);
    }
    return NO;
}

- (void)handleUninstall:(NSDictionary *)payload ident:(NSNumber *)ident {
    NSString *appPath = payload[@"appPath"];
    NSString *bundleId = payload[@"bundleId"];
    NSArray *rawExtras = payload[@"paths"];

    if (![appPath isKindOfClass:[NSString class]] || appPath.length == 0) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"缺少应用路径"}];
        return;
    }
    if (![appPath.lowercaseString hasSuffix:@".app"]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"只能卸载 .app 应用包"}];
        return;
    }
    if (![self isAllowedPath:appPath]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"这个位置的应用不允许卸载"}];
        return;
    }
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [appPath stringByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *realBid = info[@"CFBundleIdentifier"];
    if (![realBid isKindOfClass:[NSString class]]) realBid = @"";
    if ([realBid.lowercaseString hasPrefix:@"com.apple."]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"系统应用不允许卸载"}];
        return;
    }
    if ([bundleId isKindOfClass:[NSString class]] && bundleId.length &&
        ![realBid isEqualToString:bundleId]) {
        [self reply:ident payload:@{@"ok": @NO,
                                    @"error": @"应用信息已变化，请重新扫描后再试"}];
        return;
    }

    NSMutableArray *paths = [NSMutableArray arrayWithObject:appPath];
    if ([rawExtras isKindOfClass:[NSArray class]]) {
        for (id p in rawExtras) {
            if (![p isKindOfClass:[NSString class]] || ![(NSString *)p length]) continue;
            if ([p isEqualToString:appPath]) continue;
            [paths addObject:p];
        }
    }

    NSString *quitBid = realBid;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self quitApplicationWithBundleId:quitBid];
        NSDictionary *out = [self trashPathsSync:paths mode:@"uninstall"];
        NSArray *removed = out[@"removed"];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([removed containsObject:appPath]) {
                NSMutableArray *kept = [NSMutableArray array];
                for (NSDictionary *item in self.uninstallState[@"items"]) {
                    if (![removed containsObject:item[@"path"]]) [kept addObject:item];
                }
                self.uninstallState[@"items"] = kept;
                self.uninstallState[@"count"] = @(kept.count);
                [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
                [self saveScanCacheForMode:@"uninstall"];
            }
            [self reply:ident payload:@{
                @"ok": @YES,
                @"results": out[@"results"],
                @"removed": @(removed.count),
                @"batchId": out[@"batchId"],
                @"appRemoved": @([removed containsObject:appPath]),
            }];
            [self updateStatusItem];
            [self refreshTrashState];
        });
    });
}

- (void)handleReveal:(NSString *)path ident:(NSNumber *)ident {
    if (![path isKindOfClass:[NSString class]] || path.length == 0 ||
        ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"路径不存在"}];
        return;
    }
    // 原生 Finder 定位，不经过 open 命令，无需额外授权
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
    [self reply:ident payload:@{@"ok": @YES}];
}

@end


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

static int ACRunSelfTest(NSString *sheetPath) {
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

        printf("== %s：%d 项失败 ==\n", failures == 0 ? "通过" : "失败", failures);
        return failures == 0 ? 0 : 1;
    }
}

int main(int argc, const char *argv[]) {
    if (argc > 1 && [[NSString stringWithUTF8String:argv[1]] isEqualToString:@"--selftest"]) {
        NSString *sheet = (argc > 2) ? [NSString stringWithUTF8String:argv[2]] : nil;
        return ACRunSelfTest(sheet);
    }
    @autoreleasepool {
        // --trash-changed：兼容旧的 WatchPaths 兜底，只处理事件并退出
        // --background：后台常驻，不显示主窗口，只保留菜单栏入口
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--trash-changed") == 0) {
                HandleTrashChanged();
                return 0;
            }
            if (strcmp(argv[i], "--background") == 0) gBackgroundMode = YES;
        }

        NSApplication *app = [NSApplication sharedApplication];
        // 只做菜单栏应用：不占 Dock，主窗口按需从菜单栏打开
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        AppController *controller = [[AppController alloc] init];
        app.delegate = controller;
        [app run];
    }
    return 0;
}
