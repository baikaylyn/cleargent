//
//  AppController+Actions.m
//  ClearGent
//
//  所有「动手」的入口：废纸篓若干种清理、白名单、撤销、卸载、Finder 定位。
//  每个 handle* 都对应界面来的一类请求，回包统一走 reply:payload:。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"
#import <CoreServices/CoreServices.h>

@implementation AppController (Actions)

- (void)handleTrashInfo:(NSNumber *)ident {
    // 体积统计可能在后台遍历很大的废纸篓，不能卡住主线程；算完再回包
    [self refreshTrashStateWithCompletion:^{
        [self reply:ident payload:@{
            @"ok": @YES,
            @"count": @(self.lastKnownCount),
            @"size": @(self.lastKnownSize),
            @"exact": @(self.trashCountExact),
            @"needsPermission": @(!self.trashCountExact),
        }];
    }];
}

- (void)handleEmptyTrash:(NSNumber *)ident {
    BOOL ok = [self emptyTrashDirectly];
    if (!ok) ok = [self emptyTrashViaFinder];   // 没有 FDA 时交 Finder
    [self refreshTrashState];
    [self reply:ident payload:@{
        @"ok": @(ok),
        @"needsPermission": @(!self.trashCountExact),
        @"count": @(self.lastKnownCount),
        @"size": @(self.lastKnownSize),
    }];
}

- (void)handleHistory:(NSNumber *)ident {
    NSArray *log = [self readTrashLog];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *batch in log) {
        if (![batch isKindOfClass:[NSDictionary class]]) continue;
        NSArray *items = batch[@"items"];
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *entry in items) {
            NSString *p = entry[@"original"];
            if ([p isKindOfClass:[NSString class]]) [names addObject:p.lastPathComponent];
        }
        [out addObject:@{
            @"id": batch[@"id"] ?: @"",
            @"at": batch[@"at"] ?: @0,
            @"mode": batch[@"mode"] ?: @"orphan",
            @"count": @(items.count),
            @"names": names,
            @"undone": @(batch[@"undoneAt"] != nil),
        }];
        if (out.count >= 20) break;
    }
    [self reply:ident payload:@{@"ok": @YES, @"batches": out}];
}

- (void)handleWhitelist:(NSDictionary *)payload ident:(NSNumber *)ident {
    NSString *action = payload[@"action"];
    NSString *path = payload[@"path"];
    NSMutableArray *list = [[self whitelist] mutableCopy];

    if ([action isEqualToString:@"add"]) {
        if (![self isWhitelistablePath:path]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"路径不在允许范围内"}];
            return;
        }
        NSString *real = ACCanonicalTempPath(path);
        if (![list containsObject:real]) [list addObject:real];
        [self writeWhitelist:list];

        // 立刻从当前结果里拿掉，避免界面还留着已加白的项
        for (NSMutableDictionary *st in @[self.orphanState, self.junkState]) {
            NSMutableArray *kept = [NSMutableArray array];
            for (NSDictionary *item in st[@"items"]) {
                NSString *ip = item[@"path"];
                NSString *ireal = [ip isKindOfClass:[NSString class]]
                    ? ACCanonicalTempPath(ip) : ip;
                if (![ip isKindOfClass:[NSString class]]
                    || (![ip isEqualToString:real] && ![ireal isEqualToString:real])) {
                    [kept addObject:item];
                }
            }
            st[@"items"] = kept;
            st[@"count"] = @(kept.count);
        }
    } else if ([action isEqualToString:@"remove"]) {
        if ([path isKindOfClass:[NSString class]]) {
            [list removeObject:path];
            [list removeObject:[path stringByResolvingSymlinksInPath]];
        }
        [self writeWhitelist:list];
    }

    [self reply:ident payload:@{@"ok": @YES, @"whitelist": list}];
}

