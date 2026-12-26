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
/// 取色依据的外观（传状态项按钮的 effectiveAppearance）；nil 时沿用当前绘制外观。
/// 菜单栏的深浅样式不一定等于 App 的 effectiveAppearance（macOS 26 透明菜单栏 /
/// 图标样式可独立设置），所以由调用方传入状态项按钮自己的外观。
@property (nonatomic, strong) NSAppearance *appearance;
/// 自定义图标主色（菜单栏颜色设置，作用于轮廓 / 提手 / 盖子）；nil = 跟随菜单栏。
/// 有自定义色时不再设 template（template 会被系统整枚改色），液位/辉光仍按可清理量着色。
@property (nonatomic, strong) NSColor *monoColorOverride;

/// 离屏渲染一枚图标（自检金标用）
- (NSImage *)renderedImage;
@end

/// 图标主色（青色），菜单头部画同步辉光时也要用，故对外声明
NSColor *GlyphTeal(void);

/// 状态栏图标的点尺寸（18pt）；自检离屏渲染按它出图
extern const CGFloat kGlyphSize;

