//
//  AppController+Web.m
//  ClearGent
//
//  WebKit 两侧：自定义 cleargent:// 协议、脚本消息、界面回包。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"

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

/* ---------------- JS ↔ 原生 ---------------- */

- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *body = [message.body isKindOfClass:[NSDictionary class]] ? message.body : @{};
    NSNumber *ident = body[@"id"];
    NSString *path = body[@"path"] ?: @"";
    NSDictionary *payload = [body[@"body"] isKindOfClass:[NSDictionary class]] ? body[@"body"] : @{};

    if ([path isEqualToString:@"/api/state"]) {
        NSString *want = payload[@"mode"];
        if ([want isKindOfClass:[NSString class]] && ![want isEqualToString:self.mode] &&
            !(self.scanTask && self.scanTask.isRunning)) {
            [self switchMode:want];
        }
        NSMutableDictionary *out = [self.state mutableCopy];
        out[@"whitelist"] = [self whitelist];
        [self reply:ident payload:out];
    } else if ([path isEqualToString:@"/api/mode"]) {
        NSString *want = payload[@"mode"];
        if (self.scanTask && self.scanTask.isRunning) {
            [self reply:ident payload:@{@"ok": @NO, @"error": @"扫描进行中，暂不能切换"}];
        } else {
            [self switchMode:want];
            NSMutableDictionary *out = [self.state mutableCopy];
            out[@"whitelist"] = [self whitelist];
            [self reply:ident payload:out];
        }
    } else if ([path isEqualToString:@"/api/scan"]) {
        [self startScan:ident mode:payload[@"mode"] ?: self.mode];
    } else if ([path isEqualToString:@"/api/trash"]) {
        [self handleTrash:payload[@"paths"] ident:ident];
    } else if ([path isEqualToString:@"/api/uninstall"]) {
        [self handleUninstall:payload ident:ident];
    } else if ([path isEqualToString:@"/api/appicon"]) {
        [self handleAppIcon:payload[@"path"] ident:ident];
    } else if ([path isEqualToString:@"/api/reveal"]) {
        [self handleReveal:payload[@"path"] ident:ident];
    } else if ([path isEqualToString:@"/api/trashInfo"]) {
        [self handleTrashInfo:ident];
    } else if ([path isEqualToString:@"/api/emptyTrash"]) {
        [self handleEmptyTrash:ident];
    } else if ([path isEqualToString:@"/api/undo"]) {
        [self handleUndo:payload[@"batchId"] ident:ident];
    } else if ([path isEqualToString:@"/api/history"]) {
        [self handleHistory:ident];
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
        [self.state removeObjectForKey:@"pending"];
        [self reply:ident payload:@{@"ok": @YES}];
    } else if ([path isEqualToString:@"/api/ping"]) {
        [self reply:ident payload:@{@"ok": @YES}];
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

/* ---------------- 扫描 ---------------- */

@end
