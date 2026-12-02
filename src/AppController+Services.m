//
//  AppController+Services.m
//  ClearGent
//
//  Finder 右键「用 ClearGent 卸载」。
//
//  走 NSServices（Info.plist 里 NSServices 声明，NSMessage 与下面的选择器同名）：
//  Finder 把选中的 .app 作为文件 URL 放进剪贴板传进来，这里解析出路径，
//  切到「卸载」模式并把该应用预选中。不做额外权限申请 —— 服务本身就是
//  Finder 用户在上下文里的主动操作。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"

@implementation AppController (Services)

/// Finder 服务入口。签名由 AppKit 规定，不能改。
- (void)uninstallApplicationFromFinder:(NSPasteboard *)pboard
                              userData:(NSString *)userData
                                 error:(NSString **)error {
    NSArray *classes = @[[NSURL class]];
    NSDictionary *options = @{NSPasteboardURLReadingFileURLsOnlyKey: @YES};
    NSArray *urls = [pboard readObjectsForClasses:classes options:options];

    NSString *target = nil;
    for (id obj in urls) {
        if (![obj isKindOfClass:[NSURL class]]) continue;
        NSString *path = [(NSURL *)obj path];
        if (![path.lowercaseString hasSuffix:@".app"]) continue;
        target = path;
        break;
    }

    if (!target.length) {
        if (error) *error = @"请选择一个 .app 应用包";
        return;
    }

    // 不能卸载自己
    NSString *selfPath = [[NSBundle mainBundle] bundlePath];
    if ([target isEqualToString:selfPath] ||
        [target.lastPathComponent.lowercaseString containsString:@"cleargent"]) {
        if (error) *error = @"ClearGent 不能卸载自己";
        return;
    }

    // 服务回调在 AppKit 的事件线程上，界面动作统一回主线程
    dispatch_async(dispatch_get_main_queue(), ^{
        [self focusUninstallForAppAtPath:target];
    });
}

/// 切到卸载模式、打开主窗口，并把这个应用标记为「待选中」。
- (void)focusUninstallForAppAtPath:(NSString *)path {
    NSDictionary *info = ACReadAppInfo(path);
    NSString *bundleId = info[@"CFBundleIdentifier"];
    if (![bundleId isKindOfClass:[NSString class]]) bundleId = @"";

    self.focusApp = @{
        @"path": path,
        @"bundleId": bundleId,
        @"token": @([[NSDate date] timeIntervalSince1970]),
    };

    BOOL scanning = (self.scanTask && self.scanTask.isRunning);
    if (!scanning) [self switchMode:@"uninstall"];

    // 已有缓存列表时先照顾好眼前：把焦点塞进当前状态，界面能立刻定位
    if ([self.mode isEqualToString:@"uninstall"]) {
        self.uninstallState[@"focus"] = self.focusApp;
        self.state = self.uninstallState;
    }

    [self showMainWindow];

    // 窗口可能早就开着、前端不会自己再拉状态：明确叫它拉一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self.web evaluateJavaScript:@"window.__pull && window.__pull()" completionHandler:nil];
    });

    // 没有缓存（或缓存里没有这个应用）就顺手重扫一次，扫完界面会自动选中
    BOOL inCache = NO;
    for (NSDictionary *item in self.uninstallState[@"items"]) {
        if ([item[@"path"] isEqualToString:path]) { inCache = YES; break; }
    }
    if (!scanning && !inCache) {
        [self startScan:nil mode:@"uninstall"];
        // startScan 会重建状态，焦点在下一轮轮询里由 pollState 重新贴回去
        self.uninstallState[@"focus"] = self.focusApp;
        self.state[@"focus"] = self.focusApp;
    }
}

@end
