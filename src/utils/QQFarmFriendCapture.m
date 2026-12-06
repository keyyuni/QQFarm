#import "QQFarmFriendCapture.h"
#import "QQFarmDiag.h"
#import "QQFarmProtobuf.h"
#import "QQFarmUtils.h"

NSString *const kQQFarmFriendsUpdatedNotification = @"kQQFarmFriendsUpdatedNotification";

@interface QQFarmFriendCapture (PrivateIngest)
+ (BOOL)handleFriendPayload:(NSData *)payload;
@end

/** 登录前抓到的帧落在这个会话里（没有身份，也就没法匹配账号） */
static NSString *const kQQFarmUnattributedKey = @"u:";

/** 会话键 -> { openId, gid, name, accountId, gids, names, pending } */
static NSMutableDictionary<NSString *, NSMutableDictionary *> *gSessions;
static NSString *gCurrentSessionKey;

/** 账号指纹 -> 账号 ID（自动匹配用） */
static NSMutableDictionary<NSString *, NSString *> *gBindingsByOpenId;
static NSMutableDictionary<NSString *, NSString *> *gBindingsByGid;
static NSMutableDictionary<NSString *, NSString *> *gBindingsByCode;

/** 最近一次手动绑定的账号；窗口期内新出现的会话可以认定属于它 */
static NSString *gManualAccountId;
static NSTimeInterval gManualBindAt;
static const NSTimeInterval kQQFarmManualBindWindow = 900.0;

static BOOL gUploading;
static NSUInteger gUploadRevision;
static dispatch_queue_t gPersistQueue;
static dispatch_once_t gLoadOnce;

/** 服务端账号列表（用于 code / 昵称匹配），30 秒内复用 */
static BOOL gResolving;
static NSArray *gAccountsCache;
static NSTimeInterval gAccountsFetchedAt;

/** 本次运行里是否出现过「登录前抓包」，用于登录后把这几帧认领到会话 */
static BOOL gUnattributedThisRun;

/// 内部方法声明（避免与实现顺序相关的编译告警）
@interface QQFarmFriendCapture ()
+ (NSString *)storePath;
+ (NSMutableDictionary *)mutableSessionFromDictionary:(NSDictionary *)dict;
+ (void)ensureLoaded;
+ (void)persist;
+ (void)notifyChanged;
+ (NSString *)sessionKeyForOpenId:(NSString *)openId gid:(NSString *)gid;
+ (NSMutableDictionary *)sessionForKey:(NSString *)key create:(BOOL)create;
+ (void)bindSession:(NSMutableDictionary *)session toAccount:(NSString *)accountId;
+ (NSString *)boundAccountForSession:(NSDictionary *)session;
+ (NSString *)manualAccountForNewSession:(NSMutableDictionary *)session key:(NSString *)key;
+ (void)ingestIdentity:(QQFarmSelfIdentity *)identity;
+ (NSArray<NSString *> *)sortedGids:(NSArray<NSString *> *)gids;
+ (NSString *)matchAccountForSession:(NSDictionary *)session inAccounts:(NSArray *)accounts;
+ (void)applyAccount:(NSString *)accountId toSession:(NSString *)sessionKey;
+ (void)resolveAccountFromServerForSession:(NSString *)sessionKey;
+ (NSString *)autoUploadAccountId;
+ (NSArray<NSString *> *)gidsForAccount:(NSString *)accountId includeUnattributed:(BOOL)includeUnattributed;
+ (void)scheduleAutoUpload;
@end

@implementation QQFarmFriendCapture

#pragma mark - 本地存储

+ (NSString *)storePath {
    NSString *dir = [[QQFarmUtils configFilePath] stringByDeletingLastPathComponent];
    return [dir stringByAppendingPathComponent:@"friends.plist"];
}

+ (NSMutableDictionary *)mutableSessionFromDictionary:(NSDictionary *)dict {
    NSMutableDictionary *session = [NSMutableDictionary dictionary];

    if ([dict[@"openId"] isKindOfClass:[NSString class]]) session[@"openId"] = dict[@"openId"];
    if ([dict[@"gid"] isKindOfClass:[NSString class]]) session[@"gid"] = dict[@"gid"];
    if ([dict[@"name"] isKindOfClass:[NSString class]]) session[@"name"] = dict[@"name"];
    if ([dict[@"accountId"] isKindOfClass:[NSString class]]) session[@"accountId"] = dict[@"accountId"];
    if ([dict[@"code"] isKindOfClass:[NSString class]]) session[@"code"] = dict[@"code"];

    NSMutableArray<NSString *> *gids = [NSMutableArray array];
    id rawGids = dict[@"gids"];
    if ([rawGids isKindOfClass:[NSArray class]]) {
        for (id value in rawGids) {
            NSString *gid = [value description];
            if (gid.length == 0 || [gids containsObject:gid]) continue;
            [gids addObject:gid];
        }
    }
    session[@"gids"] = gids;

    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    id rawNames = dict[@"names"];
    if ([rawNames isKindOfClass:[NSDictionary class]]) [names addEntriesFromDictionary:rawNames];
    session[@"names"] = names;

    id pending = dict[@"pending"];
    session[@"pending"] = [pending isKindOfClass:[NSNumber class]] ? @([pending integerValue]) : @0;
    return session;
}

