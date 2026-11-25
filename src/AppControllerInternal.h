//
//  AppControllerInternal.h
//  ClearGent
//
//  跨实现文件互相调用的方法与文件级辅助函数声明。
//  对外接口仍在 AppController.h；分文件实现都导入本文件。
//

#import "AppController.h"

/// WebKit 三套协议在分类里声明：实现都在 AppController+Web.m，
/// 若声明在主接口会被判「分类实现了主类也实现的方法」而告警。
@interface AppController (Web) <WKScriptMessageHandler, WKURLSchemeHandler, WKUIDelegate>
@end

/// 回包给界面（WKScriptMessageHandler 与各 handle* 共用）
@interface AppController (Reply)
- (void)reply:(NSNumber *)ident payload:(id)payload;
@end

/// 手型动作：在 Finder 里显示、把路径送进废纸篓
@interface AppController (Actions)
- (void)handleReveal:(NSString *)path ident:(NSNumber *)ident;
- (void)handleTrash:(NSArray *)paths ident:(NSNumber *)ident;
@end
