//
//  AppController+Scan.m
//  ClearGent
//
//  扫描编排：拉起 python 子进程、轮询进度文件、四种模式的状态与缓存读写。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"

// 扫描引擎解释器：优先用应用包内嵌的 Python 3.11 运行时（按当前 CPU 架构选
// python-arm64 / python-x64），新机不用装 Xcode 命令行工具也能扫描。
// 运行时缺失时才回退系统的 /usr/bin/python3 —— 没装 CLT 的 Mac 上它只是个
// xcrun 壳，跑起来会弹「安装命令行工具」对话框，所以先用 `xcrun --find python3`
// （不弹 GUI）探一次。解析结果在进程内缓存。
NSString *ACPythonInterpreterPath(void) {
    static NSString *resolved = nil;
    static BOOL didResolve = NO;
    if (didResolve) return resolved;
    didResolve = YES;

    NSString *res = [[NSBundle mainBundle] resourcePath];
#if defined(__arm64__)
    NSString *archName = @"python-arm64";
#else
    NSString *archName = @"python-x64";
#endif
    NSArray<NSString *> *candidates = @[
        [[res stringByAppendingPathComponent:archName]
            stringByAppendingPathComponent:@"bin/python3.11"],
        [[res stringByAppendingPathComponent:@"python"]
            stringByAppendingPathComponent:@"bin/python3.11"],
    ];
    for (NSString *p in candidates) {
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) {
            resolved = p;
            return resolved;
        }
    }

    NSTask *probe = [[NSTask alloc] init];
    probe.launchPath = @"/usr/bin/xcrun";
    probe.arguments = @[@"--find", @"python3"];
    probe.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    probe.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [probe launch];
        [probe waitUntilExit];
        if (probe.terminationStatus == 0) resolved = @"/usr/bin/python3";
    } @catch (NSException *exc) {
        resolved = nil;
    }
    return resolved;
}

BOOL ACPythonAvailable(void) {
    return ACPythonInterpreterPath() != nil;
}

// 缓存 JSON 的结构版本（Info.plist 的 ACStateSchemaVersion）。结构变了就 +1，
// 旧缓存加载时版本不符整份作废并重扫，免得新代码误读旧字段。
static NSInteger ACStateSchemaVersion(void) {
    return [[NSBundle mainBundle].infoDictionary[@"ACStateSchemaVersion"] integerValue];
}

// 扫描看门狗：状态签名（status / progress / count / finishedAt）连续这么多秒没变化
// 就判定子进程卡死（文件系统挂起、死循环等）并终止。正常扫描每 0.3 秒都会更新状态。
static const NSTimeInterval kACScanStallTimeout = 120.0;

@implementation AppController (Scan)

- (BOOL)isScanBusy {
    return (self.scanTask && self.scanTask.isRunning) || self.batchActive || self.scanCanceled;
}

- (void)startScan:(NSNumber *)ident mode:(NSString *)mode {
    [self startScan:ident mode:mode quick:NO];
}

