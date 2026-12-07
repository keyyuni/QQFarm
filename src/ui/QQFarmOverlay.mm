#import "QQFarmOverlay.h"
#import "../utils/QQFarmUtils.h"
#import "../utils/QQFarmFriendCapture.h"
#import "../utils/QQFarmDiag.h"
#import <objc/runtime.h>

static char kAccountKey;

static NSString *const kQQFarmServerHistoryKey = @"QQFarmServerHistory";
static const NSUInteger kQQFarmServerHistoryLimit = 8;

/** 去掉首尾空格，空串返回 nil */
static NSString *QQFarmTrimmed(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}


@interface QQFarmOverlay () <UITextFieldDelegate>
@property (nonatomic, strong) UIView *containerView;
@property (nonatomic, strong) UIButton *tabAccountBtn;
@property (nonatomic, strong) UIButton *tabSettingsBtn;
@property (nonatomic, strong) UIView *accountView;
@property (nonatomic, strong) UIView *settingsView;
@property (nonatomic, strong) UILabel *serverLabel;
@property (nonatomic, strong) UITextField *serverInput;
@property (nonatomic, strong) UILabel *tokenLabel;
@property (nonatomic, strong) UITextField *tokenInput;
@property (nonatomic, strong) UITextField *codeInput;
@property (nonatomic, strong) UIButton *saveConfigButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIButton *addAccountButton; // 添加账号按钮
@property (nonatomic, strong) UIButton *fetchAccountsButton; // 获取账号按钮（从服务器拉列表）
@property (nonatomic, copy) NSString *accountsLoadError; // 上次获取账号失败的原因（为空表示成功）
@property (nonatomic, strong) UIScrollView *accountsScrollView; // 账号列表
@property (nonatomic, strong) UIRefreshControl *refreshControl; // 下拉刷新控件
@property (nonatomic, strong) UILabel *friendStatusLabel; // 设置页里的好友抓取状态
@property (nonatomic, strong) NSMutableDictionary<NSString *, UILabel *> *friendLabels; // 账号卡片里的好友行
@property (nonatomic, weak) UIView *currentAlertCover; // 当前显示的 Alert 遮罩
@property (nonatomic, strong) UIButton *serverHistoryButton; // 服务器地址历史
@property (nonatomic, strong) UIView *serverHistoryPanel;    // 历史记录面板（遮罩+列表）
@property (nonatomic, strong) NSArray<NSString *> *serverHistorySnapshot; // 面板上展示的那一份
@property (nonatomic, copy) void (^inputAlertHandler)(NSString *input); // 输入框弹窗的回调
@property (nonatomic, weak) UITextField *inputAlertField;                  // 输入框弹窗里的输入框
- (NSString *)friendStatusText;
- (NSString *)friendRowTextForAccount:(NSString *)accountId;
- (void)copyAlertText:(UILongPressGestureRecognizer *)sender;
- (void)showCustomInputAlertWithTitle:(NSString *)title
                              message:(NSString *)message
                          placeholder:(NSString *)placeholder
                                 text:(NSString *)text
                              handler:(void (^)(NSString *input))handler;
- (void)addAccountWithName:(NSString *)name
                      code:(NSString *)code
                    server:(NSString *)server
                     token:(NSString *)token;
- (NSArray<NSString *> *)serverHistory;
- (void)rememberServer:(NSString *)server;
- (void)onServerHistoryTapped;
- (void)showServerHistoryPanel:(NSArray<NSString *> *)history;
- (void)onHistoryRowTapped:(UIButton *)sender;
- (void)onClearServerHistoryTapped;
- (void)hideServerHistoryPanel;
@end

@implementation QQFarmOverlay

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

+ (instancetype)sharedInstance {
    static QQFarmOverlay *sharedInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [[self alloc] initWithFrame:[UIScreen mainScreen].bounds];
    });
    return sharedInstance;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _friendLabels = [NSMutableDictionary dictionary];
        self.windowLevel = UIWindowLevelAlert + 100;
        self.backgroundColor = [UIColor clearColor]; // 透明背景，非模态
        self.hidden = YES;
        
        // 设置根视图控制器以支持 Alert 弹出和旋转
        self.rootViewController = [[UIViewController alloc] init];
        self.rootViewController.view.backgroundColor = [UIColor clearColor];
        
        // 容器视图
        _containerView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 300, 400)];
        _containerView.center = self.center;
        _containerView.backgroundColor = [UIColor whiteColor];
        _containerView.layer.cornerRadius = 12;
        _containerView.layer.masksToBounds = NO; // 允许阴影
        
        // 添加阴影以增强悬浮感
        _containerView.layer.shadowColor = [UIColor blackColor].CGColor;
        _containerView.layer.shadowOpacity = 0.3;
        _containerView.layer.shadowOffset = CGSizeMake(0, 2);
        _containerView.layer.shadowRadius = 4;
        
        [self.rootViewController.view addSubview:_containerView];
        
        // --- 顶部 Tabs ---
        _tabAccountBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _tabAccountBtn.frame = CGRectMake(10, 10, 135, 35);
        [_tabAccountBtn setTitle:@"账号" forState:UIControlStateNormal];
        _tabAccountBtn.backgroundColor = [UIColor systemBlueColor]; // 默认选中
        [_tabAccountBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _tabAccountBtn.layer.cornerRadius = 8;
        _tabAccountBtn.tag = 0;
        [_tabAccountBtn addTarget:self action:@selector(onTabChanged:) forControlEvents:UIControlEventTouchUpInside];
        [_containerView addSubview:_tabAccountBtn];

        _tabSettingsBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _tabSettingsBtn.frame = CGRectMake(155, 10, 135, 35);
        [_tabSettingsBtn setTitle:@"设置" forState:UIControlStateNormal];
        _tabSettingsBtn.backgroundColor = [UIColor lightGrayColor]; // 默认未选中
        [_tabSettingsBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _tabSettingsBtn.layer.cornerRadius = 8;
        _tabSettingsBtn.tag = 1;
        [_tabSettingsBtn addTarget:self action:@selector(onTabChanged:) forControlEvents:UIControlEventTouchUpInside];
        [_containerView addSubview:_tabSettingsBtn];

        // --- 账号视图 (Account View) ---
        _accountView = [[UIView alloc] initWithFrame:CGRectMake(0, 50, 300, 300)];
        [_containerView addSubview:_accountView];

        // 账号列表 ScrollView
        _accountsScrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(10, 10, 280, 240)];
        _accountsScrollView.showsVerticalScrollIndicator = YES;
        _accountsScrollView.backgroundColor = [UIColor colorWithWhite:0.95 alpha:1.0];
        _accountsScrollView.layer.cornerRadius = 8;
        _accountsScrollView.alwaysBounceVertical = YES; // 允许始终可以垂直拖动以触发刷新
        [_accountView addSubview:_accountsScrollView];
        
        // 下拉刷新控件
        _refreshControl = [[UIRefreshControl alloc] init];
        [_refreshControl addTarget:self action:@selector(fetchAccounts) forControlEvents:UIControlEventValueChanged];
        [_accountsScrollView addSubview:_refreshControl];

        // 底部两个按钮：左边「获取账号」（从服务器拉列表），右边「添加账号」（新建）
        CGFloat actionBtnW = 135.0;
        CGFloat actionBtnH = 35.0;
        CGFloat actionBtnY = 260.0;

        _fetchAccountsButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _fetchAccountsButton.frame = CGRectMake(10, actionBtnY, actionBtnW, actionBtnH);
        [_fetchAccountsButton setTitle:@"获取账号" forState:UIControlStateNormal];
        _fetchAccountsButton.backgroundColor = [UIColor systemBlueColor];
        [_fetchAccountsButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _fetchAccountsButton.layer.cornerRadius = 8;
        _fetchAccountsButton.titleLabel.font = [UIFont systemFontOfSize:15];
        [_fetchAccountsButton addTarget:self action:@selector(onFetchAccountsTapped) forControlEvents:UIControlEventTouchUpInside];
        [_accountView addSubview:_fetchAccountsButton];

        _addAccountButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _addAccountButton.frame = CGRectMake(155, actionBtnY, actionBtnW, actionBtnH);
        [_addAccountButton setTitle:@"添加账号" forState:UIControlStateNormal];
        _addAccountButton.backgroundColor = [UIColor systemGreenColor];
        [_addAccountButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _addAccountButton.layer.cornerRadius = 8;
        _addAccountButton.titleLabel.font = [UIFont systemFontOfSize:15];
        [_addAccountButton addTarget:self action:@selector(onAddAccountTapped) forControlEvents:UIControlEventTouchUpInside];
        [_accountView addSubview:_addAccountButton];

        // --- 设置视图 (Settings View) ---
        _settingsView = [[UIView alloc] initWithFrame:CGRectMake(0, 50, 300, 300)];
        _settingsView.hidden = YES; // 默认隐藏
        [_containerView addSubview:_settingsView];

        // 服务器标签
        _serverLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 20, 60, 30)];
        _serverLabel.text = @"服务器:";
        _serverLabel.font = [UIFont systemFontOfSize:14];
        _serverLabel.textColor = [UIColor blackColor];
        [_settingsView addSubview:_serverLabel];

        // 服务器输入框
        _serverInput = [[UITextField alloc] initWithFrame:CGRectMake(80, 20, 160, 30)];
        _serverInput.borderStyle = UITextBorderStyleRoundedRect;
        _serverInput.placeholder = @"请输入服务器地址";
        _serverInput.font = [UIFont systemFontOfSize:14];
        _serverInput.textColor = [UIColor blackColor];
        _serverInput.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _serverInput.autocorrectionType = UITextAutocorrectionTypeNo;
        [_settingsView addSubview:_serverInput];

        // 服务器历史记录按钮（保存过的地址会留在这里，点一下可选）
        _serverHistoryButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _serverHistoryButton.frame = CGRectMake(244, 20, 36, 30);
        [_serverHistoryButton setTitle:@"历史" forState:UIControlStateNormal];
        _serverHistoryButton.titleLabel.font = [UIFont systemFontOfSize:12];
        _serverHistoryButton.backgroundColor = [UIColor colorWithWhite:0.92 alpha:1.0];
        [_serverHistoryButton setTitleColor:[UIColor darkGrayColor] forState:UIControlStateNormal];
        _serverHistoryButton.layer.cornerRadius = 6;
        [_serverHistoryButton addTarget:self action:@selector(onServerHistoryTapped) forControlEvents:UIControlEventTouchUpInside];
        [_settingsView addSubview:_serverHistoryButton];

        // Token 标签
        _tokenLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 70, 60, 30)];
        _tokenLabel.text = @"Token:";
        _tokenLabel.font = [UIFont systemFontOfSize:14];
        _tokenLabel.textColor = [UIColor blackColor];
        [_settingsView addSubview:_tokenLabel];

        // Token 输入框
        _tokenInput = [[UITextField alloc] initWithFrame:CGRectMake(80, 70, 200, 30)];
        _tokenInput.borderStyle = UITextBorderStyleRoundedRect;
        _tokenInput.placeholder = @"请输入 Token";
        _tokenInput.font = [UIFont systemFontOfSize:14];
        _tokenInput.textColor = [UIColor blackColor];
        _tokenInput.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _tokenInput.autocorrectionType = UITextAutocorrectionTypeNo;
        _tokenInput.text = [self loadConfig][@"QQFarmToken"];
        [_settingsView addSubview:_tokenInput];
        
        // Code 标签
        UILabel *codeLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 120, 60, 30)];
        codeLabel.text = @"Code:";
        codeLabel.font = [UIFont systemFontOfSize:14];
        codeLabel.textColor = [UIColor blackColor];
        [_settingsView addSubview:codeLabel];
        
        // Code 输入框 (只读)
        _codeInput = [[UITextField alloc] initWithFrame:CGRectMake(80, 120, 200, 30)];
        _codeInput.borderStyle = UITextBorderStyleRoundedRect;
        _codeInput.placeholder = @"暂无获取到的 Code";
        _codeInput.font = [UIFont systemFontOfSize:14];
        _codeInput.textColor = [UIColor grayColor];
        _codeInput.enabled = NO; // 禁止输入
        _codeInput.text = [QQFarmUtils getLastCapturedCode]; // 填充获取到的 code
        [_settingsView addSubview:_codeInput];

        // 好友抓取状态
        _friendStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(15, 210, 270, 60)];
        _friendStatusLabel.font = [UIFont systemFontOfSize:11];
        _friendStatusLabel.textColor = [UIColor grayColor];
        _friendStatusLabel.numberOfLines = 0;
        _friendStatusLabel.text = [self friendStatusText];
        _friendStatusLabel.userInteractionEnabled = YES;
        [_friendStatusLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onFriendStatusTapped)]];
        [_settingsView addSubview:_friendStatusLabel];
        
        // 监听 Code 捕获通知
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onCodeCaptured:) name:@"kQQFarmCodeCapturedNotification" object:nil];
        // 监听好友抓取通知
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onFriendsCaptured:) name:kQQFarmFriendsUpdatedNotification object:nil];
        
        // 服务器输入框 (修改回使用配置文件)
        _serverInput.text = [self loadConfig][@"QQFarmServer"];
        
        // 保存配置按钮
        _saveConfigButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _saveConfigButton.frame = CGRectMake(20, 170, 260, 40); // 调整位置
        [_saveConfigButton setTitle:@"保存配置" forState:UIControlStateNormal];
        _saveConfigButton.backgroundColor = [UIColor systemBlueColor];
        [_saveConfigButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _saveConfigButton.layer.cornerRadius = 8;
        [_saveConfigButton addTarget:self action:@selector(saveSettings) forControlEvents:UIControlEventTouchUpInside];
        [_settingsView addSubview:_saveConfigButton];
        
        // --- 公共底部 ---
        // 关闭按钮
        _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _closeButton.frame = CGRectMake(20, 355, 260, 30);
        [_closeButton setTitle:@"关闭" forState:UIControlStateNormal];
        [_closeButton setTitleColor:[UIColor grayColor] forState:UIControlStateNormal];
        [_closeButton addTarget:self action:@selector(hide) forControlEvents:UIControlEventTouchUpInside];
        [_containerView addSubview:_closeButton];
    }
    return self;
}

