//
//  AppController+Runtime.m
//  ClearGent
//
//  菜单构建与进程生命周期：菜单项装配、首次扫描、窗口显示、重开与退出收尾。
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

@implementation AppController (Runtime)

- (void)buildMenu {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] init];
    appItem.submenu = appMenu;
    [appMenu addItemWithTitle:@"关于 ClearGent" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    NSMenuItem *updateItem = [appMenu addItemWithTitle:@"检查更新…" action:@selector(checkForUpdates:) keyEquivalent:@""];
    updateItem.target = self;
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

@end
