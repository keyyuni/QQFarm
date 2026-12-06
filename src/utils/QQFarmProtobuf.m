#import "QQFarmProtobuf.h"

@implementation QQFarmFriendGid

- (NSString *)description {
    return [NSString stringWithFormat:@"<QQFarmFriendGid gid=%lld name=%@>", self.gid, self.name ?: @""];
}

@end

@implementation QQFarmSelfIdentity

- (NSString *)description {
    return [NSString stringWithFormat:@"<QQFarmSelfIdentity gid=%lld name=%@ openId=%@>",
            self.gid, self.name ?: @"", self.openId.length > 8 ? [self.openId substringToIndex:8] : (self.openId ?: @"")];
}

@end

#pragma mark - 极简 protobuf 读取器

typedef struct {
    const uint8_t *base;
    NSUInteger len;
    NSUInteger pos;
} QFPBCursor;

/** gatepb.Message 拆出来的 body 区间 */
typedef struct {
    const uint8_t *ptr;
    NSUInteger len;
} QFBodySlice;

static BOOL QFPBVarint(QFPBCursor *cursor, uint64_t *outValue) {
    uint64_t value = 0;
    int shift = 0;
    while (cursor->pos < cursor->len && shift <= 63) {
        uint8_t byte = cursor->base[cursor->pos++];
        value |= ((uint64_t)(byte & 0x7F)) << shift;
        if ((byte & 0x80) == 0) {
            *outValue = value;
            return YES;
        }
        shift += 7;
    }
    return NO;
}

static BOOL QFPBTag(QFPBCursor *cursor, uint32_t *field, uint32_t *wire) {
    uint64_t value = 0;
    if (!QFPBVarint(cursor, &value)) return NO;
    *field = (uint32_t)(value >> 3);
    *wire = (uint32_t)(value & 0x07);
    return *field != 0;
}

static BOOL QFPBLengthDelimited(QFPBCursor *cursor, const uint8_t **ptr, NSUInteger *length) {
    uint64_t len = 0;
    if (!QFPBVarint(cursor, &len)) return NO;
    if (len > (uint64_t)(cursor->len - cursor->pos)) return NO;
    *ptr = cursor->base + cursor->pos;
    *length = (NSUInteger)len;
    cursor->pos += (NSUInteger)len;
    return YES;
}

static BOOL QFPBSkip(QFPBCursor *cursor, uint32_t wire) {
    uint64_t ignored = 0;
    const uint8_t *ptr = NULL;
    NSUInteger length = 0;
    switch (wire) {
        case 0: // varint
            return QFPBVarint(cursor, &ignored);
        case 1: // fixed64
            if (cursor->len - cursor->pos < 8) return NO;
            cursor->pos += 8;
            return YES;
        case 2: // length-delimited
            return QFPBLengthDelimited(cursor, &ptr, &length);
        case 5: // fixed32
            if (cursor->len - cursor->pos < 4) return NO;
            cursor->pos += 4;
            return YES;
        default:
            return NO;
    }
}

static NSString *QFPBString(const uint8_t *ptr, NSUInteger length) {
    if (!ptr || length == 0) return nil;
    return [[NSString alloc] initWithBytes:ptr length:length encoding:NSUTF8StringEncoding];
}

static BOOL QFPBReadString(QFPBCursor *cursor, NSString **outValue) {
    const uint8_t *ptr = NULL;
    NSUInteger length = 0;
    if (!QFPBLengthDelimited(cursor, &ptr, &length)) return NO;
    *outValue = QFPBString(ptr, length);
    return YES;
}

/**
 * 拆 gatepb.Message：取出 meta 里的 service / method / error_code，以及 body 区间。
 * 结构不完整一律返回 NO。
 */
