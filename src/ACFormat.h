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
