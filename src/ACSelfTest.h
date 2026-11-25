//
//  ACSelfTest.h
//  ClearGent
//

#import <Cocoa/Cocoa.h>

/// 跑一遍离屏自检；返回 0 表示全过。sheetPath 指定画板输出位置。
int ACRunSelfTest(NSString *sheetPath);