static BOOL QFParseGateMessage(NSData *data,
                               NSString **outService,
                               NSString **outMethod,
                               uint64_t *outErrorCode,
                               QFBodySlice *outBody) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger total = data.length;

    // ---- 1. gatepb.Message：meta(1) / body(2) ----
    QFPBCursor root = { bytes, total, 0 };
    const uint8_t *metaPtr = NULL;
    NSUInteger metaLen = 0;
    const uint8_t *bodyPtr = NULL;
    NSUInteger bodyLen = 0;
    uint32_t field = 0;
    uint32_t wire = 0;

    while (root.pos < root.len) {
        if (!QFPBTag(&root, &field, &wire)) return NO;
        if (field == 1 && wire == 2) {
            if (!QFPBLengthDelimited(&root, &metaPtr, &metaLen)) return NO;
        } else if (field == 2 && wire == 2) {
            if (!QFPBLengthDelimited(&root, &bodyPtr, &bodyLen)) return NO;
        } else if (!QFPBSkip(&root, wire)) {
            return NO;
        }
    }
    if (!metaPtr || bodyLen == 0) return NO;

    // ---- 2. gatepb.Meta：service_name(1) / method_name(2) / error_code(6) ----
    QFPBCursor meta = { metaPtr, metaLen, 0 };
    NSString *serviceName = nil;
    NSString *methodName = nil;
    uint64_t errorCode = 0;

    while (meta.pos < meta.len) {
        if (!QFPBTag(&meta, &field, &wire)) return NO;
        if (field == 1 && wire == 2) {
            if (!QFPBReadString(&meta, &serviceName)) return NO;
        } else if (field == 2 && wire == 2) {
            if (!QFPBReadString(&meta, &methodName)) return NO;
        } else if (field == 6 && wire == 0) {
            if (!QFPBVarint(&meta, &errorCode)) return NO;
        } else if (!QFPBSkip(&meta, wire)) {
            return NO;
        }
    }

    if (outService) *outService = serviceName;
    if (outMethod) *outMethod = methodName;
    if (outErrorCode) *outErrorCode = errorCode;
    outBody->ptr = bodyPtr;
    outBody->len = bodyLen;
    return YES;
}

@implementation QQFarmProtobuf

+ (NSArray<QQFarmFriendGid *> *)friendsFromGateMessage:(NSData *)data
                                              complete:(BOOL *)complete
                                                method:(NSString **)method {
    if (complete) *complete = NO;
    if (method) *method = nil;
    if (data.length < 16) return nil;

    NSString *serviceName = nil;
    NSString *methodName = nil;
    uint64_t errorCode = 0;
    QFBodySlice bodySlice = { NULL, 0 };
    if (!QFParseGateMessage(data, &serviceName, &methodName, &errorCode, &bodySlice)) return nil;

    if (![serviceName isEqualToString:@"gamepb.friendpb.FriendService"]) return nil;
    BOOL isComplete = [methodName isEqualToString:@"GetAll"] || [methodName isEqualToString:@"SyncAll"];
    if (!isComplete && ![methodName isEqualToString:@"GetGameFriends"]) return nil;
    if (errorCode != 0) return nil; // 失败的 RPC 不能当成空列表处理

    // ---- 3. Reply：repeated GameFriend game_friends = 1 ----
    NSMutableArray<QQFarmFriendGid *> *friends = [NSMutableArray array];
    QFPBCursor body = { bodySlice.ptr, bodySlice.len, 0 };

    while (body.pos < body.len) {
        uint32_t field = 0;
        uint32_t wire = 0;
        if (!QFPBTag(&body, &field, &wire)) return nil;
        if (field == 1 && wire == 2) {
            const uint8_t *friendPtr = NULL;
            NSUInteger friendLen = 0;
            if (!QFPBLengthDelimited(&body, &friendPtr, &friendLen)) return nil;

            QFPBCursor friend = { friendPtr, friendLen, 0 };
            long long gid = 0;
            NSString *name = nil;
            NSString *remark = nil;

            while (friend.pos < friend.len) {
                uint32_t friendField = 0;
                uint32_t friendWire = 0;
                if (!QFPBTag(&friend, &friendField, &friendWire)) return nil;
                if (friendField == 1 && friendWire == 0) {
                    uint64_t value = 0;
                    if (!QFPBVarint(&friend, &value)) return nil;
                    gid = (long long)value;
                } else if (friendField == 3 && friendWire == 2) {
                    if (!QFPBReadString(&friend, &name)) return nil;
                } else if (friendField == 5 && friendWire == 2) {
                    if (!QFPBReadString(&friend, &remark)) return nil;
                } else if (!QFPBSkip(&friend, friendWire)) {
                    return nil;
                }
            }

            if (gid > 0) {
                QQFarmFriendGid *item = [[QQFarmFriendGid alloc] init];
                item.gid = gid;
                item.name = name.length ? name : (remark.length ? remark : @"");
                [friends addObject:item];
            }
        } else if (!QFPBSkip(&body, wire)) {
            return nil;
        }
    }

    if (complete) *complete = isComplete;
    if (method) *method = [NSString stringWithFormat:@"%@.%@", serviceName, methodName];
    return friends;
}

