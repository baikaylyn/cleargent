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
    const CGFloat H = topPad + headerH + sepH + rowH * 4 + sepH + sparkH + sepH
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
    [self silentlyCheckForUpdatesIfStale];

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
    // 并用灰色表示这些是需手动确认的谨慎项/小项，当前不能一键清理。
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
    // 可清理用 labelColor；仅谨慎项时用浅灰，避免在深色菜单栏上看不清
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

@end
