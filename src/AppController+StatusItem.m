//
//  AppController+StatusItem.m
//  ClearGent
//
//  状态项与自绘菜单面板：建立状态项、开合面板、事件监视、动效时钟、菜单栏文字刷新。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"
#import "ACMenuViews.h"
#import "ACStatusGlyph.h"
#import "ACMenuHeaderView.h"
#import "ACSparklineView.h"

// 菜单栏文字 / 图标的自定义颜色（NSUserDefaults）。空字符串或没有这个键 = 跟随菜单栏。
static NSString *const kACMenuBarTextColorKey = @"ACMenuBarTextColor";
static NSString *const kACMenuBarIconColorKey = @"ACMenuBarIconColor";

static NSFont *ACMenuBarTitleFont(void) {
    return [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium];
}

// 状态项按钮的 effectiveAppearance 变化时（菜单栏深浅 / 透明样式切换）通知控制器。
// NSApp 的 effectiveAppearance 不一定跟得上「菜单栏样式独立变化」的情况（macOS 26
// 的透明菜单栏 / 图标样式可独立设置）；viewDidChangeEffectiveAppearance 是
// AppKit 给视图的正式回调，挂在按钮的子视图上就能收到。
@interface ACStatusAppearanceWatchView : NSView
@property (nonatomic, copy) void (^onChange)(void);
@end
@implementation ACStatusAppearanceWatchView
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    if (self.onChange) self.onChange();
}
@end

@implementation AppController (StatusItem)

