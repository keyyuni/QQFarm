#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "../utils/QQFarmFriendCapture.h"

/**
 * WebSocket 收包旁路。
 *
 * 不走 %hook 的原因：SRWebSocket 的收包入口是私有方法，不同版本名字不同；
 * NSURLSessionWebSocketTask 的收包回调是 block。这里统一用
 * class_getInstanceMethod + method_setImplementation 动态挂载，
 * 方法不存在时只打日志、不调用 %orig，避免把 QQ 弄崩。
 *
 * gatepb.Message 的解析交给 QQFarmProtobuf，只有好友 RPC 才会入库。
 */

typedef void (*QFMessageFn)(id, SEL, id);
typedef void (*QFFrameFn)(id, SEL, NSData *, NSInteger);
typedef void (*QFReceiveFn)(id, SEL, void (^)(NSURLSessionWebSocketMessage *, NSError *));

static IMP gOriginalHandleMessage;
static IMP gOriginalHandleFrame;
static IMP gOriginalReceiveMessage;

static void QFHandleMessage(id self, SEL _cmd, id message) {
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

static void QFSwizzle(const char *className, const char *selectorName, IMP replacement, IMP *original) {
    Class cls = objc_getClass(className);
    if (!cls) {
        NSLog(@"[QQFarm] 未找到类 %s，跳过 %s", className, selectorName);
        return;
    }
    SEL selector = sel_registerName(selectorName);
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) {
        NSLog(@"[QQFarm] %s 没有 %s，跳过", className, selectorName);
        return;
    }
    *original = method_setImplementation(method, replacement);
    NSLog(@"[QQFarm] 已挂载收包钩子: %s %s", className, selectorName);
}

%ctor {
    QFSwizzle("SRWebSocket", "_handleMessage:", (IMP)QFHandleMessage, &gOriginalHandleMessage);
    QFSwizzle("SRWebSocket", "_handleFrameWithData:opcode:", (IMP)QFHandleFrame, &gOriginalHandleFrame);
    QFSwizzle("NSURLSessionWebSocketTask", "receiveMessageWithCompletionHandler:", (IMP)QFReceiveMessage, &gOriginalReceiveMessage);
}
