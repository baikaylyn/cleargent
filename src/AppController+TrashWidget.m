//
//  AppController+TrashWidget.m
//  ClearGent
//
//  左上角废纸篓悬浮窗：建立、计数刷新、收起动画、清空与定时清理。
//

#import "AppController.h"
#import "AppControllerInternal.h"
#import "ACSupport.h"
#import "ACMenuViews.h"
#import "ACStatusGlyph.h"
#import "ACMenuHeaderView.h"
#import "ACSparklineView.h"
#import "ACFormat.h"
#import "ACFeedbackButton.h"

// 整卡缩放：原设计 378×80，用户先要求「缩小 20%」、再要求「再缩小 10%」，
// 合计 0.8 × 0.9 = 0.72（272×58）。尺寸、圆角一律过这个宏，比例不会走样；
// 屏幕边距仍按原值，免得贴边太紧。
static const CGFloat kTrashWidgetScale = 0.72;
#define TW(v) ((CGFloat)((v) * kTrashWidgetScale))

@implementation AppController (TrashWidget)

- (void)setupTrashWidget {
    if (self.trashWidget) return;

    CGFloat w = TW(378), h = TW(80);
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                               styleMask:(NSWindowStyleMaskBorderless |
                                                          NSWindowStyleMaskNonactivatingPanel)
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.level = NSFloatingWindowLevel;
    panel.movableByWindowBackground = YES;
    panel.hidesOnDeactivate = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary;

    // 深色半透明磨砂卡片：透出后面的桌面
    NSView *bg = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
    bg.wantsLayer = YES;
    bg.layer.cornerRadius = TW(20);
    bg.layer.masksToBounds = YES;
    // 磨砂层外扩 2pt，它自带的一圈亮边被容器裁掉，卡片就不会有描边
    NSVisualEffectView *fx = [[NSVisualEffectView alloc] initWithFrame:
        NSMakeRect(-TW(2), -TW(2), w + TW(4), h + TW(4))];
    fx.material = NSVisualEffectMaterialHUDWindow;
    fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    fx.state = NSVisualEffectStateActive;
    fx.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [bg addSubview:fx];
    [panel setContentView:bg];

    // 卡片顶边一道内高光，把"玻璃片"的厚度做出来
    NSView *cardHi = [[NSView alloc] initWithFrame:
        NSMakeRect(TW(1), h - TW(1), w - TW(2), TW(1))];
    cardHi.wantsLayer = YES;
    cardHi.layer.backgroundColor = [NSColor colorWithWhite:1.0 alpha:0.16].CGColor;
    [bg addSubview:cardHi];

    // 跟主界面同一对强调色
    NSColor *blue = [NSColor colorWithSRGBRed:0x5B / 255.0
                                        green:0x8C / 255.0
                                         blue:1.0 alpha:1.0];
    NSColor *violet = [NSColor colorWithSRGBRed:0x8B / 255.0
                                          green:0x5C / 255.0
                                           blue:0xF6 / 255.0 alpha:1.0];

    // 左侧图标块：玻璃渐变 + 外发光，不再是一块死灰
    NSView *tile = [[NSView alloc] initWithFrame:NSMakeRect(TW(16), TW(19), TW(42), TW(42))];
    tile.wantsLayer = YES;
    tile.layer.cornerRadius = TW(11);
    tile.layer.masksToBounds = NO;
    tile.layer.shadowColor = blue.CGColor;
    tile.layer.shadowOpacity = 0.55;
    tile.layer.shadowRadius = TW(12);
    tile.layer.shadowOffset = CGSizeMake(0, TW(2));
    [bg addSubview:tile];

    NSView *tileFill = [[NSView alloc] initWithFrame:tile.bounds];
    tileFill.wantsLayer = YES;
    tileFill.layer.cornerRadius = TW(11);
    tileFill.layer.masksToBounds = YES;
    CAGradientLayer *tileGrad = [CAGradientLayer layer];
    tileGrad.frame = tileFill.bounds;
    tileGrad.startPoint = CGPointMake(0, 0);
    tileGrad.endPoint = CGPointMake(1, 1);
    tileGrad.colors = @[
        (id)[blue colorWithAlphaComponent:0.42].CGColor,
        (id)[violet colorWithAlphaComponent:0.30].CGColor,
    ];
    [tileFill.layer addSublayer:tileGrad];
    NSView *tileHi = [[NSView alloc] initWithFrame:NSMakeRect(0, TW(41), TW(42), TW(1))];
    tileHi.wantsLayer = YES;
    tileHi.layer.backgroundColor = [NSColor colorWithWhite:1.0 alpha:0.24].CGColor;
    [tileFill addSubview:tileHi];
    [tile addSubview:tileFill];

    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(TW(9), TW(9), TW(24), TW(24))];
    icon.image = [NSImage imageWithSystemSymbolName:@"trash.fill"
                           accessibilityDescription:@"废纸篓"];
    icon.contentTintColor = [NSColor colorWithWhite:0.95 alpha:1.0];
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:TW(20)
                                                                             weight:NSFontWeightSemibold];
    [tile addSubview:icon];

    NSTextField *title = [NSTextField labelWithString:@"废纸篓"];
    title.frame = NSMakeRect(TW(72), TW(43), TW(190), TW(15));
    title.font = [NSFont systemFontOfSize:8.5 weight:NSFontWeightMedium];
    title.textColor = [NSColor colorWithWhite:1.0 alpha:0.58];
    [bg addSubview:title];

    NSTextField *sub = [NSTextField labelWithString:@"读取中…"];
    sub.frame = NSMakeRect(TW(72), TW(21), TW(190), TW(21));
    sub.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold];
    sub.textColor = [NSColor colorWithWhite:1.0 alpha:0.97];
    sub.lineBreakMode = NSLineBreakByTruncatingTail;
    [bg addSubview:sub];
    self.widgetSub = sub;

    // 蓝→紫渐变胶囊「清空」按钮，带一层外发光
    ACFeedbackButton *empty = [[ACFeedbackButton alloc] initWithFrame:
        NSMakeRect(w - TW(78), TW(25), TW(62), TW(30))];
    empty.bordered = NO;
    empty.wantsLayer = YES;
    empty.layer.cornerRadius = TW(15);
    empty.layer.masksToBounds = NO;
    empty.layer.shadowColor = blue.CGColor;
    empty.layer.shadowOpacity = 0.8;
    empty.layer.shadowRadius = TW(12);
    empty.layer.shadowOffset = CGSizeMake(0, TW(3));
    CAGradientLayer *btnGrad = [CAGradientLayer layer];
    btnGrad.frame = empty.bounds;
    btnGrad.cornerRadius = TW(15);
    btnGrad.startPoint = CGPointMake(0, 0);
    btnGrad.endPoint = CGPointMake(1, 1);
    btnGrad.colors = @[(id)blue.CGColor, (id)violet.CGColor];
    [empty.layer insertSublayer:btnGrad atIndex:0];
    empty.attributedTitle = [[NSAttributedString alloc] initWithString:@"清空" attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor whiteColor],
    }];
    empty.target = self;
    empty.action = @selector(widgetEmptyTrash:);
    [bg addSubview:empty];

    // 右上角关闭：灰色实心圆 + 镂空 ✕
    ACFeedbackButton *close = [[ACFeedbackButton alloc] initWithFrame:
        NSMakeRect(w - TW(26), h - TW(26), TW(18), TW(18))];
    close.bordered = NO;
    close.image = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill"
                            accessibilityDescription:@"关闭"];
    close.imageScaling = NSImageScaleProportionallyDown;
    close.contentTintColor = [NSColor colorWithWhite:1.0 alpha:0.45];
    close.target = self;
    close.action = @selector(hideTrashWidget:);
    [bg addSubview:close];

    self.trashWidget = panel;

    NSScreen *screen = [NSScreen mainScreen];
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    [panel setFrameOrigin:NSMakePoint(NSMinX(visible) + 20,
                                      NSMaxY(visible) - h - 14)];
}

