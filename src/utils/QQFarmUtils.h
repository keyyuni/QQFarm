#import <Foundation/Foundation.h>

/**
 * 工具类：QQFarmUtils
 * 提供 URL 检查和 code 提取功能
 */
@interface QQFarmUtils : NSObject

/**
 * 检查 URL 并提取 code 参数
 * @param url 需要检查的 URL 对象
 */
+ (void)checkAndExtractCode:(NSURL *)url;

/**
 * 获取最后一次捕获到的 Code
 * @return 捕获到的 Code，如果没有则返回 nil
 */
+ (NSString *)getLastCapturedCode;

/**
 * 获取最后一次捕获到的 openID
 *
 * 网关地址形如
 *   wss://gate-obt.nqf.qq.com/prod/ws?platform=...&code=<CODE>&openID=<OPENID>
 * openID 是「用户 + 小游戏」维度的稳定身份，用来把抓到的数据挂到对应账号上，
 * 比每次登录都会变的 code 更适合做账号指纹。
 */
+ (NSString *)getLastCapturedOpenId;

/**
 * 配置文件路径 (Documents/QQFarm/config.plist)，目录不存在时会自动创建
 */
+ (NSString *)configFilePath;

/**
 * 读取配置 (QQFarmServer / QQFarmToken)
 */
+ (NSDictionary *)loadConfig;

@end