- (void)startScan:(NSNumber *)ident mode:(NSString *)mode quick:(BOOL)quick {
    if (self.scanTask && self.scanTask.isRunning) {
        [self reply:ident payload:@{@"ok": @YES, @"started": @NO}];
        return;
    }
    if (self.scanCanceled) [self finishCanceledScan];
    self.scanCanceled = NO;
    if (![mode isEqualToString:@"junk"] && ![mode isEqualToString:@"startup"] &&
        ![mode isEqualToString:@"uninstall"] && ![mode isEqualToString:@"usage"] &&
        ![mode isEqualToString:@"large"]) {
        mode = @"orphan";
    }

    self.scanMode = mode;
    // 静默扫描（自动收尾、主页「全部重扫」）只更新被扫描分区的状态，
    // 绝不能把当前正在查看的分区改成 running/清空 items，否则界面会永久停在“正在扫描…”。
    NSMutableDictionary *target = [self stateForMode:mode];
    if (!self.quietScan) {
        self.mode = mode;
        self.state = target;
    }

    // 包内运行时缺失、系统也没有可用 Python 时，别去拉起那个只会弹安装框的壳：
    // 直接告诉用户原因和恢复办法
    NSString *pythonPath = ACPythonInterpreterPath();
    if (!pythonPath) {
        NSString *msg = @"找不到可用的 Python 解释器：应用自带的运行时缺失，系统也没有可用的 /usr/bin/python3。"
                         "请重新安装 ClearGent，或在「终端」执行 xcode-select --install 后再点「重新扫描」。";
        target[@"status"] = msg;
        target[@"error"] = msg;
        [self reply:ident payload:@{@"ok": @NO, @"error": msg}];
        return;
    }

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
    task.launchPath = pythonPath;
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
    // 看门狗：新的一轮扫描从「现在」起算，进度签名清空
    self.scanProgressSig = nil;
    self.scanProgressAt = [NSDate date].timeIntervalSince1970;
    self.scanTimedOut = NO;
    target[@"running"] = @YES;
    target[@"status"] = [mode isEqualToString:@"usage"] ? @"正在读取本机使用记录…"
        : ([mode isEqualToString:@"startup"] ? @"正在读取启动项与登录项…"
        : ([mode isEqualToString:@"uninstall"] ? @"正在读取已安装应用…"
        : ([mode isEqualToString:@"large"]
           ? (quick ? @"正在统计常用目录体积…" : @"正在统计主目录体积…")
           : @"正在扫描…")));
    target[@"progress"] = @0;
    target[@"items"] = @[];
    target[@"count"] = @0;
    target[@"error"] = [NSNull null];
    if ([self.mode isEqualToString:mode]) self.state = target;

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
    if (self.scanCanceled) {
        if (!(self.scanTask && self.scanTask.isRunning)) {
            [self finishCanceledScan];
        }
        return;
    }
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
    // 全局扫描看门狗：状态签名长时间不变 → 判定子进程卡死（文件系统挂起/死循环），
    // 主动终止并按「异常中断」收尾（不写缓存）。正常扫描每 0.3 秒都会更新状态。
    if (self.scanTask.isRunning && !self.scanCanceled && !self.scanTimedOut) {
        NSString *sig = [NSString stringWithFormat:@"%@|%@|%@|%@",
                         target[@"status"] ?: @"", target[@"progress"] ?: @0,
                         target[@"count"] ?: @0, target[@"finishedAt"] ?: @0];
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (!self.scanProgressSig || ![self.scanProgressSig isEqualToString:sig]) {
            self.scanProgressSig = sig;
            self.scanProgressAt = now;
        } else if (now - self.scanProgressAt > kACScanStallTimeout) {
            self.scanTimedOut = YES;
            NSTask *task = self.scanTask;
            [task terminate];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (task.isRunning && task.processIdentifier > 0) {
                    kill(task.processIdentifier, SIGKILL);
                }
            });
        }
    }
    if ([self.mode isEqualToString:@"home"]) [self refreshHomeState];
    if (!self.scanTask.isRunning) {
        [self.pollTimer invalidate];
        self.pollTimer = nil;
        target[@"running"] = @NO;
        self.scanTask = nil;
        self.scanProgressSig = nil;
        if (self.scanTimedOut) {
            // 看门狗终止：丢弃半成品，尽量恢复上次缓存并写明原因
            self.scanTimedOut = NO;
            NSMutableDictionary *prev = [self loadStateAtPath:[self cachePathForMode:self.scanMode]
                                                          mode:self.scanMode];
            BOOL hasPrev = [prev[@"hasCache"] boolValue];
            if (hasPrev) {
                [target removeAllObjects];
                [target addEntriesFromDictionary:prev];
                target[@"running"] = @NO;
                target[@"status"] = @"扫描超时已自动停止 · 显示上次结果 · 点「重新扫描」重试";
            } else {
                target[@"items"] = @[];
                target[@"count"] = @0;
                target[@"status"] = @"扫描超时已自动停止 · 点「重新扫描」重试";
            }
            if ([self.mode isEqualToString:self.scanMode]) self.state = target;
            if ([self.mode isEqualToString:@"home"]) [self refreshHomeState];
        } else if ([target[@"finishedAt"] isKindOfClass:[NSNumber class]]) {
            // 正常结束的凭据是扫描器写进状态的 finishedAt（数字）。进程被杀 / 崩溃时
            // 状态只有半截（finishedAt 缺失或 null），不能当结果缓存——否则下次启动
            // 会把它当成「已完成」显示。
            [self saveScanCache];
        } else {
            target[@"status"] = @"扫描意外中断 · 点「重新扫描」重试";
        }
        [self updateStatusItem];
        // 扫描完成后自动刷新菜单栏文字（后台常驻进程也会走到这里）
        [self refreshTrashState];

        // 自动收尾：这轮静默扫描扫完了，把「几项、多大」挂到提示条上
        if (self.pendingQuery && [self.scanMode isEqualToString:@"orphan"]) {
            NSDictionary *of = [self orphanFocusForItems:target[@"items"]
                                                   query:self.pendingQuery];
            [self notePendingLeftovers:of];
            self.pendingQuery = nil;
        }

        if (self.batchActive) {
            [self advanceBatchScan];
        } else {
            if ([self.mode isEqualToString:@"home"]) [self refreshHomeState];
            if (self.pendingQuery) {
                // 上一轮被别的模式占着，现在补扫一遍
                [self prepareLeftoversForPending:self.pendingInfo];
            }
        }
    }
}

