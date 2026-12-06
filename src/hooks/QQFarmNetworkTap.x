#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <string.h>
#import "../utils/QQFarmFriendCapture.h"
#import "../utils/QQFarmDiag.h"

/**
 * WebSocket 收包旁路。
 *
 * 不走 %hook 的原因：SRWebSocket 的收包入口是私有/半私有方法，不同版本名字不同
 * （现代 SocketRocket 是 _handleFrameWithData:opCode:，老版本是 handleMessage:），
 * 而且这个类可能在 QQ 启动之后才由动态库载入。这里用
 * class_getInstanceMethod + method_setImplementation 动态挂载，并且：
 *
 *   - 同一个方法只挂一次（挂两次会丢掉 orig 链）
 *   - 类还没加载 / 方法名不对时只记一笔，不崩 QQ
 *   - 分几次延时重试，等 QQ 把 SocketRocket 载进来
 *   - 帧数据可能是 id<SRWebSocketFrameData> 而不是 NSData，统一抽 data 出来
 *
 * 挂载结果、命中的选择器、命中次数都写进诊断，悬浮窗里能直接看，不用 syslog。
 *
 * v1.3.1：真机诊断显示方法表里是 `_handleFrameWithData:opCode:`（大写 C），
 * 之前挂的是 `...opcode:`（全小写）→ class_getInstanceMethod 返回 NULL，
 * 所以「SR 帧 ✗」。这里补齐正确拼写，并加一条 delegate 兜底路径。
 */

typedef void (*QFMessageFn)(id, SEL, id);
typedef void (*QFFrameFn)(id, SEL, id, NSInteger);
typedef void (*QFReplyFn)(id, SEL, void (^)(NSURLSessionWebSocketMessage *, NSError *));
typedef void (*QFDelegateMessageFn)(id, SEL, id, id);

static IMP gOriginalHandleMessage;
static IMP gOriginalHandleFrame;
static IMP gOriginalReceiveMessage;
static IMP gOriginalDelegateMessage;

#pragma mark - 帧数据取 body

/** SRWebSocketFrameData 协议只保证有 -data，个别版本叫 payload；ARC 下不能直接 performSelector */
@protocol QFFrameDataLike <NSObject>
@optional
- (NSData *)data;
- (NSData *)payload;
- (NSData *)payloadData;
- (NSData *)rawData;
@end

static NSData *QFExtractFrameData(id frameData) {
    if (!frameData) return nil;
    if ([frameData isKindOfClass:[NSData class]]) return (NSData *)frameData;
    if ([frameData isKindOfClass:[NSString class]]) {
        return [(NSString *)frameData dataUsingEncoding:NSUTF8StringEncoding];
    }
    id<QFFrameDataLike> likable = (id<QFFrameDataLike>)frameData;
    if ([frameData respondsToSelector:@selector(data)]) {
        NSData *value = [likable data];
        if (value.length > 0) return value;
    }
    if ([frameData respondsToSelector:@selector(payload)]) {
        NSData *value = [likable payload];
        if (value.length > 0) return value;
    }
    if ([frameData respondsToSelector:@selector(payloadData)]) {
        NSData *value = [likable payloadData];
        if (value.length > 0) return value;
    }
    if ([frameData respondsToSelector:@selector(rawData)]) {
        NSData *value = [likable rawData];
        if (value.length > 0) return value;
    }
    return nil;
}

static void QFFeedPayload(NSData *payload, const char *source) {
    if (payload.length == 0) return;
    @try {
        [QQFarmFriendCapture handleWebSocketPayload:payload];
    } @catch (NSException *exception) {
        NSLog(@"[QQFarm] %s 解析异常: %@", source, exception.reason);
    }
}

#pragma mark - 各收包入口

static void QFHandleMessage(id self, SEL _cmd, id message) {
    QQFarmDiagNote(@"recv.srMessage");
    if ([message isKindOfClass:[NSData class]]) {
        QFFeedPayload((NSData *)message, "srMessage");
    } else if ([message isKindOfClass:[NSString class]]) {
        QFFeedPayload([(NSString *)message dataUsingEncoding:NSUTF8StringEncoding], "srMessage");
    }
    if (gOriginalHandleMessage) {
        ((QFMessageFn)gOriginalHandleMessage)(self, _cmd, message);
    }
}