+ (void)ensureLoaded {
    dispatch_once(&gLoadOnce, ^{
        gPersistQueue = dispatch_queue_create("com.qqfarm.friends", DISPATCH_QUEUE_SERIAL);
        gSessions = [NSMutableDictionary dictionary];
        gBindingsByOpenId = [NSMutableDictionary dictionary];
        gBindingsByGid = [NSMutableDictionary dictionary];
        gBindingsByCode = [NSMutableDictionary dictionary];

        NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:[self storePath]];
        if (![stored isKindOfClass:[NSDictionary class]]) return;

        NSDictionary *sessions = stored[@"sessions"];
        if ([sessions isKindOfClass:[NSDictionary class]]) {
            [sessions enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
                if (![key isKindOfClass:[NSString class]] || ![value isKindOfClass:[NSDictionary class]]) return;
                gSessions[key] = [self mutableSessionFromDictionary:value];
            }];
        }

        NSDictionary *bindings = stored[@"bindings"];
        if ([bindings isKindOfClass:[NSDictionary class]]) {
            NSDictionary *byOpenId = bindings[@"openId"];
            if ([byOpenId isKindOfClass:[NSDictionary class]]) [gBindingsByOpenId addEntriesFromDictionary:byOpenId];
            NSDictionary *byGid = bindings[@"gid"];
            if ([byGid isKindOfClass:[NSDictionary class]]) [gBindingsByGid addEntriesFromDictionary:byGid];
            NSDictionary *byCode = bindings[@"code"];
            if ([byCode isKindOfClass:[NSDictionary class]]) [gBindingsByCode addEntriesFromDictionary:byCode];
        }

        id manualAccount = stored[@"accountId"];
        if ([manualAccount isKindOfClass:[NSString class]] && [manualAccount length] > 0) {
            gManualAccountId = [manualAccount copy];
        }

        // ---- v1 数据迁移：{ gids, names, accountId } -> 一条 legacy 会话 ----
        if (gSessions.count == 0 && [stored[@"gids"] isKindOfClass:[NSArray class]]) {
            NSMutableDictionary *legacy = [self mutableSessionFromDictionary:@{
                @"gids": stored[@"gids"] ?: @[],
                @"names": stored[@"names"] ?: @{},
                @"accountId": gManualAccountId ?: @"",
                @"pending": @0,
            }];
            legacy[@"legacy"] = @YES;
            gSessions[kQQFarmUnattributedKey] = legacy;
        }
    });
}

+ (void)persist {
    NSDictionary *snapshot;
    @synchronized (self) {
        NSMutableDictionary *sessions = [NSMutableDictionary dictionary];
        [gSessions enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSMutableDictionary *session, BOOL *stop) {
            NSMutableDictionary *plain = [NSMutableDictionary dictionary];
            plain[@"gids"] = [session[@"gids"] copy] ?: @[];
            plain[@"names"] = [session[@"names"] copy] ?: @{};
            plain[@"pending"] = session[@"pending"] ?: @0;
            if ([session[@"openId"] length]) plain[@"openId"] = session[@"openId"];
            if ([session[@"gid"] length]) plain[@"gid"] = session[@"gid"];
            if ([session[@"name"] length]) plain[@"name"] = session[@"name"];
            if ([session[@"accountId"] length]) plain[@"accountId"] = session[@"accountId"];
            if ([session[@"code"] length]) plain[@"code"] = session[@"code"];
            sessions[key] = plain;
        }];

        snapshot = @{
            @"version": @2,
            @"sessions": sessions,
            @"bindings": @{
                @"openId": [gBindingsByOpenId copy] ?: @{},
                @"gid": [gBindingsByGid copy] ?: @{},
                @"code": [gBindingsByCode copy] ?: @{},
            },
            @"accountId": gManualAccountId ?: @"",
        };
    }

    NSString *path = [self storePath];
    dispatch_async(gPersistQueue, ^{
        [snapshot writeToFile:path atomically:YES];
    });
}

+ (void)notifyChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:kQQFarmFriendsUpdatedNotification object:nil];
    });
}

#pragma mark - 会话与账号绑定

+ (NSString *)sessionKeyForOpenId:(NSString *)openId gid:(NSString *)gid {
    if (openId.length > 0) return [@"o:" stringByAppendingString:openId];
    if (gid.length > 0) return [@"g:" stringByAppendingString:gid];
    return kQQFarmUnattributedKey;
}

+ (NSMutableDictionary *)sessionForKey:(NSString *)key create:(BOOL)create {
    NSMutableDictionary *session = gSessions[key];
    if (session || !create) return session;
    session = [NSMutableDictionary dictionary];
    session[@"gids"] = [NSMutableArray array];
    session[@"names"] = [NSMutableDictionary dictionary];
    session[@"pending"] = @0;
    gSessions[key] = session;
    return session;
}