- (void)onFetchAccountsTapped {
    NSString *server = QQFarmTrimmed(self.serverInput.text);
    NSString *token = QQFarmTrimmed(self.tokenInput.text);
    if (server.length == 0 || token.length == 0) {
        [self showCustomAlertWithTitle:@"提示" message:@"请先到「设置」标签里填写服务器地址和 Admin Token，再点「获取账号」"];
        return;
    }

    self.fetchAccountsButton.enabled = NO;
    [self.fetchAccountsButton setTitle:@"获取中…" forState:UIControlStateNormal];
    self.fetchAccountsButton.backgroundColor = [UIColor lightGrayColor];
    [self fetchAccounts];
}

- (void)resetFetchAccountsButton {
    self.fetchAccountsButton.enabled = YES;
    [self.fetchAccountsButton setTitle:@"获取账号" forState:UIControlStateNormal];
    self.fetchAccountsButton.backgroundColor = [UIColor systemBlueColor];
}

- (void)onAddAccountTapped {
    NSString *code = [QQFarmUtils getLastCapturedCode];
    if (!code || code.length == 0) {
        [self showCustomAlertWithTitle:@"错误" message:@"未获取到 Code，请先抓到 Code 再添加"];
        return;
    }

    NSString *server = QQFarmTrimmed(self.serverInput.text);
    if (server.length == 0) {
        [self showCustomAlertWithTitle:@"错误" message:@"请先到「设置」标签里填服务器地址"];
        return;
    }

    // 服务端 POST /api/accounts 要求 name 非空（空串会直接 400「账号备注不能为空」）
    NSString *defaultName = [QQFarmFriendCapture currentSelfName];
    if (defaultName.length == 0) {
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"MMdd-HHmm";
        defaultName = [NSString stringWithFormat:@"农场账号 %@", [formatter stringFromDate:[NSDate date]]];
    }

    NSString *token = self.tokenInput.text ?: @"";
    __weak typeof(self) weakSelf = self;
    [self showCustomInputAlertWithTitle:@"添加账号"
                               message:@"给这个账号起个备注（服务端必填）。备注和已有账号重名时，会被当作「重新登录」而不是新建。"
                           placeholder:@"例如：主号"
                                  text:defaultName
                               handler:^(NSString *name) {
        if (name.length == 0) {
            [weakSelf showCustomAlertWithTitle:@"添加失败" message:@"账号备注不能为空"];
            return;
        }
        [weakSelf addAccountWithName:name code:code server:server token:token];
    }];
}

