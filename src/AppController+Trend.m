//
//  AppController+Trend.m
//  ClearGent
//
//  菜单栏趋势：废纸篓体积的每日采样、趋势小折线与摘要文字、菜单快捷清理、废纸篓内容与总量。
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

@implementation AppController (Trend)

- (void)loadTrashHistory {
    NSData *data = [NSData dataWithContentsOfFile:TrashHistoryPath()];
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    self.trashHistory = [obj isKindOfClass:[NSDictionary class]]
        ? [obj mutableCopy] : [NSMutableDictionary dictionary];
}

// 每天最多记一个点，且 10 分钟内不重复落盘：这是菜单栏小工具，不该为了统计去打扰磁盘
- (void)recordTrashSample:(unsigned long long)size {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (self.lastTrashSampleAt > 0 && now - self.lastTrashSampleAt < 600) return;
    self.lastTrashSampleAt = now;
    if (!self.trashHistory) [self loadTrashHistory];

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *key = [df stringFromDate:[NSDate date]];

    NSNumber *prev = self.trashHistory[key];
    if (prev && prev.unsignedLongLongValue == size) return;   // 今天没变化就不写

    self.trashHistory[key] = @(size);

    if (self.trashHistory.count > 60) {
        NSArray *keys = [self.trashHistory.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (NSUInteger i = 0; i + 60 < keys.count; i++) {
            [self.trashHistory removeObjectForKey:keys[i]];
        }
    }

    NSData *data = [NSJSONSerialization dataWithJSONObject:self.trashHistory
                                                  options:0 error:NULL];
    [data writeToFile:TrashHistoryPath() atomically:YES];
}

- (NSArray<NSNumber *> *)trashSeries:(NSInteger)days {
    if (!self.trashHistory) [self loadTrashHistory];
    NSArray *keys = [self.trashHistory.allKeys sortedArrayUsingSelector:@selector(compare:)];
    if (days > 0 && (NSInteger)keys.count > days) {
        keys = [keys subarrayWithRange:NSMakeRange(keys.count - days, days)];
    }
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *k in keys) {
        id v = self.trashHistory[k];
        if ([v isKindOfClass:[NSNumber class]]) [out addObject:v];
    }
    return out;
}

// 用一句话说清趋势：涨了多少、掉了多少，比画坐标轴好读
- (NSString *)trendSummary:(NSArray<NSNumber *> *)series {
    if (series.count < 2) return @"积累中";
    double first = series.firstObject.doubleValue;
    double last = series.lastObject.doubleValue;
    if (first <= 0) return last > 0 ? @"今日有新增" : @"空";
    double d = (last - first) / first * 100.0;
    if (fabs(d) < 1.0) return @"基本持平";
    return [NSString stringWithFormat:@"较首日 %@%.0f%%", d > 0 ? @"+" : @"", d];
}

- (void)updateTrendItem {
    ACSparklineView *view = (ACSparklineView *)self.trendView;
    if (!view) return;

    NSArray<NSNumber *> *series = [self trashSeries:14];
    NSString *summary = [self trendSummary:series];
    // 已确认空废纸篓时显示 0 B，不能因为 0 是 falsy 就退回「—」（会被误读成读取失败）
    BOOL emptyKnown = (self.trashCountExact && self.lastKnownCount <= 0 && self.lastKnownSize == 0);
    BOOL known = self.trashCountExact || self.lastKnownCount > 0 || self.lastKnownSize > 0;
    NSString *sizeText = known ? MenuBarSizeText(self.lastKnownSize) : @"—";
    NSString *humanText = known ? HumanSize(self.lastKnownSize) : @"未知";
    view.values = series;
    view.headline = [NSString stringWithFormat:@"废纸篓 %@", sizeText];
    view.trailing = series.count >= 2
        ? [NSString stringWithFormat:@"近 %lu 天 · %@", (unsigned long)series.count, summary]
        : summary;
    view.toolTip = [NSString stringWithFormat:
        @"废纸篓体积的每日采样\n最新：%@\n%@\n共 %lu 个采样点",
        humanText, summary, (unsigned long)series.count];
    [view setNeedsDisplay:YES];

    // 菜单「清空废纸篓…」：确认已空时置灰，避免点了弹确认框却无物可清
    ACMenuRowView *trashRow = (ACMenuRowView *)self.trashClearRow;
    if (trashRow) {
        trashRow.enabled = !emptyKnown;
        [trashRow setNeedsDisplay:YES];
    }

    // 状态项上也挂一句趋势，鼠标停在菜单栏图标上就能看到
    if (self.statusItem) {
        self.statusItem.button.toolTip = [NSString stringWithFormat:
            @"废纸篓 %@ · %@", humanText, summary];
    }
}