+ (void)bindSession:(NSMutableDictionary *)session toAccount:(NSString *)accountId {
    if (accountId.length == 0 || !session) return;
    session[@"accountId"] = [accountId copy];

    NSString *openId = [session[@"openId"] isKindOfClass:[NSString class]] ? session[@"openId"] : nil;
    NSString *gid = [session[@"gid"] isKindOfClass:[NSString class]] ? session[@"gid"] : nil;
    if (openId.length > 0) gBindingsByOpenId[openId] = accountId;
    if (gid.length > 0) gBindingsByGid[gid] = accountId;
}

/** 用已经记录下来的指纹找账号 */
+ (NSString *)boundAccountForSession:(NSDictionary *)session {
    NSString *openId = session[@"openId"];
    NSString *gid = session[@"gid"];
    NSString *code = [session[@"code"] isKindOfClass:[NSString class]] ? session[@"code"] : nil;
    if (code.length == 0) code = [QQFarmUtils getLastCapturedCode];

    if ([openId isKindOfClass:[NSString class]] && openId.length > 0) {
        NSString *hit = gBindingsByOpenId[openId];
        if (hit.length > 0) return hit;
    }
    if ([gid isKindOfClass:[NSString class]] && gid.length > 0) {
        NSString *hit = gBindingsByGid[gid];
        if (hit.length > 0) return hit;
    }
    if (code.length > 0) {
        NSString *hit = gBindingsByCode[code];
        if (hit.length > 0) return hit;
    }
    return nil;
}

/** 刚点过「更新」的账号：窗口期内且没有别的会话占着它，就把这次登录认给它 */
+ (NSString *)manualAccountForNewSession:(NSMutableDictionary *)session key:(NSString *)key {
    if (gManualAccountId.length == 0) return nil;
    if ([NSDate date].timeIntervalSince1970 - gManualBindAt > kQQFarmManualBindWindow) return nil;

    for (NSString *otherKey in gSessions) {
        if ([otherKey isEqualToString:key]) continue;
        NSDictionary *other = gSessions[otherKey];
        BOOL sameAccount = [other[@"accountId"] isEqualToString:gManualAccountId];
        BOOL hasData = [other[@"gids"] count] > 0;
        if (sameAccount && hasData) return nil;
    }
    [self bindSession:session toAccount:gManualAccountId];
    return gManualAccountId;
}

#pragma mark - 抓取

+ (void)noteNewConnection {
    [self ensureLoaded];
    @synchronized (self) {
        gCurrentSessionKey = nil;
    }
}

+ (void)handleWebSocketPayload:(NSData *)payload {
    if (payload.length < 8) return;
    QQFarmDiagNote(@"frame");
    [self ensureLoaded];

    // 头几帧留个样本：是 gate 封包还是别的东西，看 hex 头就能判断
    if (QQFarmDiagCount(@"frame") <= 3) {
        QQFarmDiagSetInfo(@"sample", [QQFarmProtobuf debugDescribe:payload]);
    }

    // SocketRocket 不同版本给到的可能是整帧（带 2~14 字节帧头）也可能只是 body，
    // 这里从 0 开始按 0x0A（gate 封包 meta 字段的 tag）逐个偏移试一遍。
    const uint8_t *bytes = (const uint8_t *)payload.bytes;
    NSUInteger offsets[6] = {0};
    NSInteger offsetCount = 1;
    NSUInteger scan = MIN(payload.length, (NSUInteger)20);
    for (NSUInteger i = 1; i < scan && offsetCount < 6; i++) {
        if (bytes[i] == 0x0A) offsets[offsetCount++] = i;
    }

    for (NSInteger k = 0; k < offsetCount; k++) {
        NSUInteger offset = offsets[k];
        NSData *slice = (offset == 0)
            ? payload
            : [payload subdataWithRange:NSMakeRange(offset, payload.length - offset)];
        if (slice.length < 8) continue;

        // 1) 登录响应：先认人，好友帧才知道该记到哪个账号
        QQFarmSelfIdentity *identity = [QQFarmProtobuf identityFromGateMessage:slice];
        if (identity) {
            [self ingestIdentity:identity];
            return;
        }

        // 2) 好友列表
        BOOL hasFriends = [self handleFriendPayload:slice];
        if (hasFriends) return;
    }

    // 前几帧打一条日志，方便确认收包钩子是否生效
    static NSUInteger frameLogCount = 0;
    if (frameLogCount < 5) {
        frameLogCount++;
        NSLog(@"[QQFarm] WS 收包 第 %lu 帧，长度 %lu（未识别）", (unsigned long)frameLogCount,
              (unsigned long)payload.length);
    }
}

