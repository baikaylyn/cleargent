//
//  ACSupport.m
//  ClearGent
//
//  路径与 MIME 辅助，实现逐字未改；仅去掉文件级 static。
//

#import "ACSupport.h"
#import <CoreServices/CoreServices.h>
#import <dirent.h>
#import <sys/stat.h>
#import <string.h>
#import <limits.h>

NSString *MimeForPath(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"html"] || [ext isEqualToString:@"htm"]) return @"text/html";
    if ([ext isEqualToString:@"css"]) return @"text/css";
    if ([ext isEqualToString:@"js"]) return @"text/javascript";
    if ([ext isEqualToString:@"svg"]) return @"image/svg+xml";
    if ([ext isEqualToString:@"png"]) return @"image/png";
    if ([ext isEqualToString:@"json"]) return @"application/json";
    return @"application/octet-stream";
}

static unsigned long long ACLocalSizeBytes(const char *path) {
    struct stat st;
    if (!path || lstat(path, &st) != 0) return 0;
    if (!S_ISDIR(st.st_mode)) return (unsigned long long)st.st_size;
    DIR *dir = opendir(path);
    if (!dir) return 0;
    unsigned long long total = 0;
    size_t plen = strlen(path);
    struct dirent *ent;
    while ((ent = readdir(dir))) {
        const char *name = ent->d_name;
        if (name[0] == '.' && (name[1] == '\0' || (name[1] == '.' && name[2] == '\0'))) continue;
        size_t nlen = strlen(name);
        if (plen + 1 + nlen >= PATH_MAX) continue;
        char child[PATH_MAX];
        memcpy(child, path, plen);
        child[plen] = '/';
        memcpy(child + plen + 1, name, nlen + 1);
        struct stat cst;
        if (lstat(child, &cst) == 0) {
            if (S_ISDIR(cst.st_mode)) total += ACLocalSizeBytes(child);
            else total += (unsigned long long)cst.st_size;
        }
    }
    closedir(dir);
    return total;
}

// 快速递归求文件/目录体积（POSIX 遍历，不创建 Foundation 字典；调用方放到后台线程）
unsigned long long ACPathSizeBytes(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return 0;
    return ACLocalSizeBytes(path.fileSystemRepresentation);
}

NSString *ACCanonicalTempPath(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return path;
    NSString *p = [path stringByResolvingSymlinksInPath];
    if ([p isEqualToString:@"/private/tmp"]) return @"/tmp";
    if ([p hasPrefix:@"/private/tmp/"]) {
        return [@"/tmp" stringByAppendingString:[p substringFromIndex:@"/private/tmp".length]];
    }
    return p;
}

// 路径是否属于各扫描状态实际列出的条目（items[].path 或卸载 residuals[].path）
BOOL ACPathMatchesStateItems(NSString *path, NSArray *states) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    if ([path hasPrefix:@"virtual:"]) return NO;   // 虚拟汇总标识不是文件路径，不授予删除信任
    NSString *target = ACCanonicalTempPath(path);
    for (NSDictionary *st in states) {
        if (![st isKindOfClass:[NSDictionary class]]) continue;
        NSArray *items = st[@"items"];
        if (![items isKindOfClass:[NSArray class]]) continue;
        for (NSDictionary *it in items) {
            if (![it isKindOfClass:[NSDictionary class]]) continue;
            // 只作汇总说明的虚项（例如未确认备份的快照汇总）不授予删除信任
            if ([it[@"summaryOnly"] boolValue]) continue;
            NSString *ip = it[@"path"];
            if ([ip isKindOfClass:[NSString class]] && ![ip hasPrefix:@"virtual:"] &&
                [ACCanonicalTempPath(ip) isEqualToString:target]) return YES;
            // 复合目录拆分出的虚拟项：信任它列出的真实成员文件路径
            NSArray *members = it[@"memberPaths"];
            if ([members isKindOfClass:[NSArray class]]) {
                for (id mp in members) {
                    if ([mp isKindOfClass:[NSString class]] &&
                        [ACCanonicalTempPath(mp) isEqualToString:target]) return YES;
                }
            }
            NSArray *residuals = it[@"residuals"];
            if ([residuals isKindOfClass:[NSArray class]]) {
                for (NSDictionary *r in residuals) {
                    if (![r isKindOfClass:[NSDictionary class]]) continue;
                    NSString *rp = r[@"path"];
                    if ([rp isKindOfClass:[NSString class]] &&
                        [ACCanonicalTempPath(rp) isEqualToString:target]) return YES;
                }
            }
        }
    }
    return NO;
}