- (void)addAccountWithName:(NSString *)name
                      code:(NSString *)code
                    server:(NSString *)server
                     token:(NSString *)token {
    NSString *baseUrl = server;
    if ([baseUrl hasSuffix:@"/"]) {
        baseUrl = [baseUrl substringToIndex:baseUrl.length - 1];
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/api/accounts", baseUrl]];
    if (!url) {
        [self showCustomAlertWithTitle:@"添加失败" message:@"服务器地址格式不对，检查一下有没有写 http://"];
        return;
    }

    NSDictionary *params = @{
        @"name": name,
        @"code": code,
        @"platform": @"qq",
        @"loginType": @"manual"
    };

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (token.length > 0) {
        [request setValue:token forHTTPHeaderField:@"x-admin-token"];
    }

    NSError *jsonError = nil;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:params options:0 error:&jsonError];
    if (jsonError || !jsonData) {
        [self showCustomAlertWithTitle:@"添加失败" message:@"构建请求数据失败"];
        return;
    }
    request.HTTPBody = jsonData;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *rawBody = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";

        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                [self showCustomAlertWithTitle:@"添加失败" message:error.localizedDescription ?: @"网络请求失败"];
                return;
            }

            id json = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            NSDictionary *respDict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
            if (!respDict) {
                NSString *snippet = rawBody.length > 160 ? [[rawBody substringToIndex:160] stringByAppendingString:@"…"] : rawBody;
                NSString *message = status > 0
                    ? [NSString stringWithFormat:@"HTTP %ld：%@", (long)status, snippet.length > 0 ? snippet : @"返回不是 JSON"]
                    : (snippet.length > 0 ? snippet : @"服务器没有返回内容");
                [self showCustomAlertWithTitle:@"添加失败" message:message];
                [self fetchAccounts];
                return;
            }

            if ([respDict[@"ok"] boolValue]) {
                // 新建账号后绑定 ID，并把已抓取的好友一并上传
                NSDictionary *respData = [respDict[@"data"] isKindOfClass:[NSDictionary class]] ? respDict[@"data"] : nil;
                NSArray *accountList = [respData[@"accounts"] isKindOfClass:[NSArray class]] ? respData[@"accounts"] : nil;
                NSDictionary *newAccount = accountList.count > 0 ? accountList.lastObject : nil;
                NSString *newAccountId = newAccount[@"id"] ? [NSString stringWithFormat:@"%@", newAccount[@"id"]] : @"";
                if (newAccountId.length > 0) {
                    [QQFarmFriendCapture rememberAccountId:newAccountId];
                    if ([QQFarmFriendCapture capturedCount] > 0) {
                        [QQFarmFriendCapture uploadToAccount:newAccountId completion:nil];
                    }
                }
                [self showCustomAlertWithTitle:@"成功" message:[NSString stringWithFormat:@"账号「%@」已添加", name]];
            } else {
                // 服务端错误字段叫 error（也有部分接口用 message），两个都看，别再无脑「未知错误」
                NSString *errMsg = respDict[@"error"] ?: respDict[@"message"];
                if ([errMsg isKindOfClass:[NSDictionary class]]) errMsg = [errMsg description];
                if (![errMsg isKindOfClass:[NSString class]] || errMsg.length == 0) {
                    errMsg = status > 0 ? [NSString stringWithFormat:@"服务器返回 HTTP %ld", (long)status] : @"服务器返回 ok=false，但没有说明原因";
                }
                [self showCustomAlertWithTitle:@"添加失败" message:errMsg];
            }

            [self fetchAccounts];
        });
    }];
    [task resume];
}

- (void)onTabChanged:(UIButton *)sender {
    if (sender.tag == 0) { // 账号
        _accountView.hidden = NO;
        _settingsView.hidden = YES;
        
        _tabAccountBtn.backgroundColor = [UIColor systemBlueColor];
        _tabSettingsBtn.backgroundColor = [UIColor lightGrayColor];
        
        // [self fetchAccounts]; // 切换到账号页时刷新列表 (已移除，仅在显示和下拉时刷新)
    } else { // 设置
        _accountView.hidden = YES;
        _settingsView.hidden = NO;
        
        _tabAccountBtn.backgroundColor = [UIColor lightGrayColor];
        _tabSettingsBtn.backgroundColor = [UIColor systemBlueColor];
        
        // 切换到设置页时，刷新 Code 显示
        self.codeInput.text = [QQFarmUtils getLastCapturedCode];
        self.friendStatusLabel.text = [self friendStatusText];
    }
}

/**
 * 设置页的好友状态文案：总数 / 待同步 / 当前登录身份 / 自动匹配结果
 */
- (NSString *)friendStatusText {
    NSInteger total = [QQFarmFriendCapture capturedCount];
    NSInteger pending = [QQFarmFriendCapture pendingCount];
    NSString *identity = [QQFarmFriendCapture currentSelfDescription];
    NSString *accountId = [QQFarmFriendCapture currentAccountId];

    NSMutableString *text = [NSMutableString stringWithFormat:@"好友 GID：已抓取 %ld 个 · 待同步 %ld 个",
                             (long)total, (long)pending];
    if (identity.length > 0) {
        [text appendFormat:@"\n当前登录：%@", identity];
    }
    if (accountId.length > 0) {
        [text appendFormat:@" · 已匹配账号 %@", accountId];
    } else if (identity.length > 0) {
        [text appendString:@" · 未匹配到账号，点卡片「更新」绑定一次即可"];
    }
    [text appendFormat:@"\n收包 %lld 帧 · 点这段文字可看抓包诊断", QQFarmDiagCount(@"frame")];
    return text;
}

- (void)onCodeCaptured:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *code = notification.userInfo[@"code"];
        if (code) {
            self.codeInput.text = code;
        }
    });
}

/**
 * 点设置页的好友状态文案：重新拿服务端账号表匹配一次当前登录
 */
- (void)onFriendStatusTapped {
    NSString *identity = [QQFarmFriendCapture currentSelfDescription];
    if (identity.length == 0) {
        if (QQFarmDiagCount(@"frame") == 0) {
            [self showCustomAlertWithTitle:@"抓包诊断" message:QQFarmDiagText()];
        } else {
            [self showCustomAlertWithTitle:@"还没有登录信息"
                                   message:@"收到过帧但没解析出登录身份，可能登录响应还没到；重进一次农场看看"];
        }
        return;
    }
    [QQFarmFriendCapture refreshAccountBinding];
    [self showCustomAlertWithTitle:@"重新匹配" message:[NSString stringWithFormat:@"已清掉当前会话（%@）的匹配记录，正在按服务端账号表重新匹配；匹配不到就点对应卡片「更新」绑定一次", identity]];
}

- (void)onFriendsCaptured:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSString *accountId in self.friendLabels.allKeys) {
            UILabel *label = self.friendLabels[accountId];
            label.text = [self friendRowTextForAccount:accountId];
        }
        self.friendStatusLabel.text = [self friendStatusText];
    });
}

/**
 * 账号卡片上的好友行文案：该账号已累计的数量 + 同步状态
 */
- (NSString *)friendRowTextForAccount:(NSString *)accountId {
    NSInteger count = [QQFarmFriendCapture capturedCountForAccount:accountId];
    NSInteger pending = [QQFarmFriendCapture pendingCountForAccount:accountId];
    NSString *prefix = [[QQFarmFriendCapture currentAccountId] isEqualToString:accountId] ? @"当前登录 · " : @"";
    NSString *state = count == 0 ? @"暂无" : (pending > 0 ? [NSString stringWithFormat:@"待同步 %ld", (long)pending] : @"已同步");
    return [NSString stringWithFormat:@"%@好友 %ld 个（%@）· 点此上传", prefix, (long)count, state];
}

- (void)onFriendsTapped:(UITapGestureRecognizer *)sender {
    NSDictionary *acc = objc_getAssociatedObject(sender.view, &kAccountKey);
    if (!acc) return;
    
    NSString *accountId = [NSString stringWithFormat:@"%@", acc[@"id"] ?: @""];
    NSInteger count = [QQFarmFriendCapture capturedCountForAccount:accountId];
    NSInteger total = [QQFarmFriendCapture capturedCount];
    NSString *accountName = acc[@"name"] ?: @"当前账号";

    if (count == 0 && total == 0) {
        // 一个都没抓到，多半是收包钩子没命中：直接弹诊断，截图就能定位
        [self showCustomAlertWithTitle:@"还没抓到好友（抓包诊断）" message:QQFarmDiagText()];
        return;
    }

    NSString *msg = count > 0
        ? [NSString stringWithFormat:@"将属于「%@」的 %ld 个好友 GID 上传到服务端？", accountName, (long)count]
        : [NSString stringWithFormat:@"该账号还没有抓到好友，是否把尚未归属的 %ld 个 GID 上传到「%@」？", (long)total, accountName];

    [self showCustomConfirmAlertWithTitle:@"上传好友" message:msg confirmHandler:^{
        [QQFarmFriendCapture rememberAccountId:accountId];
        [QQFarmFriendCapture uploadToAccount:accountId completion:^(BOOL ok, NSString *message) {
            [self showCustomAlertWithTitle:(ok ? @"上传成功" : @"上传失败")
                                   message:(message.length > 0 ? message : (ok ? @"好友 GID 已上传" : @"未知错误"))];
        }];
    }];
}

// 重写 hitTest 实现点击透传
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01) {
        return nil;
    }
    
    // 优先处理 Alert
    if (self.currentAlertCover && !self.currentAlertCover.hidden) {
        CGPoint pointInCover = [self.currentAlertCover convertPoint:point fromView:self];
        if ([self.currentAlertCover pointInside:pointInCover withEvent:event]) {
            return [super hitTest:point withEvent:event];
        }
    }
    
    // 将点击坐标转换到 containerView
    CGPoint pointInContainer = [self.containerView convertPoint:point fromView:self];
    
    // 如果点击在 containerView 内部，则响应
    if ([self.containerView pointInside:pointInContainer withEvent:event]) {
        return [super hitTest:point withEvent:event];
    }
    
    // 否则返回 nil，透传给下层 Window
    return nil;
}

- (void)showWithCode:(NSString *)code {
    self.hidden = NO;
    // 不需要 makeKeyAndVisible，因为我们不需要成为 KeyWindow (那样会抢夺键盘焦点)
    // 只需要 hidden = NO 即可显示在最上层
    
    // 简单的弹出动画
    self.containerView.transform = CGAffineTransformMakeScale(0.8, 0.8);
    self.alpha = 0;
    [UIView animateWithDuration:0.2 animations:^{
        self.containerView.transform = CGAffineTransformIdentity;
        self.alpha = 1;
    }];
    
    // 显示时刷新列表
    if (!self.accountView.hidden) {
        [self fetchAccounts];
    }
}

