//
//  AppController+Update.m
//  ClearGent
//
//  手动检查更新。
//
//  只在用户点菜单里的「检查更新…」时才联网一次，平时不轮询、不上报，
//  保持 README 里「不联网」的口径；查到新版本也只给下载页，不自动装。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACFormat.h"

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

- (void)checkForUpdates:(id)sender {
    NSString *current = [[NSBundle mainBundle]
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0";

    NSURL *url = [NSURL URLWithString:
        @"https://api.github.com/repos/baikaylyn/cleargent/releases/latest"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 12;
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"ClearGent" forHTTPHeaderField:@"User-Agent"];

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf presentUpdateResult:data error:error current:current];
        });
    }];
    [task resume];
}

- (void)presentUpdateResult:(NSData *)data error:(NSError *)error current:(NSString *)current {
    [NSApp activateIgnoringOtherApps:YES];

    if (error || !data.length) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"检查更新失败";
        alert.informativeText = error.localizedDescription.length
            ? [NSString stringWithFormat:@"%@\n\n网络恢复后再试一次即可，不影响本地功能。",
                                         error.localizedDescription]
            : @"没有拿到 GitHub 的响应，网络恢复后再试一次即可。";
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
        return;
    }

    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSString *tag = [obj isKindOfClass:[NSDictionary class]] ? obj[@"tag_name"] : nil;
    NSString *page = [obj isKindOfClass:[NSDictionary class]] ? obj[@"html_url"] : nil;

    if (![tag isKindOfClass:[NSString class]] || !tag.length) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"检查更新失败";
        alert.informativeText = @"GitHub 返回的内容看不懂，稍后再试一次。";
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
        return;
    }

    if (ACCompareVersions(tag, current) <= 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = [NSString stringWithFormat:@"已是最新版本 %@", current];
        alert.informativeText = @"没有发现更新的版本。";
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"发现新版本 %@", tag];
    alert.informativeText = [NSString stringWithFormat:
        @"当前版本 %@。\n\n新版本不会自动安装，点「打开下载页」去 GitHub 取 DMG，"
        @"替换掉 /Applications 里的 ClearGent 即可，扫描缓存和设置都保留。", current];
    [alert addButtonWithTitle:@"打开下载页"];
    [alert addButtonWithTitle:@"稍后"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSURL *target = [NSURL URLWithString:
            [page isKindOfClass:[NSString class]] && page.length
                ? page
                : @"https://github.com/baikaylyn/cleargent/releases/latest"];
        [[NSWorkspace sharedWorkspace] openURL:target];
    }
}

@end
