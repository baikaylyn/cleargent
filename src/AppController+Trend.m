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
    view.values = series;
    view.headline = [NSString stringWithFormat:@"废纸篓 %@",
                     self.lastKnownSize ? MenuBarSizeText(self.lastKnownSize) : @"—"];
    view.trailing = series.count >= 2
        ? [NSString stringWithFormat:@"近 %lu 天 · %@", (unsigned long)series.count, summary]
        : summary;
    view.toolTip = [NSString stringWithFormat:
        @"废纸篓体积的每日采样\n最新：%@\n%@\n共 %lu 个采样点",
        self.lastKnownSize ? HumanSize(self.lastKnownSize) : @"未知",
        summary, (unsigned long)series.count];
    [view setNeedsDisplay:YES];

    // 状态项上也挂一句趋势，鼠标停在菜单栏图标上就能看到
    if (self.statusItem) {
        self.statusItem.button.toolTip = [NSString stringWithFormat:
            @"废纸篓 %@ · %@",
            self.lastKnownSize ? HumanSize(self.lastKnownSize) : @"未知", summary];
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
    NSTimeInterval ts = [self.junkState[@"finishedAt"] doubleValue];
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
        if ([fm fileExistsAtPath:p]) [out addObject:p];
        else [self.trashItems removeObject:p];
    }
    return out.array;
}

- (void)refreshTrashState {
    NSArray *items = [self trashContents];
    NSInteger count = (NSInteger)items.count;
    unsigned long long size = [self totalSizeOf:items];

    // 外置卷挂载/卸载、或卷上首次产生 .Trashes/<uid> 后，可监听目录集合会变；
    // 与当前 FSEvents 流不一致就重建（实现见 AppController+TrashWatch.m）。
    NSArray<NSString *> *roots = ACExistingTrashDirectories();
    if (![roots isEqualToArray:self.trashWatchPaths]) {
        [self rebuildTrashStream];
    }
    NSInteger previousCount = self.lastKnownCount;
    BOOL changed = (count != previousCount) || (size != self.lastKnownSize);
    self.lastKnownCount = count;
    self.lastKnownSize = size;

    if (changed) {
        // 内容变了：之前手动关掉的悬浮窗重新出现
        self.widgetDismissed = NO;
        NotifyLog(@"废纸篓 %ld 项 / %@（精确=%d）", (long)count,
                  HumanSize(size), self.trashCountExact);
    }

    // 只要废纸篓里有东西就显示悬浮窗
    [self updateTrashWidgetCount:count size:size];

    // 顺手记一个每日采样，菜单栏的趋势折线用它（内部有节流，不会频繁写盘）
    [self recordTrashSample:size];
}

// 递归统计体积；目录要逐层走，attributesOfItem 只给目录自身的大小
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths {    unsigned long long total = 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:p error:NULL];
        if (!attrs) continue;
        if ([attrs[NSFileType] isEqualToString:NSFileTypeDirectory]) {
            NSDirectoryEnumerator *e = [fm enumeratorAtPath:p];
            for (NSString *rel in e) {
                (void)rel;   // 只为遍历；文件属性直接从枚举器取
                NSDictionary *a = [e fileAttributes];
                total += [a[NSFileSize] unsignedLongLongValue];
            }
        } else {
            total += [attrs[NSFileSize] unsignedLongLongValue];
        }
    }
    return total;
}

/* ---------------- 左上角废纸篓悬浮窗（一键清空） ---------------- */

@end