- (void)hide {
    [self hideServerHistoryPanel];
    [self endEditing:YES];
    [UIView animateWithDuration:0.2 animations:^{
        self.alpha = 0;
    } completion:^(BOOL finished) {
        self.hidden = YES;
        self.alpha = 1; // 重置 alpha 以便下次显示
    }];
}

#pragma mark - 服务器地址历史

/** 历史按「最近保存」排在最前；顺带把配置文件里的当前地址补进来，老用户升级后也能看到 */
- (NSArray<NSString *> *)serverHistory {
    NSMutableArray<NSString *> *history = [NSMutableArray array];

    id saved = [[NSUserDefaults standardUserDefaults] objectForKey:kQQFarmServerHistoryKey];
    if ([saved isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)saved) {
            NSString *server = QQFarmTrimmed(item);
            if (server && ![history containsObject:server]) {
                [history addObject:server];
            }
        }
    }

    NSString *current = QQFarmTrimmed([self loadConfig][@"QQFarmServer"]);
    if (current && ![history containsObject:current]) {
        [history addObject:current];
    }
    return history;
}

/** 保存配置时调用：置顶、去重、最多留 8 条 */
- (void)rememberServer:(NSString *)server {
    NSString *trimmed = QQFarmTrimmed(server);
    if (!trimmed) return;

    NSMutableArray<NSString *> *history = [[self serverHistory] mutableCopy];
    [history removeObject:trimmed];
    [history insertObject:trimmed atIndex:0];
    while (history.count > kQQFarmServerHistoryLimit) {
        [history removeLastObject];
    }
    [[NSUserDefaults standardUserDefaults] setObject:history forKey:kQQFarmServerHistoryKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)onServerHistoryTapped {
    [self endEditing:YES];
    NSArray<NSString *> *history = [self serverHistory];
    if (history.count == 0) {
        [self showCustomAlertWithTitle:@"服务器历史"
                               message:@"还没有记录。保存过一次服务器地址后，这里会留下历史，下次点「历史」就能一键切换。"];
        return;
    }
    [self showServerHistoryPanel:history];
}

- (void)showServerHistoryPanel:(NSArray<NSString *> *)history {
    [self hideServerHistoryPanel];
    self.serverHistorySnapshot = history;

    CGFloat containerW = CGRectGetWidth(self.containerView.bounds);
    CGFloat containerH = CGRectGetHeight(self.containerView.bounds);

    UIView *cover = [[UIView alloc] initWithFrame:self.containerView.bounds];
    cover.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.layer.cornerRadius = 12; // 跟着卡片圆角走，不然四角会露出直角
    cover.layer.masksToBounds = YES;
    [self.containerView addSubview:cover];
    self.serverHistoryPanel = cover;

    CGFloat panelW = 260;
    CGFloat rowH = 36;
    CGFloat headerH = 34;
    CGFloat footerH = 40;
    NSInteger visibleRows = MIN((NSInteger)history.count, 6);
    CGFloat listH = visibleRows * rowH;
    CGFloat panelH = headerH + listH + footerH + 6;

    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake((containerW - panelW) / 2,
                                                             (containerH - panelH) / 2,
                                                             panelW, panelH)];
    panel.backgroundColor = [UIColor whiteColor];
    panel.layer.cornerRadius = 12;
    panel.layer.masksToBounds = YES;
    [cover addSubview:panel];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 8, panelW, 22)];
    title.text = @"选择服务器地址";
    title.font = [UIFont boldSystemFontOfSize:14];
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = [UIColor blackColor];
    [panel addSubview:title];

    UIScrollView *list = [[UIScrollView alloc] initWithFrame:CGRectMake(0, headerH, panelW, listH)];
    list.contentSize = CGSizeMake(panelW, history.count * rowH);
    list.showsVerticalScrollIndicator = history.count > (NSUInteger)visibleRows;
    list.alwaysBounceVertical = NO;
    [panel addSubview:list];

    NSString *current = QQFarmTrimmed(self.serverInput.text);
    for (NSUInteger i = 0; i < history.count; i++) {
        NSString *server = history[i];
        BOOL isCurrent = [server isEqualToString:current ?: @""];

        UIButton *row = [UIButton buttonWithType:UIButtonTypeSystem];
        row.frame = CGRectMake(10, i * rowH, panelW - 20, rowH - 1);
        row.tag = (NSInteger)i;
        row.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        row.titleLabel.font = [UIFont systemFontOfSize:13];
        row.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [row setTitle:(isCurrent ? [server stringByAppendingString:@"  ✓"] : server) forState:UIControlStateNormal];
        [row setTitleColor:(isCurrent ? [UIColor systemBlueColor] : [UIColor darkTextColor]) forState:UIControlStateNormal];
        [row addTarget:self action:@selector(onHistoryRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [list addSubview:row];

        UIView *line = [[UIView alloc] initWithFrame:CGRectMake(10, i * rowH + rowH - 1, panelW - 20, 0.5)];
        line.backgroundColor = [UIColor colorWithWhite:0.9 alpha:1.0];
        [list addSubview:line];
    }

    UIButton *clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    clearBtn.frame = CGRectMake(10, headerH + listH + 4, panelW / 2 - 15, 32);
    [clearBtn setTitle:@"清空历史" forState:UIControlStateNormal];
    [clearBtn setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:13];
    [clearBtn addTarget:self action:@selector(onClearServerHistoryTapped) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:clearBtn];

    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    cancelBtn.frame = CGRectMake(panelW / 2 + 5, headerH + listH + 4, panelW / 2 - 15, 32);
    [cancelBtn setTitle:@"取消" forState:UIControlStateNormal];
    [cancelBtn setTitleColor:[UIColor grayColor] forState:UIControlStateNormal];
    cancelBtn.titleLabel.font = [UIFont systemFontOfSize:13];
    [cancelBtn addTarget:self action:@selector(hideServerHistoryPanel) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:cancelBtn];
}

- (void)hideServerHistoryPanel {
    if (self.serverHistoryPanel) {
        [self.serverHistoryPanel removeFromSuperview];
        self.serverHistoryPanel = nil;
    }
    self.serverHistorySnapshot = nil;
}

- (void)onHistoryRowTapped:(UIButton *)sender {
    NSArray<NSString *> *history = self.serverHistorySnapshot;
    if (sender.tag < 0 || sender.tag >= (NSInteger)history.count) return;
    self.serverInput.text = history[(NSUInteger)sender.tag];
    [self hideServerHistoryPanel];
}

- (void)onClearServerHistoryTapped {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kQQFarmServerHistoryKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self hideServerHistoryPanel];
    // 当前正在用的地址重新记一条，避免清完就彻底看不见了
    [self rememberServer:self.serverInput.text];
}

- (void)saveSettings {
    NSString *server = QQFarmTrimmed(self.serverInput.text);
    NSString *token = QQFarmTrimmed(self.tokenInput.text);

    if (server.length == 0 || token.length == 0) {
        [self showCustomAlertWithTitle:@"还没填完" message:@"服务器地址和 Admin Token 都要填，否则「获取账号」会失败。"];
        return;
    }

    // 统一格式：去掉尾部斜杠，避免拼出 //api/accounts
    while ([server hasSuffix:@"/"] && server.length > 1) {
        server = [server substringToIndex:server.length - 1];
    }
    self.serverInput.text = server;
    self.tokenInput.text = token;

    NSDictionary *config = @{
        @"QQFarmServer": server,
        @"QQFarmToken": token
    };
    
    [config writeToFile:[self configFilePath] atomically:YES];
    [self rememberServer:server]; // 服务器地址留个历史，下次点「历史」直接选

    // 保存后立刻拉一次列表，省得再点一次「获取账号」
    [self fetchAccounts];
    
    // 按钮提示已保存
    NSString *originalTitle = [self.saveConfigButton titleForState:UIControlStateNormal];
    [self.saveConfigButton setTitle:@"已保存" forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.saveConfigButton setTitle:originalTitle forState:UIControlStateNormal];
    });
}

