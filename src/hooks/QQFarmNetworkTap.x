#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "../utils/QQFarmFriendCapture.h"
#import "../utils/QQFarmDiag.h"

/**
 * WebSocket 收包旁路。
 *
 * 不走 %hook 的原因：SRWebSocket 的收包入口是私有/半私有方法，不同版本名字不同
 * （有的是 handleMessage:，有的是 _handleMessage:），而且这个类可能在 QQ 启动
 * 之后才由动态库载入。这里用 class_getInstanceMethod + method_setImplementation
 * 动态挂载，并且：
 *
 *   - 同一个方法只挂一次（挂两次会丢掉 orig 链）
 *   - 类还没加载 / 方法名不对时只记一笔，不崩 QQ
 *   - 分几次延时重试，等 QQ 把 SocketRocket 载进来
 *
 * 挂载结果和命中次数写进诊断，悬浮窗里能直接看，不用 syslog。
 */

typedef void (*QFMessageFn)(id, SEL, id);
typedef void (*QFFrameFn)(id, SEL, NSData *, NSInteger);
typedef void (*QFReceiveFn)(id, SEL, void (^)(NSURLSessionWebSocketMessage *, NSError *));

static IMP gOriginalHandleMessage;
static IMP gOriginalHandleFrame;
static IMP gOriginalReceiveMessage;

static void QFHandleMessage(id self, SEL _cmd, id message) {
    QQFarmDiagNote(@"recv.srMessage");
    @try {
        if ([message isKindOfClass:[NSData class]]) {
            [QQFarmFriendCapture handleWebSocketPayload:(NSData *)message];
        } else if ([message isKindOfClass:[NSString class]]) {
            [QQFarmFriendCapture handleWebSocketPayload:[(NSString *)message dataUsingEncoding:NSUTF8StringEncoding]];
        }
    } @catch (NSException *exception) {
        NSLog(@"[QQFarm] 收包解析异常: %@", exception.reason);
    }
    if (gOriginalHandleMessage) {
        ((QFMessageFn)gOriginalHandleMessage)(self, _cmd, message);
    }
}

static void QFHandleFrame(id self, SEL _cmd, NSData *data, NSInteger opcode) {
    QQFarmDiagNote(@"recv.srFrame");
    // SROpCode: 0 continue, 1 text, 2 binary
    if (opcode == 2) {
        @try {
            [QQFarmFriendCapture handleWebSocketPayload:data];
        } @catch (NSException *exception) {
            NSLog(@"[QQFarm] 收帧解析异常: %@", exception.reason);
        }
    }
    if (gOriginalHandleFrame) {
        ((QFFrameFn)gOriginalHandleFrame)(self, _cmd, data, opcode);
    }
}

static void QFReceiveMessage(id self, SEL _cmd, void (^completion)(NSURLSessionWebSocketMessage *, NSError *)) {
    QQFarmDiagNote(@"recv.wsTask");
    void (^passthrough)(NSURLSessionWebSocketMessage *, NSError *) = [completion copy];
    void (^wrapper)(NSURLSessionWebSocketMessage *, NSError *) = ^(NSURLSessionWebSocketMessage *message, NSError *error) {
        @try {
            if (message.type == NSURLSessionWebSocketMessageTypeData && message.data.length > 0) {
                [QQFarmFriendCapture handleWebSocketPayload:message.data];
            } else if (message.string.length > 0) {
                [QQFarmFriendCapture handleWebSocketPayload:[message.string dataUsingEncoding:NSUTF8StringEncoding]];
            }
        } @catch (NSException *exception) {
            NSLog(@"[QQFarm] 原生 WS 解析异常: %@", exception.reason);
        }
        if (passthrough) passthrough(message, error);
    };
    if (gOriginalReceiveMessage) {
        ((QFReceiveFn)gOriginalReceiveMessage)(self, _cmd, wrapper);
    }
}

#pragma mark - 挂载

static BOOL gSRMessageDone;   // SRWebSocket 消息入口
static BOOL gSRFrameDone;     // SRWebSocket 帧入口
static BOOL gWSTaskDone;      // NSURLSessionWebSocketTask 收包
static NSInteger gMountAttempt;

static BOOL QFHasClass(const char *name) {
    return objc_getClass(name) != NULL;
}

static BOOL QFTryHook(const char *className, const char *selectorName, IMP replacement, IMP *original) {
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    SEL selector = sel_registerName(selectorName);
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    *original = method_setImplementation(method, replacement);
    NSLog(@"[QQFarm] 已挂载收包钩子: %s %s", className, selectorName);
    return YES;
}

static void QFMountAll(void) {
    gMountAttempt++;

    if (!gSRMessageDone) {
        // SocketRocket 各版本：handleMessage: / _handleMessage:
        gSRMessageDone = QFTryHook("SRWebSocket", "handleMessage:", (IMP)QFHandleMessage, &gOriginalHandleMessage)
                      || QFTryHook("SRWebSocket", "_handleMessage:", (IMP)QFHandleMessage, &gOriginalHandleMessage);
    }
    if (!gSRFrameDone) {
        gSRFrameDone = QFTryHook("SRWebSocket", "handleFrameWithData:opcode:", (IMP)QFHandleFrame, &gOriginalHandleFrame)
                    || QFTryHook("SRWebSocket", "_handleFrameWithData:opcode:", (IMP)QFHandleFrame, &gOriginalHandleFrame);
    }
    if (!gWSTaskDone) {
        gWSTaskDone = QFTryHook("NSURLSessionWebSocketTask", "receiveMessageWithCompletionHandler:",
                                (IMP)QFReceiveMessage, &gOriginalReceiveMessage);
    }

    BOOL complete = gSRMessageDone && gSRFrameDone && gWSTaskDone;
    NSString *summary = [NSString stringWithFormat:@"SR消息%@ SR帧%@ 原生%@（第 %ld 次）",
                         gSRMessageDone ? @"✓" : @"✗",
                         gSRFrameDone ? @"✓" : @"✗",
                         gWSTaskDone ? @"✓" : @"✗",
                         (long)gMountAttempt];
    QQFarmDiagSetInfo(@"mount", summary);
    NSLog(@"[QQFarm] 收包钩子状态: %@ | SR类%@", summary, QFHasClass("SRWebSocket") ? @"已加载" : @"未加载");

    if (complete) return;

    // 类和动态库可能晚于插件载入，分几档重试
    NSArray<NSNumber *> *delays = @[@(1.0), @(3.0), @(8.0), @(20.0), @(45.0)];
    if (gMountAttempt - 1 < (NSInteger)delays.count) {
        double delay = [delays[gMountAttempt - 1] doubleValue];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            QFMountAll();
        });
    }
}

%ctor {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        QFMountAll();
    });
}