// 只要废纸篓里有东西就显示；清空或手动关掉后收起
- (void)updateTrashWidgetCount:(NSInteger)count size:(unsigned long long)size {
    if (count <= 0 || self.widgetDismissed) {
        [self hideTrashWidgetAnimated];
        return;
    }
    [self setupTrashWidget];
    self.widgetSub.stringValue = [NSString stringWithFormat:@"%ld 项 · %@",
                                  (long)count, HumanSize(size)];
    if (!self.trashWidget.isVisible) {
        self.trashWidget.alphaValue = 0.0;
        [self.trashWidget orderFrontRegardless];   // 显示但不抢焦点
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.30;
            ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            self.trashWidget.animator.alphaValue = 1.0;
        } completionHandler:nil];
    }
}

- (void)hideTrashWidgetAnimated {
    if (!self.trashWidget || !self.trashWidget.isVisible) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.18;
        ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        self.trashWidget.animator.alphaValue = 0.0;
    } completionHandler:^{
        // 淡出期间废纸篓可能又有东西了，只有确实还透明才真正收起
        if (self.trashWidget.alphaValue < 0.05) [self.trashWidget orderOut:nil];
    }];
}

- (void)widgetEmptyTrash:(id)sender {
    [self requestEmptyTrashWithConfirm:sender];
}