- (NSString *)configFilePath {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documentsDirectory = [paths firstObject];
    NSString *qqFarmDir = [documentsDirectory stringByAppendingPathComponent:@"QQFarm"];
    
    // 确保目录存在
    NSFileManager *fileManager = [NSFileManager defaultManager];
    if (![fileManager fileExistsAtPath:qqFarmDir]) {
        [fileManager createDirectoryAtPath:qqFarmDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    
    return [qqFarmDir stringByAppendingPathComponent:@"config.plist"];
}

- (NSDictionary *)loadConfig {
    NSString *path = [self configFilePath];
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        return [NSDictionary dictionaryWithContentsOfFile:path] ?: @{};
    }
    return @{};
}

- (void)fetchAccounts {
    // 手动点「获取账号」后按钮会变成「获取中…」，这里统一收尾
    NSString *server = QQFarmTrimmed(self.serverInput.text);
    NSString *token = QQFarmTrimmed(self.tokenInput.text);

    if (server.length == 0 || token.length == 0) {
        [self finishAccountsFetch:@[] error:@"还没填服务器地址或 Token。\n切到「设置」标签填好并保存。"];
        return;
    }

    // 去掉多余的尾部斜杠，否则会拼出 //api/accounts 被服务端 404
    NSString *base = server;
    while ([base hasSuffix:@"/"] && base.length > 1) {
        base = [base substringToIndex:base.length - 1];
    }
    if (![base hasPrefix:@"http://"] && ![base hasPrefix:@"https://"]) {
        [self finishAccountsFetch:@[] error:[NSString stringWithFormat:@"地址缺少 http:// 或 https://\n当前填的是：%@", server]];
        return;
    }

    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:@"/api/accounts"]];
    if (!url) {
        [self finishAccountsFetch:@[] error:[NSString stringWithFormat:@"服务器地址格式不对：%@", server]];
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:token forHTTPHeaderField:@"x-admin-token"];
    request.timeoutInterval = 10.0;

    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *failure = nil;

        if (error) {
            NSString *hint = @"连不上服务器";
            if (error.code == NSURLErrorTimedOut) {
                hint = @"请求超时（10 秒没响应）";
            } else if (error.code == NSURLErrorCannotConnectToHost) {
                hint = @"连不上服务器（端口没开或 IP 不对）";
            } else if (error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection) {
                hint = @"HTTP 被系统的 ATS 拦了\n换成 https 地址（内网穿透的域名）再试";
            } else if (error.code == NSURLErrorNotConnectedToInternet) {
                hint = @"手机没有网络";
            }
            failure = [NSString stringWithFormat:@"%@\n%@\n地址：%@", hint, error.localizedDescription ?: @"未知网络错误", base];
        } else if (status == 401) {
            failure = [NSString stringWithFormat:@"Token 无效（HTTP 401）\n去网页后台重新复制管理令牌，粘贴到「设置」再保存。\n地址：%@", base];
        } else if (status >= 400 || status == 0) {
            NSString *rawBody = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
            NSString *snippet = [rawBody stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (snippet.length > 120) snippet = [[snippet substringToIndex:120] stringByAppendingString:@"…"];
            failure = [NSString stringWithFormat:@"服务器返回 HTTP %ld\n%@\n地址：%@", (long)status, snippet.length > 0 ? snippet : @"（没有内容）", base];
        }

        id json = nil;
        if (data.length > 0) {
            json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        }
        NSDictionary *respDict = [json isKindOfClass:[NSDictionary class]] ? json : nil;

        if (!failure) {
            if (!respDict) {
                NSString *rawBody = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
                NSString *snippet = [rawBody stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (snippet.length > 120) snippet = [[snippet substringToIndex:120] stringByAppendingString:@"…"];
                failure = [NSString stringWithFormat:@"返回的不是 JSON（HTTP %ld）\n%@\n确认地址指向 QQFarm 后端，而不是别的服务。", (long)status, snippet.length > 0 ? snippet : @"（空响应）"];
            } else if (![respDict[@"ok"] boolValue]) {
                id reason = respDict[@"error"] ?: respDict[@"message"];
                if ([reason isKindOfClass:[NSDictionary class]]) reason = [reason description];
                failure = [reason isKindOfClass:[NSString class]] && [reason length] > 0
                    ? [NSString stringWithFormat:@"服务器拒绝了请求：%@", reason]
                    : @"服务器返回 ok=false，但没说原因";
            }
        }

        // 解析账号数组：data.accounts（对象）或 data 直接是数组，两种都兼容
        NSArray *accounts = nil;
        if (!failure) {
            id dataValue = respDict[@"data"];
            if ([dataValue isKindOfClass:[NSDictionary class]] && [((NSDictionary *)dataValue)[@"accounts"] isKindOfClass:[NSArray class]]) {
                accounts = ((NSDictionary *)dataValue)[@"accounts"];
            } else if ([dataValue isKindOfClass:[NSArray class]]) {
                accounts = (NSArray *)dataValue;
            } else {
                failure = @"返回里找不到账号列表（data.accounts）\n可能不是 QQFarm 的后端地址。";
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self finishAccountsFetch:accounts ?: @[] error:failure];
        });
    }] resume];
}

- (void)finishAccountsFetch:(NSArray *)accounts error:(NSString *)error {
    self.accountsLoadError = error;
    [self renderAccounts:accounts ?: @[]];
    [self.refreshControl endRefreshing];
}