static void QFHandleFrame(id self, SEL _cmd, id frameData, NSInteger opCode) {
    QQFarmDiagNote(@"recv.srFrame");
    // SROpCode: 1 text / 2 binary / 8 close / 9 ping / 10 pong
    if (opCode == 1 || opCode == 2) {
        QQFarmDiagNote(@"recv.srPayload");
        QFFeedPayload(QFExtractFrameData(frameData), "srFrame");
    }
    if (gOriginalHandleFrame) {
        ((QFFrameFn)gOriginalHandleFrame)(self, _cmd, frameData, opCode);
    }
}

static void QFReceiveMessage(id self, SEL _cmd, void (^completion)(NSURLSessionWebSocketMessage *, NSError *)) {
    QQFarmDiagNote(@"recv.wsTask");
    void (^passthrough)(NSURLSessionWebSocketMessage *, NSError *) = [completion copy];
    void (^wrapper)(NSURLSessionWebSocketMessage *, NSError *) = ^(NSURLSessionWebSocketMessage *message, NSError *error) {
        if (message.type == NSURLSessionWebSocketMessageTypeData && message.data.length > 0) {
            QFFeedPayload(message.data, "wsTask");
        } else if (message.string.length > 0) {
            QFFeedPayload([message.string dataUsingEncoding:NSUTF8StringEncoding], "wsTask");
        }
        if (passthrough) passthrough(message, error);
    };
    if (gOriginalReceiveMessage) {
        ((QFReplyFn)gOriginalReceiveMessage)(self, _cmd, wrapper);
    }
}

/** 兜底：业务方自己的 SRWebSocketDelegate 回调，能在 SR 内部实现改名时继续拿到数据 */
static void QFDelegateMessage(id self, SEL _cmd, id webSocket, id message) {
    QQFarmDiagNote(@"recv.delegate");
    if ([message isKindOfClass:[NSData class]]) {
        QFFeedPayload((NSData *)message, "delegate");
    } else if ([message isKindOfClass:[NSString class]]) {
        QQFarmDiagNote(@"recv.delegateString");
        QFFeedPayload([(NSString *)message dataUsingEncoding:NSUTF8StringEncoding], "delegate");
    }
    if (gOriginalDelegateMessage) {
        ((QFDelegateMessageFn)gOriginalDelegateMessage)(self, _cmd, webSocket, message);
    }
}

#pragma mark - 挂载

static BOOL gSRMessageDone;    // SRWebSocket 消息入口
static BOOL gSRFrameDone;      // SRWebSocket 帧入口（现代版本，主要路径）
static BOOL gWSTaskDone;       // NSURLSessionWebSocketTask 收包
static BOOL gDelegateDone;     // 业务方 delegate
static NSString *gSRFrameSelector;   // 实际挂上的帧方法名
static NSInteger gMountAttempt;
static NSInteger gDelegateScanCount;

static BOOL QFTryHook(const char *className, const char *selectorName, IMP replacement, IMP *original) {
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    SEL selector = sel_registerName(selectorName);
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    IMP current = method_getImplementation(method);
    if (current == replacement) { // 已经挂过（比如同一个方法两个候选名都命中）
        return YES;
    }
    *original = method_setImplementation(method, replacement);
    NSLog(@"[QQFarm] 已挂载收包钩子: %s %s", className, selectorName);
    return YES;
}

