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
NSString *WhitelistPath(void);
NSString *TrashLogPath(void);
NSString *TrashHistoryPath(void);
NSString *MimeForPath(NSString *path);

/// 「刚送进废纸篓，下次启动要不要提示撤销」的记录文件
NSString *PendingPath(void);
