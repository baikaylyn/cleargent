//
//  AppController+Scan.m
//  ClearGent
//
//  扫描编排：拉起 python 子进程、轮询进度文件、四种模式的状态与缓存读写。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"

@implementation AppController (Scan)

- (void)startScan:(NSNumber *)ident mode:(NSString *)mode {
    [self startScan:ident mode:mode quick:NO];
}

- (void)startScan:(NSNumber *)ident mode:(NSString *)mode quick:(BOOL)quick {
    if (self.scanTask && self.scanTask.isRunning) {
        [self reply:ident payload:@{@"ok": @YES, @"started": @NO}];
        return;
    }
    if (![mode isEqualToString:@"junk"] && ![mode isEqualToString:@"uninstall"] &&
        ![mode isEqualToString:@"usage"] && ![mode isEqualToString:@"large"]) {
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
    NSMutableDictionary *env = [@{
        @"PATH": @"/usr/bin:/bin:/usr/sbin:/sbin",
        @"HOME": NSHomeDirectory(),
        @"LANG": @"en_US.UTF-8",
        @"PYTHONDONTWRITEBYTECODE": @"1",
        @"AGENTCLEAR_RUNNING_BUNDLE_IDS": [runningIDs componentsJoinedByString:@","],
        @"AGENTCLEAR_RUNNING_NAMES": [runningNames componentsJoinedByString:@","],
    } mutableCopy];
    // 大文件「只看常用目录」：只遍历下载/影片/文稿/桌面/图片，快十几倍
    if (quick && [mode isEqualToString:@"large"]) env[@"AGENTCLEAR_LARGE_QUICK"] = @"1";
    task.environment = env;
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
        : ([mode isEqualToString:@"uninstall"] ? @"正在读取已安装应用…"
        : ([mode isEqualToString:@"large"]
           ? (quick ? @"正在统计常用目录体积…" : @"正在统计主目录体积…")
           : @"正在扫描…"));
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
            // 服务带进来的「待选中应用」不在扫描结果里，每轮补一次
            if (self.focusApp) target[@"focus"] = self.focusApp;
            // 「清理某个 App 的残留」也靠每轮补：扫描会重建整个状态字典
            if (self.orphanQuery && [self.scanMode isEqualToString:@"orphan"]) {
                NSDictionary *of = [self orphanFocusForItems:target[@"items"]
                                                       query:self.orphanQuery];
                target[@"focus"] = of;
                NSUInteger hit = [(NSArray *)of[@"paths"] count];
                NSUInteger sel = [(NSArray *)of[@"select"] count];
                NSString *who = self.orphanQuery[@"name"] ?: self.orphanQuery[@"bundleId"] ?: @"";
                target[@"status"] = hit
                    ? [NSString stringWithFormat:@"找到 %lu 项与「%@」相关的残留，已勾选 %lu 项可安全清理",
                       (unsigned long)hit, who, (unsigned long)sel]
                    : [NSString stringWithFormat:@"没有找到「%@」的残留", who];
            }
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
    BOOL largeMode = [mode isEqualToString:@"large"];
    NSString *status = un ? @"还没有扫描过应用 · 点「重新扫描」开始"
                          : (junk ? @"还没有扫描过缓存 · 点「重新扫描」开始"
                                  : (usage ? @"还没有扫描过使用记录 · 点「重新扫描」开始"
                                           : (largeMode ? @"还没有扫描过大文件 · 点「重新扫描」开始"
                                                        : @"准备就绪")));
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
    if ([mode isEqualToString:@"large"]) return self.largeState;
    return self.orphanState;
}

- (NSString *)cachePathForMode:(NSString *)mode {
    if ([mode isEqualToString:@"junk"]) return JunkCachePath();
    if ([mode isEqualToString:@"uninstall"]) return UninstallCachePath();
    if ([mode isEqualToString:@"usage"]) return UsageCachePath();
    if ([mode isEqualToString:@"large"]) return LargeCachePath();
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
    } else if ([mode isEqualToString:@"large"]) {
        st[@"status"] = @"显示上次大文件结果 · 点「重新扫描」更新";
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
        ![mode isEqualToString:@"uninstall"] && ![mode isEqualToString:@"usage"] &&
        ![mode isEqualToString:@"large"]) return;
    if ([mode isEqualToString:self.mode]) return;
    self.mode = mode;
    self.state = [self stateForMode:mode];
}

@end
