//
//  ACSparklineView.h
//  ClearGent
//
//  从 src/main.m 拆出，声明与实现未改动。
//

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>


// 菜单里的自绘折线：面积 + 折线 + 末点，一眼看出"在涨还是在清"。
// 不做坐标轴和刻度 —— 菜单项高度只有 46pt，刻度只会变成噪音。
@interface ACSparklineView : NSView
@property (nonatomic, copy) NSArray<NSNumber *> *values;
@property (nonatomic, copy) NSString *headline;
@property (nonatomic, copy) NSString *trailing;
@property (nonatomic, assign) NSTimeInterval clock;
@property (nonatomic, copy) void (^onActivate)(void);   // 点一下打开废纸篓
@end
