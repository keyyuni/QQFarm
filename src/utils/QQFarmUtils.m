#import "QQFarmUtils.h"
#import "QQFarmFriendCapture.h"
#import <UIKit/UIKit.h>

static NSString *gLastCapturedCode = nil;
static NSString *gLastCapturedOpenId = nil;

@implementation QQFarmUtils

+ (void)checkAndExtractCode:(NSURL *)url {
    if (!url) return;
    
    NSString *urlString = url.absoluteString;
    // 检查是否匹配目标域名和路径
    if ([urlString containsString:@"gate-obt.nqf.qq.com/prod/ws"]) {
        NSLog(@"[QQFarm] 🎯 捕获到目标 WebSocket URL: %@", urlString);

        // 新建网关卡 = 新的一次登录（换账号 / 重连），先清掉「当前会话」，
        // 收到的帧先进入未归属桶，等登录响应到达再归位
        [QQFarmFriendCapture noteNewConnection];
        
        NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        NSArray<NSURLQueryItem *> *queryItems = components.queryItems;
        
        NSString *code = nil;
        NSString *openId = nil;
        for (NSURLQueryItem *item in queryItems) {
            NSString *key = item.name.lowercaseString;
            NSString *value = item.value;
            if (value.length == 0) continue;
            if ([key isEqualToString:@"code"]) {
                code = value;
            } else if ([key isEqualToString:@"openid"] || [key isEqualToString:@"open_id"]) {
                openId = value;
            }
        }
        
        if (code.length > 0) {
            NSLog(@"[QQFarm] ✅ 成功提取 Code: %@", code);
            
            // 保存 Code
            gLastCapturedCode = [code copy];
            
            // 发送通知
            dispatch_async(dispatch_get_main_queue(), ^{
                [UIPasteboard generalPasteboard].string = code;
                [[NSNotificationCenter defaultCenter] postNotificationName:@"kQQFarmCodeCapturedNotification" object:nil userInfo:@{@"code": code}];
            });
        }
        if (openId.length > 0) {
            // 同一用户每次登录 openID 不变，作为账号指纹保存
            gLastCapturedOpenId = [openId copy];
        }
    }
}

+ (NSString *)getLastCapturedCode {
    return gLastCapturedCode;
}

+ (NSString *)getLastCapturedOpenId {
    return gLastCapturedOpenId;
}

+ (NSString *)configFilePath {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documentsDirectory = [paths firstObject] ?: NSTemporaryDirectory();
    NSString *qqFarmDir = [documentsDirectory stringByAppendingPathComponent:@"QQFarm"];

    NSFileManager *fileManager = [NSFileManager defaultManager];
    if (![fileManager fileExistsAtPath:qqFarmDir]) {
        [fileManager createDirectoryAtPath:qqFarmDir withIntermediateDirectories:YES attributes:nil error:nil];
    }

    return [qqFarmDir stringByAppendingPathComponent:@"config.plist"];
}

+ (NSDictionary *)loadConfig {
    NSDictionary *config = [NSDictionary dictionaryWithContentsOfFile:[self configFilePath]];
    return [config isKindOfClass:[NSDictionary class]] ? config : @{};
}

@end
