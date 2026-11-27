//
//  ACFormat.m
//  ClearGent
//

#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import "ACFormat.h"
#import "ACSupport.h"

void NotifyLog(NSString *fmt, ...) {
    if (!DebugEnabled()) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *file = [AppSupportDir() stringByAppendingPathComponent:@"notify.log"];
    NSString *stamp = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                    dateStyle:NSDateFormatterNoStyle
                                                    timeStyle:NSDateFormatterMediumStyle];
    NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", stamp, line];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:file];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    } else {
        [entry writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}

void DiagLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *entry = [NSString stringWithFormat:@"[%@ pid=%d] %@\n",
                       [df stringFromDate:[NSDate date]], getpid(), line];

    NSString *file = [AppSupportDir() stringByAppendingPathComponent:@"diag.log"];
    NSData *data = [entry dataUsingEncoding:NSUTF8StringEncoding];
    NSFileManager *fm = [NSFileManager defaultManager];

    // 超过 512 KB 就砍掉前一半，避免长跑把盘写满
    NSDictionary *attrs = [fm attributesOfItemAtPath:file error:NULL];
    if ([attrs fileSize] > 512 * 1024) {
        NSData *old = [NSData dataWithContentsOfFile:file];
        if (old.length > 256 * 1024) {
            NSData *tail = [old subdataWithRange:
                            NSMakeRange(old.length - 256 * 1024, 256 * 1024)];
            [tail writeToFile:file atomically:YES];
        }
    }

    if (![fm fileExistsAtPath:file]) {
        [data writeToFile:file atomically:YES];
        return;
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:file];
    if (!fh) return;
    @try {
        [fh seekToEndOfFile];
        [fh writeData:data];
    } @catch (NSException *e) {
        // 写日志失败绝不能影响主流程
    } @finally {
        [fh closeFile];
    }
}

BOOL DebugEnabled(void) {
    static int cached = -1;
    if (cached < 0) {
        NSString *flag = [AppSupportDir() stringByAppendingPathComponent:@"DEBUG"];
        cached = [[NSFileManager defaultManager] fileExistsAtPath:flag] ? 1 : 0;
    }
    return cached == 1;
}

NSString *MenuBarSizeText(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    double v = bytes / 1024.0;
    NSArray *units = @[@"KB", @"MB", @"GB", @"TB"];
    NSUInteger i = 0;
    while (v >= 1024.0 && i < units.count - 1) { v /= 1024.0; i++; }
    NSString *num = v >= 100.0 ? [NSString stringWithFormat:@"%.0f", v]
                               : [NSString stringWithFormat:@"%.1f", v];
    return [NSString stringWithFormat:@"%@ %@", num, units[i]];
}

NSString *HumanSize(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    double v = bytes / 1024.0;
    NSArray *units = @[@"KB", @"MB", @"GB", @"TB"];
    NSUInteger i = 0;
    while (v >= 1024.0 && i < units.count - 1) { v /= 1024.0; i++; }
    return [NSString stringWithFormat:@"%.1f %@", v, units[i]];
}

NSString *const kShowWindowNotification = @"com.wilkins.cleargent.showWindow";

BOOL gBackgroundMode = NO;
