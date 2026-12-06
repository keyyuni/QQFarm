#import <Foundation/Foundation.h>

extern NSString *const kQQFarmFriendsUpdatedNotification;

/**
 * 好友 GID 抓取器
 *
 * 工作方式：hook 到 WebSocket 收包后，把每一帧交给 QQFarmProtobuf 解析：
 *
 * 1. gamepb.userpb.UserService.Login / PlayerLogin 的响应 → 自己的 GID / 昵称 / openID，
 *    用 openID（以及 GID、code）把这次登录会话对应到服务端账号，做到自动匹配；
 * 2. gamepb.friendpb.FriendService 的 GetAll / SyncAll / GetGameFriends → 好友 GID，
 *    按会话分别累计到本地（Documents/QQFarm/friends.plist），
 *    再上传到服务端的「已知好友 GID」列表：
 *        POST /api/friend-known-gids/batch-add
 *        headers: x-account-id / x-admin-token
 *        body:    { "gids": ["123", "456"] }
 *
 * 服务端接口是增量合并（store.setKnownFriendGids），不会覆盖机器人自己
 * 通过游戏协议同步到的好友，因此全量/分批抓取都可以放心重复上传。
 *
 * 自动匹配的顺序：openID 绑定 → 自己的 GID 绑定 → code 绑定 → 昵称唯一匹配；
 * 手动点过一次「更新 / 添加账号」会把这些绑定写下来，之后同一账号登录就自动归位。
 */
@interface QQFarmFriendCapture : NSObject

/// 处理一条服务器→客户端的 WebSocket 消息（二进制，gatepb.Message）
+ (void)handleWebSocketPayload:(NSData *)payload;

/**
 * 网关卡新建连接时调用（每次换账号 / 重新登录都会新建）。
 * 清掉「当前会话」，让随后的收包先落到未归属桶里，等登录响应到达再认领，
 * 避免切换账号时把新账号的好友记到上一个账号名下。
 */
+ (void)noteNewConnection;

/// 当前会话累计的好友 GID（字符串形式，按数值升序）；没有会话时返回全部
+ (NSArray<NSString *> *)capturedGids;

/// 已累计的好友数量（所有会话合计）
+ (NSInteger)capturedCount;

/// 某个服务端账号已累计的好友数量
+ (NSInteger)capturedCountForAccount:(NSString *)accountId;

/// 待同步（新增后还没上传成功）的好友数量，全部账号合计
+ (NSInteger)pendingCount;

/// 某个服务端账号待同步的好友数量
+ (NSInteger)pendingCountForAccount:(NSString *)accountId;

/// 当前登录会话匹配到的服务端账号 ID；未匹配返回 nil
+ (NSString *)currentAccountId;

/// 当前登录会话的昵称 / GID 描述，例如「张三 · GID 1000123」；未知返回 nil
+ (NSString *)currentSelfDescription;

/// 当前登录会话里抓到的人物昵称（不含 GID 后缀），用于「添加账号」的备注默认值
+ (NSString *)currentSelfName;

/// 手机端为某个账号记录到的农场 GID（匹配上的那个会话自己的 GID）；未知返回 nil
+ (NSString *)selfGidForAccount:(NSString *)accountId;

/// 清空本地缓存（只影响手机端，不影响服务器）
+ (void)clearCaptured;

/**
 * 把当前登录会话（以及当前 code）绑定到服务端账号 ID。
 * 手动点「更新 / 添加账号」成功后会调用；同时记下 openID / GID → 账号 的映射，
 * 下次同一账号登录时自动匹配，无需再点。
 */
+ (void)rememberAccountId:(NSString *)accountId;

/// 最近一次绑定的账号 ID（当前会话优先，其次手动绑定）
+ (NSString *)rememberedAccountId;

/**
 * 服务端账号被删掉后，把手机端指向它的绑定全部抹掉。
 * 三张指纹表（openID / GID / code）里的映射、会话上的 accountId、手动绑定都会清；
 * 已抓到的好友 GID 保留（会话不删），并全部回到「待同步」，重新添加账号后能一次上传。
 */
+ (void)forgetAccountId:(NSString *)accountId;

/// 主动用服务端账号列表做一次匹配（读取 settings 里的服务器 / Token）
+ (void)refreshAccountBinding;

/// 上传到指定账号；accountId 传 nil 时使用当前会话匹配到的账号
+ (void)uploadToAccount:(NSString *)accountId
            completion:(void (^)(BOOL ok, NSString *message))completion;

@end
