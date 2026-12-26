//
//  AppControllerInternal.h
//  ClearGent
//
//  跨实现文件互相调用的方法与文件级辅助函数声明。
//  对外接口仍在 AppController.h；分文件实现都导入本文件。
//

#import "AppController.h"

/// 扫描引擎解释器（实现见 AppController+Scan.m）：优先应用包内嵌运行时
/// （Contents/Resources/python-arm64|python-x64/bin/python3.11），
/// 缺失时才回退系统 /usr/bin/python3；nil 表示两者都不可用。
FOUNDATION_EXPORT NSString *ACPythonInterpreterPath(void);
FOUNDATION_EXPORT BOOL ACPythonAvailable(void);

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
- (void)handleTrash:(NSArray *)paths
     allowProtected:(BOOL)allowProtected
              ident:(NSNumber *)ident;
@end

/// 扫描编排（实现见 AppController+Scan.m）
@interface AppController (Scan)
- (void)startScan:(NSNumber *)ident mode:(NSString *)mode;
- (void)startScan:(NSNumber *)ident mode:(NSString *)mode quick:(BOOL)quick;
- (void)saveScanCache;
- (void)saveScanCacheForMode:(NSString *)mode;
- (NSMutableDictionary *)defaultStateForMode:(NSString *)mode;
- (NSMutableDictionary *)stateForMode:(NSString *)mode;
- (NSMutableDictionary *)loadStateAtPath:(NSString *)path mode:(NSString *)mode;
- (void)refreshHomeState;
- (void)startScanAll:(NSNumber *)ident;
- (void)advanceBatchScan;
- (void)prepareLeftoversForPending:(NSDictionary *)payload;
- (void)notePendingLeftovers:(NSDictionary *)focus;
- (void)switchMode:(NSString *)mode;
- (BOOL)isScanBusy;
- (BOOL)stopScan;
- (void)finishCanceledScan;
- (NSString *)cachePathForMode:(NSString *)mode;
@end

/// 其余内部方法：菜单、废纸篓、撤销、卸载、状态项等（实现分散在各文件）
@interface AppController (Internal)
- (NSInteger)recentItemsCount;
- (NSInteger)clearRecentItemsMenu;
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
- (void)handleUninstall:(NSDictionary *)payload ident:(NSNumber *)ident;
- (void)handleAppIcon:(NSString *)path ident:(NSNumber *)ident;
- (void)quitApplicationWithBundleId:(NSString *)bundleId;
- (BOOL)waitUntilAppExits:(NSString *)bundleId timeout:(NSTimeInterval)seconds;
- (void)setCleanHeaderText:(NSString *)text;
- (void)openTrash:(id)sender;
- (void)scheduleAutomaticUpdateCheck;
- (void)refreshUpdateRow;
- (void)silentlyCheckForUpdatesIfStale;
- (void)checkForUpdates:(id)sender;
- (void)focusUninstallForAppAtPath:(NSString *)path;
- (BOOL)isAllowedPath:(NSString *)path;
- (BOOL)isSelfApplicationPath:(NSString *)path;
- (BOOL)isTrustedScannedPath:(NSString *)path;
- (BOOL)isTrustedTrashOriginalPath:(NSString *)path;
- (NSString *)appendTrashBatch:(NSArray *)items mode:(NSString *)mode;
- (void)handleTrashInfo:(NSNumber *)ident;
- (void)handleEmptyTrash:(NSNumber *)ident;
- (void)handleUndo:(NSString *)batchId ident:(NSNumber *)ident;
- (void)focusOrphansForBundleId:(NSString *)bundleId name:(NSString *)name;
- (BOOL)isRecentSelfTrash;
- (NSDictionary *)orphanFocusForItems:(NSArray *)items query:(NSDictionary *)query;
- (void)handleExport:(NSNumber *)ident;
- (void)handleHistory:(NSNumber *)ident;
- (void)handleWhitelist:(NSDictionary *)payload ident:(NSNumber *)ident;
- (void)startTrashSweep;
- (void)refreshTrashState;
- (void)refreshTrashStateWithCompletion:(void (^)(void))completion;
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths;
- (void)emptyTrash:(id)sender;
- (BOOL)emptyTrashDirectly;
- (void)afterEmptyTrash;
- (void)setupTrashWidget;
- (void)updateTrashWidgetCount:(NSInteger)count size:(unsigned long long)size;
- (void)widgetEmptyTrash:(id)sender;
- (void)hideTrashWidget:(id)sender;
@end

/// 状态项与菜单面板（实现见 AppController+StatusItem.m）
@interface AppController (StatusItem)
- (void)setupStatusItem;
- (void)setupMenuPanel;
- (void)toggleMenuPanel:(id)sender;
- (void)openMenuPanel;
- (void)closeMenuPanel;
- (void)updateStatusItem;
@end

/// 趋势与废纸篓状态（实现见 AppController+Trend.m）
@interface AppController (Trend)
- (NSArray<NSString *> *)trashContents;
- (unsigned long long)totalSizeOf:(NSArray<NSString *> *)paths;
- (NSDictionary *)trashPathsSync:(NSArray *)paths mode:(NSString *)mode;
@end

/// 废纸篓悬浮窗（实现见 AppController+TrashWidget.m）
@interface AppController (TrashWidget)
- (void)startTrashSweep;
- (void)emptyTrash:(id)sender;
- (BOOL)emptyTrashDirectly;
- (BOOL)emptyTrashViaFinder;
- (void)afterEmptyTrash;
- (void)setupTrashWidget;
- (void)widgetEmptyTrash:(id)sender;
- (void)requestEmptyTrashWithConfirm:(id)sender;
- (void)hideTrashWidget:(id)sender;
@end

/// 仍在 AppController.m / 其它分类里实现、但 +(Lifecycle) 要调的方法
@interface AppController ()
@end

/// 实时废纸篓监听（实现见 AppController+TrashWatch.m）
@interface AppController (TrashWatch)
- (void)startTrashWatch;
- (void)stopTrashWatch;
- (void)rebuildTrashStream;
- (void)stopTrashStreamOnly;
- (void)startPendingWatch;
- (BOOL)isStartupReplay;
- (void)noteTrashPaths:(NSArray *)paths;
@end

/// 菜单构建与进程生命周期（实现见 AppController+Runtime.m）
@interface AppController (Runtime)
- (void)buildMenu;
- (void)maybeInitialScan;
- (void)showMainWindow;
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender;
- (void)applicationWillTerminate:(NSNotification *)note;
@end

/// Whitelist（实现见 AppController+Whitelist.m）
@interface AppController (Whitelist)
- (BOOL)isWhitelistablePath:(NSString *)path;
- (NSArray *)readTrashLog;
- (NSArray *)whitelist;
- (void)writeTrashLog:(NSArray *)log;
- (void)writeWhitelist:(NSArray *)list;
@end

/// 进程入口（实现见 AppController+Entry.m）
@interface AppController (Entry)
- (void)notifyTrashed:(NSDictionary *)payload;
- (void)setPendingForPath:(NSString *)path;
@end