+ (QQFarmSelfIdentity *)identityFromGateMessage:(NSData *)data {
    if (data.length < 16) return nil;

    NSString *serviceName = nil;
    NSString *methodName = nil;
    uint64_t errorCode = 0;
    QFBodySlice bodySlice = { NULL, 0 };
    if (!QFParseGateMessage(data, &serviceName, &methodName, &errorCode, &bodySlice)) return nil;

    if (![serviceName isEqualToString:@"gamepb.userpb.UserService"]) return nil;
    // PlayerLoginReply / LoginReply / BasicNotify 的 body 结构都是 { basic = 1 }
    if (!([methodName isEqualToString:@"Login"]
          || [methodName isEqualToString:@"PlayerLogin"]
          || [methodName isEqualToString:@"BasicNotify"])) return nil;
    if (errorCode != 0) return nil;

    QFPBCursor body = { bodySlice.ptr, bodySlice.len, 0 };
    const uint8_t *basicPtr = NULL;
    NSUInteger basicLen = 0;

    while (body.pos < body.len) {
        uint32_t field = 0;
        uint32_t wire = 0;
        if (!QFPBTag(&body, &field, &wire)) return nil;
        if (field == 1 && wire == 2) {
            if (!QFPBLengthDelimited(&body, &basicPtr, &basicLen)) return nil;
        } else if (!QFPBSkip(&body, wire)) {
            return nil;
        }
    }
    if (!basicPtr || basicLen == 0) return nil;

    QFPBCursor basic = { basicPtr, basicLen, 0 };
    long long gid = 0;
    NSString *name = nil;
    NSString *openId = nil;

    while (basic.pos < basic.len) {
        uint32_t field = 0;
        uint32_t wire = 0;
        if (!QFPBTag(&basic, &field, &wire)) return nil;
        if (field == 1 && wire == 0) {
            uint64_t value = 0;
            if (!QFPBVarint(&basic, &value)) return nil;
            gid = (long long)value;
        } else if (field == 2 && wire == 2) {
            if (!QFPBReadString(&basic, &name)) return nil;
        } else if (field == 6 && wire == 2) {
            if (!QFPBReadString(&basic, &openId)) return nil;
        } else if (!QFPBSkip(&basic, wire)) {
            return nil;
        }
    }

    if (gid <= 0) return nil;

    QQFarmSelfIdentity *identity = [[QQFarmSelfIdentity alloc] init];
    identity.gid = gid;
    identity.name = name ?: @"";
    identity.openId = openId ?: @"";
    return identity;
}

/** 前 n 字节 hex，用于诊断 */
static NSString *QFPBHexPreview(NSData *data, NSUInteger maxBytes) {
    if (data.length == 0) return @"空";
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger count = MIN(data.length, maxBytes);
    NSMutableString *hex = [NSMutableString stringWithCapacity:count * 2];
    for (NSUInteger i = 0; i < count; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    if (data.length > count) [hex appendFormat:@"…(%luB)", (unsigned long)data.length];
    return hex;
}

+ (NSString *)debugDescribe:(NSData *)data {
    if (data.length == 0) return @"空包";
    NSString *head = QFPBHexPreview(data, 16);

    NSString *serviceName = nil;
    NSString *methodName = nil;
    uint64_t errorCode = 0;
    QFBodySlice bodySlice = { NULL, 0 };
    if (!QFParseGateMessage(data, &serviceName, &methodName, &errorCode, &bodySlice)) {
        return [NSString stringWithFormat:@"%@ | 非 gate 封包", head];
    }
    return [NSString stringWithFormat:@"%@ | %@.%@ err=%llu body=%lu",
            head,
            serviceName.length ? serviceName : @"?",
            methodName.length ? methodName : @"?",
            errorCode,
            (unsigned long)bodySlice.len];
}

@end
