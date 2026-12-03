//
//  AppController+Entry.m
//  ClearGent
//
//  进程入口的四个方法：启动前置、苹果事件里的 URL 打开、待撤销记录、
//  以及「刚送进废纸篓」的内存态同步与通知。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"

@implementation AppController (Entry)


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
    // cleargent://orphans 不带 path，必须在 path 判空之前处理
    if ([comps.host isEqualToString:@"orphans"]) {
        NSMutableDictionary *q = [NSMutableDictionary dictionary];
        for (NSURLQueryItem *item in comps.queryItems) {
            if (item.value) q[item.name ?: @""] = item.value;
        }
        [self focusOrphansForBundleId:q[@"bundleId"] ?: @"" name:q[@"name"] ?: @""];
        [self showMainWindow];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self.web evaluateJavaScript:@"window.__pull && window.__pull()" completionHandler:nil];
        });
        [NSApp activateIgnoringOtherApps:YES];
        return;
    }

    if (!target.length) return;

    // cleargent://uninstall?path=… 直接进卸载模式并预选中该应用
    //（Finder 服务、快捷指令、脚本都走这条，服务回调本身只负责拿路径）
    if ([comps.host isEqualToString:@"uninstall"]) {
        [self focusUninstallForAppAtPath:target];
        [NSApp activateIgnoringOtherApps:YES];
        return;
    }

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

    NSDictionary *info = ACReadAppInfo(path);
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
    self.pendingInfo = [payload mutableCopy];
    if (self.state) self.state[@"pending"] = payload;

    [self notifyTrashed:payload];

    // 自动收尾：后台静默扫一遍，把「它的残留有几项、多大」先算好
    [self prepareLeftoversForPending:payload];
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
