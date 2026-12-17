//
//  AppController+Whitelist.m
//  ClearGent
//
//  白名单与清理日志：读写名单、清理记录追加、可否加入名单的判定。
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

@implementation AppController (Whitelist)

- (NSArray *)whitelist {
    NSData *data = [NSData dataWithContentsOfFile:WhitelistPath()];
    if (!data.length) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:[NSArray class]] ? obj : @[];
}

- (void)writeWhitelist:(NSArray *)list {
    NSData *data = [NSJSONSerialization dataWithJSONObject:list options:0 error:NULL];
    if (data) [data writeToFile:WhitelistPath() atomically:YES];
}

- (NSArray *)readTrashLog {
    NSData *data = [NSData dataWithContentsOfFile:TrashLogPath()];
    if (!data.length) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:[NSArray class]] ? obj : @[];
}

- (void)writeTrashLog:(NSArray *)log {
    NSData *data = [NSJSONSerialization dataWithJSONObject:log options:0 error:NULL];
    if (data) [data writeToFile:TrashLogPath() atomically:YES];
}

- (NSString *)appendTrashBatch:(NSArray *)items mode:(NSString *)mode {
    if (!items.count) return nil;
    NSMutableArray *log = [[self readTrashLog] mutableCopy];
    NSString *batchId = [NSString stringWithFormat:@"%.0f-%u",
                         [[NSDate date] timeIntervalSince1970] * 1000,
                         arc4random_uniform(1000000)];
    NSDictionary *batch = @{
        @"id": batchId,
        @"at": @([[NSDate date] timeIntervalSince1970]),
        @"mode": mode ?: @"orphan",
        @"items": items,
    };
    [log insertObject:batch atIndex:0];
    if (log.count > 100) {
        [log removeObjectsInRange:NSMakeRange(100, log.count - 100)];
    }
    [self writeTrashLog:log];
    return batchId;
}

- (BOOL)isWhitelistablePath:(NSString *)path {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    if ([self isSelfApplicationPath:path]) return NO;
    if (![self isAllowedPath:path]) return NO;
    // 只要确实是当前扫描结果里的条目（含已知隐藏缓存、大文件等），都允许加入白名单。
    if ([self isTrustedScannedPath:path]) return YES;
    NSString *real = ACCanonicalTempPath(path);
    NSString *base = ACCanonicalTempPath([[NSHomeDirectory() stringByAppendingPathComponent:@"Library"]
                      stringByResolvingSymlinksInPath]);
    if (real.length > base.length + 1 && ![real isEqualToString:base]) return YES;

    // 1.6.5 起缓存扫描也会列出 $TMPDIR 与 /private/tmp 的直接子级；
    // isAllowedPath 已校验过命名口径、跳过列表与当前用户归属，这里放行这些临时子级。
    NSMutableArray<NSString *> *tmpRoots = [NSMutableArray array];
    NSString *tmpEnv = [NSProcessInfo processInfo].environment[@"TMPDIR"];
    if (tmpEnv.length) {
        NSString *r = ACCanonicalTempPath(tmpEnv);
        if (r.length && ![tmpRoots containsObject:r]) [tmpRoots addObject:r];
    }
    NSString *shared = ACCanonicalTempPath(@"/private/tmp");
    if (shared.length && ![tmpRoots containsObject:shared]) [tmpRoots addObject:shared];
    for (NSString *root in tmpRoots) {
        NSString *prefix = [root stringByAppendingString:@"/"];
        if (![real hasPrefix:prefix]) continue;
        NSString *rest = [real substringFromIndex:prefix.length];
        if (rest.length > 0 && ![rest containsString:@"/"]) return YES;
    }
    return NO;
}

@end