/// 中断当前扫描（单个分区或主页「全部重扫」批次）。
/// 返回是否有正在进行的扫描被请求中断。
- (BOOL)stopScan {
    BOOL running = self.scanTask && self.scanTask.isRunning;
    if (!running && !self.batchActive) return NO;

    self.scanCanceled = YES;
    self.batchActive = NO;
    self.scanAllQueue = nil;

    if (self.scanMode) {
        NSMutableDictionary *st = [self stateForMode:self.scanMode];
        if (st && st != self.homeState) st[@"status"] = @"正在中断扫描…";
    }

    if (running) {
        NSTask *task = self.scanTask;
        [task terminate];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            AppController *strongSelf = weakSelf;
            NSTask *t = strongSelf.scanTask;
            if (strongSelf.scanCanceled && t && t.isRunning && t.processIdentifier > 0) {
                kill(t.processIdentifier, SIGKILL);
            }
        });
    } else {
        [self finishCanceledScan];
    }

    [self updateStatusItem];
    if ([self.mode isEqualToString:@"home"]) {
        [self refreshHomeState];
        if (running) self.homeState[@"status"] = @"正在中断扫描…";
    }
    return YES;
}

/// 中断收尾：丢弃本轮未完成结果，恢复显示上次落盘缓存（不覆盖旧缓存）。
- (void)finishCanceledScan {
    self.scanCanceled = NO;
    self.scanTimedOut = NO;
    self.scanProgressSig = nil;
    if (self.pollTimer) {
        [self.pollTimer invalidate];
        self.pollTimer = nil;
    }
    self.scanTask = nil;

    NSString *mode = self.scanMode ?: @"orphan";
    NSMutableDictionary *target = [self stateForMode:mode];
    NSMutableDictionary *prev = [self loadStateAtPath:[self cachePathForMode:mode] mode:mode];
    BOOL hasCache = [prev[@"hasCache"] boolValue];
    [target removeAllObjects];
    [target addEntriesFromDictionary:prev];
    target[@"running"] = @NO;
    target[@"progress"] = @0;
    target[@"hasCache"] = @(hasCache);
    target[@"status"] = hasCache ? @"已中断扫描 · 显示上次结果"
                                 : @"已中断扫描 · 点「重新扫描」重新开始";
    if (self.focusApp && [mode isEqualToString:@"uninstall"]) target[@"focus"] = self.focusApp;
    if ([self.mode isEqualToString:mode]) self.state = target;
    if ([self.mode isEqualToString:@"home"]) [self refreshHomeState];

    [self updateStatusItem];
    [self refreshTrashState];
    [self.web evaluateJavaScript:@"window.__scanStopped && window.__scanStopped()"
               completionHandler:nil];
}

