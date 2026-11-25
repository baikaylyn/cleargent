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
    if (![self isAllowedPath:path]) return NO;
    NSString *base = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library"]
                      stringByResolvingSymlinksInPath];
    NSString *real = [path stringByResolvingSymlinksInPath];
    return real.length > base.length + 1 && ![real isEqualToString:base];
}

@end
