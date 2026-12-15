//
//  ACTrashChanged.m
//  ClearGent
//
//  --trash-changed 模式：用 FSEvents 回放刚发生的事件拿到精确路径
//  （~/.Trash 不允许枚举，只能靠事件流拿路径，再直接读该路径）。
//

#import <Cocoa/Cocoa.h>
#import <CoreServices/CoreServices.h>
#import "ACTrashChanged.h"
#import "ACFormat.h"
#import "ACSupport.h"

static NSMutableArray<NSString *> *gTrashEvents = nil;

static void TrashEventCallback(ConstFSEventStreamRef stream, void *info, size_t count,
                               void *paths, const FSEventStreamEventFlags flags[],
                               const FSEventStreamEventId ids[]) {
    for (id path in (__bridge NSArray *)paths) {
        if ([path isKindOfClass:[NSString class]]) [gTrashEvents addObject:path];
    }
}

void HandleTrashChanged(void) {
    gTrashEvents = [NSMutableArray array];
    // 与主进程一致：主盘 + 各外置卷废纸篓都要回放，外置盘上删掉的 App 也能提示残留清理。
    NSArray<NSString *> *trashes = ACExistingTrashDirectories();
    if (trashes.count == 0) {
        NSString *mainTrash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
        trashes = @[mainTrash];
    }

    FSEventStreamRef stream = FSEventStreamCreate(NULL, TrashEventCallback, NULL,
        (__bridge CFArrayRef)trashes,
        FSEventsGetCurrentEventId() - 2000,   // 回放最近若干事件
        0.05,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer |
        kFSEventStreamCreateFlagUseCFTypes);
    if (!stream) return;

    FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
    if (!FSEventStreamStart(stream)) {
        FSEventStreamRelease(stream);
        return;
    }
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
    FSEventStreamStop(stream);
    FSEventStreamInvalidate(stream);
    FSEventStreamRelease(stream);

    // 事件按时间顺序返回，取最后一个符合条件的 .app
    NSString *candidate = nil;
    for (NSString *path in gTrashEvents) {
        NSString *name = path.lastPathComponent;
        if (![name.lowercaseString hasSuffix:@".app"]) continue;
        if ([name.lowercaseString containsString:@"agentclear"]) continue;
        if ([name.lowercaseString containsString:@"cleargent"]) continue;
        if ([name.lowercaseString containsString:@"orphansweep"]) continue;
        candidate = path;
    }
    if (!candidate) return;

    NSDictionary *info = ACReadAppInfo(candidate);
    NSString *display = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"]
                        ?: [candidate.lastPathComponent stringByDeletingPathExtension];
    NSString *bundleId = info[@"CFBundleIdentifier"] ?: @"";

    NSDictionary *payload = @{
        @"name": display,
        @"bundleId": bundleId,
        @"path": candidate,
        @"ts": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    [data writeToFile:PendingPath() atomically:YES];

    // 事件已落盘，后台常驻实例会自己读到；不再把主界面叫到前台
}

/* ---------------- 菜单栏动态图标 ---------------- */

// 注意：不要继承 NSImage 只覆盖 -drawInRect:。NSStatusBarButton 画 image 时走的是
// NSImageRep 路径，没有 rep 的自定义 NSImage 根本不会调用 -drawInRect:（表现为图标整个消失）。
