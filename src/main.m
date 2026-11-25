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
#import "ACSelfTest.h"
#import "ACTrashChanged.h"
// 由 LaunchAgent 以 --background 启动：不显示主窗口、不占 Dock，只保留菜单栏入口

// 数据目录、各缓存/记录文件路径、MIME 判定、待撤销记录路径都在 ACSupport.h/.m
// （原来写在这里的一串 static，分文件实现后挪成了模块）

/* ---------------- 废纸篓监控 ---------------- */

// --trash-changed 模式：用 FSEvents 回放刚发生的事件拿到精确路径
// （~/.Trash 不允许枚举，只能靠事件流拿路径，再直接读该路径）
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

@end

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