- (void)renderAccounts:(NSArray *)accounts {
    // 不管是首次渲染还是手动「获取账号」，渲染时都把按钮恢复成可点状态
    [self resetFetchAccountsButton];

    // 清除原有内容，但保留 refreshControl
    for (UIView *v in self.accountsScrollView.subviews) {
        if (v != self.refreshControl) {
            [v removeFromSuperview];
        }
    }
    
    if (accounts.count == 0) {
        BOOL failed = self.accountsLoadError.length > 0;
        UILabel *emptyLabel = [[UILabel alloc] initWithFrame:CGRectInset(self.accountsScrollView.bounds, 12, 8)];
        emptyLabel.text = failed
            ? [NSString stringWithFormat:@"获取失败\n\n%@", self.accountsLoadError]
            : @"服务器上还没有账号\n点下面蓝色「获取账号」刷新列表\n或点绿色「添加账号」用当前 Code 新建";
        emptyLabel.numberOfLines = 0;
        emptyLabel.textAlignment = NSTextAlignmentCenter;
        emptyLabel.textColor = failed ? [UIColor systemRedColor] : [UIColor grayColor];
        emptyLabel.font = [UIFont systemFontOfSize:failed ? 12 : 13];
        [self.accountsScrollView addSubview:emptyLabel];
        self.accountsScrollView.contentSize = self.accountsScrollView.bounds.size;
        return;
    }
    
    CGFloat y = 10;
    CGFloat width = self.accountsScrollView.frame.size.width - 20;
    [self.friendLabels removeAllObjects];
    
    for (NSDictionary *acc in accounts) {
        // 卡片容器 (负责阴影)
        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(10, y, width, 112)];
        card.backgroundColor = [UIColor clearColor];
        card.layer.shadowColor = [UIColor blackColor].CGColor;
        card.layer.shadowOpacity = 0.1;
        card.layer.shadowOffset = CGSizeMake(0, 1);
        card.layer.shadowRadius = 2;
        
        // 卡片内容视图 (负责圆角和裁剪)
        UIView *cardContent = [[UIView alloc] initWithFrame:card.bounds];
        cardContent.backgroundColor = [UIColor whiteColor];
        cardContent.layer.cornerRadius = 6;
        cardContent.layer.masksToBounds = YES;
        [card addSubview:cardContent];
        
        // 列表需要显示：name platform gid nick
        NSString *nameStr = [NSString stringWithFormat:@"%@", acc[@"name"] ?: @""];
        
        NSString *rawPlatform = acc[@"platform"] ?: @"";
        NSString *platformDisplay = @"未知";
        if ([rawPlatform isEqualToString:@"qq"]) {
            platformDisplay = @"QQ";
        } else if ([rawPlatform isEqualToString:@"wx"]) {
            platformDisplay = @"微信";
        }
        
        NSString *platformStr = [NSString stringWithFormat:@"平台: %@", platformDisplay];
        // GID 优先用服务端返回的；服务端没有时用手机端匹配到的这个账号登录 GID
        NSString *cardAccountId = [NSString stringWithFormat:@"%@", acc[@"id"] ?: @""];
        NSString *gidValue = acc[@"gid"];
        if (![gidValue isKindOfClass:[NSString class]] || [gidValue length] == 0) {
            gidValue = [QQFarmFriendCapture selfGidForAccount:cardAccountId];
        }
        NSString *gidStr = [NSString stringWithFormat:@"GID: %@", gidValue ?: @""];
        
        // 状态角标
        BOOL isRunning = [acc[@"running"] boolValue];
        UILabel *statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(width - 50, 5, 40, 20)];
        statusLabel.text = isRunning ? @"运行" : @"停止";
        statusLabel.font = [UIFont boldSystemFontOfSize:12];
        statusLabel.textColor = [UIColor whiteColor];
        statusLabel.backgroundColor = isRunning ? [UIColor systemGreenColor] : [UIColor lightGrayColor]; // 停止使用灰色，运行使用绿色
        statusLabel.textAlignment = NSTextAlignmentCenter;
        statusLabel.layer.cornerRadius = 4;
        statusLabel.layer.masksToBounds = YES;
        [cardContent addSubview:statusLabel];
        
        UILabel *l1 = [[UILabel alloc] initWithFrame:CGRectMake(10, 5, width - 60, 20)]; // 调整宽度避免遮挡角标
        l1.text = [NSString stringWithFormat:@"%@（%@）", nameStr, acc[@"nick"] ?: @""];
        l1.font = [UIFont boldSystemFontOfSize:13];
        [cardContent addSubview:l1];
        
        UILabel *l2 = [[UILabel alloc] initWithFrame:CGRectMake(10, 25, width - 20, 20)];
        l2.text = [NSString stringWithFormat:@"%@ | %@", platformStr, gidStr];
        l2.font = [UIFont systemFontOfSize:12];
        l2.textColor = [UIColor darkGrayColor];
        [cardContent addSubview:l2];
        
        // 好友抓取行（点击上传该账号）
        UILabel *l3 = [[UILabel alloc] initWithFrame:CGRectMake(10, 45, width - 20, 18)];
        l3.text = [self friendRowTextForAccount:cardAccountId];
        l3.font = [UIFont systemFontOfSize:11];
        l3.textColor = [UIColor systemBlueColor];
        l3.userInteractionEnabled = YES;
        [l3 addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onFriendsTapped:)]];
        objc_setAssociatedObject(l3, &kAccountKey, acc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [cardContent addSubview:l3];
        if (acc[@"id"]) {
            self.friendLabels[[NSString stringWithFormat:@"%@", acc[@"id"]]] = l3;
        }
        
        [self.accountsScrollView addSubview:card];
        
        // 按钮布局
        CGFloat btnW = (width - 40) / 3;
        CGFloat btnH = 28.0;
        CGFloat btnY = 72.0;
        
        // 更新按钮
        UIButton *updateBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        updateBtn.frame = CGRectMake(10, btnY, btnW, btnH);
        [updateBtn setTitle:@"更新" forState:UIControlStateNormal];
        updateBtn.backgroundColor = [UIColor systemBlueColor];
        [updateBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        updateBtn.layer.cornerRadius = 4;
        updateBtn.titleLabel.font = [UIFont systemFontOfSize:12];
        objc_setAssociatedObject(updateBtn, &kAccountKey, acc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [updateBtn addTarget:self action:@selector(onUpdateTapped:) forControlEvents:UIControlEventTouchUpInside];
        [cardContent addSubview:updateBtn];
        
        // 启动/停止按钮
        UIButton *toggleBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        toggleBtn.frame = CGRectMake(10 + btnW + 10, btnY, btnW, btnH);
        [toggleBtn setTitle:isRunning ? @"停止" : @"启动" forState:UIControlStateNormal];
        toggleBtn.backgroundColor = isRunning ? [UIColor systemRedColor] : [UIColor systemGreenColor];
        [toggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        toggleBtn.layer.cornerRadius = 4;
        toggleBtn.titleLabel.font = [UIFont systemFontOfSize:12];
        objc_setAssociatedObject(toggleBtn, &kAccountKey, acc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [toggleBtn addTarget:self action:@selector(onToggleTapped:) forControlEvents:UIControlEventTouchUpInside];
        [cardContent addSubview:toggleBtn];

        // 删除按钮
        UIButton *deleteBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        deleteBtn.frame = CGRectMake(10 + btnW * 2 + 20, btnY, btnW, btnH);
        [deleteBtn setTitle:@"删除" forState:UIControlStateNormal];
        deleteBtn.backgroundColor = [UIColor grayColor];
        [deleteBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        deleteBtn.layer.cornerRadius = 4;
        deleteBtn.titleLabel.font = [UIFont systemFontOfSize:12];
        objc_setAssociatedObject(deleteBtn, &kAccountKey, acc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [deleteBtn addTarget:self action:@selector(onDeleteTapped:) forControlEvents:UIControlEventTouchUpInside];
        [cardContent addSubview:deleteBtn];
        
        y += 122; // 112 (高度) + 10 (间距)
    }
    
    self.accountsScrollView.contentSize = CGSizeMake(self.accountsScrollView.frame.size.width, y);
}

- (void)onUpdateTapped:(UIButton *)sender {
    NSDictionary *acc = objc_getAssociatedObject(sender, &kAccountKey);
    // NSString *lastCode = [QQFarmUtils getLastCapturedCode];
    
    NSString *title = [NSString stringWithFormat:@"更新（%@）", acc[@"name"]];
    NSString *msg = @"是否上传 Code 到当前账号？";
    
    [self showCustomConfirmAlertWithTitle:title message:msg confirmHandler:^{
        NSLog(@"确认更新账号: %@", acc[@"name"]);
        
        NSString *server = QQFarmTrimmed(self.serverInput.text);
        NSString *token = self.tokenInput.text;
        NSString *code = [QQFarmUtils getLastCapturedCode];
        
        if (!code || code.length == 0) {
            [self showCustomAlertWithTitle:@"错误" message:@"未获取到 Code，请先抓取 Code"];
            return;
        }
        
        if (!server || server.length == 0) {
            [self showCustomAlertWithTitle:@"错误" message:@"请先配置服务器地址"];
            return;
        }
        
        // 构建请求参数
        NSMutableDictionary *params = [NSMutableDictionary dictionary];
        if (acc[@"id"]) params[@"id"] = acc[@"id"];
        if (acc[@"name"]) params[@"name"] = acc[@"name"];
        params[@"code"] = code;
        if (acc[@"platform"]) params[@"platform"] = acc[@"platform"];
        // 继承 loginType，默认 manual
        params[@"loginType"] = acc[@"loginType"] ?: @"manual";
        
        // 处理 URL
        NSString *baseUrl = server;
        if ([baseUrl hasSuffix:@"/"]) {
            baseUrl = [baseUrl substringToIndex:baseUrl.length - 1];
        }
        NSString *urlString = [NSString stringWithFormat:@"%@/api/accounts", baseUrl];
        NSURL *url = [NSURL URLWithString:urlString];
        
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        if (token && token.length > 0) {
            [request setValue:token forHTTPHeaderField:@"x-admin-token"];
        }
        
        NSError *jsonError;
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:params options:0 error:&jsonError];
        if (jsonError) {
            [self showCustomAlertWithTitle:@"错误" message:@"构建请求数据失败"];
            return;
        }
        request.HTTPBody = jsonData;
        
        NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) {
                    [self showCustomAlertWithTitle:@"更新失败" message:error.localizedDescription];
                } else {
                    NSError *jsonError;
                    NSDictionary *respDict = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
                    if (jsonError) {
                         NSString *respStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                         [self showCustomAlertWithTitle:@"更新失败" message:[NSString stringWithFormat:@"解析错误: %@", respStr]];
                    } else if ([respDict[@"ok"] boolValue]) {
                        // 记住账号，之后抓到的新好友会自动上传
                        NSString *accountId = [NSString stringWithFormat:@"%@", acc[@"id"] ?: @""];
                        [QQFarmFriendCapture rememberAccountId:accountId];
                        if ([QQFarmFriendCapture capturedCount] > 0) {
                            [QQFarmFriendCapture uploadToAccount:accountId completion:nil];
                        }
                        [self showCustomAlertWithTitle:@"成功" message:@"账号 Code 已更新"];
                    } else {
                        // 如果 ok 为 false，尝试显示 message 或者整个 json
                        NSString *errMsg = respDict[@"message"] ?: @"未知错误";
                        [self showCustomAlertWithTitle:@"更新失败" message:errMsg];
                    }
                }
                
                // 无论成功失败，都刷新列表
                [self fetchAccounts];
            });
        }];
        [task resume];
    }];
}

- (void)onToggleTapped:(UIButton *)sender {
    NSDictionary *acc = objc_getAssociatedObject(sender, &kAccountKey);
    BOOL isRunning = [acc[@"running"] boolValue];
    // NSString *action = isRunning ? @"停止" : @"启动";
    
    NSString *title = [NSString stringWithFormat:@"操作（%@）", acc[@"name"]];
    NSString *msg = isRunning ? @"是否停止智能助手？" : @"是否启动智能助手？";
    
    [self showCustomConfirmAlertWithTitle:title message:msg confirmHandler:^{
        NSLog(@"确认%@账号: %@", isRunning ? @"停止" : @"启动", acc[@"name"]);
        
        NSString *server = QQFarmTrimmed(self.serverInput.text);
        NSString *token = self.tokenInput.text;
        
        if (!server || server.length == 0) {
            [self showCustomAlertWithTitle:@"错误" message:@"请先配置服务器地址"];
            return;
        }
        
        // 处理 URL
        NSString *baseUrl = server;
        if ([baseUrl hasSuffix:@"/"]) {
            baseUrl = [baseUrl substringToIndex:baseUrl.length - 1];
        }
        
        NSString *accountId = [NSString stringWithFormat:@"%@", acc[@"id"]];
        NSString *actionPath = isRunning ? @"stop" : @"start";
        NSString *urlString = [NSString stringWithFormat:@"%@/api/accounts/%@/%@", baseUrl, accountId, actionPath];
        NSURL *url = [NSURL URLWithString:urlString];
        
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        if (token && token.length > 0) {
            [request setValue:token forHTTPHeaderField:@"x-admin-token"];
        }
        
        NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) {
                    [self showCustomAlertWithTitle:@"操作失败" message:error.localizedDescription];
                } else {
                    NSError *jsonError;
                    NSDictionary *respDict = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
                    if (jsonError) {
                         NSString *respStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                         [self showCustomAlertWithTitle:@"操作失败" message:[NSString stringWithFormat:@"解析错误: %@", respStr]];
                    } else if ([respDict[@"ok"] boolValue]) {
                        NSString *successMsg = isRunning ? @"已停止" : @"已启动";
                        [self showCustomAlertWithTitle:@"成功" message:successMsg];
                    } else {
                        NSString *errMsg = respDict[@"message"] ?: @"未知错误";
                        [self showCustomAlertWithTitle:@"操作失败" message:errMsg];
                    }
                }
                // 刷新列表
                [self fetchAccounts];
            });
        }];
        [task resume];
    }];
}