/** 扫描所有已加载类，挂 business 侧的 webSocket:didReceiveMessage: 类回调 */
static NSInteger QFHookDelegateMethods(void) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return 0;
    Class *classes = (Class *)calloc((size_t)count, sizeof(Class));
    if (!classes) return 0;
    count = objc_getClassList(classes, count);

    NSArray<NSString *> *selectors = @[
        @"webSocket:didReceiveMessage:",
        @"webSocket:didReceiveMessageWithString:",
        @"webSocket:didReceiveMessageWithData:"
    ];

    NSInteger hooked = 0;
    for (int i = 0; i < count; i++) {
        Class cls = classes[i];
        const char *name = class_getName(cls);
        if (!name || strncmp(name, "QQFarm", 6) == 0) continue;
        for (NSString *selectorName in selectors) {
            SEL selector = NSSelectorFromString(selectorName);
            Method method = class_getInstanceMethod(cls, selector);
            if (!method) continue;
            if (method_getImplementation(method) == (IMP)QFDelegateMessage) continue;
            gOriginalDelegateMessage = method_setImplementation(method, (IMP)QFDelegateMessage);
            NSLog(@"[QQFarm] 已挂载 delegate 收包: %s %s", name, selectorName.UTF8String);
            hooked++;
        }
    }
    free(classes);
    return hooked;
}

static void QFMountAll(void) {
    gMountAttempt++;

    if (!gSRMessageDone) {
        gSRMessageDone = QFTryHook("SRWebSocket", "handleMessage:", (IMP)QFHandleMessage, &gOriginalHandleMessage)
                      || QFTryHook("SRWebSocket", "_handleMessage:", (IMP)QFHandleMessage, &gOriginalHandleMessage);
    }
    if (!gSRFrameDone) {
        // 真机方法表里是大写 C 的 opCode；小写那份是别的版本，留着不吃亏
        if (QFTryHook("SRWebSocket", "_handleFrameWithData:opCode:", (IMP)QFHandleFrame, &gOriginalHandleFrame)) {
            gSRFrameDone = YES;
            gSRFrameSelector = @"_handleFrameWithData:opCode:";
        } else if (QFTryHook("SRWebSocket", "handleFrameWithData:opCode:", (IMP)QFHandleFrame, &gOriginalHandleFrame)) {
            gSRFrameDone = YES;
            gSRFrameSelector = @"handleFrameWithData:opCode:";
        } else if (QFTryHook("SRWebSocket", "_handleFrameWithData:opcode:", (IMP)QFHandleFrame, &gOriginalHandleFrame)) {
            gSRFrameDone = YES;
            gSRFrameSelector = @"_handleFrameWithData:opcode:";
        } else if (QFTryHook("SRWebSocket", "handleFrameWithData:opcode:", (IMP)QFHandleFrame, &gOriginalHandleFrame)) {
            gSRFrameDone = YES;
            gSRFrameSelector = @"handleFrameWithData:opcode:";
        }
    }
    if (!gWSTaskDone) {
        gWSTaskDone = QFTryHook("NSURLSessionWebSocketTask", "receiveMessageWithCompletionHandler:",
                                (IMP)QFReceiveMessage, &gOriginalReceiveMessage);
    }
    if (!gDelegateDone && !gSRFrameDone && !gSRMessageDone && gDelegateScanCount < 3) {
        gDelegateScanCount++;
        if (QFHookDelegateMethods() > 0) gDelegateDone = YES;
    }

    BOOL enough = gSRFrameDone || gSRMessageDone || gDelegateDone;
    NSString *summary = [NSString stringWithFormat:@"帧%@ 消息%@ 代理%@ 原生%@（第 %ld 次）",
                         gSRFrameDone ? @"✓" : @"✗",
                         gSRMessageDone ? @"✓" : @"✗",
                         gDelegateDone ? @"✓" : @"✗",
                         gWSTaskDone ? @"✓" : @"✗",
                         (long)gMountAttempt];
    QQFarmDiagSetInfo(@"mount", summary);
    if (gSRFrameSelector.length > 0) QQFarmDiagSetInfo(@"mount.frameSel", gSRFrameSelector);
    NSLog(@"[QQFarm] 收包钩子状态: %@ | SR类%@", summary, objc_getClass("SRWebSocket") ? @"已加载" : @"未加载");

    if (enough) return;

    // 类和动态库可能晚于插件载入，分几档重试；最后一档拉长到 150 秒，覆盖慢启动
    NSArray<NSNumber *> *delays = @[@0.3, @0.7, @1.5, @3.0, @6.0, @12.0, @25.0, @50.0, @90.0, @150.0];
    NSInteger index = gMountAttempt - 1;
    if (index < (NSInteger)delays.count) {
        double delay = [delays[(NSUInteger)index] doubleValue];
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