- (void)handleUndo:(NSString *)batchId ident:(NSNumber *)ident {
    if (![batchId isKindOfClass:[NSString class]] || batchId.length == 0) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"缺少批次号"}];
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *log = [[self readTrashLog] mutableCopy];
        NSInteger index = NSNotFound;
        for (NSInteger i = 0; i < (NSInteger)log.count; i++) {
            if ([log[i][@"id"] isEqualToString:batchId]) { index = i; break; }
        }
        if (index == NSNotFound) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self reply:ident payload:@{@"ok": @NO, @"error": @"找不到这条清理记录"}];
            });
            return;
        }

        NSMutableDictionary *batch = [log[index] mutableCopy];
        if (batch[@"undoneAt"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self reply:ident payload:@{@"ok": @NO, @"error": @"这条记录已经撤销过"}];
            });
            return;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *trashBase = [[NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]
                               stringByResolvingSymlinksInPath];
        NSMutableArray *results = [NSMutableArray array];
        NSInteger restored = 0;

        for (NSDictionary *entry in batch[@"items"]) {
            NSString *original = entry[@"original"];
            NSString *trashed = entry[@"trashed"];
            if (![original isKindOfClass:[NSString class]] ||
                ![trashed isKindOfClass:[NSString class]]) {
                [results addObject:@{@"path": original ?: @"", @"ok": @NO,
                                     @"error": @"记录缺少路径"}];
                continue;
            }
            if (![self isAllowedPath:original] &&
                ![self isTrustedTrashOriginalPath:original]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"原路径不在允许范围内"}];
                continue;
            }
            NSString *trashReal = [trashed stringByResolvingSymlinksInPath];
            if (![trashReal hasPrefix:[trashBase stringByAppendingString:@"/"]]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"废纸篓路径校验失败"}];
                continue;
            }
            if (![fm fileExistsAtPath:trashed]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"废纸篓中已不存在（可能已清空）"}];
                continue;
            }
            if ([fm fileExistsAtPath:original]) {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": @"原路径已存在，未覆盖"}];
                continue;
            }
            [fm createDirectoryAtPath:[original stringByDeletingLastPathComponent]
          withIntermediateDirectories:YES attributes:nil error:NULL];
            NSError *err = nil;
            if ([fm moveItemAtPath:trashed toPath:original error:&err]) {
                restored++;
                [results addObject:@{@"path": original, @"ok": @YES}];
            } else {
                [results addObject:@{@"path": original, @"ok": @NO,
                                     @"error": err.localizedDescription ?: @"恢复失败"}];
            }
        }

        if (restored > 0) {
            batch[@"undoneAt"] = @([[NSDate date] timeIntervalSince1970]);
            batch[@"undoneCount"] = @(restored);
            log[index] = batch;
            [self writeTrashLog:log];
        } else {
            DiagLog(@"撤销失败（批次 %@）：%@", batchId, results);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (restored > 0) {
                self.state[@"status"] = [NSString stringWithFormat:
                    @"已恢复 %ld 项 · 点「重新扫描」刷新列表", (long)restored];
            }
            [self refreshTrashState];
            [self reply:ident payload:@{
                @"ok": @(restored > 0),
                @"restored": @(restored),
                @"results": results,
                @"error": restored > 0 ? [NSNull null] : @"没有文件被恢复",
            }];
        });
    });
}

/* ---------------- 删除 ---------------- */

// 绝不把 ClearGent 自己移进废纸篓（包括同 bundle id 的副本）
- (BOOL)isSelfApplicationPath:(NSString *)path {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    NSString *real = ACCanonicalTempPath(path);
    NSString *selfPath = ACCanonicalTempPath([[NSBundle mainBundle] bundlePath]);
    if ([real isEqualToString:selfPath]) return YES;
    if (![real.lowercaseString hasSuffix:@".app"]) return NO;
    NSDictionary *info = ACReadAppInfo(real);
    NSString *bid = info[@"CFBundleIdentifier"];
    return [bid isKindOfClass:[NSString class]] &&
           [bid isEqualToString:[[NSBundle mainBundle] bundleIdentifier]];
}