- (void)onDeleteTapped:(UIButton *)sender {
    NSDictionary *acc = objc_getAssociatedObject(sender, &kAccountKey);
    NSString *title = [NSString stringWithFormat:@"删除（%@）", acc[@"name"]];
    NSString *msg = @"会同时删掉服务端账号和任务，手机端对它的绑定也会解除；已抓到的好友 GID 保留，重新添加账号后可以再上传一次。确认删除？";
    
    [self showCustomConfirmAlertWithTitle:title message:msg confirmHandler:^{
        NSLog(@"确认删除账号: %@", acc[@"name"]);
        
        NSString *server = QQFarmTrimmed(self.serverInput.text);
        NSString *token = self.tokenInput.text;
        
        if (!server || server.length == 0) {
            [self showCustomAlertWithTitle:@"错误" message:@"请先配置服务器地址"];
            return;
        }
        
        // 处理 URL
        NSString *baseUrl = server;
        if ([baseUrl hasSuffix:@"/"]) {
            baseUrl = [baseUrl substringToIndex:baseUrl.length - 1];
        }
        
        NSString *accountId = [NSString stringWithFormat:@"%@", acc[@"id"]];
        NSString *urlString = [NSString stringWithFormat:@"%@/api/accounts/%@", baseUrl, accountId];
        NSURL *url = [NSURL URLWithString:urlString];
        
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.HTTPMethod = @"DELETE";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        if (token && token.length > 0) {
            [request setValue:token forHTTPHeaderField:@"x-admin-token"];
        }
        
        NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) {
                    [self showCustomAlertWithTitle:@"删除失败" message:error.localizedDescription];
                } else {
                    NSError *jsonError;
                    NSDictionary *respDict = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
                    if (jsonError) {
                         NSString *respStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                         [self showCustomAlertWithTitle:@"删除失败" message:[NSString stringWithFormat:@"解析错误: %@", respStr]];
                    } else if ([respDict[@"ok"] boolValue]) {
                        // 服务端删掉了，手机端还留着绑定的话，自动上传会一直往已删账号发
                        [QQFarmFriendCapture forgetAccountId:accountId];
                        [self showCustomAlertWithTitle:@"成功"
                                               message:@"账号已删除。需要重新添加时，点列表下方绿色「添加账号」即可（备注可以沿用原来的名字）。"];
                    } else {
                        NSString *errMsg = respDict[@"error"] ?: respDict[@"message"];
                        if ([errMsg isKindOfClass:[NSDictionary class]]) errMsg = [errMsg description];
                        if (![errMsg isKindOfClass:[NSString class]] || errMsg.length == 0) {
                            NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                            errMsg = code > 0 ? [NSString stringWithFormat:@"服务器返回 HTTP %ld", (long)code] : @"服务器返回 ok=false，但没有说明原因";
                        }
                        [self showCustomAlertWithTitle:@"删除失败" message:errMsg];
                    }
                }
                // 刷新列表
                [self fetchAccounts];
            });
        }];
        [task resume];
    }];
}

#pragma mark - Custom Alert

