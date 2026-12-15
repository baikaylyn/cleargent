//
//  AppController+Update.m
//  ClearGent
//
//  更新检查与应用内安装。
//
//  - 启动后低频静默检查一次，之后最多每天一次；有新版只在菜单栏入口加红点，不弹窗。
//  - 用户确认后直接下载 Release 里的 DMG，校验版本与签名，再由独立的一次性
//    launchd 安装任务退出主程序、替换 /Applications 中的 App 并重新拉起。
//  - 不打开网页下载页；界面文案不展示仓库地址。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACFormat.h"
#import "ACSupport.h"
#import "ACMenuViews.h"

// 走网页跳转而不是 Releases API：匿名 API 在共享出口 IP 上容易触发 403 限流。
static NSString *const kACReleasesLatestPage =
    @"https://github.com/baikaylyn/cleargent/releases/latest";
static NSString *const kACDownloadBase =
    @"https://github.com/baikaylyn/cleargent/releases/download";
static NSString *const kACDefaultsLastCheck = @"ACUpdateLastCheckAt";
static NSString *const kACDefaultsTag = @"ACUpdateTag";
static NSString *const kACDefaultsAssetURL = @"ACUpdateAssetURL";
static NSString *const kACDefaultsAssetName = @"ACUpdateAssetName";
static NSString *const kACUpdaterLabel = @"com.wilkins.cleargent.updater";

@implementation AppController (Update)

static NSArray<NSNumber *> *ACVersionParts(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return @[];
    NSString *s = text.lowercaseString;
    if ([s hasPrefix:@"v"]) s = [s substringFromIndex:1];
    NSMutableArray<NSNumber *> *parts = [NSMutableArray array];
    for (NSString *piece in [s componentsSeparatedByString:@"."]) {
        NSInteger value = 0;
        NSScanner *scanner = [NSScanner scannerWithString:piece];
        if (![scanner scanInteger:&value]) break;
        [parts addObject:@(value)];
    }
    return parts;
}

/// a > b 返回 1，相等 0，a < b 返回 -1
static NSInteger ACCompareVersions(NSString *a, NSString *b) {
    NSArray<NSNumber *> *pa = ACVersionParts(a);
    NSArray<NSNumber *> *pb = ACVersionParts(b);
    NSUInteger n = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < n; i++) {
        NSInteger va = i < pa.count ? pa[i].integerValue : 0;
        NSInteger vb = i < pb.count ? pb[i].integerValue : 0;
        if (va != vb) return va > vb ? 1 : -1;
    }
    return 0;
}

static NSString *ACNormalizedVersion(NSString *tag) {
    NSString *s = [tag isKindOfClass:[NSString class]] ? tag : @"";
    if ([s.lowercaseString hasPrefix:@"v"]) s = [s substringFromIndex:1];
    return s;
}

- (NSString *)currentVersion {
    return [[NSBundle mainBundle]
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0";
}

#pragma mark - 自动检查与菜单状态

- (void)scheduleAutomaticUpdateCheck {
    [self loadCachedRelease];
    [self refreshUpdateRow];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self silentlyCheckForUpdatesIfStale];
    });

    // 常驻进程可能连续运行很久：每小时看一次是否已经超过 24 小时节流间隔。
    self.updateCheckTimer =
        [NSTimer scheduledTimerWithTimeInterval:3600
                                         repeats:YES
                                           block:^(__unused NSTimer *t) {
                                               [self silentlyCheckForUpdatesIfStale];
                                           }];
}

- (void)loadCachedRelease {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *tag = [defs stringForKey:kACDefaultsTag];
    NSString *url = [defs stringForKey:kACDefaultsAssetURL];
    if (!tag.length || !url.length) {
        self.latestRelease = nil;
        return;
    }
    if (ACCompareVersions(tag, [self currentVersion]) <= 0) {
        [self clearCachedRelease];
        return;
    }
    self.latestRelease = @{
        @"tag": tag,
        @"assetURL": url,
        @"assetName": [defs stringForKey:kACDefaultsAssetName] ?: @"",
    };
}

- (void)clearCachedRelease {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    [defs removeObjectForKey:kACDefaultsTag];
    [defs removeObjectForKey:kACDefaultsAssetURL];
    [defs removeObjectForKey:kACDefaultsAssetName];
    self.latestRelease = nil;
}