// 缓存体积不是每秒统计出来的（全量重算很重），但也不该一直停在启动时那份结果：
// 定时静默重扫 + 每次打开菜单时按需重扫，让菜单栏维持“接近实时”。
- (void)startMenuRefreshTimer {
    __weak typeof(self) weakSelf = self;
    self.menuRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:15 * 60
                                                           repeats:YES
                                                             block:^(NSTimer *timer) {
        [weakSelf silentlyRefreshJunkIfStale];
    }];
}

- (void)silentlyRefreshJunkIfStale {
    if (!self.statusItem || [self isScanBusy]) return;
    id tsVal = self.junkState[@"finishedAt"];
    NSTimeInterval ts = [tsVal isKindOfClass:[NSNumber class]] ? [tsVal doubleValue] : 0;
    if ([[NSDate date] timeIntervalSince1970] - ts < 60) return;

    [self setCleanHeaderText:@"正在刷新缓存…"];
    // 后台刷新：只更新缓存分区状态，不切走用户当前查看的页签
    BOOL wasQuiet = self.quietScan;
    self.quietScan = YES;
    [self startScan:nil mode:@"junk"];
    self.quietScan = wasQuiet;
}

- (void)menuRescanJunk:(id)sender {
    [self startScan:nil mode:@"junk"];
    [self updateStatusItem];
}

- (void)menuQuickClean:(id)sender {
    if (self.scanTask.isRunning) return;
    NSMutableArray *paths = [NSMutableArray array];
    for (NSDictionary *it in self.junkState[@"items"]) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSString *p = it[@"path"];
        if (![p isKindOfClass:[NSString class]] || !p.length) continue;
        if (![it[@"defaultSelect"] boolValue] || [it[@"running"] boolValue]) continue;
        [paths addObject:p];
    }
    if (!paths.count) {
        NSBeep();
        return;
    }

    NSArray *targets = paths;
    if ([self isScanBusy]) return;
    self.selfTrashAt = [[NSDate date] timeIntervalSince1970];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *out = [self trashPathsSync:targets mode:@"junk"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.selfTrashAt = [[NSDate date] timeIntervalSince1970];
            NSMutableArray *kept = [NSMutableArray array];
            for (NSDictionary *it in self.junkState[@"items"]) {
                if (![out[@"removed"] containsObject:it[@"path"]]) [kept addObject:it];
            }
            self.junkState[@"items"] = kept;
            self.junkState[@"count"] = @(kept.count);
            self.junkState[@"status"] = [NSString stringWithFormat:
                @"已一键清理 %lu 项，移入废纸篓后可撤销",
                (unsigned long)[out[@"removed"] count]];
            [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
            [self saveScanCacheForMode:@"junk"];
            [self updateStatusItem];
        });
    });
}

// 同步执行删除，返回 {results, removed, batchId}。
// 主界面与菜单栏共用，避免两套删除逻辑各自演化。

// /Applications 里由 root 拥有的 App Store 应用受 macOS「应用管理」保护：
// 本进程直接 rename / trashItem 会拿到 EPERM（实测连 mv 都被拒）。
// Finder 天然持有这项权限，所以兜底让它把东西丢进废纸篓；
// 首次会弹一次「允许 ClearGent 控制 Finder」，之后不再打扰。
- (BOOL)trashViaFinder:(NSString *)path {
    NSString *escaped = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    NSString *src = [NSString stringWithFormat:
                     @"tell application \"Finder\" to delete (POSIX file \"%@\")", escaped];
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:src];
    NSDictionary *err = nil;
    [script executeAndReturnError:&err];
    if (err) return NO;
    return ![[NSFileManager defaultManager] fileExistsAtPath:path];
}