- (void)showCustomConfirmAlertWithTitle:(NSString *)title message:(NSString *)message confirmHandler:(void (^)(void))confirmHandler {
    // 移除旧的 Alert
    if (self.currentAlertCover) {
        [self.currentAlertCover removeFromSuperview];
    }
    
    // 全屏遮罩
    UIView *cover = [[UIView alloc] initWithFrame:self.bounds];
    cover.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
    [self.rootViewController.view addSubview:cover];
    self.currentAlertCover = cover;
    
    // Alert 容器
    UIView *alert = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 270, 160)];
    alert.center = cover.center;
    alert.backgroundColor = [UIColor whiteColor];
    alert.layer.cornerRadius = 14;
    alert.layer.masksToBounds = YES;
    [cover addSubview:alert];
    
    // 标题
    UILabel *tLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 20, 270, 22)];
    tLabel.text = title;
    tLabel.font = [UIFont boldSystemFontOfSize:17];
    tLabel.textAlignment = NSTextAlignmentCenter;
    tLabel.textColor = [UIColor blackColor];
    [alert addSubview:tLabel];
    
    // 内容
    UILabel *mLabel = [[UILabel alloc] initWithFrame:CGRectMake(15, 50, 240, 50)];
    mLabel.text = message;
    mLabel.font = [UIFont systemFontOfSize:13];
    mLabel.textAlignment = NSTextAlignmentCenter;
    mLabel.textColor = [UIColor blackColor];
    mLabel.numberOfLines = 0;
    [alert addSubview:mLabel];
    
    // 分割线（横向）
    UIView *hLine = [[UIView alloc] initWithFrame:CGRectMake(0, 110, 270, 0.5)];
    hLine.backgroundColor = [UIColor lightGrayColor];
    [alert addSubview:hLine];
    
    // 分割线（纵向）
    UIView *vLine = [[UIView alloc] initWithFrame:CGRectMake(135, 110, 0.5, 50)];
    vLine.backgroundColor = [UIColor lightGrayColor];
    [alert addSubview:vLine];
    
    // 取消按钮
    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    cancelBtn.frame = CGRectMake(0, 110.5, 135, 49.5);
    [cancelBtn setTitle:@"取消" forState:UIControlStateNormal];
    [cancelBtn.titleLabel setFont:[UIFont systemFontOfSize:17]];
    [cancelBtn setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    [cancelBtn addTarget:self action:@selector(dismissCustomAlert:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(cancelBtn, "alert_cover", cover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [alert addSubview:cancelBtn];
    
    // 确定按钮
    UIButton *confirmBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    confirmBtn.frame = CGRectMake(135, 110.5, 135, 49.5);
    [confirmBtn setTitle:@"确定" forState:UIControlStateNormal];
    [confirmBtn.titleLabel setFont:[UIFont boldSystemFontOfSize:17]];
    [confirmBtn setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    
    if (confirmHandler) {
        objc_setAssociatedObject(confirmBtn, "confirm_handler", confirmHandler, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    [confirmBtn addTarget:self action:@selector(onConfirmTapped:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(confirmBtn, "alert_cover", cover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [alert addSubview:confirmBtn];
    
    // 动画
    cover.alpha = 0;
    alert.transform = CGAffineTransformMakeScale(1.2, 1.2);
    [UIView animateWithDuration:0.2 animations:^{
        cover.alpha = 1;
        alert.transform = CGAffineTransformIdentity;
    }];
}

- (void)onConfirmTapped:(UIButton *)sender {
    void (^handler)(void) = objc_getAssociatedObject(sender, "confirm_handler");
    if (handler) {
        handler();
    }
    [self dismissCustomAlert:sender];
}

/**
 * 带输入框的弹窗（iOS 原生 alert + textField 那种，但我们自己画，避免非 keyWindow 上系统弹窗出问题）。
 * 用于「添加账号」时填备注——服务端 POST /api/accounts 的 name 必填。
 */
- (void)showCustomInputAlertWithTitle:(NSString *)title
                              message:(NSString *)message
                          placeholder:(NSString *)placeholder
                                 text:(NSString *)text
                              handler:(void (^)(NSString *input))handler {
    if (self.currentAlertCover) {
        [self.currentAlertCover removeFromSuperview];
    }
    self.inputAlertHandler = handler;

    CGFloat alertWidth = 285;
    CGFloat textWidth = alertWidth - 30;
    UIFont *msgFont = [UIFont systemFontOfSize:12];
    CGSize msgSize = [message boundingRectWithSize:CGSizeMake(textWidth, MAXFLOAT)
                                           options:NSStringDrawingUsesLineFragmentOrigin
                                        attributes:@{NSFontAttributeName: msgFont}
                                           context:nil].size;
    CGFloat msgHeight = MAX(ceil(msgSize.height), 16);

    CGFloat msgY = 42;
    CGFloat fieldY = msgY + msgHeight + 12;
    CGFloat lineY = fieldY + 34 + 14;
    CGFloat alertHeight = lineY + 48;

    UIView *cover = [[UIView alloc] initWithFrame:self.bounds];
    cover.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
    [self.rootViewController.view addSubview:cover];
    self.currentAlertCover = cover;

    UIView *alert = [[UIView alloc] initWithFrame:CGRectMake(0, 0, alertWidth, alertHeight)];
    alert.center = cover.center;
    alert.backgroundColor = [UIColor whiteColor];
    alert.layer.cornerRadius = 14;
    alert.layer.masksToBounds = YES;
    [cover addSubview:alert];

    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 16, alertWidth, 22)];
    titleLabel.text = title;
    titleLabel.font = [UIFont boldSystemFontOfSize:17];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.textColor = [UIColor blackColor];
    [alert addSubview:titleLabel];

    UILabel *msgLabel = [[UILabel alloc] initWithFrame:CGRectMake(15, msgY, textWidth, msgHeight)];
    msgLabel.text = message;
    msgLabel.font = msgFont;
    msgLabel.textAlignment = NSTextAlignmentCenter;
    msgLabel.textColor = [UIColor darkGrayColor];
    msgLabel.numberOfLines = 0;
    [alert addSubview:msgLabel];

    UITextField *field = [[UITextField alloc] initWithFrame:CGRectMake(15, fieldY, textWidth, 34)];
    field.borderStyle = UITextBorderStyleRoundedRect;
    field.font = [UIFont systemFontOfSize:14];
    field.textColor = [UIColor blackColor];
    field.text = text;
    field.placeholder = placeholder;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.returnKeyType = UIReturnKeyDone;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    [field addTarget:self action:@selector(confirmInputAlert) forControlEvents:UIControlEventEditingDidEndOnExit];
    [alert addSubview:field];
    self.inputAlertField = field;

    UIView *line = [[UIView alloc] initWithFrame:CGRectMake(0, lineY, alertWidth, 0.5)];
    line.backgroundColor = [UIColor lightGrayColor];
    [alert addSubview:line];

    UIView *vline = [[UIView alloc] initWithFrame:CGRectMake(alertWidth / 2, lineY, 0.5, alertHeight - lineY)];
    vline.backgroundColor = [UIColor lightGrayColor];
    [alert addSubview:vline];

    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    cancelBtn.frame = CGRectMake(0, lineY + 0.5, alertWidth / 2, alertHeight - lineY - 0.5);
    [cancelBtn setTitle:@"取消" forState:UIControlStateNormal];
    [cancelBtn.titleLabel setFont:[UIFont systemFontOfSize:17]];
    [cancelBtn setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    [cancelBtn addTarget:self action:@selector(dismissInputAlert) forControlEvents:UIControlEventTouchUpInside];
    [alert addSubview:cancelBtn];

    UIButton *okBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    okBtn.frame = CGRectMake(alertWidth / 2 + 0.5, lineY + 0.5, alertWidth / 2, alertHeight - lineY - 0.5);
    [okBtn setTitle:@"确定" forState:UIControlStateNormal];
    [okBtn.titleLabel setFont:[UIFont boldSystemFontOfSize:17]];
    [okBtn setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    [okBtn addTarget:self action:@selector(confirmInputAlert) forControlEvents:UIControlEventTouchUpInside];
    [alert addSubview:okBtn];

    cover.alpha = 0;
    alert.transform = CGAffineTransformMakeScale(1.2, 1.2);
    [UIView animateWithDuration:0.2 animations:^{
        cover.alpha = 1;
        alert.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        [field becomeFirstResponder];
    }];
}

- (void)closeInputAlertCover {
    UIView *cover = self.currentAlertCover;
    if (cover) {
        [UIView animateWithDuration:0.15 animations:^{
            cover.alpha = 0;
        } completion:^(BOOL finished) {
            [cover removeFromSuperview];
        }];
    }
    if (self.currentAlertCover == cover) {
        self.currentAlertCover = nil;
    }
    self.inputAlertField = nil;
}

- (void)dismissInputAlert {
    [self.inputAlertField resignFirstResponder];
    self.inputAlertHandler = nil;
    [self closeInputAlertCover];
}

- (void)confirmInputAlert {
    void (^handler)(NSString *) = self.inputAlertHandler;
    self.inputAlertHandler = nil;
    NSString *value = QQFarmTrimmed(self.inputAlertField.text);
    [self.inputAlertField resignFirstResponder];
    [self closeInputAlertCover];
    if (handler) handler(value ?: @"");
}

- (void)showCustomAlertWithTitle:(NSString *)title message:(NSString *)message {
    // 移除旧的 Alert
    if (self.currentAlertCover) {
        [self.currentAlertCover removeFromSuperview];
    }

    // 先按文案算高度，诊断这种多行文本才不会被裁掉
    CGFloat alertWidth = 285;
    CGFloat textWidth = alertWidth - 30;
    UIFont *msgFont = [UIFont systemFontOfSize:12];
    CGSize textSize = [message boundingRectWithSize:CGSizeMake(textWidth, MAXFLOAT)
                                           options:NSStringDrawingUsesLineFragmentOrigin
                                        attributes:@{NSFontAttributeName: msgFont}
                                           context:nil].size;
    CGFloat msgHeight = MAX(ceil(textSize.height) + 2, 22);
    CGFloat lineY = 50 + msgHeight + 14;
    CGFloat alertHeight = lineY + 50;

    // 太长就截断，避免弹窗比屏幕还高
    CGFloat maxHeight = CGRectGetHeight(self.bounds) - 120;
    if (alertHeight > maxHeight) {
        alertHeight = maxHeight;
        msgHeight = alertHeight - 50 - 14 - 50;
        lineY = 50 + msgHeight + 14;
    }

    // 全屏遮罩
    UIView *cover = [[UIView alloc] initWithFrame:self.bounds];
    cover.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
    [self.rootViewController.view addSubview:cover];
    self.currentAlertCover = cover;

    // Alert 容器
    UIView *alert = [[UIView alloc] initWithFrame:CGRectMake(0, 0, alertWidth, alertHeight)];
    alert.center = cover.center;
    alert.backgroundColor = [UIColor whiteColor];
    alert.layer.cornerRadius = 14;
    alert.layer.masksToBounds = YES;
    [cover addSubview:alert];

    // 标题
    UILabel *tLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 18, alertWidth, 22)];
    tLabel.text = title;
    tLabel.font = [UIFont boldSystemFontOfSize:17];
    tLabel.textAlignment = NSTextAlignmentCenter;
    tLabel.textColor = [UIColor blackColor];
    [alert addSubview:tLabel];

    // 内容（长按可复制，诊断信息方便直接发出去）
    UIView *messageView = nil;
    if (message.length > 160) {
        // 诊断文本行数会超过屏幕上限，用可滚动的文本视图，既不裁内容也能选中复制
        UITextView *textView = [[UITextView alloc] initWithFrame:CGRectMake(15, 46, textWidth, msgHeight)];
        textView.text = message;
        textView.font = msgFont;
        textView.textAlignment = NSTextAlignmentCenter;
        textView.textColor = [UIColor blackColor];
        textView.backgroundColor = [UIColor clearColor];
        textView.editable = NO;
        textView.selectable = YES;
        textView.scrollEnabled = YES;
        textView.textContainerInset = UIEdgeInsetsMake(0, 0, 6, 0);
        textView.textContainer.lineFragmentPadding = 0;
        textView.showsVerticalScrollIndicator = YES;
        messageView = textView;
    } else {
        UILabel *mLabel = [[UILabel alloc] initWithFrame:CGRectMake(15, 46, textWidth, msgHeight)];
        mLabel.text = message;
        mLabel.font = msgFont;
        mLabel.textAlignment = NSTextAlignmentCenter;
        mLabel.textColor = [UIColor blackColor];
        mLabel.numberOfLines = 0;
        mLabel.userInteractionEnabled = YES;
        [mLabel addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(copyAlertText:)]];
        messageView = mLabel;
    }
    [alert addSubview:messageView];

    // 分割线
    UIView *line = [[UIView alloc] initWithFrame:CGRectMake(0, lineY, alertWidth, 0.5)];
    line.backgroundColor = [UIColor lightGrayColor];
    [alert addSubview:line];

    // 按钮
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.frame = CGRectMake(0, lineY + 0.5, alertWidth, alertHeight - lineY - 0.5);
    [btn setTitle:@"确定" forState:UIControlStateNormal];
    [btn.titleLabel setFont:[UIFont boldSystemFontOfSize:17]];
    [btn setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    [btn addTarget:self action:@selector(dismissCustomAlert:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(btn, "alert_cover", cover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [alert addSubview:btn];

    // 动画
    cover.alpha = 0;
    alert.transform = CGAffineTransformMakeScale(1.2, 1.2);
    [UIView animateWithDuration:0.2 animations:^{
        cover.alpha = 1;
        alert.transform = CGAffineTransformIdentity;
    }];
}

/// 长按弹窗正文：复制到剪贴板
- (void)copyAlertText:(UILongPressGestureRecognizer *)sender {
    if (sender.state != UIGestureRecognizerStateBegan) return;
    if (![sender.view isKindOfClass:[UILabel class]]) return;
    NSString *text = ((UILabel *)sender.view).text;
    if (text.length == 0) return;
    [UIPasteboard generalPasteboard].string = text;
}

- (void)dismissCustomAlert:(UIButton *)sender {
    UIView *cover = objc_getAssociatedObject(sender, "alert_cover");
    if (cover) {
        [UIView animateWithDuration:0.2 animations:^{
            cover.alpha = 0;
        } completion:^(BOOL finished) {
            [cover removeFromSuperview];
            if (self.currentAlertCover == cover) {
                self.currentAlertCover = nil;
            }
        }];
    }
}

@end