// 路径是否曾出现在清理记录的原路径里（撤销时用）
BOOL ACPathMatchesTrashLog(NSString *path, NSArray *batches) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    NSString *target = ACCanonicalTempPath(path);
    for (NSDictionary *batch in batches) {
        if (![batch isKindOfClass:[NSDictionary class]]) continue;
        NSArray *items = batch[@"items"];
        if (![items isKindOfClass:[NSArray class]]) continue;
        for (NSDictionary *entry in items) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            NSString *original = entry[@"original"];
            if ([original isKindOfClass:[NSString class]] &&
                [ACCanonicalTempPath(original) isEqualToString:target]) return YES;
        }
    }
    return NO;
}

BOOL ACTmpChildNameAllowed(NSString *name) {
    if (![name isKindOfClass:[NSString class]] || name.length == 0) return NO;
    if ([name hasPrefix:@"."]) return NO;
    NSString *low = name.lowercaseString;
    if ([low hasSuffix:@".sock"] || [low hasSuffix:@".lock"]) return NO;
    NSArray<NSString *> *skipPrefixes = @[
        @"aha_sbox_ipc_", @"workbuddy-sandbox-", @"com.apple.launchd.",
        @"tmp-mount-", @".sboxlib_", @".wine-", @"EditorSdk_",
    ];
    for (NSString *p in skipPrefixes) {
        if ([low hasPrefix:p.lowercaseString]) return NO;
    }
    // 旧安装包 / 解包残渣（与 junk.py TMP_PREFIXES 一致）
    NSArray<NSString *> *installerPrefixes = @[
        @"pip-unpack-", @"pip-build-", @"pip-install-", @"com.microsoft.",
    ];
    for (NSString *p in installerPrefixes) {
        if ([low hasPrefix:p]) return YES;
    }
    if ([low hasSuffix:@"-silent.mp4"]) return YES;

    static NSArray<NSRegularExpression *> *allowRes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *patterns = @[
            @"(?:^|-)profile(?:-\\d+)?$",
            @"(?:^|[-_])frames\\d*$",
            @"-\\d{3,4}p?$",
            @"-(?:build|test)\\d*$",
        ];
        NSMutableArray<NSRegularExpression *> *arr = [NSMutableArray array];
        for (NSString *pat in patterns) {
            NSRegularExpression *re = [NSRegularExpression
                regularExpressionWithPattern:pat
                                     options:NSRegularExpressionCaseInsensitive
                                       error:NULL];
            if (re) [arr addObject:re];
        }
        allowRes = arr;
    });
    NSRange full = NSMakeRange(0, name.length);
    for (NSRegularExpression *re in allowRes) {
        if ([re firstMatchInString:name options:0 range:full]) return YES;
    }
    return NO;
}

NSString *TrashHistoryPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"trash-history.json"];
}

NSString *SpaceHistoryPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"space-history.json"];
}

NSString *TrashLogPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"trash-log.json"];
}

NSString *WhitelistPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"whitelist.json"];
}

NSString *UsageCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-usage-scan.json"];
}

NSString *StartupCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-startup-scan.json"];
}

NSString *UninstallCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-uninstall-scan.json"];
}

NSString *JunkCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-junk-scan.json"];
}

NSString *LargeCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-large-scan.json"];
}

NSString *ScanCachePath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"last-scan.json"];
}

NSString *AppSupportDir(void) {
    NSString *dir = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Application Support/ClearGent"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir
  withIntermediateDirectories:YES
                   attributes:nil
                        error:NULL];

    // 从旧名 AgentClear 迁移一次：扫描缓存、白名单、清理记录都保留
    static BOOL migrated = NO;
    if (!migrated) {
        migrated = YES;
        NSString *legacy = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Library/Application Support/AgentClear"];
        if ([fm fileExistsAtPath:legacy]) {
            for (NSString *name in [fm contentsOfDirectoryAtPath:legacy error:NULL]) {
                NSString *src = [legacy stringByAppendingPathComponent:name];
                NSString *dst = [dir stringByAppendingPathComponent:name];
                if (![fm fileExistsAtPath:dst]) {
                    [fm moveItemAtPath:src toPath:dst error:NULL];
                }
            }
            if ([fm contentsOfDirectoryAtPath:legacy error:NULL].count == 0) {
                [fm removeItemAtPath:legacy error:NULL];
            }
        }
    }
    return dir;
}

NSString *PendingPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"pending.json"];
}


NSDictionary *ACReadAppInfo(NSString *appPath) {
    if (!appPath.length) return nil;
    NSArray *candidates = @[
        [appPath stringByAppendingPathComponent:@"Contents/Info.plist"],
        [appPath stringByAppendingPathComponent:@"Info.plist"],              // iOS 扁平包
        [appPath stringByAppendingPathComponent:@"WrappedBundle/Info.plist"] // iOS 包裹式外层
    ];
    for (NSString *path in candidates) {
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:path];
        if (info.count) return info;
    }
    return nil;
}


