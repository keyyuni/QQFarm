#import <Foundation/Foundation.h>

// 悬浮窗是 .mm（Objective-C++），不加 extern "C" 这些 C 函数会被按 C++ 名字改编，
// 链接时对不上 QQFarmDiag.m 里的 C 符号。
#ifdef __cplusplus
extern "C" {
#endif

/**
 * 抓包链路诊断计数器。
 *
 * 目的：手机上不方便看 syslog，把「钩子挂没挂上 / 挂上后有没有命中 / 解析命中几条」
 * 计数出来，拼成一段文本显示在悬浮窗里，截图就能定位问题在哪一层。
 *
 * 键名约定：
 *   create.sr / create.ns          SRWebSocket / NSURLSessionWebSocketTask 创建次数
 *   recv.srFrame / recv.srPayload / recv.srMessage / recv.delegate / recv.wsTask
 *                                  各收包钩子的命中次数（帧 / 帧里取到数据 / 消息 / 代理 / 原生）
 *   frame / ident / friends       交给 QQFarmFriendCapture 后：收帧 / 认出登录 / 认出好友
 *
 * 一次性信息：
 *   mount          挂载结果摘要
 *   mount.frameSel 实际挂上的帧方法名
 *   sample         头几帧的 hex 头 + 解析出的 RPC 名（判断是不是 gate 封包）
 */
void QQFarmDiagReset(void);

void QQFarmDiagNote(NSString *key);
void QQFarmDiagAdd(NSString *key, long long amount);
long long QQFarmDiagCount(NSString *key);

/// 挂载结果之类的一次性信息，会原样出现在报告里
void QQFarmDiagSetInfo(NSString *key, NSString *value);
NSString *QQFarmDiagInfo(NSString *key);

/// 拼成可直接显示的诊断文本（多行，给悬浮窗弹窗用）
NSString *QQFarmDiagText(void);

#ifdef __cplusplus
}
#endif