// 路径来自各分区扫描器真实产出（缓存/残留/卸载/隐私/大文件）时直接信任。
// 扫描器负责业务安全筛选；原生护栏不再用一套更窄的目录规则把已展示的条目挡回去，
// 例如内容识别出的 /private/tmp/mg-speed、大文件页的目录/隐藏项/资源包、隐私页的 .zsh_history。
- (BOOL)isTrustedScannedPath:(NSString *)path {
    NSArray *states = @[
        self.orphanState ?: @{}, self.junkState ?: @{}, self.uninstallState ?: @{},
        self.usageState ?: @{}, self.startupState ?: @{}, self.largeState ?: @{},
        self.state ?: @{},
    ];
    return ACPathMatchesStateItems(path, states);
}

// 撤销时原路径已不在当前结果里，允许恢复历史清理日志里记录过的原路径。
- (BOOL)isTrustedTrashOriginalPath:(NSString *)path {
    return ACPathMatchesTrashLog(path, [self readTrashLog]);
}

- (BOOL)isAllowedPath:(NSString *)path {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    // 登录项用 loginitem:<名字> 作为标识；只允许当前扫描结果里真实列出的登记项
    if ([path hasPrefix:@"loginitem:"]) return [self isTrustedScannedPath:path];
    NSString *real = ACCanonicalTempPath(path);
    if ([self isSelfApplicationPath:real]) return NO;
    if ([self isTrustedScannedPath:real]) return YES;
    NSString *home = ACCanonicalTempPath(NSHomeDirectory());
    NSString *base = ACCanonicalTempPath([[home stringByAppendingPathComponent:@"Library"]
                      stringByResolvingSymlinksInPath]);
    if ([real hasPrefix:[base stringByAppendingString:@"/"]]) return YES;

    // 缓存扫描器（junk.py HOME_HIDDEN_CACHES）会列出主目录下的隐藏缓存目录，
    // 例如 ~/.npm/_cacache、~/.cache/babeldoc；下面的通用 home 规则出于保护
    // .ssh/.gnupg 的目的拒绝所有隐藏目录，因此这里按「已知缓存根」精确开口子。
    // 只认明确的缓存目录本身及其内部路径，不放开整个隐藏目录树。
    NSArray<NSString *> *knownHiddenCaches = @[
        @".unicom_monitor/trash",
        @".npm/_cacache",
        @".gradle/caches",
        @".cache/babeldoc",
        @".cache/huggingface",
    ];
    for (NSString *rel in knownHiddenCaches) {
        NSString *root = ACCanonicalTempPath([[home stringByAppendingPathComponent:rel]
                          stringByResolvingSymlinksInPath]);
        if ([real isEqualToString:root] ||
            [real hasPrefix:[root stringByAppendingString:@"/"]]) {
            return YES;
        }
    }

    // 临时目录扫描器（junk.py _scan_tmp）会列出 $TMPDIR 和 /private/tmp 的直接子级：
    // 旧安装包残渣（pip-unpack-* 等）以及视频/图片生成中间产物（*-frames、*-720、
    // *-profile-*、*-silent.mp4、*-build、*-test）。这里按同一命名口径放行，
    // 并额外确认是当前用户自己的文件、不在 IPC/锁/隐藏项范围内。
    NSMutableArray<NSString *> *tmpRoots = [NSMutableArray array];
    NSString *tmpEnv = [NSProcessInfo processInfo].environment[@"TMPDIR"];
    if (tmpEnv.length) {
        NSString *resolved = ACCanonicalTempPath(tmpEnv);
        if (resolved.length) [tmpRoots addObject:resolved];
    }
    NSString *sharedTmp = ACCanonicalTempPath(@"/private/tmp");
    if (sharedTmp.length && ![tmpRoots containsObject:sharedTmp]) {
        [tmpRoots addObject:sharedTmp];
    }
    for (NSString *root in tmpRoots) {
        NSString *rootPrefix = [root stringByAppendingString:@"/"];
        if (![real hasPrefix:rootPrefix]) continue;
        NSString *rest = [real substringFromIndex:rootPrefix.length];
        if (rest.length == 0 || [rest containsString:@"/"]) continue;
        if (!ACTmpChildNameAllowed(rest)) continue;
        // 只允许当前用户自己的临时文件；撤销恢复时原路径可能已不存在，此时按名字放行
        NSDictionary *attrs = [[NSFileManager defaultManager]
            attributesOfItemAtPath:real error:NULL];
        NSNumber *owner = attrs[NSFileOwnerAccountID];
        if (owner && owner.unsignedIntValue != getuid()) continue;
        return YES;
    }

    // 大文件：$HOME 下的普通文件（其余隐藏目录一律不碰：.ssh / .gnupg / .git 都在里面）。
    // 只放行「文件」，不放行目录 —— 大文件列表里不会有目录，避免有人构造请求整目录删。
    NSString *homePrefix = [home stringByAppendingString:@"/"];
    if ([real hasPrefix:homePrefix]) {
        NSString *rel = [real substringFromIndex:homePrefix.length];
        NSString *first = [rel componentsSeparatedByString:@"/"].firstObject;
        BOOL hidden = [first hasPrefix:@"."];
        BOOL isDir = NO;
        NSFileManager *fm = [NSFileManager defaultManager];
        BOOL exists = [fm fileExistsAtPath:real isDirectory:&isDir];
        // 撤销时原路径已经不存在，这时看父目录是否还在，且只放行「文件」语义的路径
        BOOL parentDir = NO;
        [fm fileExistsAtPath:[real stringByDeletingLastPathComponent] isDirectory:&parentDir];
        if (!hidden && ![real.lowercaseString hasSuffix:@".app"] &&
            (exists ? !isDir : parentDir)) {
            return YES;
        }
    }

    // 卸载：只允许应用程序包本体（/Applications 与 ~/Applications）
    if (![real.lowercaseString hasSuffix:@".app"]) return NO;
    NSString *systemApps = [@"/Applications" stringByAppendingString:@"/"];
    NSString *userApps = [[[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]
                           stringByResolvingSymlinksInPath] stringByAppendingString:@"/"];
    if (![real hasPrefix:systemApps] && ![real hasPrefix:userApps]) return NO;

    // 绝不把本应用自己移进废纸篓
    NSDictionary *info = ACReadAppInfo(real);
    NSString *bid = info[@"CFBundleIdentifier"];
    if ([bid isKindOfClass:[NSString class]] &&
        [bid isEqualToString:[[NSBundle mainBundle] bundleIdentifier]]) {
        return NO;
    }
    return YES;
}

