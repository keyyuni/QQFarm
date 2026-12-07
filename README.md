# QQFarm 助手

这是一个 iOS Tweak 插件，用于辅助管理 QQFarm 账号。它可以自动抓取 QQ 的登录凭证（Code），并与远程服务器进行交互，实现账号的更新和自动化任务的启停控制。


## 功能特性

*   **自动抓取 Code**：Hook QQ 的 WebSocket 通信，自动提取登录凭证。
*   **自动抓取好友 GID**：旁路解析 WebSocket 收包里的好友 RPC（`gamepb.friendpb.FriendService`），去重累计后自动上传到服务端「已知好友 GID」列表，无需再走服务器抓包代理。
*   **好友按账号自动归位**：从登录响应（`gamepb.userpb.UserService.PlayerLogin`）里取自己的 GID / 昵称 / openID 作为账号指纹，抓到的好友会自动只上传给对应的那个服务端账号；多账号切换时也不会互相串数据。
*   **服务器地址历史**：保存过的服务器地址会留下记录（最多 8 条，最近的排最前），点输入框右侧「历史」即可一键切换，不用每次手打 IP。
*   **获取 / 添加两个按钮**：账号页底部蓝色「获取账号」手动刷新服务器列表，绿色「添加账号」用当前 Code 新建，删号后可原地重建。
*   **双指双击唤出**：在 QQ 界面用两根手指连续点两下（双指双击）即可唤出悬浮控制台（需先成功抓取 Code），不再需要摇手机。
*   **非模态悬浮窗**：操作悬浮窗的同时不影响 QQ 的正常使用，支持点击穿透。
*   **账号管理**：
    *   查看服务器上的账号列表（底部蓝色「获取账号」手动拉取，也支持下拉刷新）。
    *   **更新账号**：一键将当前抓取的 Code 上传绑定到指定账号。
    *   **启停控制**：远程启动或停止账号的自动化任务。
*   **配置管理**：支持配置服务器地址和 Admin Token，并持久化保存。

## 编译与安装