// 所有「用户手动点清空」的原生入口（悬浮窗、菜单栏行）共用的二次确认。
// 重启后带着权限自动重试的流程不走这里（那是用户此前已确认过的延续动作）。
- (void)requestEmptyTrashWithConfirm:(id)sender {
    // 已知为空：不弹无意义的「清空废纸篓？」确认框
    if (self.trashCountExact && self.lastKnownCount <= 0 && self.lastKnownSize == 0) return;
    // 悬浮窗/菜单都是误点高发的小目标，历史上曾多次一点即删；
    // 默认按钮是「取消」（回车/Esc 都不会删），「清空」标红。
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"清空废纸篓？";
    if (self.trashCountExact && self.lastKnownCount > 0) {
        alert.informativeText = [NSString stringWithFormat:
            @"将永久删除废纸篓中的 %ld 项（约 %@），包括外置磁盘上的项目。此操作不能撤销。",
            (long)self.lastKnownCount, HumanSize(self.lastKnownSize)];
    } else {
        alert.informativeText = @"将永久删除废纸篓中的项目（包括外置磁盘）。此操作不能撤销。";
    }
    [alert addButtonWithTitle:@"取消"];
    NSButton *confirm = [alert addButtonWithTitle:@"清空"];
    confirm.hasDestructiveAction = YES;

    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse response = [alert runModal];
    // 按钮顺序：取消=First（右、默认），清空=Second（左、红色）
    if (response != NSAlertSecondButtonReturn) return;

    [self emptyTrash:sender];
}

- (void)hideTrashWidget:(id)sender {
    // 只收起当前这次；废纸篓内容再变化时会重新出现
    self.widgetDismissed = YES;
    [self hideTrashWidgetAnimated];
}

// 每 20 秒对一次账：用户在 Finder 里清空了，菜单栏数字要跟上
- (void)startTrashSweep {
    if (!self.trashItems) self.trashItems = [NSMutableSet set];
    __weak typeof(self) weakSelf = self;
    self.trashSweepTimer = [NSTimer scheduledTimerWithTimeInterval:20.0
                                                           repeats:YES
                                                             block:^(NSTimer *t) {
        [weakSelf refreshTrashState];
    }];
}

- (void)openTrash:(id)sender {
    // Finder 的废纸篓窗口是主盘 + 各外置卷的聚合视图；
    // 直接 open ~/.Trash 只会打开主盘目录，外置盘删掉的东西看不到。
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:
        @"tell application \"Finder\"\n"
         "  activate\n"
         "  open trash\n"
         "end tell"];
    NSDictionary *error = nil;
    if ([script executeAndReturnError:&error]) return;

    DiagLog(@"Finder 打开废纸篓失败，回退打开 ~/.Trash：%@ (%@)",
            error[NSAppleScriptErrorMessage], error[NSAppleScriptErrorNumber]);
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:
        [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]]];
}

// 一键清空：直接删掉各废纸篓目录（~/.Trash 与外置卷 .Trashes/<uid>）的直接子项。
// 不走 AppleScript —— 那会触发「想访问其他 App 的数据」授权弹窗，
// 而 ad-hoc 签名每次重建都变，系统记不住授权，等于每次都要重新点一遍。
- (void)emptyTrash:(id)sender {
    NotifyLog(@"请求清空废纸篓");
    DiagLog(@"请求清空废纸篓：精确=%d 已知 %ld 项", self.trashCountExact, (long)self.lastKnownCount);

    if ([self emptyTrashDirectly]) {
        [self afterEmptyTrash];
        return;
    }

    // 直删走不通（没有完全磁盘访问权限，列不出 ~/.Trash）→ 交 Finder。
    // Finder 自己有系统授权，不需要 ClearGent 拿 FDA；而且本项目为了「卸载交给 Finder」
    // 早就拿过 AppleEvents 授权，这条路通常不会再弹窗。
    if ([self emptyTrashViaFinder]) {
        DiagLog(@"Finder 兜底清空成功");
        // Finder 已确认剩余 0 项：清掉无 FDA 时的路径缓存，避免已不存在的历史项继续显示
        [self.trashItems removeAllObjects];
        [self.trashSizeCache removeAllObjects];
        [self afterEmptyTrash];
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"还差一步权限";
    alert.informativeText = @"清空废纸篓需要「完全磁盘访问权限」。\n\n"
                             "到「系统设置 › 隐私与安全性 › 完全磁盘访问权限」勾选 ClearGent，"
                             "然后点下面第二个按钮，让 ClearGent 带着新权限重启并接着清空。\n"
                             "（这个权限只在启动时生效，不重启是不会放行的。）";
    [alert addButtonWithTitle:@"打开设置"];
    [alert addButtonWithTitle:@"重启并重试"];
    [alert addButtonWithTitle:@"打开废纸篓"];
    [alert addButtonWithTitle:@"取消"];
    NSModalResponse r = [alert runModal];
    if (r == NSAlertFirstButtonReturn) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]];
    } else if (r == NSAlertSecondButtonReturn) {
        // 落一个标记，重启后由 LaunchAgent 拉起的新进程接着清空
        NSData *flag = [@"1" dataUsingEncoding:NSUTF8StringEncoding];
        [flag writeToFile:RetryEmptyPath() atomically:YES];
        [NSApp terminate:nil];
    } else if (r == NSAlertThirdButtonReturn) {
        [self openTrash:nil];
    }
}