- (void)handleTrash:(NSArray *)paths
     allowProtected:(BOOL)allowProtected
              ident:(NSNumber *)ident {
    if (![paths isKindOfClass:[NSArray class]] || paths.count == 0) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"没有选中项"}];
        return;
    }

    // 只读项（如 /Library 下的全局启动项）只展示，原生侧直接拒绝删除。
    NSMutableSet<NSString *> *readOnlyPaths = [NSMutableSet set];
    for (NSDictionary *it in self.state[@"items"]) {
        if ([it isKindOfClass:[NSDictionary class]] &&
            [it[@"readOnly"] boolValue] &&
            [it[@"path"] isKindOfClass:[NSString class]]) {
            [readOnlyPaths addObject:it[@"path"]];
        }
    }
    for (id p in paths) {
        if ([p isKindOfClass:[NSString class]] && [readOnlyPaths containsObject:p]) {
            [self reply:ident payload:@{
                @"ok": @NO,
                @"error": @"其中包含只读的系统级启动项，ClearGent 不会删除它。",
            }];
            return;
        }
    }

    // 「建议保留」项（游戏存档/用户档案等）默认锁定，前端必须在用户显式解锁后
    // 带 ackProtected 才放行；原生侧再拦一道，避免被构造请求直接删除。
    NSMutableSet<NSString *> *protectedPaths = [NSMutableSet set];
    for (NSDictionary *it in self.state[@"items"]) {
        if ([it isKindOfClass:[NSDictionary class]] &&
            [it[@"risk"] isEqualToString:@"protected"] &&
            [it[@"path"] isKindOfClass:[NSString class]]) {
            [protectedPaths addObject:it[@"path"]];
        }
    }
    if (!allowProtected) {
        for (id p in paths) {
            if ([p isKindOfClass:[NSString class]] && [protectedPaths containsObject:p]) {
                DiagLog(@"拒绝删除受保护项（未解锁）：%@", p);
                [self reply:ident payload:@{
                    @"ok": @NO,
                    @"error": @"其中包含默认锁定的「建议保留」项，请先在界面解锁后再删除。",
                }];
                return;
            }
        }
    } else {
        for (id p in paths) {
            if ([p isKindOfClass:[NSString class]] && [protectedPaths containsObject:p]) {
                NotifyLog(@"用户已解锁并删除建议保留项：%@", p);
                DiagLog(@"用户确认解锁后删除 protected 项：%@", p);
            }
        }
    }

    NSString *activeMode = self.mode ?: @"orphan";
    self.selfTrashAt = [[NSDate date] timeIntervalSince1970];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *out = [self trashPathsSync:paths mode:activeMode];
        NSArray *results = out[@"results"];
        NSArray *removed = out[@"removed"];
        NSNumber *batchId = out[@"batchId"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self.selfTrashAt = [[NSDate date] timeIntervalSince1970];
            if (removed.count) {
                NSMutableArray *kept = [NSMutableArray array];
                for (NSDictionary *item in self.state[@"items"]) {
                    NSString *itemPath = item[@"path"];
                    if ([removed containsObject:itemPath]) continue;
                    // 复合目录虚拟项：成员文件全部移入废纸篓后，父项也从列表消失
                    NSArray *members = [item[@"memberPaths"] isKindOfClass:[NSArray class]]
                        ? item[@"memberPaths"] : nil;
                    if (members.count) {
                        BOOL allGone = YES;
                        for (NSString *mp in members) {
                            if (![removed containsObject:mp]) { allGone = NO; break; }
                        }
                        if (allGone) continue;
                    }
                    [kept addObject:item];
                }
                self.state[@"items"] = kept;
                self.state[@"count"] = @(kept.count);
                self.state[@"status"] = [NSString stringWithFormat:
                    @"列表已更新 · 剩 %ld 项", (long)kept.count];
                // 自己删的东西不该再弹「刚被删除」提示
                [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
                [self saveScanCacheForMode:activeMode];
            }
            [self reply:ident payload:@{@"ok": @YES,
                                        @"results": results,
                                        @"removed": @(removed.count),
                                        @"batchId": batchId}];
            [self updateStatusItem];
        });
    });
}

