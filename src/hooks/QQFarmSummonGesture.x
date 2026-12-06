#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "../ui/QQFarmOverlay.h"
#import "../utils/QQFarmUtils.h"

/**
 * 双指双击（two-finger double tap）唤出悬浮窗，替代原来的摇一摇。
 *
 * 为什么不挂在某个视图控制器上：QQ 里的农场是小游戏/网页容器，VC 层级和生命周期
 * 都不固定，但所有触摸最终都会经过 keyWindow。挂在 window 上以两级命中：
 *
 *   - 手势放在 window：子视图（webview / 游戏层）也会把触摸算进来
 *   - cancelsTouchesInView = NO + 允许同时识别：不吃掉游戏自己的点击、拖拽、缩放
 *
 * 另外 QQ 可能换 keyWindow（小游戏全屏、切前后台），所以 makeKeyAndVisible /
 * didAddSubview 各挂一次，%ctor 里再补几次延时兜底。
 */

static const void *kQQFarmTapGestureKey = &kQQFarmTapGestureKey;

@interface QQFarmGestureSummoner : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)installOnWindow:(UIWindow *)window;
@end

@implementation QQFarmGestureSummoner

+ (instancetype)shared {
    static QQFarmGestureSummoner *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (void)installOnWindow:(UIWindow *)window {
    if (![window isKindOfClass:[UIWindow class]]) return;
    if ([window isKindOfClass:[QQFarmOverlay class]]) return; // 自己的悬浮窗不装，免得自己挡自己
    if (objc_getAssociatedObject(window, kQQFarmTapGestureKey)) return;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                        action:@selector(handleTwoFingerDoubleTap:)];
    tap.numberOfTouchesRequired = 2;  // 双指
    tap.numberOfTapsRequired = 2;     // 双击
    tap.cancelsTouchesInView = NO;    // 不吞游戏/网页的触摸
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = self;
    [window addGestureRecognizer:tap];

    objc_setAssociatedObject(window, kQQFarmTapGestureKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSLog(@"[QQFarm] 已装上「双指双击」唤出手势: %@", NSStringFromClass([window class]));
}

#pragma mark - UIGestureRecognizerDelegate

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO; // 不让别人的手势把我们挤掉
}

#pragma mark - 触发

- (void)handleTwoFingerDoubleTap:(UITapGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateEnded) return;

    // 多个窗口都装了同一手势时会重复触发，这里 0.6 秒内只认一次
    static NSTimeInterval lastSummonAt = 0;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (now - lastSummonAt < 0.6) return;
    lastSummonAt = now;

    NSString *code = [QQFarmUtils getLastCapturedCode];
    if (code.length == 0) {
        NSLog(@"[QQFarm] 双指双击：还没有抓到 code，忽略");
        return;
    }
    NSLog(@"[QQFarm] 双指双击：唤出悬浮窗");
    [[QQFarmOverlay sharedInstance] showWithCode:code];
}

@end

#pragma mark - 找 keyWindow 并安装

/**
 * 不只看 keyWindow：小游戏/腾讯 SDK 可能把自己的窗口盖在上面，触摸实际落在它身上。
 * 所以给所有可见窗口都装一份，重复触发由 0.6 秒去重挡住。
 */
static void QQFarmInstallSummonGesture(void) {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    UIWindow *keyWindow = [UIApplication sharedApplication].keyWindow;
    if (keyWindow && ![windows containsObject:keyWindow]) {
        [windows addObject:keyWindow];
    }
    for (UIWindow *window in windows) {
        [[QQFarmGestureSummoner shared] installOnWindow:window];
    }
}

%hook UIWindow

/** 主窗口变成 keyWindow 的常规入口 */
- (void)makeKeyAndVisible {
    %orig;
    [[QQFarmGestureSummoner shared] installOnWindow:self];
}

/** 有些容器（小游戏/分屏/腾讯 SDK 的浮层）是 addSubview 上来再接管的，这里再兜一次 */
- (void)didAddSubview:(UIView *)subview {
    %orig;
    [[QQFarmGestureSummoner shared] installOnWindow:self];
}

%end

%ctor {
    // QQ 的窗口可能比插件晚一步就绪，分几档补装
    NSArray<NSNumber *> *delays = @[@0.5, @2.0, @5.0, @12.0];
    for (NSNumber *delay in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            QQFarmInstallSummonGesture();
        });
    }
}
