#import "QQFarmDiag.h"
#import <objc/runtime.h>

static NSMutableDictionary<NSString *, NSNumber *> *gCounters;
static NSMutableDictionary<NSString *, NSString *> *gInfos;

static void QQFarmDiagEnsure(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gCounters = [NSMutableDictionary dictionary];
        gInfos = [NSMutableDictionary dictionary];
    });
}

void QQFarmDiagReset(void) {
    QQFarmDiagEnsure();
    @synchronized (gCounters) {
        [gCounters removeAllObjects];
    }
}

void QQFarmDiagNote(NSString *key) {
    QQFarmDiagAdd(key, 1);
}

void QQFarmDiagAdd(NSString *key, long long amount) {
    if (key.length == 0) return;
    QQFarmDiagEnsure();
    @synchronized (gCounters) {
        long long value = [gCounters[key] longLongValue] + amount;
        gCounters[key] = @(value);
    }
}

long long QQFarmDiagCount(NSString *key) {
    QQFarmDiagEnsure();
    @synchronized (gCounters) {
        return [gCounters[key] longLongValue];
    }
}

void QQFarmDiagSetInfo(NSString *key, NSString *value) {
    if (key.length == 0) return;
    QQFarmDiagEnsure();
    @synchronized (gInfos) {
        gInfos[key] = value ?: @"";
    }
}

NSString *QQFarmDiagInfo(NSString *key) {
    QQFarmDiagEnsure();
    @synchronized (gInfos) {
        return gInfos[key];
    }
}

/** 把 SRWebSocket 上和收包可能相关的方法名捞出来，方法名猜错时靠这个纠正 */
static NSString *QQFarmDiagSRMethodList(void) {
    static NSString *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = objc_getClass("SRWebSocket");
        if (!cls) {
            cached = @"（没加载 SRWebSocket 类）";
            return;
        }
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        NSMutableArray<NSString *> *hits = [NSMutableArray array];
        NSArray<NSString *> *keywords = @[@"handle", @"receive", @"frame", @"message", @"data", @"stream"];
        for (unsigned int i = 0; i < count; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            NSString *lower = [name lowercaseString];
            for (NSString *keyword in keywords) {
                if ([lower containsString:keyword]) {
                    [hits addObject:name];
                    break;
                }
            }
        }
        if (methods) free(methods);
        cached = hits.count > 0
            ? [hits componentsJoinedByString:@" "]
            : @"（没找到相关方法）";
        if (cached.length > 220) {
            cached = [[cached substringToIndex:220] stringByAppendingString:@"…"];
        }
    });
    return cached;
}

NSString *QQFarmDiagText(void) {
    QQFarmDiagEnsure();

    NSString *mount = QQFarmDiagInfo(@"mount") ?: @"（未挂载）";
    if (mount.length == 0) mount = @"（未挂载）";

    NSString *text = [NSString stringWithFormat:
        @"抓包诊断（截图发我即可）\n"
        @"WS 创建：SR %lld / 原生 %lld\n"
        @"收包命中：SR消息 %lld / SR帧 %lld / 原生 %lld\n"
        @"帧 %lld · 登录 %lld · 好友 %lld\n"
        @"挂载：%@\n"
        @"SR 方法：%@",
        QQFarmDiagCount(@"create.sr"),
        QQFarmDiagCount(@"create.ns"),
        QQFarmDiagCount(@"recv.srMessage"),
        QQFarmDiagCount(@"recv.srFrame"),
        QQFarmDiagCount(@"recv.wsTask"),
        QQFarmDiagCount(@"frame"),
        QQFarmDiagCount(@"ident"),
        QQFarmDiagCount(@"friends"),
        mount,
        QQFarmDiagSRMethodList()];

    return text;
}
