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
