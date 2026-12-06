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
    Class cls = objc_getClass("SRWebSocket");
    if (!cls) return @"（没加载 SRWebSocket 类）";

    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    NSArray<NSString *> *keywords = @[@"frame", @"messag", @"receive", @"handleevent", @"stream"];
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

    if (hits.count == 0) return @"（没找到收包相关方法）";
    NSString *joined = [hits componentsJoinedByString:@" "];
    if (joined.length > 420) {
        joined = [[joined substringToIndex:420] stringByAppendingString:@"…"];
    }
    return joined;
}

NSString *QQFarmDiagText(void) {
    QQFarmDiagEnsure();

    NSString *mount = QQFarmDiagInfo(@"mount") ?: @"（未挂载）";
    if (mount.length == 0) mount = @"（未挂载）";

    NSString *frameSel = QQFarmDiagInfo(@"mount.frameSel");
    NSString *sample = QQFarmDiagInfo(@"sample");

    NSMutableString *text = [NSMutableString stringWithFormat:
        @"抓包诊断（截图发我即可）\n"
        @"WS 创建：SR %lld / 原生 %lld\n"
        @"收包命中：SR帧 %lld（取到 %lld）/ 消息 %lld / 代理 %lld / 原生 %lld\n"
        @"帧 %lld · 登录 %lld · 好友 %lld\n"
        @"挂载：%@\n",
        QQFarmDiagCount(@"create.sr"),
        QQFarmDiagCount(@"create.ns"),
        QQFarmDiagCount(@"recv.srFrame"),
        QQFarmDiagCount(@"recv.srPayload"),
        QQFarmDiagCount(@"recv.srMessage"),
        QQFarmDiagCount(@"recv.delegate"),
        QQFarmDiagCount(@"recv.wsTask"),
        QQFarmDiagCount(@"frame"),
        QQFarmDiagCount(@"ident"),
        QQFarmDiagCount(@"friends"),
        mount];

    if (frameSel.length > 0) {
        [text appendFormat:@"帧方法：%@\n", frameSel];
    }
    if (sample.length > 0) {
        [text appendFormat:@"样本：%@\n", sample];
    }
    [text appendFormat:@"SR 方法：%@", QQFarmDiagSRMethodList()];

    return text;
}