/** 是好友 RPC 就把 gid 收进当前会话；返回 YES 表示这帧确实是好友数据 */
+ (BOOL)handleFriendPayload:(NSData *)payload {
    BOOL complete = NO;
    NSString *method = nil;
    NSArray<QQFarmFriendGid *> *friends = [QQFarmProtobuf friendsFromGateMessage:payload
                                                                       complete:&complete
                                                                         method:&method];
    if (friends.count == 0) return NO;

    NSInteger added = 0;
    NSString *sessionKey = nil;
    @synchronized (self) {
        sessionKey = gCurrentSessionKey ?: kQQFarmUnattributedKey;
        NSMutableDictionary *session = [self sessionForKey:sessionKey create:YES];
        NSMutableArray *gids = session[@"gids"];
        NSMutableDictionary *names = session[@"names"];

        for (QQFarmFriendGid *friend in friends) {
            NSString *gid = [NSString stringWithFormat:@"%lld", friend.gid];
            if (![gids containsObject:gid]) {
                [gids addObject:gid];
                added++;
            }
            if (friend.name.length > 0) names[gid] = friend.name;
        }
        if (added > 0) {
            session[@"pending"] = @([session[@"pending"] integerValue] + added);
            if ([sessionKey isEqualToString:kQQFarmUnattributedKey]) gUnattributedThisRun = YES;
        }
    }

    if (added == 0) return YES;

    QQFarmDiagNote(@"friends");
    NSLog(@"[QQFarm] 好友抓取 +%ld，累计 %ld 个（%@%@）", (long)added, (long)[self capturedCount],
          method ?: @"?", complete ? @"，全量" : @"，分批");

    [self persist];
    [self notifyChanged];
    [self scheduleAutoUpload];
    return YES;
}

+ (void)ingestIdentity:(QQFarmSelfIdentity *)identity {
    QQFarmDiagNote(@"ident");
    NSString *gid = [NSString stringWithFormat:@"%lld", identity.gid];
    NSString *openId = identity.openId.length > 0 ? identity.openId : @"";
    NSString *key = [self sessionKeyForOpenId:openId gid:gid];

    NSString *accountId = nil;
    BOOL isNewSession = NO;

    @synchronized (self) {
        NSMutableDictionary *session = gSessions[key];
        if (!session) {
            session = [self sessionForKey:key create:YES];
            isNewSession = YES;
        }
        if (openId.length > 0) session[@"openId"] = openId;
        session[@"gid"] = gid;
        if (identity.name.length > 0) session[@"name"] = identity.name;
        session[@"gids"] = session[@"gids"] ?: [NSMutableArray array];
        session[@"names"] = session[@"names"] ?: [NSMutableDictionary dictionary];
        session[@"pending"] = session[@"pending"] ?: @0;
        if (![session[@"code"] length]) {
            // 记下这条连接用的 code，之后服务端匹配不再受后续 code 变化影响
            NSString *code = [QQFarmUtils getLastCapturedCode];
            if (code.length > 0) session[@"code"] = [code copy];
        }

        // 登录前抓到的几帧：认领到这次登录的会话里
        if (gUnattributedThisRun) {
            NSMutableDictionary *loose = gSessions[kQQFarmUnattributedKey];
            if (loose && loose != session && [loose[@"gids"] count] > 0) {
                NSMutableArray *gids = session[@"gids"];
                NSInteger moved = 0;
                for (NSString *gid in loose[@"gids"]) {
                    if ([gids containsObject:gid]) continue;
                    [gids addObject:gid];
                    moved++;
                }
                NSDictionary *looseNames = loose[@"names"];
                if ([looseNames isKindOfClass:[NSDictionary class]]) {
                    [session[@"names"] addEntriesFromDictionary:looseNames];
                }
                session[@"pending"] = @([session[@"pending"] integerValue] + moved);
                [gSessions removeObjectForKey:kQQFarmUnattributedKey];
                NSLog(@"[QQFarm] 登录前抓到的 %ld 个好友已归入本次会话", (long)moved);
            }
            gUnattributedThisRun = NO;
        }

        gCurrentSessionKey = [key copy];

        accountId = [session[@"accountId"] length] > 0 ? session[@"accountId"] : [self boundAccountForSession:session];
        if (accountId.length > 0) {
            [self bindSession:session toAccount:accountId];
        } else {
            accountId = [self manualAccountForNewSession:session key:key];
        }
    }

    NSLog(@"[QQFarm] 登录身份 %@（GID %@）%@", identity.name, gid,
          accountId.length > 0 ? [NSString stringWithFormat:@"-> 账号 %@", accountId] : @"，等待匹配账号");

    [self persist];
    [self notifyChanged];

    if (accountId.length == 0) {
        // 本地没有指纹记录，拿服务端账号表按 code / 昵称对一次
        [self resolveAccountFromServerForSession:key];
    } else if (isNewSession || [self pendingCountForAccount:accountId] > 0) {
        [self scheduleAutoUpload];
    }
}

#pragma mark - 查询