/* ---------------- 主页：各模式摘要 ---------------- */

static NSArray *ACHomeModes(void) {
    return @[@"orphan", @"junk", @"startup", @"uninstall", @"usage", @"large"];
}

static NSString *ACHomeTitle(NSString *mode) {
    if ([mode isEqualToString:@"junk"]) return @"缓存";
    if ([mode isEqualToString:@"startup"]) return @"启动项";
    if ([mode isEqualToString:@"uninstall"]) return @"卸载";
    if ([mode isEqualToString:@"usage"]) return @"隐私";
    if ([mode isEqualToString:@"large"]) return @"大文件";
    return @"残留";
}

/// 从六个模式各自的状态里滚出摘要。都是内存数据，不读盘、不做扫描。
- (void)refreshHomeState {
    NSMutableArray *cards = [NSMutableArray array];
    NSInteger allSafe = 0;
    double allSafeBytes = 0;
    for (NSString *mode in ACHomeModes()) {
        NSMutableDictionary *st = [self stateForMode:mode];
        NSArray *items = [st[@"items"] isKindOfClass:[NSArray class]] ? st[@"items"] : @[];
        double bytes = 0;
        double safeBytes = 0;
        NSInteger safe = 0;
        for (NSDictionary *it in items) {
            if (![it isKindOfClass:[NSDictionary class]]) continue;
            double b = [it[@"sizeBytes"] doubleValue];
            bytes += b;
            if ([it[@"risk"] isEqualToString:@"safe"]) { safe++; safeBytes += b; }
        }
        id finished = st[@"finishedAt"];
        if (!finished || finished == [NSNull null]) finished = [NSNull null];
        [cards addObject:@{
            @"mode": mode,
            @"title": ACHomeTitle(mode),
            @"count": @(items.count),
            @"bytes": @(bytes),
            @"safeCount": @(safe),
            @"safeBytes": @(safeBytes),
            @"finishedAt": finished,
            @"status": st[@"status"] ?: @"",
            @"hasCache": st[@"hasCache"] ?: @NO,
            @"running": st[@"running"] ?: @NO,
            @"progress": st[@"progress"] ?: @0,
        }];
        allSafe += safe;
        allSafeBytes += safeBytes;
    }

    NSString *status = self.batchActive
        ? (self.homeState[@"status"] ?: @"正在重扫…")
        : (allSafe > 0
           ? [NSString stringWithFormat:@"共有 %ld 项可安全清理，约 %@",
              (long)allSafe, HumanSize((unsigned long long)allSafeBytes)]
           : @"五个页面都在这里，点「全部重扫」一次刷新");

    self.homeState = [@{
        @"mode": @"home",
        @"running": @(self.batchActive),
        @"status": status,
        @"progress": @(self.batchActive ? 1.0 / ACHomeModes().count : 0),
        @"cards": cards,
        @"safeCount": @(allSafe),
        @"safeBytes": @(allSafeBytes),
        @"batch": @(self.batchActive),
        @"hasCache": @YES,
        @"items": @[],
    } mutableCopy];
}

/* ---------------- 主页「全部重扫」：排队一把跑完 ---------------- */

- (void)startScanAll:(NSNumber *)ident {
    if (self.scanTask.isRunning || self.batchActive) {
        [self reply:ident payload:@{@"ok": @YES, @"started": @NO, @"error": @"扫描进行中"}];
        return;
    }
    self.scanAllQueue = [ACHomeModes() mutableCopy];
    self.batchActive = YES;
    [self refreshHomeState];
    NSString *first = self.scanAllQueue.firstObject;
    [self.scanAllQueue removeObjectAtIndex:0];
    self.homeState[@"status"] = [NSString stringWithFormat:@"正在重扫 %@（1/%lu）…",
                                 ACHomeTitle(first), (unsigned long)ACHomeModes().count];
    self.quietScan = YES;
    [self startScan:nil mode:first];
    self.quietScan = NO;
    [self reply:ident payload:@{@"ok": @YES, @"started": @YES}];
}