- (NSDictionary *)trashPathsSync:(NSArray *)paths mode:(NSString *)mode {
    NSMutableArray *results = [NSMutableArray array];
    NSMutableArray *removed = [NSMutableArray array];
    NSMutableArray *logItems = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    for (id raw in paths) {
        if (![raw isKindOfClass:[NSString class]]) continue;
        NSString *p = raw;
        if ([p hasPrefix:@"loginitem:"]) {
            NSString *loginName = [p substringFromIndex:@"loginitem:".length];
            if (ACRemoveLoginItemNamed(loginName)) {
                [results addObject:@{@"path": p, @"ok": @YES}];
                [removed addObject:p];
            } else {
                [results addObject:@{@"path": p, @"ok": @NO,
                                     @"error": @"移出登录项失败（可能已在系统设置中移除）"}];
            }
            continue;
        }
        if (![fm fileExistsAtPath:p]) {
            [results addObject:@{@"path": p, @"ok": @NO, @"error": @"路径不存在"}];
            continue;
        }
        if (![self isAllowedPath:p]) {
            [results addObject:@{@"path": p, @"ok": @NO, @"error": @"不在允许范围内"}];
            continue;
        }
        NSError *err = nil;
        NSURL *resulting = nil;
        if ([fm trashItemAtURL:[NSURL fileURLWithPath:p]
             resultingItemURL:&resulting
                        error:&err] &&
            ![fm fileExistsAtPath:p]) {
            [results addObject:@{@"path": p, @"ok": @YES}];
            [removed addObject:p];
            NSMutableDictionary *entry = [@{@"original": p} mutableCopy];
            if (resulting.path.length) entry[@"trashed"] = resulting.path;
            [logItems addObject:entry];
        } else if ([self trashViaFinder:p]) {
            // 直接移动被「应用管理」挡住了，交给 Finder 丢进废纸篓
            [results addObject:@{@"path": p, @"ok": @YES}];
            [removed addObject:p];
            [logItems addObject:@{@"original": p}];
        } else {
            NSString *msg = err.localizedDescription ?: @"移入废纸篓失败";
            if (err.code == NSFileWriteNoPermissionError || err.code == EPERM) {
                msg = @"没有权限移动（受 macOS「应用管理」保护）：到 系统设置 › 隐私与安全性 › 应用管理 允许 ClearGent，或允许它控制 Finder";
            }
            [results addObject:@{@"path": p, @"ok": @NO, @"error": msg}];
        }
    }

    NSString *batchId = [self appendTrashBatch:logItems mode:mode];
    return @{@"results": results,
             @"removed": removed,
             @"batchId": batchId ?: [NSNull null]};
}

/* ---------------- 废纸篓状态 + 菜单栏常驻指示 ---------------- */