/* ---------------- 应用图标 ---------------- */

// 按需把 .app 的图标渲染成 64px PNG（data URL）：状态文件里不塞二进制，
// 前端取回后自己缓存，切回列表时不再请求。
- (void)handleAppIcon:(NSString *)path ident:(NSNumber *)ident {
    if (![path isKindOfClass:[NSString class]] || path.length == 0 ||
        ![path.lowercaseString hasSuffix:@".app"]) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }
    NSString *cached = self.iconCache[path];
    if (cached.length) {
        [self reply:ident payload:@{@"ok": @YES, @"dataURL": cached}];
        return;
    }

    NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:path];
    if (!icon) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:64
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *ctx = rep ? [NSGraphicsContext graphicsContextWithBitmapImageRep:rep] : nil;
    if (!ctx) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }

    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];
    [icon drawInRect:NSMakeRect(0, 0, 64, 64)
            fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver
            fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];

    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png.length) {
        [self reply:ident payload:@{@"ok": @NO}];
        return;
    }
    NSString *dataURL = [@"data:image/png;base64,"
        stringByAppendingString:[png base64EncodedStringWithOptions:0]];
    self.iconCache[path] = dataURL;
    [self reply:ident payload:@{@"ok": @YES, @"dataURL": dataURL}];
}

/* ---------------- 卸载 ---------------- */