- (void)advanceBatchScan {
    NSString *next = self.scanAllQueue.firstObject;
    if (next) {
        [self.scanAllQueue removeObjectAtIndex:0];
        NSUInteger done = ACHomeModes().count - self.scanAllQueue.count - 1;
        self.homeState[@"status"] = [NSString stringWithFormat:@"正在重扫 %@（%lu/%lu）…",
                                     ACHomeTitle(next), (unsigned long)(done + 1),
                                     (unsigned long)ACHomeModes().count];
        self.quietScan = YES;
        [self startScan:nil mode:next];
        self.quietScan = NO;
        return;
    }
    self.scanAllQueue = nil;
    self.batchActive = NO;
    [self refreshHomeState];
    [self.web evaluateJavaScript:@"window.__onPending && window.__onPending()"
               completionHandler:nil];
}

// 把结果落盘。下次启动（含后台常驻进程重启）直接读缓存，不再触发系统授权弹窗。
- (void)saveScanCache {
    [self saveScanCacheForMode:self.scanMode ?: self.mode ?: @"orphan"];
}

- (NSMutableDictionary *)defaultStateForMode:(NSString *)mode {
    if ([mode isEqualToString:@"home"]) {
        return [@{@"mode": @"home", @"running": @NO, @"status": @"准备就绪",
                  @"progress": @0, @"cards": @[], @"items": @[]} mutableCopy];
    }
    BOOL junk = [mode isEqualToString:@"junk"];
    BOOL startup = [mode isEqualToString:@"startup"];
    BOOL un = [mode isEqualToString:@"uninstall"];
    BOOL usage = [mode isEqualToString:@"usage"];
    BOOL largeMode = [mode isEqualToString:@"large"];
    NSString *status = un ? @"还没有扫描过应用 · 点「重新扫描」开始"
                          : (junk ? @"还没有扫描过缓存 · 点「重新扫描」开始"
                                  : (startup ? @"还没有扫描过启动项 · 点「重新扫描」开始"
                                             : (usage ? @"还没有扫描过使用记录 · 点「重新扫描」开始"
                                                      : (largeMode ? @"还没有扫描过大文件 · 点「重新扫描」开始"
                                                                   : @"准备就绪"))));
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
    if ([mode isEqualToString:@"home"]) {
        if (!self.homeState) [self refreshHomeState];
        return self.homeState;
    }
    if ([mode isEqualToString:@"junk"]) return self.junkState;
    if ([mode isEqualToString:@"startup"]) return self.startupState;
    if ([mode isEqualToString:@"uninstall"]) return self.uninstallState;
    if ([mode isEqualToString:@"usage"]) return self.usageState;
    if ([mode isEqualToString:@"large"]) return self.largeState;
    return self.orphanState;
}

