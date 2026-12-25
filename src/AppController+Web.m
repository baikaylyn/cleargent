//
//  AppController+Web.m
//  ClearGent
//
//  WebKit 两侧：自定义 cleargent:// 协议、脚本消息、界面回包。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACFormat.h"

@implementation AppController (Web)

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSURL *url = task.request.URL;
    NSString *rel = url.path;
    if (rel.length <= 1) rel = @"/index.html";
    if ([rel containsString:@".."]) {
        [task didFailWithError:[NSError errorWithDomain:@"cleargent" code:403 userInfo:nil]];
        return;
    }
    NSString *file = [self.webDir stringByAppendingPathComponent:rel];
    NSData *data = [NSData dataWithContentsOfFile:file];
    if (!data) {
        [task didFailWithError:[NSError errorWithDomain:@"cleargent" code:404 userInfo:nil]];
        return;
    }
    NSURLResponse *resp = [[NSURLResponse alloc] initWithURL:url
                                                    MIMEType:MimeForPath(file)
                                       expectedContentLength:(NSInteger)data.length
                                            textEncodingName:@"utf-8"];
    [task didReceiveResponse:resp];
    [task didReceiveData:data];
    [task didFinish];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {
    // 无需处理
}

/* ---------------- 原生对话框（JS 的 alert/confirm 兜底） ---------------- */

- (void)webView:(WKWebView *)webView
    runJavaScriptConfirmPanelWithMessage:(NSString *)message
                        initiatedByFrame:(WKFrameInfo *)frame
                       completionHandler:(void (^)(BOOL))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"ClearGent";
    alert.informativeText = message;
    [alert addButtonWithTitle:@"确定"];
    [alert addButtonWithTitle:@"取消"];
    completionHandler([alert runModal] == NSAlertFirstButtonReturn);
}

- (void)webView:(WKWebView *)webView
    runJavaScriptAlertPanelWithMessage:(NSString *)message
                      initiatedByFrame:(WKFrameInfo *)frame
                     completionHandler:(void (^)(void))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"ClearGent";
    alert.informativeText = message;
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
    completionHandler();
}


/// 发给界面的状态负载：除当前页数据外，额外附上全局扫描态与进度。
/// 这样扫描中切换到其它页面查看时，顶栏仍能显示扫描进度/活动页签/中断入口。
- (NSMutableDictionary *)webStatePayloadForMode:(NSString *)mode {
    if ([mode isEqualToString:@"home"]) [self refreshHomeState];
    BOOL busy = [self isScanBusy];
    NSMutableDictionary *out = [[self stateForMode:mode] mutableCopy];
    out[@"whitelist"] = [self whitelist];
    out[@"batch"] = @(self.batchActive);
    out[@"scanActive"] = @(busy);
    out[@"scanMode"] = busy ? (self.scanMode ?: @"") : @"";

    NSMutableDictionary *scanState = self.scanMode ? [self stateForMode:self.scanMode] : nil;
    double progress = scanState ? [scanState[@"progress"] doubleValue] : 0;
    out[@"scanProgress"] = @(progress);
    out[@"scanStatus"] = (scanState && scanState[@"status"]) ? scanState[@"status"] : @"";
    double percent = 0;
    if (busy) {
        if (self.batchActive) {
            NSArray *modes = @[@"orphan", @"junk", @"startup", @"uninstall", @"usage", @"large"];
            NSUInteger idx = [modes indexOfObject:self.scanMode ?: @""];
            if (idx == NSNotFound) idx = 0;
            percent = ((double)idx + MAX(0, MIN(1, progress))) / (double)modes.count;
        } else {
            percent = MAX(0, MIN(1, progress));
        }
    }
    out[@"scanPercent"] = @(percent);

    // 焦点应用由原生持有：状态被重载（换模式、重扫、前端手拉）后要补回去
    if (self.focusApp && [mode isEqualToString:@"uninstall"]) out[@"focus"] = self.focusApp;
    // 废纸篓提示条同理：切模式后也要还在（含「它的残留几项、多大」）
    if (self.pendingInfo) out[@"pending"] = self.pendingInfo;
    return out;
}

/* ---------------- JS ↔ 原生 ---------------- */

- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *body = [message.body isKindOfClass:[NSDictionary class]] ? message.body : @{};
    NSNumber *ident = body[@"id"];
    NSString *path = body[@"path"] ?: @"";
    NSDictionary *payload = [body[@"body"] isKindOfClass:[NSDictionary class]] ? body[@"body"] : @{};

    if ([path isEqualToString:@"/api/state"]) {
        NSString *want = payload[@"mode"];
        if ([want isKindOfClass:[NSString class]] && ![want isEqualToString:self.mode]) {
            [self switchMode:want];
        }
        [self reply:ident payload:[self webStatePayloadForMode:self.mode]];
    } else if ([path isEqualToString:@"/api/mode"]) {
        id want = payload[@"mode"];
        if (![want isKindOfClass:[NSString class]]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"无效的分区"}];
            return;
        }
        // 扫描期间允许切换分区查看；页面内的清理/卸载等操作由前端置灰、原生兜底拦截
        [self switchMode:want];
        [self reply:ident payload:[self webStatePayloadForMode:self.mode]];
    } else if ([path isEqualToString:@"/api/scan"]) {
        BOOL quick = [payload[@"quick"] boolValue];
        // 主页/单卡「重扫」：只更新那一页的数据，不把界面切走
        BOOL quiet = [payload[@"quiet"] boolValue];
        BOOL wasQuiet = self.quietScan;
        if (quiet) self.quietScan = YES;
        [self startScan:ident mode:payload[@"mode"] ?: self.mode quick:quick];
        self.quietScan = wasQuiet;
    } else if ([path isEqualToString:@"/api/scan/stop"]) {
        BOOL stopped = [self stopScan];
        [self reply:ident payload:@{@"ok": @YES, @"stopped": @(stopped)}];
    } else if ([path isEqualToString:@"/api/trash"]) {
        if ([self isScanBusy]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，已禁用清理操作；可先中断扫描"}];
        } else {
            [self handleTrash:payload[@"paths"]
               allowProtected:[payload[@"ackProtected"] boolValue]
                        ident:ident];
        }
    } else if ([path isEqualToString:@"/api/uninstall"]) {
        if ([self isScanBusy]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，已禁用卸载操作；可先中断扫描"}];
        } else {
            [self handleUninstall:payload ident:ident];
        }
    } else if ([path isEqualToString:@"/api/appicon"]) {
        [self handleAppIcon:payload[@"path"] ident:ident];
    } else if ([path isEqualToString:@"/api/reveal"]) {
        [self handleReveal:payload[@"path"] ident:ident];
    } else if ([path isEqualToString:@"/api/trashInfo"]) {
        [self handleTrashInfo:ident];
    } else if ([path isEqualToString:@"/api/emptyTrash"]) {
        if ([self isScanBusy]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，已禁用清空废纸篓；可先中断扫描"}];
        } else {
            [self handleEmptyTrash:ident];
        }
    } else if ([path isEqualToString:@"/api/clearRecentItems"]) {
        if ([self isScanBusy]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，已禁用清空最近项目；可先中断扫描"}];
        } else {
            NSInteger removed = [self clearRecentItemsMenu];
            [self reply:ident payload:@{@"ok": @YES, @"removed": @(removed),
                                        @"left": @([self recentItemsCount])}];
        }
    } else if ([path isEqualToString:@"/api/scanAll"]) {
        [self startScanAll:ident];
    } else if ([path isEqualToString:@"/api/focusOrphans"]) {
        [self focusOrphansForBundleId:payload[@"bundleId"] name:payload[@"name"]];
        NSMutableDictionary *out = [self.state mutableCopy];
        out[@"whitelist"] = [self whitelist];
        [self reply:ident payload:out];
    } else if ([path isEqualToString:@"/api/export"]) {
        [self handleExport:ident];
    } else if ([path isEqualToString:@"/api/undo"]) {
        if ([self isScanBusy]) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，已禁用撤销操作；可先中断扫描"}];
        } else {
            [self handleUndo:payload[@"batchId"] ident:ident];
        }
    } else if ([path isEqualToString:@"/api/history"]) {
        [self handleHistory:ident];
    } else if ([path isEqualToString:@"/api/spaceHistory"]) {
        // 只回前端要用的时间线，不带 snapshots（那是给下一次扫描做 diff 的原始快照）；
        // 前端最多展示最近 80 条，这里同步裁剪，避免每次轮询搬运越来越大的 JSON。
        NSData *data = [NSData dataWithContentsOfFile:SpaceHistoryPath()];
        id obj = data.length
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([obj isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *out = [obj mutableCopy];
            NSArray *entries = [out[@"entries"] isKindOfClass:[NSArray class]] ? out[@"entries"] : @[];
            if (entries.count > 80) entries = [entries subarrayWithRange:NSMakeRange(0, 80)];
            out[@"entries"] = entries;
            [out removeObjectForKey:@"snapshots"];
            [self reply:ident payload:out];
        } else {
            [self reply:ident payload:@{@"version": @1, @"entries": @[], @"latest": @{}}];
        }
    } else if ([path isEqualToString:@"/api/whitelist"]) {
        [self handleWhitelist:payload ident:ident];
    } else if ([path isEqualToString:@"/api/openSettings"]) {
        NSURL *url = [NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"];
        if (url) [[NSWorkspace sharedWorkspace] openURL:url];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/openTrash"]) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:
            [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]]];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/quit"]) {
        [self reply:ident payload:@{@"ok": @YES}];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    } else if ([path isEqualToString:@"/api/clearPending"]) {
        self.pendingInfo = nil;
        self.pendingQuery = nil;
        [self.state removeObjectForKey:@"pending"];
        [[NSFileManager defaultManager] removeItemAtPath:PendingPath() error:NULL];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/ping"]) {
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/drag"]) {
        // 网页判定「按在标题栏空白处」后发来，不需要回包
        [self handleWindowDragWithClicks:payload[@"clicks"]];
    } else {
        [self reply:ident payload:@{@"ok": @NO, @"error": @"未知接口"}];
    }
}

