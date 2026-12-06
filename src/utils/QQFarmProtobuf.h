#import <Foundation/Foundation.h>

/**
 * 好友条目（只保留解析所需的字段）
 */
@interface QQFarmFriendGid : NSObject
@property (nonatomic, assign) long long gid;
@property (nonatomic, copy) NSString *name;
@end

/**
 * 自己的账号身份（从登录响应里取）
 */
@interface QQFarmSelfIdentity : NSObject
@property (nonatomic, assign) long long gid;   // 农场全局 GID
@property (nonatomic, copy) NSString *name;    // 昵称
@property (nonatomic, copy) NSString *openId;  // 小游戏 openID（账号指纹）
@end

/**
 * 极简 protobuf 解析：从 gatepb.Message 里读出两类信息。
 *
 * 协议来源于服务端 core/src/proto/{game,userpb,friendpb}.proto：
 *   gatepb.Message         { meta = 1, body = 2 }
 *   gatepb.Meta            { service_name = 1, method_name = 2, error_code = 6 }
 *   userpb.LoginReply      { basic = 1 }              // PlayerLoginReply 同结构
 *   userpb.BasicInfo       { gid = 1, name = 2, open_id = 6 }
 *   friendpb.*Reply        { game_friends = 1 (repeated GameFriend) }
 *   GameFriend             { gid = 1, name = 3, remark = 5 }
 *
 * 只做“读”，不参与发包；解析失败一律返回 nil，交由调用方忽略。
 */
@interface QQFarmProtobuf : NSObject

/**
 * @param data     服务器→客户端的 WebSocket 二进制消息
 * @param complete 是否为全量好友列表（GetAll / SyncAll）
 * @param method   命中的 RPC 名称，例如 gamepb.friendpb.FriendService.GetAll
 * @return 好友数组；不是好友 RPC / 解析失败时返回 nil
 */
+ (NSArray<QQFarmFriendGid *> *)friendsFromGateMessage:(NSData *)data
                                              complete:(BOOL *)complete
                                                method:(NSString **)method;

/**
 * 从登录响应（gamepb.userpb.UserService.Login / PlayerLogin）里取自己的 gid / 昵称 / openID。
 *
 * @param data 服务器→客户端的 WebSocket 二进制消息
 * @return 身份信息；不是登录 RPC / 解析失败 / gid 无效时返回 nil
 */
+ (QQFarmSelfIdentity *)identityFromGateMessage:(NSData *)data;

/**
 * 诊断用：把一个收包拆成「前若干字节 hex | service.method err= body=」。
 * 不能当协议数据用，只为了在手机上判断「这帧到底是不是 gate 封包」。
 */
+ (NSString *)debugDescribe:(NSData *)data;

@end