// Finder Dock 废纸篓是聚合视图：主盘 ~/.Trash + 各挂载卷 .Trashes/<uid>。
// 主盘默认不允许枚举；有「完全磁盘访问权限」时才能列目录。
// 主盘列不出来时退回到「事件流已知路径 + 逐个 fileExistsAtPath」——已知路径可以读。
- (NSArray<NSString *> *)trashContents {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *mainTrash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];

    // 有序集合去重：无 FDA 时事件回放路径可能与仍可枚举的外置卷结果重叠。
    NSMutableOrderedSet<NSString *> *out = [NSMutableOrderedSet orderedSet];
    BOOL mainReadable = NO;

    // 诊断只在「状态翻转 / 错误码变化」时写，避免 20 秒一轮刷爆日志。
    static int lastMainState = -1;   // -1 未知 / 1 可枚举 / 0 不可枚举
    static NSMutableDictionary<NSString *, NSNumber *> *lastExternalError;
    static NSMutableSet<NSString *> *loggedExternalOK;
    if (!lastExternalError) lastExternalError = [NSMutableDictionary dictionary];
    if (!loggedExternalOK) loggedExternalOK = [NSMutableSet set];

    for (NSString *dir in ACUserTrashDirectories()) {
        BOOL isMain = [dir isEqualToString:mainTrash];

        // 外置卷的备选目录（如网络卷 .Trash/<uid>）大概率不存在：
        // 主盘目录固定存在要保留权限诊断，外置目录不存在则静默跳过，
        // 等它首次出现后下一轮 sweep 自然纳入。
        if (!isMain) {
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
        }

        NSError *error = nil;
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:&error];

        if (!names) {
            if (isMain) {
                if (lastMainState != 0) {
                    DiagLog(@"枚举 ~/.Trash 失败：%@ %ld（%@）",
                            error.domain ?: @"?", (long)error.code,
                            error.localizedDescription ?: @"无描述");
                    lastMainState = 0;
                }
            } else {
                NSNumber *code = @(error.code);
                if (![lastExternalError[dir] isEqual:code]) {
                    DiagLog(@"枚举外置废纸篓失败：%@ → %@ %ld（%@）", dir,
                            error.domain ?: @"?", (long)error.code,
                            error.localizedDescription ?: @"无描述");
                    lastExternalError[dir] = code;
                }
            }
            continue;
        }

        if (isMain) {
            mainReadable = YES;
            if (lastMainState != 1) {
                DiagLog(@"枚举 ~/.Trash 成功：%lu 项 → 完全磁盘访问权限可用",
                        (unsigned long)names.count);
                lastMainState = 1;
            }
        } else if (lastExternalError[dir]) {
            DiagLog(@"枚举外置废纸篓恢复：%@（%lu 项）", dir, (unsigned long)names.count);
            [lastExternalError removeObjectForKey:dir];
            [loggedExternalOK addObject:dir];
        } else if (![loggedExternalOK containsObject:dir]) {
            DiagLog(@"枚举外置废纸篓成功：%@（%lu 项）", dir, (unsigned long)names.count);
            [loggedExternalOK addObject:dir];
        }

        for (NSString *n in names) {
            if ([n hasPrefix:@"."]) continue;   // .DS_Store 等卷元数据
            [out addObject:[dir stringByAppendingPathComponent:n]];
        }
    }

    if (mainReadable) {
        self.trashCountExact = YES;
        return out.array;
    }

    // 主盘没有「完全磁盘访问权限」，直接列目录会被拒。
    // 退一步用事件流里见过的路径，剔除已经不存在的。
    // 注意：不走 AppleScript 问 Finder 枚举 —— 那会触发「想访问其他 App 的数据」授权弹窗，
    // 而 ad-hoc 签名每次重建都变，系统记不住授权，等于每次启动都弹一次。
    // 这份清单只覆盖「本应用见过的」，不是真实总数。
    self.trashCountExact = NO;
    for (NSString *p in [self.trashItems copy]) {
        // 只认废纸篓目录的直接子项：事件流会带回废纸篓根目录本身，
        // 不剔除的话会被当成「1 项 · 0 B」且 Finder 永远清不掉
        if (ACIsDirectTrashChildPath(p) && [fm fileExistsAtPath:p]) [out addObject:p];
        else [self.trashItems removeObject:p];
    }
    return out.array;
}

- (void)refreshTrashState {
    [self refreshTrashStateWithCompletion:nil];
}

// 把算好的状态应用到菜单栏/悬浮窗。complete=NO 表示还有新条目体积在后台统计。
- (void)applyTrashStateCount:(NSInteger)count size:(unsigned long long)size complete:(BOOL)complete {
    NSInteger previousCount = self.lastKnownCount;
    unsigned long long previousSize = self.lastKnownSize;
    BOOL changed = (count != previousCount) || (size != previousSize);
    self.lastKnownCount = count;
    self.lastKnownSize = size;

    if (changed) {
        // 内容变了：之前手动关掉的悬浮窗重新出现
        self.widgetDismissed = NO;
        if (complete) {
            NotifyLog(@"废纸篓 %ld 项 / %@（精确=%d）", (long)count,
                      HumanSize(size), self.trashCountExact);
        }
    }

    [self updateTrashWidgetCount:count size:size];
    if (complete) [self recordTrashSample:size];
    [self updateTrendItem];   // 废纸篓变化时同步刷新菜单趋势卡与「清空废纸篓…」可用状态
}

