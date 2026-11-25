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
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *iconCache;
@property (nonatomic, copy) NSString *mode;          // 当前界面模式：orphan / junk / uninstall
@property (nonatomic, copy) NSString *scanMode;      // 正在跑的那次扫描属于哪个模式
@property (nonatomic, strong) NSTask *scanTask;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, strong) NSTimer *pendingTimer;
@property (nonatomic, strong) NSTimer *menuRefreshTimer;   // 菜单栏缓存总量的定时刷新
@property (nonatomic, copy) NSString *statePath;
@property (nonatomic, copy) NSString *webDir;
@property (nonatomic, copy) NSString *scanScript;
// 应用运行期间自己盯着 ~/.Trash，不依赖 LaunchAgent
@property (nonatomic, assign) FSEventStreamRef trashStream;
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
@property (nonatomic, assign) NSTimeInterval launchedAt;
@property (nonatomic, strong) NSStatusItem *statusItem;   // 菜单栏：缓存总量 + 一键清理
// 自绘下拉面板：原生 NSMenu 必然是半透明材质，只有自己画才能不透
@property (nonatomic, strong) NSPanel *menuPanel;
@property (nonatomic, strong) id cleanRow;                // ACMenuRowView（一键清理那行）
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
@property (nonatomic, strong) NSAttributedString *lastShownTitle;  // 归零期间顶住菜单栏文字的上一份值
// 左上角废纸篓悬浮窗
@property (nonatomic, strong) NSPanel *trashWidget;
@property (nonatomic, strong) NSTextField *widgetSub;
@property (nonatomic, assign) BOOL widgetDismissed;   // 手动关掉后先不弹，废纸篓内容变化再出现
- (void)maybeInitialScan;
- (void)showMainWindow;
- (void)setupStatusItem;
- (void)setupMenuPanel;
- (void)toggleMenuPanel:(id)sender;
- (void)openMenuPanel;
- (void)closeMenuPanel;
- (void)updateStatusItem;
- (void)loadTrashHistory;
- (void)recordTrashSample:(unsigned long long)size;
- (NSArray<NSNumber *> *)trashSeries:(NSInteger)days;
- (NSString *)trendSummary:(NSArray<NSNumber *> *)series;
- (void)updateTrendItem;
- (void)startMenuRefreshTimer;
- (void)silentlyRefreshJunkIfStale;
- (void)menuQuickClean:(id)sender;
- (void)menuRescanJunk:(id)sender;
- (NSDictionary *)trashPathsSync:(NSArray *)paths mode:(NSString *)mode;
- (void)startScan:(NSNumber *)ident mode:(NSString *)mode;
- (void)saveScanCache;
- (void)saveScanCacheForMode:(NSString *)mode;
- (NSMutableDictionary *)defaultStateForMode:(NSString *)mode;
- (NSMutableDictionary *)stateForMode:(NSString *)mode;
- (NSMutableDictionary *)loadStateAtPath:(NSString *)path mode:(NSString *)mode;
- (void)switchMode:(NSString *)mode;
- (void)handleUninstall:(NSDictionary *)payload ident:(NSNumber *)ident;
- (void)handleAppIcon:(NSString *)path ident:(NSNumber *)ident;
- (void)quitApplicationWithBundleId:(NSString *)bundleId;
- (BOOL)waitUntilAppExits:(NSString *)bundleId timeout:(NSTimeInterval)seconds;
- (NSString *)cachePathForMode:(NSString *)mode;
- (NSArray *)whitelist;
- (void)writeWhitelist:(NSArray *)list;
- (NSArray *)readTrashLog;
- (void)writeTrashLog:(NSArray *)log;
- (NSString *)appendTrashBatch:(NSArray *)items mode:(NSString *)mode;
- (void)handleTrashInfo:(NSNumber *)ident;
- (void)handleEmptyTrash:(NSNumber *)ident;
- (void)handleUndo:(NSString *)batchId ident:(NSNumber *)ident;
- (void)handleHistory:(NSNumber *)ident;
- (void)handleWhitelist:(NSDictionary *)payload ident:(NSNumber *)ident;
- (BOOL)isStartupReplay;
- (void)noteTrashPaths:(NSArray *)paths;
- (void)notifyTrashed:(NSDictionary *)payload;
- (void)startTrashSweep;
- (void)refreshTrashState;
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths;
- (void)emptyTrash:(id)sender;
- (BOOL)emptyTrashDirectly;
- (void)afterEmptyTrash;
- (void)setupTrashWidget;
- (void)updateTrashWidgetCount:(NSInteger)count size:(unsigned long long)size;
- (void)widgetEmptyTrash:(id)sender;
- (void)hideTrashWidget:(id)sender;
@end