+ (NSArray<NSString *> *)sortedGids:(NSArray<NSString *> *)gids {
    return [gids sortedArrayUsingComparator:^NSComparisonResult(NSString *lhs, NSString *rhs) {
        long long a = lhs.longLongValue;
        long long b = rhs.longLongValue;
        if (a < b) return NSOrderedAscending;
        if (a > b) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

+ (NSArray<NSString *> *)capturedGids {
    [self ensureLoaded];
    NSArray<NSString *> *gids = @[];
    @synchronized (self) {
        NSDictionary *session = gCurrentSessionKey ? gSessions[gCurrentSessionKey] : nil;
        if (session) {
            gids = [session[@"gids"] copy] ?: @[];
        } else {
            NSMutableArray<NSString *> *all = [NSMutableArray array];
            for (NSDictionary *item in gSessions.allValues) {
                for (NSString *gid in item[@"gids"]) {
                    if (![all containsObject:gid]) [all addObject:gid];
                }
            }
            gids = all;
        }
    }
    return [self sortedGids:gids];
}

+ (NSInteger)capturedCount {
    [self ensureLoaded];
    NSInteger total = 0;
    @synchronized (self) {
        for (NSDictionary *session in gSessions.allValues) total += (NSInteger)[session[@"gids"] count];
    }
    return total;
}

+ (NSInteger)capturedCountForAccount:(NSString *)accountId {
    if (accountId.length == 0) return 0;
    [self ensureLoaded];
    NSInteger total = 0;
    @synchronized (self) {
        for (NSDictionary *session in gSessions.allValues) {
            if (![session[@"accountId"] isEqualToString:accountId]) continue;
            total += (NSInteger)[session[@"gids"] count];
        }
    }
    return total;
}

+ (NSInteger)pendingCount {
    [self ensureLoaded];
    NSInteger total = 0;
    @synchronized (self) {
        for (NSDictionary *session in gSessions.allValues) total += [session[@"pending"] integerValue];
    }
    return total;
}

+ (NSInteger)pendingCountForAccount:(NSString *)accountId {
    if (accountId.length == 0) return 0;
    [self ensureLoaded];
    NSInteger total = 0;
    @synchronized (self) {
        for (NSDictionary *session in gSessions.allValues) {
            if (![session[@"accountId"] isEqualToString:accountId]) continue;
            total += [session[@"pending"] integerValue];
        }
    }
    return total;
}

+ (NSString *)currentAccountId {
    [self ensureLoaded];
    @synchronized (self) {
        NSDictionary *session = gCurrentSessionKey ? gSessions[gCurrentSessionKey] : nil;
        NSString *accountId = session[@"accountId"];
        if ([accountId isKindOfClass:[NSString class]] && accountId.length > 0) return accountId;
    }
    return nil;
}

+ (NSString *)currentSelfDescription {
    [self ensureLoaded];
    @synchronized (self) {
        NSDictionary *session = gCurrentSessionKey ? gSessions[gCurrentSessionKey] : nil;
        NSString *name = [session[@"name"] isKindOfClass:[NSString class]] ? session[@"name"] : @"";
        NSString *gid = [session[@"gid"] isKindOfClass:[NSString class]] ? session[@"gid"] : @"";
        if (name.length > 0 && gid.length > 0) return [NSString stringWithFormat:@"%@ · GID %@", name, gid];
        if (name.length > 0) return name;
        if (gid.length > 0) return [NSString stringWithFormat:@"GID %@", gid];
    }
    return nil;
}

+ (NSString *)currentSelfName {
    [self ensureLoaded];
    @synchronized (self) {
        NSDictionary *session = gCurrentSessionKey ? gSessions[gCurrentSessionKey] : nil;
        NSString *name = [session[@"name"] isKindOfClass:[NSString class]] ? session[@"name"] : nil;
        if (name.length > 0) return name;
        // 没有「当前会话」时，退一步用最近一个有名字的会话（比如刚登录完还没标记当前）
        for (NSString *key in gSessions) {
            NSString *candidate = gSessions[key][@"name"];
            if ([candidate isKindOfClass:[NSString class]] && candidate.length > 0) return candidate;
        }
    }
    return nil;
}

+ (NSString *)selfGidForAccount:(NSString *)accountId {
    if (accountId.length == 0) return nil;
    [self ensureLoaded];
    @synchronized (self) {
        for (NSDictionary *session in gSessions.allValues) {
            if (![session[@"accountId"] isEqualToString:accountId]) continue;
            NSString *gid = session[@"gid"];
            if ([gid isKindOfClass:[NSString class]] && gid.length > 0) return gid;
        }
    }
    return nil;
}

+ (void)clearCaptured {
    [self ensureLoaded];
    @synchronized (self) {
        [gSessions removeAllObjects];
        gCurrentSessionKey = nil;
    }
    [self persist];
    [self notifyChanged];
}

#pragma mark - 手动绑定

+ (void)rememberAccountId:(NSString *)accountId {
    if (accountId.length == 0) return;
    [self ensureLoaded];

    NSString *code = [QQFarmUtils getLastCapturedCode];
    NSString *description = nil;
    @synchronized (self) {
        gManualAccountId = [accountId copy];
        gManualBindAt = [NSDate date].timeIntervalSince1970;
        if (code.length > 0) gBindingsByCode[code] = accountId;

        NSMutableDictionary *session = gCurrentSessionKey ? gSessions[gCurrentSessionKey] : nil;
        if (session) {
            NSString *existing = session[@"accountId"];
            BOOL belongsToOther = [existing isKindOfClass:[NSString class]]
                && existing.length > 0
                && ![existing isEqualToString:accountId];
            NSString *sessionCode = [session[@"code"] isKindOfClass:[NSString class]] ? session[@"code"] : @"";
            // 这次上传的 code 就是该会话用的 code，说明会话确实属于这个账号（可用于纠正之前匹配错的绑定）
            BOOL sameLogin = code.length > 0 && [sessionCode isEqualToString:code];
            if (!belongsToOther || sameLogin) {
                [self bindSession:session toAccount:accountId];
                description = [NSString stringWithFormat:@"GID %@", session[@"gid"] ?: @"?"];
            } else {
                description = [NSString stringWithFormat:@"当前会话属于账号 %@，已跳过", existing];
            }
        }
        if (code.length > 0) {
            NSString *suffix = [NSString stringWithFormat:@"code ...%@", [code substringFromIndex:MAX((NSInteger)code.length - 6, 0)]];
            description = description.length > 0 ? [NSString stringWithFormat:@"%@ / %@", description, suffix] : suffix;
        }
    }

    NSLog(@"[QQFarm] 手动绑定账号 %@（%@）", accountId, description ?: @"暂无登录身份");
    [self persist];
    [self notifyChanged];
}

+ (void)forgetAccountId:(NSString *)accountId {
    if (accountId.length == 0) return;
    [self ensureLoaded];

    NSInteger clearedSessions = 0;
    NSInteger clearedBindings = 0;
    NSArray<NSMutableDictionary *> *tables = @[gBindingsByOpenId, gBindingsByGid, gBindingsByCode];
    @synchronized (self) {
        // 1) 三张指纹表里所有指向这个账号的映射都删掉，避免删完还往老 ID 上传
        for (NSMutableDictionary<NSString *, NSString *> *table in tables) {
            NSMutableArray<NSString *> *staleKeys = [NSMutableArray array];
            [table enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
                if ([value isEqualToString:accountId]) [staleKeys addObject:key];
            }];
            clearedBindings += staleKeys.count;
            [table removeObjectsForKeys:staleKeys];
        }

        // 2) 会话解绑：好友数据留着，pending 重置成全部待同步
        for (NSString *key in gSessions.allKeys) {
            NSMutableDictionary *session = gSessions[key];
            if (![session[@"accountId"] isEqualToString:accountId]) continue;
            [session removeObjectForKey:@"accountId"];
            NSArray *gids = [session[@"gids"] isKindOfClass:[NSArray class]] ? session[@"gids"] : @[];
            session[@"pending"] = @(gids.count);
            clearedSessions++;
        }

        if ([gManualAccountId isEqualToString:accountId]) {
            gManualAccountId = nil;
            gManualBindAt = 0;
        }
    }

    NSLog(@"[QQFarm] 账号 %@ 已从手机端解绑：会话 %ld 个、指纹 %ld 条", accountId,
          (long)clearedSessions, (long)clearedBindings);
    [self persist];
    [self notifyChanged];
}

+ (NSString *)rememberedAccountId {
    [self ensureLoaded];
    NSString *accountId = [self currentAccountId];
    if (accountId.length > 0) return accountId;
    @synchronized (self) {
        return gManualAccountId.length > 0 ? gManualAccountId : nil;
    }
}

#pragma mark - 服务端匹配

+ (NSString *)matchAccountForSession:(NSDictionary *)session inAccounts:(NSArray *)accounts {
    if (![accounts isKindOfClass:[NSArray class]] || accounts.count == 0) return nil;

    // 1) code 精确匹配：账号就是用这条 code 建的 / 更新的
    NSString *code = [session[@"code"] isKindOfClass:[NSString class]] ? session[@"code"] : @"";
    if (code.length == 0) code = [QQFarmUtils getLastCapturedCode];
    code = code ?: @"";
    if (code.length > 0) {
        for (NSDictionary *account in accounts) {
            if (![account isKindOfClass:[NSDictionary class]]) continue;
            id value = account[@"code"];
            if ([value isKindOfClass:[NSString class]] && [value isEqualToString:code]) {
                return [NSString stringWithFormat:@"%@", account[@"id"] ?: @""];
            }
        }
    }

    // 2) 昵称唯一匹配：服务端会用自己的昵称填充 nick
    NSString *name = [session[@"name"] isKindOfClass:[NSString class]] ? session[@"name"] : @"";
    if (name.length > 0) {
        NSMutableArray<NSString *> *hits = [NSMutableArray array];
        for (NSDictionary *account in accounts) {
            if (![account isKindOfClass:[NSDictionary class]]) continue;
            NSString *nick = [account[@"nick"] isKindOfClass:[NSString class]] ? account[@"nick"] : @"";
            NSString *remark = [account[@"name"] isKindOfClass:[NSString class]] ? account[@"name"] : @"";
            if ([nick isEqualToString:name] || [remark isEqualToString:name]) {
                NSString *accountId = [NSString stringWithFormat:@"%@", account[@"id"] ?: @""];
                if (accountId.length > 0 && ![hits containsObject:accountId]) [hits addObject:accountId];
            }
        }
        if (hits.count == 1) return hits.firstObject;
    }

    // 3) 只有一个账号时直接认定
    if (accounts.count == 1) {
        NSDictionary *only = accounts.firstObject;
        if ([only isKindOfClass:[NSDictionary class]]) {
            return [NSString stringWithFormat:@"%@", only[@"id"] ?: @""];
        }
    }
    return nil;
}

+ (void)applyAccount:(NSString *)accountId toSession:(NSString *)sessionKey {
    if (accountId.length == 0) return;
    @synchronized (self) {
        NSMutableDictionary *session = gSessions[sessionKey];
        if (!session) return;
        [self bindSession:session toAccount:accountId];
    }
    [self persist];
    [self notifyChanged];
    [self scheduleAutoUpload];
}

+ (void)resolveAccountFromServerForSession:(NSString *)sessionKey {
    if (sessionKey.length == 0 || gResolving) return;

    NSDictionary *sessionSnapshot = nil;
    @synchronized (self) {
        NSDictionary *session = gSessions[sessionKey];
        if (!session) return;
        if ([session[@"accountId"] length] > 0) return;
        sessionSnapshot = [session copy];
    }

    NSDictionary *config = [QQFarmUtils loadConfig];
    NSString *server = [config[@"QQFarmServer"] isKindOfClass:[NSString class]] ? config[@"QQFarmServer"] : @"";
    if (server.length == 0) return;

    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (gAccountsCache && now - gAccountsFetchedAt < 30.0) {
        NSString *matched = [self matchAccountForSession:sessionSnapshot inAccounts:gAccountsCache];
        if (matched.length > 0) {
            NSLog(@"[QQFarm] 自动匹配账号成功（缓存）: %@ -> %@", sessionSnapshot[@"name"] ?: @"?", matched);
            [self applyAccount:matched toSession:sessionKey];
        }
        return;
    }

    NSString *token = [config[@"QQFarmToken"] isKindOfClass:[NSString class]] ? config[@"QQFarmToken"] : @"";
    if ([server hasSuffix:@"/"]) server = [server substringToIndex:server.length - 1];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/api/accounts", server]];
    if (!url) return;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.timeoutInterval = 10.0;
    if (token.length > 0) [request setValue:token forHTTPHeaderField:@"x-admin-token"];

    gResolving = YES;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        gResolving = NO;
        if (error || data.length == 0) return;

        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *accounts = nil;
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            NSDictionary *payload = parsed[@"data"];
            if ([payload isKindOfClass:[NSDictionary class]] && [payload[@"accounts"] isKindOfClass:[NSArray class]]) {
                accounts = payload[@"accounts"];
            } else if ([parsed[@"accounts"] isKindOfClass:[NSArray class]]) {
                accounts = parsed[@"accounts"];
            }
        }
        if (![accounts isKindOfClass:[NSArray class]]) return;

        gAccountsCache = accounts;
        gAccountsFetchedAt = [NSDate date].timeIntervalSince1970;

        NSString *matched = [self matchAccountForSession:sessionSnapshot inAccounts:accounts];
        if (matched.length == 0) {
            NSLog(@"[QQFarm] 自动匹配账号失败：服务端 %lu 个账号都对不上（code / 昵称）",
                  (unsigned long)accounts.count);
            return;
        }
        NSLog(@"[QQFarm] 自动匹配账号成功: %@ -> %@", sessionSnapshot[@"name"] ?: @"?", matched);
        [self applyAccount:matched toSession:sessionKey];
    }];
    [task resume];
}