// 正常退出；超时后再强制结束，避免删掉仍在运行的 .app 后留下孤儿进程
- (void)quitApplicationWithBundleId:(NSString *)bundleId {
    if (![bundleId isKindOfClass:[NSString class]] || bundleId.length == 0) return;
    NSArray *running = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleId];
    if (!running.count) return;
    for (NSRunningApplication *app in running) {
        if (!app.terminated) [app terminate];
    }
    if ([self waitUntilAppExits:bundleId timeout:4.0]) return;
    for (NSRunningApplication *app in
         [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleId]) {
        [app forceTerminate];
    }
    [self waitUntilAppExits:bundleId timeout:3.0];
}

- (BOOL)waitUntilAppExits:(NSString *)bundleId timeout:(NSTimeInterval)seconds {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        BOOL alive = NO;
        for (NSRunningApplication *app in
             [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleId]) {
            if (!app.terminated) { alive = YES; break; }
        }
        if (!alive) return YES;
        usleep(120 * 1000);
    }
    return NO;
}

- (void)handleUninstall:(NSDictionary *)payload ident:(NSNumber *)ident {
    NSString *appPath = payload[@"appPath"];
    NSString *bundleId = payload[@"bundleId"];
    NSArray *rawExtras = payload[@"paths"];

    if (![appPath isKindOfClass:[NSString class]] || appPath.length == 0) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"缺少应用路径"}];
        return;
    }
    if (![appPath.lowercaseString hasSuffix:@".app"]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"只能卸载 .app 应用包"}];
        return;
    }
    if (![self isAllowedPath:appPath]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"这个位置的应用不允许卸载"}];
        return;
    }
    NSDictionary *info = ACReadAppInfo(appPath);
    NSString *realBid = info[@"CFBundleIdentifier"];
    if (![realBid isKindOfClass:[NSString class]]) realBid = @"";
    if ([realBid.lowercaseString hasPrefix:@"com.apple."]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"系统应用不允许卸载"}];
        return;
    }
    if ([bundleId isKindOfClass:[NSString class]] && bundleId.length &&
        ![realBid isEqualToString:bundleId]) {
        [self reply:ident payload:@{@"ok": @NO,
                                    @"error": @"应用信息已变化，请重新扫描后再试"}];
        return;
    }

    NSMutableArray *paths = [NSMutableArray arrayWithObject:appPath];
    if ([rawExtras isKindOfClass:[NSArray class]]) {
        for (id p in rawExtras) {
            if (![p isKindOfClass:[NSString class]] || ![(NSString *)p length]) continue;
            if ([p isEqualToString:appPath]) continue;
            [paths addObject:p];
        }
    }

    NSString *quitBid = realBid;
    self.selfTrashAt = [[NSDate date] timeIntervalSince1970];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self quitApplicationWithBundleId:quitBid];
        NSDictionary *out = [self trashPathsSync:paths mode:@"uninstall"];
        NSArray *removed = out[@"removed"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.selfTrashAt = [[NSDate date] timeIntervalSince1970];
            if ([removed containsObject:appPath]) {
                NSMutableArray *kept = [NSMutableArray array];
                for (NSDictionary *item in self.uninstallState[@"items"]) {
                    if (![removed containsObject:item[@"path"]]) [kept addObject:item];
                }
                self.uninstallState[@"items"] = kept;
                self.uninstallState[@"count"] = @(kept.count);
                self.uninstallState[@"status"] = [NSString stringWithFormat:
                    @"列表已更新 · 剩 %ld 个应用", (long)kept.count];
                [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
                [self saveScanCacheForMode:@"uninstall"];
            }
            [self reply:ident payload:@{
                @"ok": @YES,
                @"results": out[@"results"],
                @"removed": @(removed.count),
                @"batchId": out[@"batchId"],
                @"appRemoved": @([removed containsObject:appPath]),
            }];
            [self updateStatusItem];
            [self refreshTrashState];
        });
    });
}

- (BOOL)isRecentSelfTrash {
    if (self.selfTrashAt <= 0) return NO;
    return ([[NSDate date] timeIntervalSince1970] - self.selfTrashAt) < 6.0;
}

