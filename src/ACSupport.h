//
//  ACSupport.h
//  ClearGent
//
//  应用数据目录与各缓存/记录文件的路径，以及按扩展名判 MIME。
//  原来是 main.m 的文件级 static，分文件实现后多个文件都要用，故独立成模块。
//

#import <Cocoa/Cocoa.h>

NSString *AppSupportDir(void);
NSString *ScanCachePath(void);
NSString *JunkCachePath(void);
NSString *UninstallCachePath(void);
NSString *UsageCachePath(void);
NSString *StartupCachePath(void);
NSString *LargeCachePath(void);
NSString *WhitelistPath(void);
NSString *TrashLogPath(void);
NSString *TrashHistoryPath(void);
NSString *SpaceHistoryPath(void);
NSString *MimeForPath(NSString *path);

/// 临时目录（$TMPDIR 与 /private/tmp）直接子级名字是否属于 ClearGent 可清理的范围：
/// 旧安装包残渣前缀 + 视频/图片生成中间产物（抓帧、抓图 profile、静音视频、构建/测试目录）。
/// 与 app/junk.py 的 TMP_PREFIXES / _tmp_skip / _tmp_name_hint 保持一致；IPC、锁、隐藏项一律拒绝。
BOOL ACTmpChildNameAllowed(NSString *name);

/// 规范化路径里的 /private/tmp 别名：Foundation 对“存在/不存在”的路径解析结果不一致
/// （已存在时会变成 /tmp，缺失时保留 /private/tmp），这里统一收敛为 /tmp，便于白名单与撤销校验。
NSString *ACCanonicalTempPath(NSString *path);
BOOL ACPathMatchesStateItems(NSString *path, NSArray *states);
BOOL ACPathMatchesTrashLog(NSString *path, NSArray *batches);
unsigned long long ACPathSizeBytes(NSString *path);

/// 读一个 .app 的 Info.plist。macOS 原生应用在 Contents/ 下；App Store 装的
/// iPhone / iPad 应用是扁平「包裹式」包，Info.plist 在包根或 Wrapper/WrappedBundle 里。
/// 读不到返回 nil。
NSDictionary *ACReadAppInfo(NSString *appPath);

/// 「刚送进废纸篓，下次启动要不要提示撤销」的记录文件
NSString *PendingPath(void);

/// 用户点了「重启并重试」——重启后接着清空废纸篓
NSString *RetryEmptyPath(void);

/// 当前用户全部废纸篓目录（候选，不保证存在/可枚举）：
/// 主盘 ~/.Trash + 除主盘外每个已挂载卷的 .Trashes/<uid>（网络卷常见 .Trash/<uid> 也一并计入）。
/// Finder Dock 废纸篓本身就是这些目录的聚合视图。
NSArray<NSString *> *ACUserTrashDirectories(void);

/// 上者中实际存在且是目录的子集，用于 FSEvents 监听。
NSArray<NSString *> *ACExistingTrashDirectories(void);

/// 是否是某个废纸篓目录的直接子项（非目录自身、非隐藏元数据、非更深层嵌套）。
/// FSEvents 会回调废纸篓目录本身，无 FDA 时如果把这个根路径当成「1 项」就会永远清不掉。
BOOL ACIsDirectTrashChildPath(NSString *path);

/// 从「系统设置 → 通用 → 登录项与扩展 → 登录时打开」移除一条登记项（只移除登记，不删除应用）。
/// 找不到或系统拒绝时返回 NO。
BOOL ACRemoveLoginItemNamed(NSString *name);

/// 菜单栏颜色设置用的十六进制颜色解析（接受 #RGB / #RRGGBB，带不带 # 都行）。
/// 格式不合法返回 nil。
NSColor *ACColorFromHexString(NSString *raw);

/// NSColor → "#RRGGBB"（sRGB 取整）。
NSString *ACColorHexString(NSColor *color);