- (void)silentlyCheckForUpdatesIfStale {
    if (self.updateCheckInFlight || self.updateDownloadTask) return;
    NSTimeInterval last =
        [[NSUserDefaults standardUserDefaults] doubleForKey:kACDefaultsLastCheck];
    if (last > 0 && [[NSDate date] timeIntervalSince1970] - last < 24 * 3600) return;
    [self fetchReleaseManual:NO];
}

- (void)refreshUpdateRow {
    ACMenuRowView *row = (ACMenuRowView *)self.updateRow;
    if (![row isKindOfClass:[ACMenuRowView class]]) return;

    NSString *tag = self.latestRelease[@"tag"];
    if ([tag isKindOfClass:[NSString class]] && tag.length) {
        row.title = [NSString stringWithFormat:@"发现新版本 %@", ACNormalizedVersion(tag)];
        row.symbol = @"arrow.down.circle.fill";
        row.detail = nil;
        row.accentDot = YES;
    } else {
        row.title = @"检查更新…";
        row.symbol = @"arrow.down.circle";
        row.detail = nil;
        row.accentDot = NO;
    }
    [row setNeedsDisplay:YES];
}

#pragma mark - 手动检查

- (void)checkForUpdates:(id)sender {
    if (self.updateDownloadTask) {
        [NSApp activateIgnoringOtherApps:YES];
        [self.updateProgressAlert.window makeKeyAndOrderFront:nil];
        return;
    }
    if (self.latestRelease) {
        [self confirmAndDownloadRelease:self.latestRelease];
        return;
    }
    [self fetchReleaseManual:YES];
}

- (void)fetchReleaseManual:(BOOL)manual {
    if (self.updateCheckInFlight) return;
    self.updateCheckInFlight = YES;

    NSURL *url = [NSURL URLWithString:kACReleasesLatestPage];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 12;
    [req setValue:@"text/html" forHTTPHeaderField:@"Accept"];
    [req setValue:@"ClearGent" forHTTPHeaderField:@"User-Agent"];

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleReleaseResponse:data response:response error:error manual:manual];
        });
    }];
    [task resume];
}

- (void)handleReleaseResponse:(NSData *)data
                     response:(NSURLResponse *)response
                        error:(NSError *)error
                       manual:(BOOL)manual {
    self.updateCheckInFlight = NO;
    NSString *current = [self currentVersion];

    if (error || !data.length) {
        if (manual) {
            [self showUpdateAlertTitle:@"检查更新失败"
                               message:@"网络暂时不可用，请稍后再试；不影响本地清理功能。"];
        }
        return;
    }

    // 正常情况下 /releases/latest 会 302 到 /releases/tag/<tag>。
    NSURL *finalURL = response.URL;
    NSString *tag = nil;
    if ([finalURL.path containsString:@"/releases/tag/"]) {
        tag = finalURL.lastPathComponent;
    }
    if (![tag isKindOfClass:[NSString class]] || !tag.length || [tag isEqualToString:@"latest"]) {
        if (manual) {
            [self showUpdateAlertTitle:@"检查更新失败"
                               message:@"更新信息暂时无法识别，请稍后再试。"];
        }
        return;
    }

    [[NSUserDefaults standardUserDefaults]
        setDouble:[[NSDate date] timeIntervalSince1970]
           forKey:kACDefaultsLastCheck];

    if (ACCompareVersions(tag, current) <= 0) {
        [self clearCachedRelease];
        [self refreshUpdateRow];
        if (manual) {
            [self showUpdateAlertTitle:[NSString stringWithFormat:@"已是最新版本 %@", current]
                               message:@"没有发现更新的版本。"];
        }
        return;
    }

    NSString *version = ACNormalizedVersion(tag);
    NSString *assetName = [NSString stringWithFormat:@"ClearGent-%@.dmg", version];
    NSString *encodedTag =
        [tag stringByAddingPercentEncodingWithAllowedCharacters:
            [NSCharacterSet URLPathAllowedCharacterSet]] ?: tag;
    NSString *assetURL = [NSString stringWithFormat:@"%@/%@/%@",
                                                    kACDownloadBase, encodedTag, assetName];
    NSDictionary *release = @{
        @"tag": tag,
        @"assetURL": assetURL,
        @"assetName": assetName,
    };
    self.latestRelease = release;
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    [defs setObject:tag forKey:kACDefaultsTag];
    [defs setObject:assetURL forKey:kACDefaultsAssetURL];
    [defs setObject:assetName forKey:kACDefaultsAssetName];
    [self refreshUpdateRow];

    if (manual) [self confirmAndDownloadRelease:release];
}