- (void)handleReveal:(NSString *)path ident:(NSNumber *)ident {
    if (![path isKindOfClass:[NSString class]] || path.length == 0 ||
        ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"路径不存在"}];
        return;
    }
    // 原生 Finder 定位，不经过 open 命令，无需额外授权
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
    [self reply:ident payload:@{@"ok": @YES}];
}



/// 废纸篓提示条上的「清理它的残留」：切到残留模式，把这个应用名/bundleId
/// 能对上的条目挑出来并勾上可安全清理的那些。
- (NSDictionary *)orphanFocusForItems:(NSArray *)items query:(NSDictionary *)query {
    NSString *bid = [query[@"bundleId"] lowercaseString] ?: @"";
    NSString *nm = [query[@"name"] lowercaseString] ?: @"";
    NSMutableArray *matched = [NSMutableArray array];
    NSMutableArray *safe = [NSMutableArray array];
    double bytes = 0;
    double safeBytes = 0;
    for (NSDictionary *item in items) {
        NSString *path = item[@"path"];
        if (![path isKindOfClass:[NSString class]]) continue;
        NSString *low = path.lowercaseString;
        BOOL hit = (bid.length && [low containsString:bid]) ||
                   (nm.length >= 2 && [low containsString:nm]);
        if (!hit) continue;
        double b = [item[@"sizeBytes"] doubleValue];
        bytes += b;
        [matched addObject:path];
        if ([item[@"risk"] isEqualToString:@"safe"]) {
            [safe addObject:path];
            safeBytes += b;
        }
    }
    return @{ @"paths": matched, @"select": safe,
              @"bytes": @(bytes), @"safeBytes": @(safeBytes),
              @"name": query[@"name"] ?: bid,
              @"orgToken": query[@"token"] ?: @0 };
}

- (void)focusOrphansForBundleId:(NSString *)bundleId name:(NSString *)name {
    NSString *bid = bundleId ?: @"";
    NSString *nm = name ?: @"";
    if (!bid.length && !nm.length) return;

    self.orphanQuery = @{ @"bundleId": bid, @"name": nm,
                          @"token": @([[NSDate date] timeIntervalSince1970]) };
    if (![self.mode isEqualToString:@"orphan"]) [self switchMode:@"orphan"];
    if (self.scanTask.isRunning) return;

    NSDictionary *focus = [self orphanFocusForItems:self.state[@"items"] query:self.orphanQuery];
    if ([(NSArray *)focus[@"paths"] count]) {
        self.state[@"focus"] = focus;
        self.state[@"status"] = [NSString stringWithFormat:
            @"找到 %lu 项与「%@」相关的残留，已勾选 %lu 项可安全清理",
            (unsigned long)[(NSArray *)focus[@"paths"] count], nm ?: bid,
            (unsigned long)[(NSArray *)focus[@"select"] count]];
        return;
    }

    // 缓存里没有就不硬凑：重扫一遍残留，扫完 pollState 会把焦点补回去
    self.state[@"focus"] = nil;
    self.state[@"status"] = [NSString stringWithFormat:@"正在重新扫描，找「%@」的残留…", nm ?: bid];
    [self startScan:nil mode:@"orphan"];
}