本项目基于 [Theos](https://github.com/theos/theos) 开发。

### 前置要求

*   macOS / Linux / Windows (WSL)
*   Theos 开发环境
*   配置好的 `THEOS_DEVICE_IP` (如果需要远程安装)

### 编译命令

```bash
# 编译
make

# 打包
make package

# 安装到设备
make install
```

或者使用项目自带的构建脚本：

```bash
./build.sh
```

### 没有本地环境：用 GitHub Actions 构建

本机不用装 Theos / Xcode，仓库里已经带好 workflow（`.github/workflows/build.yml`），推上去就自动编译：

1. 把代码推到 GitHub（`main` / `master` 分支）。
2. 打开仓库的 **Actions** 页，等 `Build Tweak` 跑完。
3. 在对应运行记录的 **Artifacts** 里下载 `QQFarm-deb`，解压后得到 `traditional` / `rootless` 两个 `.deb`（顺带还有对应的 `QQFarm.dylib`）。
4. 也可以手动触发：Actions → Build Tweak → **Run workflow**。

两个包对应不同的越狱环境，装之前先确认自己属于哪种：

| 包 | 适用环境 | 安装路径 |
| --- | --- | --- |
| `traditional` | 传统 rootful 越狱（unc0ver / checkra1n 等，有 `/Library` 可写根） | `/Library/MobileSubstrate/DynamicLibraries` |
| `rootless` | Dopamine / palera1n rootless（无根，文件在 `/var/jb`） | `/var/jb/Library/...` |

> `roothide` 打不了：Theos 本体没有这个 package scheme（那是 roothide 自己维护的 fork），CI 里只跑前两个。
> 打 tag（例如 `git tag v1.2.0 && git push --tags`）会额外自动建 Release，把 `.deb` 都挂上去，方便直接在手机上用 Sileo / Filza 下载安装。
> 构建失败时 CI 会把 install/build 日志推到 `ci-logs` 分支，方便排查（Actions 日志接口需要仓库 admin 权限，匿名读不到）。

也可以直接用别人/自己搭的 Linux 或 macOS 机器，装好 Theos 后 `./build.sh` 一样能出包。

## 使用说明

1.  **安装插件**：将生成的 `.deb` 包安装到越狱的 iOS 设备上（支持巨魔注入），并注销（Respring）。
2.  **抓取 Code**：
    *   打开手机 QQ。
    *   进行一些操作（进入 动态->QQ经典农场）以触发网络请求。
    *   插件会自动在后台静默抓取 Code。
3.  **唤出控制台**：
    *   当成功抓取到 Code 后，在 QQ 界面**双指双击**（两根手指同时点两下）即可唤出悬浮窗。
4.  **配置服务器**：
    *   点击悬浮窗顶部的“设置”标签。
    *   输入您的后端服务器地址（例如 `http://192.168.1.100:3000`）；以前保存过的地址会记在输入框右边的「历史」里，点一下就能选回来。
    *   输入 Admin Token（如果服务器需要）。
    *   点击“保存配置”。
5.  **管理账号**：
    *   切换到“账号”标签。
    *   列表下方有两个按钮：蓝色**「获取账号」**从服务器拉最新列表，绿色**「添加账号」**新建账号。
    *   点「添加账号」：弹窗里填**备注名**（服务端 `POST /api/accounts` 的 `name` 必填，空着会直接 400），确定后会把当前 Code 提交为新账号并自动启动。备注与现有账号重名时，服务端当作「重新登录」覆盖旧账号，不是新建。
    *   卡片右侧灰色「删除」会调 `DELETE /api/accounts/:id`，删账号和任务的同时，手机端对该账号的绑定也一并解除；已抓到的好友 GID 保留，重新添加后可以再上传一次。
    *   点击“更新”：将当前手机 QQ 的 Code 上传到该账号。
    *   点击“启动/停止”：控制该账号在服务器端的运行状态。

## API 接口适配

插件依赖以下后端 API 接口：

*   `GET /api/accounts`：获取账号列表。
*   `POST /api/accounts`：更新账号信息（上传 Code）。
    *   参数：`id`, `name`, `code`, `platform`, `loginType`
*   `POST /api/accounts/:id/start`：启动任务。
*   `POST /api/accounts/:id/stop`：停止任务。
*   `POST /api/friend-known-gids/batch-add`：上传抓取到的好友 GID（增量合并）。
    *   Header：`x-account-id`（目标账号）、`x-admin-token`
    *   参数：`{ "gids": ["123456789", "987654321"] }`

## 好友 GID 自动上传

1.  插件会从登录响应里读当前登录的 `openID / 自己的 GID / 昵称`，先用本地记录过的绑定匹配服务端账号；本地没有记录时再拉一次 `GET /api/accounts`，依次按 `code`、昵称唯一匹配、唯一账号兜底来认。
2.  首次使用时建议在对应账号卡片点一次「更新」（或点卡片上的好友行手动上传一次）：这一步会把 `openID / GID / code → 账号` 的绑定写进 `friends.plist`，之后同一账号登录就完全自动，不用再点。
3.  在 QQ 里打开 农场 → 好友列表，插件旁路解析 WS 收包中的好友列表 RPC，按登录会话分别累计 GID。
4.  抓到新好友 15 秒后自动上传给匹配到的账号；账号卡片上的好友行显示「好友 N 个（待同步 X）/ 已同步」，点一下可立即上传。
5.  GID 与绑定关系持久化在 `Documents/QQFarm/friends.plist`，重启 QQ 不清空；换回之前登录过的账号时能直接命中 openID 绑定。

> 说明：服务端接口是增量合并（`store.setKnownFriendGids`），不会覆盖机器人自己同步的好友列表，因此分批抓取、重复上传都没问题。

## 抓不到好友时怎么查

点账号卡片上的好友行（或者设置页那段状态文案）会弹出「抓包诊断」，长按可复制。看几个数就行：

| 现象 | 说明 |
| --- | --- |
| `WS 创建：SR 0 / 原生 0` | 拦截到的 WebSocket 创建次数是 0，说明这个版本 QQ 没用我们认识的类，得换 hook 点 |
| `帧 ✗ / 消息 ✗ / 代理 ✗` | 收包方法没挂上（方法名不对或类还没加载）；诊断里会列出 SRWebSocket 里和收包相关的方法名，照着补 |
| `收包命中 0` 但创建 > 0 | 挂上了但没命中，通常是 QQ 走的是帧层而不是消息层，或回调在别的对象上 |
| `帧 > 0 · 登录 0` | 收到帧但没解析出登录身份，可能协议帧有外层包装/加密；看「样本」那行的 hex 头对不对 |
| `帧 > 0 · 好友 0` | 收包正常，只是还没触发好友列表 RPC，去农场里打开一次好友面板 |

### 账号列表拉不到怎么办

「获取账号」失败时不会再说「暂无账号」，而是直接把原因写在列表里：

| 提示 | 原因 | 处理 |
| --- | --- | --- |
| `还没填服务器地址或 Token` | 配置没保存 | 去「设置」标签填好并点保存 |
| `Token 无效（HTTP 401）` | `x-admin-token` 不对或已过期（服务器重启后旧会话令牌会失效） | 重新登录网页后台复制令牌 |
| `地址缺少 http:// 或 https://` | 少写协议头 | 补成 `http://IP:端口` |
| `连不上服务器（端口没开或 IP 不对）` | 端口没监听 / 手机不在同一网络 | 手机浏览器先打开后台地址试试 |
| `HTTP 被系统的 ATS 拦了` | iOS 不允许明文 HTTP | 换 https 域名（内网穿透） |
| `返回的不是 JSON` / `找不到账号列表` | 地址指向了别的服务 | 确认是 QQFarm 后端根地址 |

发送/接收的判断都在 `src/hooks/QQFarmNetworkTap.x`，方法名候选改这里是唯一入口。挂载失败会自动延时重试（0.3s 起递增到 150s），等 QQ 把动态库载进来。

> 1.3.1 修正：真机 `SRWebSocket` 的帧入口实际叫 `_handleFrameWithData:opCode:`（大写 C），1.3.0 挂的是全小写 `opcode:`，`class_getInstanceMethod` 直接返回 NULL，所以「SR 帧」一直是 ✗、一帧都收不到。这一版补齐全部四种拼写，并额外扫一遍所有类，挂 `webSocket:didReceiveMessage:` 这类业务侧代理方法兜底；收包时也会自动跳过最多 20 字节的帧头再解析。

## 目录结构

*   `src/hooks/`：Tweak 钩子代码 (WebSocket Hook, 双指双击唤出手势)。
*   `src/ui/`：界面相关代码 (悬浮窗, 列表, 设置页)。
*   `src/utils/`：工具类 (Code 管理)。
*   `Tweak.x`：入口文件。

## 免责声明

本项目仅供学习交流使用，请勿用于非法用途。