// 主线程入口：目录枚举只列废纸篓直接子项（快）；递归体积全部丢到后台串行队列，
// 并按路径缓存，只计算新增条目。删除东西后不再在主线程遍历整个废纸篓。
- (void)refreshTrashStateWithCompletion:(void (^)(void))completion {
    if (completion) {
        if (self.trashRefreshCompletion) {
            // 上一个等待回包的请求先用现有缓存值回掉，避免前端挂起
            void (^old)(void) = self.trashRefreshCompletion;
            self.trashRefreshCompletion = nil;
            old();
        }
        self.trashRefreshCompletion = [completion copy];
    }

    if (!self.trashSizeCache) self.trashSizeCache = [NSMutableDictionary dictionary];
    NSArray<NSString *> *items = [self trashContents];

    // 外置卷挂载/卸载、或卷上首次产生 .Trashes/<uid> 后，可监听目录集合会变；
    // 与当前 FSEvents 流不一致就重建（实现见 AppController+TrashWatch.m）。
    NSArray<NSString *> *roots = ACExistingTrashDirectories();
    if (![roots isEqualToArray:self.trashWatchPaths]) {
        [self rebuildTrashStream];
    }

    NSSet<NSString *> *present = [NSSet setWithArray:items];
    for (NSString *key in self.trashSizeCache.allKeys) {
        if (![present containsObject:key]) [self.trashSizeCache removeObjectForKey:key];
    }

    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    unsigned long long knownSize = 0;
    for (NSString *p in items) {
        NSNumber *cached = self.trashSizeCache[p];
        if (cached) knownSize += cached.unsignedLongLongValue;
        else [missing addObject:p];
    }

    self.trashRefreshGeneration += 1;
    NSUInteger gen = self.trashRefreshGeneration;

    if (missing.count == 0) {
        [self applyTrashStateCount:(NSInteger)items.count size:knownSize complete:YES];
        if (self.trashRefreshCompletion) {
            void (^done)(void) = self.trashRefreshCompletion;
            self.trashRefreshCompletion = nil;
            done();
        }
        return;
    }

    // 有缓存时先用已知项之和立即更新（新条目算完再补差）；缓存为空时先不闪成 0 B，
    // 等后台遍历完一次性应用。
    if (knownSize > 0 || items.count == 0) {
        [self applyTrashStateCount:(NSInteger)items.count size:knownSize complete:NO];
    } else {
        self.lastKnownCount = (NSInteger)items.count;
    }

    NSArray<NSString *> *toCompute = [missing copy];
    static dispatch_queue_t trashSizeQueue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        trashSizeQueue = dispatch_queue_create("com.wilkins.agentclear.trashsize", DISPATCH_QUEUE_SERIAL);
    });
    __weak typeof(self) weakSelf = self;
    dispatch_async(trashSizeQueue, ^{
        NSMutableDictionary<NSString *, NSNumber *> *computed = [NSMutableDictionary dictionaryWithCapacity:toCompute.count];
        for (NSString *p in toCompute) {
            computed[p] = @(ACPathSizeBytes(p));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            AppController *strongSelf = weakSelf;
            if (!strongSelf) return;
            for (NSString *p in computed) strongSelf.trashSizeCache[p] = computed[p];
            if (gen != strongSelf.trashRefreshGeneration) return;   // 已有更新的一轮在算，交给它应用
            unsigned long long total = 0;
            for (NSString *p in items) total += [strongSelf.trashSizeCache[p] unsignedLongLongValue];
            [strongSelf applyTrashStateCount:(NSInteger)items.count size:total complete:YES];
            if (strongSelf.trashRefreshCompletion) {
                void (^done)(void) = strongSelf.trashRefreshCompletion;
                strongSelf.trashRefreshCompletion = nil;
                done();
            }
        });
    });
}

// 递归统计体积；目录要逐层走，attributesOfItem 只给目录自身的大小
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths {
    unsigned long long total = 0;
    for (NSString *p in paths) total += ACPathSizeBytes(p);
    return total;
}

/* ---------------- 左上角废纸篓悬浮窗（一键清空） ---------------- */

@end
