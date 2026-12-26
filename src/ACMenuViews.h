//
//  ACMenuViews.h
//  ClearGent
//
//  自绘下拉面板的四块视图：行、分隔线、无边框面板、面板内容视图。
//  从 src/main.m 拆出，声明未改动。
//

#import <Cocoa/Cocoa.h>

@interface ACMenuRowView : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbol;      // SF Symbol 名
@property (nonatomic, copy) NSString *detail;      // 右侧小字，可为 nil
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL destructive;    // 退出这种：悬停时走橙红
@property (nonatomic, assign) BOOL accentDot;      // 右侧红点：有新版本等待更新
@property (nonatomic, copy) void (^onActivate)(void);
/// 测试专用：强制进入悬停态，供离屏渲染金标
- (void)setHoveredForTest:(BOOL)hovered;
@end

@interface ACMenuSeparatorView : NSView
@end

/// 菜单栏颜色选择行：标题 +「跟随」+ 预设色点 +「自定义」。
/// onPick 的入参：@"" = 跟随菜单栏，@"#RRGGBB" = 预设色，@"custom" = 打开系统取色面板。
/// 与菜单行同一套卡片风格（自绘、深色、强调色选中态）。
@interface ACMenuColorRowView : NSView
@property (nonatomic, copy) NSString *title;          // 文字 / 图标
@property (nonatomic, copy) NSString *selectedHex;    // "" = 跟随菜单栏
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *swatches;
@property (nonatomic, copy) void (^onPick)(NSString *choice);
@end

/// 菜单栏预设色板：@[@[@"#RRGGBB", @"名字"], …]
NSArray<NSArray<NSString *> *> *ACMenuBarColorSwatches(void);

@interface ACMenuPanel : NSPanel
@end

@interface ACMenuPanelView : NSView
@end