- (void)setupStatusItem {
    self.statusItem = [[NSStatusBar systemStatusBar]
        statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = self.statusItem.button;
    ACStatusGlyph *glyph = [[ACStatusGlyph alloc] init];
    self.statusGlyph = glyph;
    button.image = [glyph renderedImage];
    button.imagePosition = NSImageLeft;
    button.imageScaling = NSImageScaleNone;
    button.font = ACMenuBarTitleFont();
    // 不再挂 NSMenu：面板由我们自己弹，左右键都走同一个 action（点一下开、再点一下关）
    button.target = self;
    button.action = @selector(toggleMenuPanel:);
    [button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

    [self setupMenuPanel];

    // 深浅外观切换时自绘图标要重新取色。观察 NSApplication 的 effectiveAppearance
    // 作为兜底；另外挂一个子视图听状态项按钮自己的外观变化——菜单栏样式独立于
    // 系统深浅色时（macOS 26 透明菜单栏 / 图标样式），只有按钮这一层会变。
    [NSApp addObserver:self
            forKeyPath:@"effectiveAppearance"
               options:NSKeyValueObservingOptionNew
               context:NULL];
    __weak typeof(self) weakWatchSelf = self;
    ACStatusAppearanceWatchView *watch =
        [[ACStatusAppearanceWatchView alloc] initWithFrame:NSZeroRect];
    watch.onChange = ^{ [weakWatchSelf effectiveAppearanceChanged:nil]; };
    [button addSubview:watch];

    [self updateStatusItem];
}

/// 按状态项按钮当前的外观重新渲染图标。
/// 不能只 setNeedsDisplay：图标是渲染好的位图，外观变了必须重建才能换色。
- (void)refreshStatusGlyphImage {
    NSStatusBarButton *button = self.statusItem.button;
    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    if (!button || !glyph) return;
    glyph.monoColorOverride = [self menuBarIconColorPref];
    glyph.appearance = button.effectiveAppearance;
    button.image = [glyph renderedImage];
    [button setNeedsDisplay:YES];
}

/// 菜单栏文字自定义颜色；nil = 跟随菜单栏（交给系统按菜单栏样式着色）。
- (NSColor *)menuBarTextColorPref {
    NSString *hex = [[NSUserDefaults standardUserDefaults] stringForKey:kACMenuBarTextColorKey];
    return hex.length ? ACColorFromHexString(hex) : nil;
}

/// 菜单栏图标主色自定义；nil = 跟随菜单栏（labelColor / template）。
- (NSColor *)menuBarIconColorPref {
    NSString *hex = [[NSUserDefaults standardUserDefaults] stringForKey:kACMenuBarIconColorKey];
    return hex.length ? ACColorFromHexString(hex) : nil;
}

/// 当前生效的菜单栏自定义色（"#RRGGBB"）；空串 = 跟随菜单栏。
- (NSString *)menuBarColorHexForKind:(NSString *)kind {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *key = [kind isEqualToString:@"text"] ? kACMenuBarTextColorKey : kACMenuBarIconColorKey;
    NSString *hex = [defs stringForKey:key] ?: @"";
    return hex.length ? hex.uppercaseString : @"";
}

/// 设置菜单栏自定义色；hex 传 @"" / nil 恢复「跟随菜单栏」。
- (void)setMenuBarColorHex:(NSString *)hex forKind:(NSString *)kind {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *key = [kind isEqualToString:@"text"] ? kACMenuBarTextColorKey : kACMenuBarIconColorKey;
    NSString *norm = @"";
    if (hex.length) {
        NSColor *c = ACColorFromHexString(hex);
        norm = c ? ACColorHexString(c) : @"";
    }
    NSString *oldString = [defs stringForKey:key] ?: @"";
    if ([oldString isEqualToString:norm]) return;
    if (norm.length) [defs setObject:norm forKey:key];
    else [defs removeObjectForKey:key];
    [self updateStatusItem];
}

/// 面板里的颜色行选了某个值："" = 跟随，hex = 预设色，custom = 打开系统取色面板。
- (void)pickMenuBarColorChoice:(NSString *)choice kind:(NSString *)kind {
    if ([choice isEqualToString:@"custom"]) {
        self.menuBarColorPickKind = kind;
        NSColorPanel *panel = [NSColorPanel sharedColorPanel];
        panel.showsAlpha = NO;
        panel.continuous = YES;
        [panel setTarget:self];
        [panel setAction:@selector(menuBarColorPanelChanged:)];
        NSString *cur = [self menuBarColorHexForKind:kind];
        NSColor *c = cur.length ? ACColorFromHexString(cur) : nil;
        if (!c) c = [NSColor colorWithWhite:0.9 alpha:1.0];
        [panel setColor:c];
        [NSApp activateIgnoringOtherApps:YES];
        [panel orderFrontRegardless];
        return;
    }
    [self setMenuBarColorHex:choice forKind:kind];
    [self refreshMenuBarColorRows];
}

- (void)menuBarColorPanelChanged:(NSColorPanel *)panel {
    if (!self.menuBarColorPickKind.length) return;
    [self setMenuBarColorHex:ACColorHexString(panel.color)
                     forKind:self.menuBarColorPickKind];
    [self refreshMenuBarColorRows];
}

/// 把存储里的颜色同步到面板那两行（打开面板时 / 取色后调用）。
- (void)refreshMenuBarColorRows {
    ACMenuColorRowView *tr = (ACMenuColorRowView *)self.menuBarTextColorRow;
    ACMenuColorRowView *ir = (ACMenuColorRowView *)self.menuBarIconColorRow;
    if (tr) {
        tr.selectedHex = [self menuBarColorHexForKind:@"text"];
        [tr setNeedsDisplay:YES];
    }
    if (ir) {
        ir.selectedHex = [self menuBarColorHexForKind:@"icon"];
        [ir setNeedsDisplay:YES];
    }
}

// 面板结构：状态行 / 三个动作 / 趋势卡 / 两个动作。高度是算出来的，不写死。
- (void)setupMenuPanel {
    if (self.menuPanel) return;

    const CGFloat W = 288, pad = 12, inner = W - pad * 2;
    const CGFloat headerH = 26, rowH = 32, sepH = 17, sparkH = 66, topPad = 12, botPad = 10;
    const CGFloat colorRowH = 28;
    const CGFloat H = topPad + headerH + sepH + rowH * 4 + sepH + colorRowH * 2 + sepH
                    + sparkH + sepH + rowH * 2 + botPad;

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

    ACMenuRowView *update = [[ACMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
    update.title = @"检查更新…";
    update.symbol = @"arrow.down.circle";
    update.enabled = YES;
    update.onActivate = ^{
        [weakSelf closeMenuPanel];
        [weakSelf checkForUpdates:nil];
    };
    [root addSubview:update];
    self.updateRow = update;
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

    // 菜单栏颜色：文字 / 图标两行（跟随菜单栏 + 预设色点 + 自定义取色）
    ACMenuColorRowView *textColorRow = [[ACMenuColorRowView alloc]
        initWithFrame:NSMakeRect(pad, y, inner, colorRowH)];
    textColorRow.title = @"文字";
    textColorRow.onPick = ^(NSString *choice) {
        [weakSelf pickMenuBarColorChoice:choice kind:@"text"];
    };
    [root addSubview:textColorRow];
    self.menuBarTextColorRow = textColorRow;
    y += colorRowH;

    ACMenuColorRowView *iconColorRow = [[ACMenuColorRowView alloc]
        initWithFrame:NSMakeRect(pad, y, inner, colorRowH)];
    iconColorRow.title = @"图标";
    iconColorRow.onPick = ^(NSString *choice) {
        [weakSelf pickMenuBarColorChoice:choice kind:@"icon"];
    };
    [root addSubview:iconColorRow];
    self.menuBarIconColorRow = iconColorRow;
    y += colorRowH;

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
        // 已知废纸篓为空时直接忽略，避免弹出「清空」确认却无物可清
        if (weakSelf.trashCountExact && weakSelf.lastKnownCount <= 0 && weakSelf.lastKnownSize == 0) return;
        // 与废纸篓悬浮窗一致：先弹二次确认，避免误点菜单行直接清空
        [weakSelf requestEmptyTrashWithConfirm:nil];
    };
    [root addSubview:trash];
    self.trashClearRow = trash;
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
    [self refreshUpdateRow];
    [self refreshMenuBarColorRows];
    [self silentlyCheckForUpdatesIfStale];

    // 面板要成为 key window 才能吃到 Esc 和「点外部」的对焦事件，
    // 这需要 App 是活动状态；本 App 是 LSUIElement，激活不会抢走菜单栏。
    [NSApp activateIgnoringOtherApps:YES];
    [self.menuPanel makeKeyAndOrderFront:nil];

    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    glyph.menuOpen = YES;
    [self refreshStatusGlyphImage];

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
    [self refreshStatusGlyphImage];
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
    // 不能只 setNeedsDisplay：图标是位图、文字是已经建好的 attributedTitle，
    // 外观变了要重渲染图标并按新外观重建文字，否则旧颜色会一直留着。
    [self updateStatusItem];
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
    [self refreshStatusGlyphImage];

    ACMenuHeaderView *header = (ACMenuHeaderView *)self.headerView;
    header.clock = self.animClock;
    [header setNeedsDisplay:YES];

    ACSparklineView *spark = (ACSparklineView *)self.trendView;
    spark.clock = self.animClock;
    [spark setNeedsDisplay:YES];
}

// 有没有东西值得动起来。
// 只留「正在扫描」「菜单开着」两种：原先「有可清理项」也常驻 30fps 呼吸动画，
// 实测空闲时每帧重建 NSImage 并重设状态栏按钮，CPU 长期在 15% 上下。
// 液位与配色本身就能读出「有东西可清」，呼吸辉光只在菜单打开/扫描时才动。
- (BOOL)shouldAnimate {
    ACStatusGlyph *glyph = (ACStatusGlyph *)self.statusGlyph;
    if (!glyph) return NO;
    if (glyph.scanning || glyph.menuOpen) return YES;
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
    NSInteger listedCount = 0;
    for (NSDictionary *it in self.junkState[@"items"]) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        listedCount++;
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
        // 没有默认勾选的安全项：大头通常是「谨慎项」（日志/依赖缓存/PWA 离线数据）、
        // 小到没达勾选门槛的项，或少数运行中 App 的缓存。旧文案一律谎称
        // 「被运行中的应用占用」，实测 running 全为 false 时也这么显示，误导用户。
        // 面板宽度固定，文案要能一行放下；超长由 ACMenuHeaderView 用省略号收尾。
        [self setCleanHeaderText:[NSString stringWithFormat:
            @"%ld 项需手动确认 · %@", (long)listedCount, HumanSize(totalBytes)]];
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
        [self refreshStatusGlyphImage];

        ACMenuHeaderView *header = (ACMenuHeaderView *)self.headerView;
        header.cleanable = safeCount > 0;
        header.scanning = glyph.scanning;
        [header setNeedsDisplay:YES];
    }
    if ([self shouldAnimate]) [self startAnimTimer]; else [self stopAnimTimer];

    // 趋势与缓存总量无关：即使没有可清理项也要刷新
    [self updateTrendItem];

    // 菜单栏始终显示一个体积：优先「可清理」；没有可清理项时退回缓存总量，
    // 并用灰色表示这些是需手动确认的谨慎项/小项，当前不能一键清理。
    unsigned long long shown = safeCount ? safeBytes : totalBytes;
    if (!shown) {
        // 扫描/刷新期间 junkState 会短暂归零，此时把菜单栏文字抹掉，
        // 用户看到的就是「点一下，旁边的 xx M 凭空消失」。扫描中顶住上一份文字，
        // 只有扫描结束且确实一干二净时才留空。
        if (self.scanTask.isRunning && self.lastShownText.length) {
            [self applyStatusTitle:self.lastShownText gray:self.lastShownGray];
        } else {
            self.lastShownText = nil;
            self.lastShownGray = NO;
            [self applyStatusTitle:@"" gray:NO];
        }
        return;
    }
    // 可清理：文字不指定颜色，交给 AppKit 按菜单栏当前样式画（和系统图标同源，
    // 深/浅、透明菜单栏都一致）；只有「仅谨慎项」的次要状态用固定中灰，
    // 0.46 在白底 / 黑底上的对比都够（约 4.5:1），不依赖外观解析。
    NSString *text = [NSString stringWithFormat:@" %@", MenuBarSizeText(shown)];
    self.lastShownText = text;
    self.lastShownGray = (safeCount == 0);
    [self applyStatusTitle:text gray:(safeCount == 0)];
}

/// 菜单栏文字：普通状态用 plain `button.title`，由 AppKit 用菜单栏自己的样式着色
/// （和系统图标一致，深/浅、macOS 26 透明菜单栏都成立）；「仅谨慎项」用固定中灰
/// 的 attributedTitle，不依赖 NSApp 的外观解析。用户在「外观 › 菜单栏颜色」里设了
/// 自定义文字色时，用该颜色绘制（不论可清理 / 仅谨慎项）。
- (void)applyStatusTitle:(NSString *)text gray:(BOOL)gray {
    NSStatusBarButton *button = self.statusItem.button;
    if (!button) return;
    if (text.length == 0) {
        button.title = @"";
        return;
    }
    NSColor *custom = [self menuBarTextColorPref];
    if (custom) {
        button.attributedTitle = [[NSAttributedString alloc]
            initWithString:text
                attributes:@{
                    NSFontAttributeName: ACMenuBarTitleFont(),
                    NSForegroundColorAttributeName: custom,
                }];
        return;
    }
    if (!gray) {
        button.title = text;
        return;
    }
    button.attributedTitle = [[NSAttributedString alloc]
        initWithString:text
            attributes:@{
                NSFontAttributeName: ACMenuBarTitleFont(),
                NSForegroundColorAttributeName: [NSColor colorWithWhite:0.46 alpha:1.0],
            }];
}

/* ---------------- 废纸篓体积趋势 ---------------- */

@end