NSString *RetryEmptyPath(void) {
    return [AppSupportDir() stringByAppendingPathComponent:@"retry-empty"];
}

NSArray<NSString *> *ACUserTrashDirectories(void) {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];

    // 主盘（启动卷）用户废纸篓固定是 ~/.Trash。
    NSString *homeTrash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    [dirs addObject:homeTrash];

    // 其余挂载卷（U 盘 / 外置 SSD / 网络卷）：Finder 按卷维护 .Trashes/<uid>，
    // 部分网络卷用 .Trash/<uid>。主盘不能再按 /.Trashes/<uid> 重复计入。
    NSURL *homeURL = [NSURL fileURLWithPath:NSHomeDirectory()];
    id homeVolumeID = nil;
    [homeURL getResourceValue:&homeVolumeID forKey:NSURLVolumeIdentifierKey error:NULL];

    NSString *uid = [NSString stringWithFormat:@"%d", (int)getuid()];
    NSArray<NSURL *> *volumes = [[NSFileManager defaultManager]
        mountedVolumeURLsIncludingResourceValuesForKeys:@[NSURLVolumeIdentifierKey]
                                                options:0];
    for (NSURL *volume in volumes) {
        NSString *root = volume.path;
        if (root.length == 0 || ![root hasPrefix:@"/Volumes/"]) continue;
        id volumeID = nil;
        [volume getResourceValue:&volumeID forKey:NSURLVolumeIdentifierKey error:NULL];
        if (homeVolumeID && volumeID && [homeVolumeID isEqual:volumeID]) continue;

        [dirs addObject:[[root stringByAppendingPathComponent:@".Trashes"]
                            stringByAppendingPathComponent:uid]];
        [dirs addObject:[[root stringByAppendingPathComponent:@".Trash"]
                            stringByAppendingPathComponent:uid]];
    }
    return dirs;
}

BOOL ACIsDirectTrashChildPath(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    NSString *p = [path stringByStandardizingPath];
    for (NSString *dir in ACUserTrashDirectories()) {
        NSString *root = [dir stringByStandardizingPath];
        NSString *prefix = [root stringByAppendingString:@"/"];
        if (![p hasPrefix:prefix]) continue;
        NSString *rest = [p substringFromIndex:prefix.length];
        if (rest.length == 0 || [rest containsString:@"/"]) return NO;
        if ([rest hasPrefix:@"."]) return NO;   // .DS_Store 等卷元数据不算废纸篓条目
        return YES;
    }
    return NO;
}

NSArray<NSString *> *ACExistingTrashDirectories(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *dir in ACUserTrashDirectories()) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:dir isDirectory:&isDir] && isDir) [out addObject:dir];
    }
    return out;
}


BOOL ACRemoveLoginItemNamed(NSString *name) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (![name isKindOfClass:[NSString class]] || name.length == 0) return NO;
    LSSharedFileListRef list = LSSharedFileListCreate(NULL, kLSSharedFileListSessionLoginItems, NULL);
    if (!list) return NO;
    NSArray *items = CFBridgingRelease(LSSharedFileListCopySnapshot(list, NULL));
    BOOL removed = NO;
    for (id item in items) {
        LSSharedFileListItemRef it = (__bridge LSSharedFileListItemRef)item;
        CFStringRef display = LSSharedFileListItemCopyDisplayName(it);
        NSString *displayName = display ? CFBridgingRelease(display) : @"";
        if ([displayName isEqualToString:name]) {
            if (LSSharedFileListItemRemove(list, it) == noErr) removed = YES;
        }
    }
    CFRelease(list);
    return removed;
#pragma clang diagnostic pop
}

NSColor *ACColorFromHexString(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *s = [[raw stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length == 3) {
        unichar a = [s characterAtIndex:0], b = [s characterAtIndex:1], c = [s characterAtIndex:2];
        s = [NSString stringWithFormat:@"%C%C%C%C%C%C", a, a, b, b, c, c];
    }
    if (s.length != 6) return nil;
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    if ([s rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    unsigned v = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&v]) return nil;
    return [NSColor colorWithSRGBRed:((v >> 16) & 0xFF) / 255.0
                               green:((v >> 8) & 0xFF) / 255.0
                                blue:(v & 0xFF) / 255.0
                               alpha:1.0];
}

NSString *ACColorHexString(NSColor *color) {
    if (![color isKindOfClass:[NSColor class]]) return @"";
    NSColor *c = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    if (!c) return @"";
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (int)lround(c.redComponent * 255.0),
            (int)lround(c.greenComponent * 255.0),
            (int)lround(c.blueComponent * 255.0)];
}
