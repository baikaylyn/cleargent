//
//  AppController+Lifecycle.m
//  ClearGent
//
//  启动收尾：装配窗口与 WebView、注册协议与消息、恢复上次界面、拉起后台常驻件。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACMenuViews.h"
#import "ACStatusGlyph.h"
#import "ACMenuHeaderView.h"
#import "ACSparklineView.h"
#import "ACFormat.h"
#import "ACFeedbackButton.h"

@implementation AppController (Lifecycle)

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    // Finder 右键服务的接客端口：NSServices 里写的是 NSPortName=ClearGent，
    // 应用必须自己把 provider 注册到这个名字上，pbs 才连得上。
    NSRegisterServicesProvider(self, @"ClearGent");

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
    self.startupState = [self loadStateAtPath:StartupCachePath() mode:@"startup"];
    self.largeState = [self loadStateAtPath:LargeCachePath() mode:@"large"];
    self.iconCache = [NSMutableDictionary dictionary];
    // 启动落在主页：六页的概况一眼看完，想深挖再点进去
    [self refreshHomeState];
    self.mode = @"home";
    self.state = self.homeState;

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
    [self scheduleAutomaticUpdateCheck];
    [self startTrashSweep];
    [self refreshTrashState];

    // 上一轮在「还差一步权限」里点了重启并重试：这次带着新权限接着清空
    if ([[NSFileManager defaultManager] fileExistsAtPath:RetryEmptyPath()]) {
        [[NSFileManager defaultManager] removeItemAtPath:RetryEmptyPath() error:NULL];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self showMainWindow]; });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self emptyTrash:nil]; });
    }

    // 后台常驻模式不扫描；正常启动时（用户主动打开）才补首次扫描
    if (!gBackgroundMode) [self maybeInitialScan];

    // 菜单栏需要缓存总量：后台实例启动时若缓存过期或规则版本变旧就静默重扫一次。
    // 期望的规则版本由 Info.plist 的 ACJunkRulesVersion 提供（build.sh 从
    // app/junk.py 的 RULES_VERSION 盖章；verify.sh 校验两处一致），不再在代码里写死。
    if (gBackgroundMode) {
        // JSON 里的 null 是 NSNull，直接 doubleValue/integerValue 会抛异常
        id tsVal = self.junkState[@"finishedAt"];
        id rulesVal = self.junkState[@"rulesVersion"];
        NSTimeInterval ts = [tsVal isKindOfClass:[NSNumber class]] ? [tsVal doubleValue] : 0;
        NSInteger rules = [rulesVal isKindOfClass:[NSNumber class]] ? [rulesVal integerValue] : 0;
        NSInteger expectedRules = [[NSBundle mainBundle].infoDictionary[@"ACJunkRulesVersion"] integerValue];
        if ([[NSDate date] timeIntervalSince1970] - ts > 6 * 3600 || rules != expectedRules) {
            [self startScan:nil mode:@"junk"];
            // startScan 会切界面模式，后台实例没有窗口，切回去避免下次开窗默认停在缓存页
            self.mode = @"orphan";
            self.state = self.orphanState;
        }
    }
}

/* ---------------- 运行期实时监听 ~/.Trash ---------------- */

@end