/// 导出当前视图的清单（CSV，带 BOM，Excel 直接可读）
- (void)handleExport:(NSNumber *)ident {
    NSArray *items = self.state[@"items"];
    if (![items isKindOfClass:[NSArray class]] || !items.count) {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"当前没有可导出的条目"}];
        return;
    }

    NSMutableString *csv = [NSMutableString stringWithString:
        @"名称,体积,体积(字节),风险,类型,模式,路径,这是什么\n"];
    for (NSDictionary *it in items) {
        NSString *name = it[@"name"] ?: @"";
        NSString *path = it[@"path"] ?: @"";
        NSString *kind = it[@"kind"] ?: @"";
        NSString *riskRaw = it[@"risk"] ?: @"";
        NSString *modeRaw = it[@"mode"] ?: self.mode ?: @"";
        NSDictionary *riskNames = @{@"safe": @"可安全清理", @"caution": @"需确认", @"protected": @"建议保留"};
        NSDictionary *modeNames = @{@"junk": @"缓存", @"orphan": @"残留", @"uninstall": @"卸载",
                                    @"usage": @"记录", @"large": @"大文件", @"startup": @"启动项"};
        NSString *risk = riskNames[riskRaw] ?: riskRaw;
        NSString *mode = modeNames[modeRaw] ?: modeRaw;
        NSString *desc = it[@"whatItIs"] ?: @"";
        double bytes = [it[@"sizeBytes"] doubleValue];
        NSString *human = HumanSize((unsigned long long)bytes);

        NSArray *cols = @[name, human, [NSString stringWithFormat:@"%.0f", bytes],
                          risk, kind, mode, path, desc];
        NSMutableArray *quoted = [NSMutableArray array];
        for (NSString *c in cols) {
            NSString *v = [c stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
            [quoted addObject:[NSString stringWithFormat:@"\"%@\"", v]];
        }
        [csv appendFormat:@"%@\n", [quoted componentsJoinedByString:@","]];
    }

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyyMMdd-HHmm";
    NSString *name = [NSString stringWithFormat:@"ClearGent-清单-%@.csv",
                      [fmt stringFromDate:[NSDate date]]];
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *outPath = [dir stringByAppendingPathComponent:name];

    NSData *bom = [@"\xEF\xBB\xBF" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *data = [NSMutableData dataWithData:bom];
    [data appendData:[csv dataUsingEncoding:NSUTF8StringEncoding]];
    NSError *err = nil;
    if (![data writeToFile:outPath options:NSDataWritingAtomic error:&err]) {
        [self reply:ident payload:@{@"ok": @NO,
                                    @"error": err.localizedDescription ?: @"写入失败"}];
        return;
    }
    [self reply:ident payload:@{@"ok": @YES, @"path": outPath}];
}


/* ---------------- 苹果菜单「最近使用的项目」 ---------------- */

/* 苹果菜单这一份「最近使用的项目」由 lsd 从
   `~/Library/Application Support/com.apple.sharedfilelist/` 下的
   `com.apple.LSSharedFileList.Recent*.sfl3` 读出来再画进菜单。

   这个目录被 TCC 锁成「能读、不能列目录、也不能写」，主进程里
   NSFileManager 连 fileExistsAtPath 都拿不到结果，但 App 拉起的 python 子进程
   能读到——实测就是这样。所以清空走 python：搬进废纸篓，再让 lsd 重载。
   macOS 15 上 LSSharedFileList 私有接口已失效（建对象成功、快照恒 0 项）。 */

- (NSInteger)runUsageCLI:(NSString *)flag {
    NSString *usage = [[[NSBundle mainBundle] resourcePath]
                       stringByAppendingPathComponent:@"app/usage.py"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:usage]) return 0;

    NSString *pythonPath = ACPythonInterpreterPath();
    if (!pythonPath) return 0;
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = pythonPath;
    task.arguments = @[usage, flag];
    task.environment = @{ @"PATH": @"/usr/bin:/bin:/usr/sbin:/sbin",
                          @"HOME": NSHomeDirectory(),
                          @"LANG": @"en_US.UTF-8",
                          @"PYTHONDONTWRITEBYTECODE": @"1" };
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [task launch];
        [task waitUntilExit];
    } @catch (NSException *exc) {
        DiagLog(@"最近项目：python 启动失败 %@", exc.reason);
        return 0;
    }
    NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
    NSString *out = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return (NSInteger)[out integerValue];
}

- (NSInteger)recentItemsCount {
    return [self runUsageCLI:@"--count-recent"];
}

- (NSInteger)clearRecentItemsMenu {
    NSInteger removed = [self runUsageCLI:@"--clear-recent"];
    DiagLog(@"清空最近使用的项目：python 报告移除 %ld", (long)removed);
    return removed;
}

@end