+ (void)refreshAccountBinding {
    [self ensureLoaded];
    NSString *sessionKey = nil;
    @synchronized (self) {
        sessionKey = [gCurrentSessionKey copy];
    }
    if (sessionKey.length == 0) return;

    // 手动重试：先丢掉当前会话的匹配结果与指纹，再按服务端账号表重新对一次
    @synchronized (self) {
        NSMutableDictionary *session = gSessions[sessionKey];
        if (session) {
            NSString *openId = session[@"openId"];
            NSString *gid = session[@"gid"];
            NSString *code = session[@"code"];
            if ([openId isKindOfClass:[NSString class]] && openId.length > 0) [gBindingsByOpenId removeObjectForKey:openId];
            if ([gid isKindOfClass:[NSString class]] && gid.length > 0) [gBindingsByGid removeObjectForKey:gid];
            if ([code isKindOfClass:[NSString class]] && code.length > 0) [gBindingsByCode removeObjectForKey:code];
            [session removeObjectForKey:@"accountId"];
        }
    }
    [self persist];

    gAccountsCache = nil;
    [self resolveAccountFromServerForSession:sessionKey];
}

#pragma mark - 上传

/** 自动上传的目标：当前会话匹配到的账号；会话还没匹配就先不动 */
+ (NSString *)autoUploadAccountId {
    NSString *current = [self currentAccountId];
    if (current.length > 0) return current;

    @synchronized (self) {
        if (gCurrentSessionKey && gSessions[gCurrentSessionKey]) return nil;
    }
    return [self rememberedAccountId];
}

