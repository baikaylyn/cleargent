//
//  ACFormat.h
//  ClearGent
//

#import <Cocoa/Cocoa.h>

extern BOOL gBackgroundMode;
extern NSString *const kShowWindowNotification;

NSString *HumanSize(unsigned long long bytes);
NSString *MenuBarSizeText(unsigned long long bytes);
BOOL DebugEnabled(void);
void NotifyLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

/// 诊断日志：**不受 Debug 开关影响，正式构建也写**。
/// 写 `~/Library/Application Support/ClearGent/diag.log`，超过 512 KB 时从中间截断。
/// 只给「线上排不出原因」的少数路径用（废纸篓权限这类），别拿它当通用日志。
void DiagLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