- (void)showUpdateAlertTitle:(NSString *)title message:(NSString *)message {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = message;
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
}

#pragma mark - 下载

- (void)confirmAndDownloadRelease:(NSDictionary *)release {
    if (self.updateDownloadTask) {
        [NSApp activateIgnoringOtherApps:YES];
        [self.updateProgressAlert.window makeKeyAndOrderFront:nil];
        return;
    }

    NSString *version = ACNormalizedVersion(release[@"tag"]);
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"发现新版本 %@", version];
    alert.informativeText =
        @"将直接下载并安装新的 ClearGent。安装时会自动退出并重新打开，"
         "扫描记录、设置和清理历史都会保留。";
    [alert addButtonWithTitle:@"立即更新"];
    [alert addButtonWithTitle:@"稍后"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    [self downloadRelease:release];
}

- (void)downloadRelease:(NSDictionary *)release {
    NSString *urlString = release[@"assetURL"];
    NSURL *url = [NSURL URLWithString:urlString ?: @""];
    if (!url) {
        [self showUpdateAlertTitle:@"下载失败" message:@"安装包地址无效，请稍后再试。"];
        return;
    }

    NSString *version = ACNormalizedVersion(release[@"tag"]);
    NSString *preferredName = release[@"assetName"];

    __block BOOL canceled = NO;
    __block NSString *savedPath = nil;
    __block NSError *moveError = nil;

    NSURLSessionDownloadTask *task =
        [[NSURLSession sharedSession] downloadTaskWithURL:url
                                        completionHandler:^(NSURL *location,
                                                            NSURLResponse *response,
                                                            NSError *error) {
        if (canceled) return;

        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishDownloadModal];
                if (!canceled) {
                    [self showUpdateAlertTitle:@"下载失败"
                                       message:error.localizedDescription.length
                                                   ? error.localizedDescription
                                                   : @"网络中断，请稍后重试。"];
                }
            });
            return;
        }

        NSString *fileName = preferredName;
        if (![fileName isKindOfClass:[NSString class]] || !fileName.length) {
            fileName = [response suggestedFilename] ?: @"ClearGent-update.dmg";
        }
        NSString *dir = [AppSupportDir() stringByAppendingPathComponent:@"updates"];
        NSString *dest = [dir stringByAppendingPathComponent:fileName];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        [fm removeItemAtPath:dest error:NULL];

        NSError *moveErr = nil;
        if (![fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&moveErr]) {
            moveError = moveErr;
        } else {
            savedPath = dest;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self finishDownloadModal];
            if (canceled) return;
            if (moveError || !savedPath) {
                [self showUpdateAlertTitle:@"下载失败"
                                   message:moveError.localizedDescription.length
                                               ? moveError.localizedDescription
                                               : @"安装包保存失败，请检查磁盘空间后重试。"];
                return;
            }
            [self verifyAndInstallDMG:savedPath version:version];
        });
    }];

    self.updateDownloadTask = task;

    NSAlert *progress = [[NSAlert alloc] init];
    progress.messageText = [NSString stringWithFormat:@"正在下载 ClearGent %@", version];
    progress.informativeText = @"下载完成后会自动校验并安装，期间请保持网络畅通。";
    NSProgressIndicator *bar =
        [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 280, 18)];
    bar.minValue = 0;
    bar.maxValue = 1;
    bar.doubleValue = 0;
    progress.accessoryView = bar;
    [progress addButtonWithTitle:@"取消下载"];
    self.updateProgressAlert = progress;
    self.updateProgressBar = bar;

    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.1
                                                     repeats:YES
                                                       block:^(__unused NSTimer *t) {
        NSProgress *p = task.progress;
        if (p.totalUnitCount > 0 && p.completedUnitCount >= 0) {
            bar.indeterminate = NO;
            bar.doubleValue = (double)p.completedUnitCount / (double)p.totalUnitCount;
        } else {
            bar.indeterminate = YES;
            [bar startAnimation:nil];
        }
    }];

    [task resume];
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse modalResponse = [progress runModal];
    [timer invalidate];

    // 用户点「取消下载」时 runModal 以按钮返回；下载完成路径会先清空 alert 并 abortModal。
    if (modalResponse == NSAlertFirstButtonReturn && self.updateProgressAlert) {
        canceled = YES;
        [task cancel];
        self.updateDownloadTask = nil;
        self.updateProgressAlert = nil;
        self.updateProgressBar = nil;
    }
}

