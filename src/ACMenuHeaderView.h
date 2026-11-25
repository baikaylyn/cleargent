//
//  ACMenuHeaderView.h
//  ClearGent
//
//  从 src/main.m 拆出，声明与实现未改动。
//

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>


// 原来是一行纯文字。改成「一颗会呼吸的圆点 + 文字」：
// 扫描时圆点脉冲、平时常亮、一切干净时暗掉——不点开菜单也知道系统在干什么。

@interface ACMenuHeaderView : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) BOOL cleanable;
@property (nonatomic, assign) BOOL scanning;
@property (nonatomic, assign) NSTimeInterval clock;
@end
