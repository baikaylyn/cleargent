//
//  AppController.h
//  ClearGent
//
//  原 src/main.m 里的单一控制器声明，拆出以便按职责分文件实现。
//

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <CoreServices/CoreServices.h>

@interface AppController : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSMutableDictionary *state;
@property (nonatomic, strong) NSMutableDictionary *orphanState;
@property (nonatomic, strong) NSMutableDictionary *junkState;
@property (nonatomic, strong) NSMutableDictionary *uninstallState;
@property (nonatomic, strong) NSMutableDictionary *usageState;
@property (nonatomic, strong) NSMutableDictionary *startupState;
@property (nonatomic, strong) NSMutableDictionary *largeState;
@property (nonatomic, copy) NSDictionary *focusApp;   // Finder 服务带进来的待卸载应用
@property (nonatomic, copy) NSDictionary *orphanQuery;  // 废纸篓提示条带来的「查谁的残留」
// 自动收尾：App 进废纸篓后偷偷扫一遍残留，把「几项、多大」算好挂到提示条上
@property (nonatomic, copy) NSDictionary *pendingQuery;
@property (nonatomic, strong) NSMutableDictionary *pendingInfo;
@property (nonatomic, assign) BOOL batchActive;        // 主页「全部重扫」正在跑
@property (nonatomic, assign) BOOL scanCanceled;       // 用户主动中断扫描，等待子进程退出后收尾
@property (nonatomic, assign) BOOL quietScan;          // 后台扫描：不切换界面显示的模式
@property (nonatomic, strong) NSMutableDictionary *homeState;   // 主页：各模式摘要
@property (nonatomic, strong) NSMutableArray *scanAllQueue;     // 主页「全部重扫」的待跑队列
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *iconCache;
@property (nonatomic, copy) NSString *mode;          // 当前界面模式：orphan / junk / startup / uninstall
@property (nonatomic, assign) NSTimeInterval selfTrashAt; // 本程序自己往废纸篓移东西的时间（抑制自触发残留扫描）
@property (nonatomic, copy) NSString *scanMode;      // 正在跑的那次扫描属于哪个模式
@property (nonatomic, strong) NSTask *scanTask;
@property (nonatomic, strong) NSTimer *pollTimer;
// 扫描看门狗：状态签名（status/progress/count/finishedAt）多久没变就判卡死
@property (nonatomic, copy) NSString *scanProgressSig;
@property (nonatomic, assign) NSTimeInterval scanProgressAt;
@property (nonatomic, assign) BOOL scanTimedOut;
@property (nonatomic, strong) NSTimer *pendingTimer;
@property (nonatomic, strong) NSTimer *menuRefreshTimer;   // 菜单栏缓存总量的定时刷新
@property (nonatomic, strong) NSTimer *updateCheckTimer;   // 常驻期间低频检查更新
@property (nonatomic, strong) NSDictionary *latestRelease; // 已确认比当前新的 Release（tag/安装包地址）
@property (nonatomic, assign) BOOL updateCheckInFlight;
@property (nonatomic, strong) NSURLSessionDownloadTask *updateDownloadTask;
@property (nonatomic, strong) NSAlert *updateProgressAlert;
@property (nonatomic, strong) NSProgressIndicator *updateProgressBar;
@property (nonatomic, copy) NSString *statePath;
@property (nonatomic, copy) NSString *webDir;
@property (nonatomic, copy) NSString *scanScript;
// 应用运行期间自己盯着各卷废纸篓，不依赖 LaunchAgent
@property (nonatomic, assign) FSEventStreamRef trashStream;
@property (nonatomic, copy) NSArray<NSString *> *trashWatchPaths;  // 当前事件流实际监听的目录
@property (nonatomic, strong) NSTimer *volumeDebounce;             // 挂载/卸载后重建监听去抖
@property (nonatomic, strong) NSMutableArray<NSString *> *liveEvents;
@property (nonatomic, strong) NSTimer *liveDebounce;
@property (nonatomic, copy) NSString *lastNotifiedPath;
@property (nonatomic, assign) NSTimeInterval lastNotifiedAt;
// 废纸篓状态跟踪
@property (nonatomic, strong) NSMutableSet<NSString *> *trashItems;
@property (nonatomic, strong) NSTimer *trashSweepTimer;
@property (nonatomic, assign) NSInteger lastKnownCount;
@property (nonatomic, assign) unsigned long long lastKnownSize;
@property (nonatomic, assign) BOOL trashCountExact;   // 能否真正列目录（需完全磁盘访问权限）
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *trashSizeCache;
@property (nonatomic, assign) NSUInteger trashRefreshGeneration;
@property (nonatomic, copy) void (^trashRefreshCompletion)(void);
@property (nonatomic, assign) NSTimeInterval launchedAt;
@property (nonatomic, strong) NSStatusItem *statusItem;   // 菜单栏：缓存总量 + 一键清理
// 自绘下拉面板：原生 NSMenu 必然是半透明材质，只有自己画才能不透
@property (nonatomic, strong) NSPanel *menuPanel;
@property (nonatomic, strong) id cleanRow;                // ACMenuRowView（一键清理那行）
@property (nonatomic, strong) id trashClearRow;           // ACMenuRowView（清空废纸篓那行）
@property (nonatomic, strong) id updateRow;               // ACMenuRowView（检查更新/发现新版本）
@property (nonatomic, assign) BOOL menuPanelOpen;
@property (nonatomic, strong) id panelGlobalMonitor;      // 点别的 App 时收起
@property (nonatomic, strong) id panelLocalMonitor;       // Esc / 点自家窗口时收起
// 废纸篓体积趋势：菜单里的自绘小折线 + 每日采样
@property (nonatomic, strong) id trendView;               // ACSparklineView
@property (nonatomic, strong) NSMutableDictionary *trashHistory;
@property (nonatomic, assign) NSTimeInterval lastTrashSampleAt;
@property (nonatomic, assign) BOOL initialScanStarted;
// 菜单栏动态化：状态项图标 + 菜单里的状态行
@property (nonatomic, strong) id statusGlyph;             // ACStatusGlyph
@property (nonatomic, strong) id headerView;              // ACMenuHeaderView
@property (nonatomic, strong) NSTimer *animTimer;         // 动画时钟
@property (nonatomic, assign) NSTimeInterval animClock;
@property (nonatomic, copy) NSString *lastShownText;   // 归零期间顶住菜单栏文字的上一份值
@property (nonatomic, assign) BOOL lastShownGray;        // 上一份值是否为「仅谨慎项」灰字
@property (nonatomic, copy) NSString *menuBarColorPickKind;  // 取色面板正在改哪一项：text / icon
@property (nonatomic, strong) id menuBarTextColorRow;    // ACMenuColorRowView（文字）
@property (nonatomic, strong) id menuBarIconColorRow;    // ACMenuColorRowView（图标）
// 左上角废纸篓悬浮窗
@property (nonatomic, strong) NSPanel *trashWidget;
@property (nonatomic, strong) NSTextField *widgetSub;
@property (nonatomic, assign) BOOL widgetDismissed;   // 手动关掉后先不弹，废纸篓内容变化再出现
@end