// 直接删除废纸篓内容；主盘列不出目录就返回 NO，交回上层 Finder 兜底处理
- (BOOL)emptyTrashDirectly {
    NSArray *items = [self trashContents];
    if (!self.trashCountExact) {
        DiagLog(@"直删放弃：列不出主盘 ~/.Trash（缺完全磁盘访问权限）");
        return NO;   // 没有权限，别乱删
    }

    // 护栏：只允许删除「某个废纸篓根目录的直接子项」，
    // 根集合 = ~/.Trash + 各挂载卷 .Trashes/<uid> / .Trash/<uid>。
    NSSet<NSString *> *roots = [NSSet setWithArray:ACUserTrashDirectories()];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSInteger removed = 0, failed = 0, skipped = 0;
    NSString *firstError = nil;
    for (NSString *p in items) {
        BOOL isDirectTrashChild = NO;
        for (NSString *root in roots) {
            NSString *prefix = [root stringByAppendingString:@"/"];
            if (![p hasPrefix:prefix]) continue;
            NSString *rest = [p substringFromIndex:prefix.length];
            // 相对路径里再含 "/" 说明是废纸篓内容物内部的嵌套路径，跳过
            if (rest.length > 0 && ![rest containsString:@"/"]) {
                isDirectTrashChild = YES;
            }
            break;
        }
        if (!isDirectTrashChild) { skipped++; continue; }

        NSError *err = nil;
        if ([fm removeItemAtPath:p error:&err]) {
            removed++;
        } else {
            failed++;
            if (!firstError) {
                firstError = [NSString stringWithFormat:@"%@ → %@ %ld (%@)",
                              p.lastPathComponent, err.domain, (long)err.code,
                              err.localizedDescription];
            }
        }
    }
    NotifyLog(@"直接清空：删除 %ld 项", (long)removed);
    DiagLog(@"直删结果：删除 %ld / 失败 %ld / 跳过非直接子项 %ld / 共 %lu 项%@",
            (long)removed, (long)failed, (long)skipped, (unsigned long)items.count,
            firstError ? [@"；首个错误 " stringByAppendingString:firstError] : @"");
    // 只要还剩一项就不算完成，交 Finder 收尾。
    // 实测：受「应用管理」保护的 App（天猫校园.app）即便有 FDA 也删不动，
    // 报 NSCocoaErrorDomain 513，Finder 一把就能清掉。原先写 removed > 0，
    // 会导致「删掉 8 项、剩 1 项也报成功」，用户得点第二次。
    return failed == 0;
}

// 兜底：让 Finder 去清空。Finder 有系统给的权限，不需要 ClearGent 自己拿 FDA。
// 代价是一次 Automation 授权（本项目卸载时已经拿过，一般不再弹）。
- (BOOL)emptyTrashViaFinder {
    static NSString *const kScript =
        @"tell application \"Finder\"\n"
         "  if (count of items in trash) > 0 then empty trash\n"
         "  return (count of items in trash) as integer\n"
         "end tell";
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:kScript];
    if (!script) {
        DiagLog(@"Finder 兜底：脚本创建失败");
        return NO;
    }
    NSDictionary *err = nil;
    NSAppleEventDescriptor *result = [script executeAndReturnError:&err];
    if (err) {
        DiagLog(@"Finder 兜底失败：%@ (code=%@)",
                err[NSAppleScriptErrorMessage], err[NSAppleScriptErrorNumber]);
        return NO;
    }
    NSInteger left = result ? (NSInteger)[result int32Value] : -1;
    DiagLog(@"Finder 兜底：剩余 %ld 项", (long)left);
    return left == 0;
}

- (void)afterEmptyTrash {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf refreshTrashState];
    });
}

@end