- (void)finishDownloadModal {
    self.updateDownloadTask = nil;
    if (self.updateProgressAlert) {
        [NSApp abortModal];
        self.updateProgressAlert = nil;
        self.updateProgressBar = nil;
    }
}

#pragma mark - 校验与安装

- (void)verifyAndInstallDMG:(NSString *)dmgPath version:(NSString *)version {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *checking = [[NSAlert alloc] init];
    checking.messageText = @"正在校验安装包…";
    checking.informativeText = @"会检查版本、签名和应用完整性，通过后才会退出当前版本。";
    NSProgressIndicator *spinner =
        [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 280, 18)];
    spinner.indeterminate = YES;
    [spinner startAnimation:nil];
    checking.accessoryView = spinner;

    NSModalSession session = [NSApp beginModalSessionForWindow:checking.window];
    [checking.window makeKeyAndOrderFront:nil];

    __block BOOL done = NO;
    __block BOOL verified = NO;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *mount = nil;
        NSString *appPath = [self mountAndVerifyDMG:dmgPath
                                            version:version
                                         mountPoint:&mount];
        if (mount) {
            [self runLaunchPath:@"/usr/bin/hdiutil"
                      arguments:@[@"detach", mount, @"-quiet"]
                         output:NULL];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            verified = appPath != nil;
            done = YES;
        });
    });

    while (!done) {
        NSModalResponse response = [NSApp runModalSession:session];
        if (response != NSModalResponseContinue) break;
        [[NSRunLoop currentRunLoop] runMode:NSModalPanelRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    [NSApp endModalSession:session];

    if (verified) {
        [self launchInstallerForDMG:dmgPath version:version];
    } else {
        [self showUpdateAlertTitle:@"安装包校验失败"
                           message:@"下载的文件可能已损坏或版本不匹配，请稍后重试。"];
    }
}

/// 同步挂载并校验；成功返回挂载卷内的 .app 路径，失败返回 nil。
- (NSString *)mountAndVerifyDMG:(NSString *)dmgPath
                        version:(NSString *)version
                     mountPoint:(NSString **)outMount {
    NSString *attachOutput = nil;
    NSInteger rc = [self runLaunchPath:@"/usr/bin/hdiutil"
                             arguments:@[@"attach", dmgPath,
                                         @"-nobrowse", @"-readonly", @"-plist"]
                                output:&attachOutput];
    if (rc != 0 || !attachOutput.length) return nil;

    NSDictionary *plist =
        [NSPropertyListSerialization propertyListWithData:
            [attachOutput dataUsingEncoding:NSUTF8StringEncoding]
                                                  options:0
                                                   format:NULL
                                                    error:NULL];
    NSString *mount = nil;
    for (id entity in plist[@"system-entities"]) {
        if ([entity isKindOfClass:[NSDictionary class]]) {
            NSString *candidate = entity[@"mount-point"];
            if ([candidate isKindOfClass:[NSString class]] && candidate.length) {
                mount = candidate;
                break;
            }
        }
    }
    if (!mount) return nil;
    if (outMount) *outMount = mount;

    NSArray *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:mount
                                                                            error:NULL];
    NSString *appPath = nil;
    for (NSString *name in contents) {
        if ([[name pathExtension] isEqualToString:@"app"]) {
            appPath = [mount stringByAppendingPathComponent:name];
            break;
        }
    }
    if (!appPath) return nil;

    NSString *infoPath = [appPath stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSString *bundledVersion = nil;
    NSInteger verRC = [self runLaunchPath:@"/usr/libexec/PlistBuddy"
                                arguments:@[@"-c",
                                            @"Print :CFBundleShortVersionString",
                                            infoPath]
                                   output:&bundledVersion];
    bundledVersion = [bundledVersion stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (verRC != 0 || ![bundledVersion isEqualToString:version]) return nil;

    NSInteger signRC = [self runLaunchPath:@"/usr/bin/codesign"
                                 arguments:@[@"--verify", appPath]
                                    output:NULL];
    if (signRC != 0) return nil;
    return appPath;
}

- (NSInteger)runLaunchPath:(NSString *)path
                 arguments:(NSArray<NSString *> *)arguments
                    output:(NSString **)output {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = path;
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;

    NSMutableData *data = [NSMutableData data];
    [[pipe fileHandleForReading] setReadabilityHandler:^(NSFileHandle *handle) {
        NSData *chunk = [handle availableData];
        if (chunk.length) [data appendData:chunk];
    }];

    @try {
        [task launch];
        [task waitUntilExit];
    } @catch (NSException *exception) {
        if (output) *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        return -1;
    }

    [[pipe fileHandleForReading] setReadabilityHandler:nil];
    if (output) *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return task.terminationStatus;
}

- (void)launchInstallerForDMG:(NSString *)dmgPath version:(NSString *)version {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dest = @"/Applications/ClearGent.app";

    // 替换 /Applications 里的条目需要的是 /Applications 目录写权限。
    if (![fm isWritableFileAtPath:@"/Applications"]) {
        [self openDMGForManualInstall:dmgPath];
        [self showUpdateAlertTitle:@"需要手动完成安装"
                           message:@"系统不允许直接替换应用，已打开安装窗口，请把 ClearGent 拖进「应用程序」文件夹。"];
        return;
    }

    NSString *support = AppSupportDir();
    NSString *scriptPath = [support stringByAppendingPathComponent:@"update-install.sh"];
    NSString *logPath = [support stringByAppendingPathComponent:@"update-install.log"];
    NSString *agentDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents"];
    NSString *updaterPlistPath =
        [agentDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.plist",
                                                                             kACUpdaterLabel]];

    NSString *templatePath = [[NSBundle mainBundle] pathForResource:@"update-install"
                                                             ofType:@"sh"];
    NSError *readError = nil;
    NSString *script = templatePath.length
        ? [NSString stringWithContentsOfFile:templatePath
                                    encoding:NSUTF8StringEncoding
                                       error:&readError]
        : nil;
    NSError *writeError = nil;
    [fm createDirectoryAtPath:agentDir withIntermediateDirectories:YES attributes:nil error:NULL];
    [script writeToFile:scriptPath
             atomically:YES
               encoding:NSUTF8StringEncoding
                  error:&writeError];
    if (!script || readError || writeError) {
        [self openDMGForManualInstall:dmgPath];
        [self showUpdateAlertTitle:@"无法启动安装程序"
                           message:@"安装脚本写入失败，已打开安装包，请手动拖入应用程序文件夹。"];
        return;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @(0755)} ofItemAtPath:scriptPath error:NULL];

    NSDictionary *plist = @{
        @"Label": kACUpdaterLabel,
        @"ProgramArguments": @[@"/bin/bash", scriptPath, dmgPath, version],
        @"RunAtLoad": @YES,
        @"LimitLoadToSessionType": @"Aqua",
        @"StandardOutPath": logPath,
        @"StandardErrorPath": logPath,
    };
    [plist writeToFile:updaterPlistPath atomically:YES];

    NSString *uid = [NSString stringWithFormat:@"%d", getuid()];
    [self runLaunchPath:@"/bin/launchctl"
              arguments:@[@"bootout",
                          [NSString stringWithFormat:@"gui/%@/%@", uid, kACUpdaterLabel]]
                 output:NULL];
    NSInteger loadRC = [self runLaunchPath:@"/bin/launchctl"
                                 arguments:@[@"bootstrap",
                                             [NSString stringWithFormat:@"gui/%@", uid],
                                             updaterPlistPath]
                                    output:NULL];
    if (loadRC != 0) {
        loadRC = [self runLaunchPath:@"/bin/launchctl"
                           arguments:@[@"load", updaterPlistPath]
                              output:NULL];
    }
    if (loadRC != 0) {
        [self openDMGForManualInstall:dmgPath];
        [self showUpdateAlertTitle:@"无法自动安装"
                           message:@"安装服务启动失败，已打开安装包，请手动拖入应用程序文件夹。"];
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [NSApp terminate:nil];
    });
}

- (void)openDMGForManualInstall:(NSString *)dmgPath {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dmgPath]];
}

@end