- (NSString *)cachePathForMode:(NSString *)mode {
    if ([mode isEqualToString:@"home"]) return nil;   // 主页只是摘要，不单独存
    if ([mode isEqualToString:@"junk"]) return JunkCachePath();
    if ([mode isEqualToString:@"startup"]) return StartupCachePath();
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
    // 缓存结构版本：带了版本但不等于当前值 → 整份作废回退空状态（下次重扫）。
    // 早期缓存没有这个键，按当前结构兼容读取。
    id schemaVal = obj[@"schemaVersion"];
    if (schemaVal != nil) {
        NSInteger schema = [schemaVal isKindOfClass:[NSNumber class]] ? [schemaVal integerValue] : -1;
        if (schema != ACStateSchemaVersion()) return st;
    }
    [st addEntriesFromDictionary:obj];
    st[@"mode"] = mode;
    st[@"running"] = @NO;
    st[@"hasCache"] = @YES;
    // JSON 里的 null 是 NSNull（不是 nil）：后面多处直接对 finishedAt / rulesVersion
    // 调 doubleValue / integerValue 会抛 unrecognized selector。扫描子进程被杀时
    // 存下的半成品状态就可能带 finishedAt: null——这里统一摘掉，回落到「没有」。
    for (NSString *k in @[@"finishedAt", @"rulesVersion"]) {
        if (st[k] == [NSNull null]) [st removeObjectForKey:k];
    }
    if ([mode isEqualToString:@"junk"]) {
        st[@"status"] = @"显示上次缓存扫描结果 · 点「重新扫描」更新";
    } else if ([mode isEqualToString:@"startup"]) {
        st[@"status"] = @"显示上次启动项与登录项 · 点「重新扫描」更新";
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
    if ([mode isEqualToString:@"home"]) return;
    NSMutableDictionary *st = [self stateForMode:mode];
    if (!st) return;
    NSMutableDictionary *snap = [st mutableCopy];
    snap[@"mode"] = mode;
    snap[@"running"] = @NO;
    snap[@"hasCache"] = @YES;
    snap[@"schemaVersion"] = @(ACStateSchemaVersion());
    [snap removeObjectForKey:@"pending"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:snap options:0 error:NULL];
    if (data) [data writeToFile:[self cachePathForMode:mode] atomically:YES];
    // 内存里也标一下：主页卡片据此区分「真没有」和「还没扫过」
    st[@"hasCache"] = @YES;
}

- (void)switchMode:(NSString *)mode {
    if (![mode isEqualToString:@"junk"] && ![mode isEqualToString:@"orphan"] &&
        ![mode isEqualToString:@"startup"] && ![mode isEqualToString:@"uninstall"] &&
        ![mode isEqualToString:@"usage"] && ![mode isEqualToString:@"large"] &&
        ![mode isEqualToString:@"home"]) return;
    if ([mode isEqualToString:self.mode]) return;
    self.mode = mode;
    self.state = [self stateForMode:mode];
}

/* ---------------- 自动收尾：App 进废纸篓后台算好残留 ---------------- */

/// 记下「刚被删掉的是哪个应用」，并静默扫一遍残留，把「几项、多大」算出来。
/// 只准备不执行：真正的删除仍然要用户点一下。
- (void)prepareLeftoversForPending:(NSDictionary *)payload {
    if (![payload isKindOfClass:[NSDictionary class]]) return;
    self.pendingInfo = [payload mutableCopy];
    NSString *bid = payload[@"bundleId"] ?: @"";
    NSString *nm = payload[@"name"] ?: @"";
    if (!bid.length && !nm.length) return;
    self.pendingQuery = @{ @"bundleId": bid, @"name": nm,
                           @"token": payload[@"ts"] ?: @0 };
    // 有扫描在跑就先记着，pollState 结算完会回头补这一轮
    if ((self.scanTask && self.scanTask.isRunning) || self.batchActive) return;
    BOOL wasQuiet = self.quietScan;
    self.quietScan = YES;
    [self startScan:nil mode:@"orphan"];
    self.quietScan = wasQuiet;
}

/// 把扫描算出的命中结果挂到提示条上（只多两个数字，不改任何状态）
- (void)notePendingLeftovers:(NSDictionary *)focus {
    if (!self.pendingInfo) return;
    NSMutableDictionary *p = [self.pendingInfo mutableCopy];
    p[@"leftovers"] = @{
        @"count": @([(NSArray *)focus[@"paths"] count]),
        @"selectable": @([(NSArray *)focus[@"select"] count]),
        @"bytes": focus[@"bytes"] ?: @0,
        @"safeBytes": focus[@"safeBytes"] ?: @0,
        @"ready": @YES,
    };
    self.pendingInfo = p;
    [self.web evaluateJavaScript:@"window.__onPending && window.__onPending()"
               completionHandler:nil];
}

@end