- (void)reply:(NSNumber *)ident payload:(id)payload {
    if (!ident) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!data) data = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSString *js = [NSString stringWithFormat:@"window.__nativeResolve(%@, %@)", ident, json];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.web evaluateJavaScript:js completionHandler:nil];
    });
}

/* ---------------- 自绘标题栏拖动 ---------------- */

// 窗口是 fullSizeContentView + 隐藏标题栏：原生只有最上面那条 28pt 能拖，
// 而界面里那排 66pt 的自绘标题栏（logo、页签、搜索框、重新扫描）全在 WebView 里。
//
// 不能用 performWindowDragWithEvent:。JS 的消息回到主线程时，那条 mouseDown
// 早已派发完毕，NSApp.currentEvent 已经是别的（甚至为空），系统拖窗会直接不响应。
// 所以自己接：记下按下时的鼠标位置与窗口原点，用本地事件监听跟住 dragged/up，
// 每帧把窗口原点平移同样的位移。松手即解绑，不会卡住。
static id gDragMonitor = nil;
static NSPoint gDragStartMouse;
static NSPoint gDragStartOrigin;

- (void)endManualWindowDrag {
    if (gDragMonitor) {
        [NSEvent removeMonitor:gDragMonitor];
        gDragMonitor = nil;
    }
}

- (void)beginManualWindowDrag {
    NSWindow *win = self.window;
    if (!win) return;
    [self endManualWindowDrag];

    gDragStartMouse = [NSEvent mouseLocation];       // 屏幕坐标，左下原点
    gDragStartOrigin = win.frame.origin;

    __weak AppController *weakSelf = self;
    gDragMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
                        (NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                        handler:^NSEvent *(NSEvent *e) {
        AppController *strongSelf = weakSelf;
        NSWindow *w = strongSelf.window;
        if (!w) return e;

        // 松手即停；万一 mouseUp 没送到（拖到别的应用上），按键状态也能兜住
        NSPoint cur = [NSEvent mouseLocation];
        BOOL released = (e.type == NSEventTypeLeftMouseUp) ||
                        ((NSEvent.pressedMouseButtons & 1) == 0);
        // 每帧都按光标当前位置落位（而不是累加旧位置），松手这一帧也一样，
        // 这样拖得快、中途丢帧时终点不会差几像素。
        [w setFrameOrigin:NSMakePoint(
            gDragStartOrigin.x + (cur.x - gDragStartMouse.x),
            gDragStartOrigin.y + (cur.y - gDragStartMouse.y))];
        if (released) [strongSelf endManualWindowDrag];
        return e;
    }];
}

- (void)handleWindowDragWithClicks:(NSNumber *)clicks {
    NSWindow *win = self.window;
    if (!win || !win.isVisible) return;

    NSInteger n = [clicks isKindOfClass:[NSNumber class]] ? clicks.integerValue : 1;
    if (n >= 2) {
        // 空白处双击 = 系统「双击标题栏」偏好（默认缩放，可改成最小化）
        NSString *action = [[NSUserDefaults standardUserDefaults]
                            stringForKey:@"AppleActionOnDoubleClick"];
        if ([action isEqualToString:@"Minimize"]) {
            [win performMiniaturize:nil];
        } else if ([action isEqualToString:@"None"]) {
            return;
        } else {
            [win zoom:nil];
        }
        return;
    }
    // 只有按着左键才起拖；快速点一下（消息到的时候已经松手）就当没拖，避免窗口跳位
    if (NSEvent.pressedMouseButtons & 1) [self beginManualWindowDrag];
}

/* ---------------- 扫描 ---------------- */

@end
