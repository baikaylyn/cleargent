// ClearGent 原生外壳
//
// 单进程：NSWindow + WKWebView，界面资源通过自定义 cleargent:// 协议从包内读取，
// 不再启动 HTTP 服务，也不再需要 bash 启动器。
// 扫描交给一次性的 python 子进程，进度写入状态文件，由本进程轮询。

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <CoreServices/CoreServices.h>
#import <QuartzCore/QuartzCore.h>

#import "ACFeedbackButton.h"
#import "ACStatusGlyph.h"
#import "ACMenuHeaderView.h"
#import "ACSparklineView.h"
#import "ACMenuViews.h"
#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"
// 由 LaunchAgent 以 --background 启动：不显示主窗口、不占 Dock，只保留菜单栏入口

// 数据目录、各缓存/记录文件路径、MIME 判定、待撤销记录路径都在 ACSupport.h/.m
// （原来写在这里的一串 static，分文件实现后挪成了模块）

/* ---------------- 废纸篓监控 ---------------- */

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

/* ---------------- 菜单栏动态图标 ---------------- */

// 注意：不要继承 NSImage 只覆盖 -drawInRect:。NSStatusBarButton 画 image 时走的是
// NSImageRep 路径，没有 rep 的自定义 NSImage 根本不会调用 -drawInRect:（表现为图标整个消失）。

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

// 菜单栏文字要短：774 MB / 2.1 GB，避免在状态栏里被挤掉

// 通知链路的诊断日志：默认关闭。
// 在 ~/Library/Application Support/ClearGent/DEBUG 放一个文件即可打开（open 不传环境变量，只能用文件开关）

- (void)notifyTrashed:(NSDictionary *)payload {
    self.lastNotifiedPath = payload[@"path"];
    self.lastNotifiedAt = [[NSDate date] timeIntervalSince1970];
    [self refreshTrashState];
}

/* ---------------- 菜单栏：缓存总量 + 一键清理 ---------------- */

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