+ (NSArray<NSString *> *)gidsForAccount:(NSString *)accountId includeUnattributed:(BOOL)includeUnattributed {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    @synchronized (self) {
        for (NSDictionary *session in gSessions.allValues) {
            if (![session[@"accountId"] isEqualToString:accountId]) continue;
            for (NSString *gid in session[@"gids"]) {
                if (![result containsObject:gid]) [result addObject:gid];
            }
        }
        if (includeUnattributed && result.count == 0) {
            // 还没匹配上的抓取：手动指定账号时一并归属过去
            for (NSDictionary *session in gSessions.allValues) {
                NSString *bound = session[@"accountId"];
                if ([bound isKindOfClass:[NSString class]] && bound.length > 0) continue;
                for (NSString *gid in session[@"gids"]) {
                    if (![result containsObject:gid]) [result addObject:gid];
                }
            }
        }
    }
    return [self sortedGids:result];
}

+ (void)scheduleAutoUpload {
    NSString *accountId = [self autoUploadAccountId];
    if (accountId.length == 0) return;
    if ([self pendingCountForAccount:accountId] == 0) return;

    NSDictionary *config = [QQFarmUtils loadConfig];
    if ([config[@"QQFarmServer"] length] == 0) return;

    // 15 秒防抖：一批好友到齐后再上传一次，避免每帧都打服务端
    NSUInteger revision = ++gUploadRevision;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (revision != gUploadRevision) return;
        if ([self pendingCountForAccount:accountId] == 0) return;
        [self uploadToAccount:accountId completion:^(BOOL ok, NSString *message) {
            NSLog(@"[QQFarm] 好友 GID 自动上传%@，账号 %@，共 %ld 个%@", ok ? @"成功" : @"失败",
                  accountId, (long)[self capturedCountForAccount:accountId],
                  message.length > 0 ? [NSString stringWithFormat:@"（%@）", message] : @"");
        }];
    });
}

