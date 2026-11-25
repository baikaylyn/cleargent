//
//  ACStatusGlyph.h
//  ClearGent
//
//  从 src/main.m 拆出，声明与实现未改动。
//

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

@interface ACStatusGlyph : NSObject
@property (nonatomic, assign) double fillRatio;      // 桶内液位 0..1（可清理量）
@property (nonatomic, assign) BOOL cleanable;        // 有可清理项 → 呼吸辉光
@property (nonatomic, assign) BOOL scanning;         // 扫描中 → 掠过细线
@property (nonatomic, assign) BOOL menuOpen;         // 菜单展开 → 跟随系统反色
@property (nonatomic, assign) NSTimeInterval clock;  // 动画时钟（秒）

/// 离屏渲染一枚图标（自检金标用）
- (NSImage *)renderedImage;
@end

/// 图标主色（青色），菜单头部画同步辉光时也要用，故对外声明
NSColor *GlyphTeal(void);

/// 状态栏图标的点尺寸（18pt）；自检离屏渲染按它出图
extern const CGFloat kGlyphSize;

