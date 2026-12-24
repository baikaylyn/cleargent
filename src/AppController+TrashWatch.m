//
//  AppController+TrashWatch.m
//  ClearGent
//
//  实时废纸篓监听：FSEvents 去抖、事件落盘、启动回放判定、界面提示与待撤销轮询。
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

@implementation AppController (TrashWatch)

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

    // 外置卷挂载/卸载后，废纸篓目录集合会变（/Volumes/<盘>/.Trashes/<uid>），
    // 收到通知去抖重建事件流；20 秒 sweep 还会兜底发现「卷没动、目录新建」的情况。
    NSNotificationCenter *nc = [NSWorkspace sharedWorkspace].notificationCenter;
    [nc addObserver:self
           selector:@selector(volumeMountsChanged:)
               name:NSWorkspaceDidMountNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(volumeMountsChanged:)
               name:NSWorkspaceDidUnmountNotification
             object:nil];

    [self rebuildTrashStream];
}

- (void)volumeMountsChanged:(NSNotification *)note {
    [self.volumeDebounce invalidate];
    __weak typeof(self) weakSelf = self;
    self.volumeDebounce = [NSTimer scheduledTimerWithTimeInterval:1.5
                                                          repeats:NO
                                                            block:^(NSTimer *t) {
        [weakSelf rebuildTrashStream];
        [weakSelf refreshTrashState];
    }];
}

// 按当前实际存在的全部废纸篓目录（主盘 + 各外置卷）重建 FSEvents 流。
- (void)rebuildTrashStream {
    [self stopTrashStreamOnly];

    NSArray<NSString *> *roots = ACExistingTrashDirectories();
    self.trashWatchPaths = roots;
    if (roots.count == 0) {
        NotifyLog(@"没有可监听的废纸篓目录");
        return;
    }

    FSEventStreamContext ctx = {0, (__bridge void *)self, NULL, NULL, NULL};

    // 从「当前事件 ID 往回退一段」开始：启动/重建瞬间会把最近的变更回放一遍，
    // 这样已经躺在废纸篓里的东西也能被统计到（SinceNow 只看未来，会漏掉）
    FSEventStreamRef stream = FSEventStreamCreate(NULL, LiveTrashCallback, &ctx,
        (__bridge CFArrayRef)roots,
        FSEventsGetCurrentEventId() - 5000,
        0.3,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
        kFSEventStreamCreateFlagWatchRoot);
    if (!stream) {
        NotifyLog(@"FSEventStreamCreate 失败：%@", [roots componentsJoinedByString:@", "]);
        return;
    }

    FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
    if (!FSEventStreamStart(stream)) {
        NotifyLog(@"FSEventStreamStart 失败（%s）", strerror(errno));
        FSEventStreamRelease(stream);
        return;
    }
    self.trashStream = stream;
    NotifyLog(@"废纸篓事件流已启动（%lu 个目录）：%@",
              (unsigned long)roots.count, [roots componentsJoinedByString:@" | "]);
}

- (void)stopTrashStreamOnly {
    if (!self.trashStream) return;
    FSEventStreamStop(self.trashStream);
    FSEventStreamInvalidate(self.trashStream);
    FSEventStreamRelease(self.trashStream);
    self.trashStream = NULL;
}

- (void)noteTrashPaths:(NSArray *)paths {
    NotifyLog(@"收到 %lu 个事件", (unsigned long)paths.count);
    if (!self.liveEvents) self.liveEvents = [NSMutableArray array];
    if (!self.trashItems) self.trashItems = [NSMutableSet set];
    for (id p in paths) {
        if (![p isKindOfClass:[NSString class]]) continue;
        [self.liveEvents addObject:p];
        // 记下来，没权限枚举废纸篓时靠这份清单估算剩余项数；
        // 只收直接子项，排除事件流里的废纸篓根目录与隐藏元数据
        if (ACIsDirectTrashChildPath(p) &&
            [[NSFileManager defaultManager] fileExistsAtPath:p]) [self.trashItems addObject:p];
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

    // 本程序自己清理/卸载时刚移入废纸篓的应用，不再触发「刚被删除」残留扫描
    if ([self isRecentSelfTrash]) {
        [self refreshTrashState];
        return;
    }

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

- (void)stopTrashWatch {
    [self.volumeDebounce invalidate];
    self.volumeDebounce = nil;
    [[NSWorkspace sharedWorkspace].notificationCenter removeObserver:self];
    [self stopTrashStreamOnly];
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

    // 本程序自己移入废纸篓产生的临时事件文件：丢弃，不后台重扫
    if ([self isRecentSelfTrash]) return;

    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return;

    // 超过 3 分钟的旧事件直接丢弃
    double ts = [obj[@"ts"] doubleValue];
    if (fabs([[NSDate date] timeIntervalSince1970] - ts) > 180) return;

    self.pendingInfo = [obj mutableCopy];
    self.state[@"pending"] = obj;
    // 别的实例写进来的事件：同样后台算一遍残留
    [self prepareLeftoversForPending:obj];
    [self.web evaluateJavaScript:@"window.__onPending && window.__onPending()"
               completionHandler:nil];
}

@end