+ (void)uploadToAccount:(NSString *)accountId
             completion:(void (^)(BOOL, NSString *))completion {
    [self ensureLoaded];
    void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        if (!completion) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(ok, message ?: @"");
        });
    };

    if (gUploading) {
        finish(NO, @"上一次上传还未结束");
        return;
    }

    NSString *target = accountId.length > 0 ? accountId : [self rememberedAccountId];
    if (target.length == 0) {
        finish(NO, @"还没有匹配到服务端账号，请在该账号卡片上点一次「更新」");
        return;
    }

    // 先只看归属该账号的抓取；没有才把「还没匹配上」的抓取也算进来（手动指定账号时才允许）
    BOOL useUnattributed = NO;
    NSArray<NSString *> *gids = [self gidsForAccount:target includeUnattributed:NO];
    if (gids.count == 0) {
        gids = [self gidsForAccount:target includeUnattributed:YES];
        useUnattributed = gids.count > 0;
    }
    if (gids.count == 0) {
        finish(NO, [self capturedCount] > 0
               ? @"抓到的好友属于其他账号，请在该账号的卡片上点「上传」"
               : @"还没抓到好友，请先打开农场好友列表");
        return;
    }

    NSDictionary *config = [QQFarmUtils loadConfig];
    NSString *server = [config[@"QQFarmServer"] isKindOfClass:[NSString class]] ? config[@"QQFarmServer"] : @"";
    NSString *token = [config[@"QQFarmToken"] isKindOfClass:[NSString class]] ? config[@"QQFarmToken"] : @"";
    if (server.length == 0) {
        finish(NO, @"请先在设置里填写服务器地址");
        return;
    }
    if ([server hasSuffix:@"/"]) {
        server = [server substringToIndex:server.length - 1];
    }

    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/api/friend-known-gids/batch-add", server]];
    if (!url) {
        finish(NO, @"服务器地址无效");
        return;
    }

    NSError *jsonError = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"gids": gids} options:0 error:&jsonError];
    if (jsonError || !body) {
        finish(NO, @"构建上传数据失败");
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 15.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (token.length > 0) {
        [request setValue:token forHTTPHeaderField:@"x-admin-token"];
    }
    [request setValue:target forHTTPHeaderField:@"x-account-id"];
    request.HTTPBody = body;

    gUploading = YES;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        gUploading = NO;

        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        BOOL ok = (error == nil) && (http == nil || (http.statusCode >= 200 && http.statusCode < 300));
        NSString *message = error.localizedDescription ?: @"";

        NSDictionary *json = nil;
        if (data.length > 0) {
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([parsed isKindOfClass:[NSDictionary class]]) json = parsed;
        }
        if (json) {
            id okFlag = json[@"ok"];
            if (okFlag != nil && ![okFlag boolValue]) {
                ok = NO;
                id reason = json[@"error"] ?: json[@"message"];
                if ([reason isKindOfClass:[NSString class]]) message = reason;
            } else if (ok) {
                id added = json[@"addedCount"];
                message = [added isKindOfClass:[NSNumber class]]
                    ? [NSString stringWithFormat:@"服务端新增 %@ 个", added]
                    : @"已上传";
            }
        } else if (ok) {
            message = @"已上传";
        }

        if (ok) {
            @synchronized (self) {
                for (NSString *key in gSessions.allKeys) {
                    NSMutableDictionary *session = gSessions[key];
                    BOOL isTarget = [session[@"accountId"] isEqualToString:target];
                    BOOL isUnattributed = useUnattributed && [session[@"accountId"] length] == 0;
                    if (!isTarget && !isUnattributed) continue;
                    session[@"pending"] = @0;
                    if (isUnattributed) [self bindSession:session toAccount:target];
                }
            }
            [self persist];
            [self notifyChanged];
            NSLog(@"[QQFarm] 好友 GID 上传成功: %ld 个 -> 账号 %@", (long)gids.count, target);
        } else {
            NSLog(@"[QQFarm] 好友 GID 上传失败: %@", message);
        }
        finish(ok, message);
    }];
    [task resume];
}

@end
