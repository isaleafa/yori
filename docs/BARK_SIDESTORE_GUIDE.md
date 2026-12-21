# Bark 端到端加密推送 & SideStore 私有更新源保姆级教程

这套方案解决两个自建个人工具最常见的痛点：
1. **安全收短信**：短信验证码、快递取件码、银行流水不想明文经过第三方推送服务器。
2. **免费装自己的 iOS App**：不想为了给自己一个人用的 App 每年花 99 美元买 Apple Developer 账号，又希望能像 App Store 一样在手机上一键检测并更新自己写的 SwiftUI App。

![Bark 加密推送与 SideStore 私有源链路](images/bark-sidestore-flow.svg)

---

## 第一部分：闲置安卓备用机 + SmsForwarder + Frp 穿透

### 1. 为什么用 WSS 复用同一端口？

多数家庭/公司网络只开放极少数公网端口，Yori 直接把 Frp 的 WebSocket 隧道挂载在主 HTTPS 服务的 `/~!frp` 路径上：
- 公网只需要暴露 **1 个端口**（默认 `19443`）；
- 网页端、iOS 客户端、Webhook 和 Frp 隧道全部共享同一张 TLS 证书。

### 2. 安卓备用机一键配置

登录 Yori 网页端后，进入 **「短信」或「话费流量」→ 点击备用机终端卡片 →「发短信 / 配置」→「一键复制 SmsForwarder 配置」**，服务端已经帮你生成好了全部参数：

1. **发送通道 → Webhook**（收短信和来电入库）：
   - Webhook Server (POST)：`https://yori.example.com:19443/api/k40/webhook`
   - Header：`Authorization: Bearer <private/device>`
   - 自定义模板 (`webParams`)：直接粘贴页面生成的 JSON 模板。
2. **主动控制 → 服务端 (HttpServer)**（远程发短信、查电量、WOL）：
   - 监听端口填 `5000`
   - 安全措施选「签名校验」，粘贴 `private/k40_sign`
   - 勾选开启「发送短信 / 查询电量 / 查询通话 / WOL」。
3. **内网穿透 → Frpc 客户端**：
   - 直接复制页面生成的 `frpc.toml`，把备用机本地 `5000` 端口安全映射回服务端 `frps:15000`。

> **避坑提示**：安卓备用机建议开启「充电保护（上限 80%）」、在系统电池优化里把 SmsForwarder 和 Frpc 设为「无限制」、并锁后台，实测可连续稳定运行数月不掉线。

---

## 第二部分：Bark 端到端加密推送（AES-128-CBC）

默认 Bark 推送会把通知正文发给 `api.day.app` 再转交 Apple APNs。开启端到端加密后，Yori 会在发出前把真实标题、正文、自动复制的验证码全部加密成密文，只有你手机上的 Bark App 用同一把本地密钥才能解开。

### 1. 生成 16 位加密密钥

在服务端生成一个恰好 **16 字节**的 ASCII 随机密钥写入 `private/bark_key`：

```bash
openssl rand -hex 8 > private/bark_key
chmod 600 private/bark_key
```

> 注意：`openssl rand -hex 8` 输出正好是 16 个十六进制字符（16 字节），符合 AES-128-CBC 要求。如果长度不对，Yori 启动时会打印警告并自动降级为不带正文的脱敏通知，绝不裸奔发明文。

### 2. 在 iPhone Bark App 中配对同一把密钥

1. 打开 Bark App → 点击底部 **「设置」→「推送加密」**；
2. 算法选择 **`AES128`**，模式选择 **`CBC`**，填充选择 **`PKCS7Padding`**；
3. 将刚才 `private/bark_key` 的 16 位字符串填入 **Key**（IV 留空即可，Yori 每次推送都会自动生成随机 16 字节 IV 并随请求附带）；
4. 把 Bark App 首页的 **Device Key** 写入服务端 `private/bark`。

### 3. 验证加密生效

向备用机发一条测试验证码短信，观察效果：
- iPhone 锁屏正常弹出带验证码的通知，并支持点击通知栏通过 `url` 深链直接打开 Yori App；
- 打开服务端 `/api/health`，确认返回 `"bark": {"configured": true, "encrypted": true}`。

---

## 第三部分：SideStore 私有应用商店（免 $99 账号自动更新）

如果你用 Xcode 给自己写了原生 iOS App，用普通免费 Apple ID 签名有两大痛点：每 7 天要插电脑重签、每次改完代码都要重新连数据线编译安装。

**SideStore + Yori 私有更新源**彻底解决这两个问题：
- **SideStore** 允许在 iPhone 上仅靠本地 VPN 回路（无线、不插电脑）完成 7 天自动续签；
- **私有更新源（`source.json`）** 让你在 Mac 上敲一行命令，iPhone 上就能直接像 App Store 一样收到新版提示并一键覆盖安装，**本地 Keychain 和配置全保留**。

### 1. 服务端开启私有分发源

生成一个高熵随机令牌写入 `private/app_dist`（至少 16 字节，建议 32 字节）：

```bash
openssl rand -hex 24 > private/app_dist
chmod 600 private/app_dist
```

重启 Yori 后，以下两个端点即自动生效（令牌错误一律返回 `404` 防枚举）：
- SideStore 订阅源：`https://yori.example.com:19443/app/<app_dist_token>/source.json`
- IPA 下载地址：`https://yori.example.com:19443/app/<app_dist_token>/Yori-vX.Y.Z-bN.ipa`

### 2. Mac 一键打包并原子发布

每次改完 iOS 代码，只需提升 Xcode 里的 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`，然后执行：

```bash
YORI_REMOTE_HOST=your-server \
YORI_PUBLIC_ORIGIN=https://yori.example.com:19443 \
./scripts/release-ios.sh "优化桌面端同步，修复已知问题"
```

脚本会自动完成 4 件事：
1. 调用 `xcodebuild` 编译无签名 Release `.app` 并打包成 `.ipa`；
2. 校验 `.ipa` 内的 `Info.plist` 版本号与 Bundle ID，防打错包；
3. 计算文件大小与 `SHA256`，安全上传至服务器 `data/releases/`；
4. 在文件锁下原子更新 `manifest.json`（保留最近 5 个历史版本，且严禁静默覆盖同版本不同哈希的包）。

### 3. 在 iPhone SideStore 添加你的私有源

1. 确保 iPhone 已安装并初始化好 SideStore（首次安装按 SideStore 官方文档配置配对文件即可）；
2. 打开 **SideStore → Sources（源）→ 右上角 `+`**；
3. 粘贴你的私有源地址：
   ```text
   https://yori.example.com:19443/app/<你的 app_dist 令牌>/source.json
   ```
4. 添加成功后即可看到 **Yori** 卡片、版本号与更新日志，点击 **FREE / UPDATE** 即可直接无线重签并安装！

### 4. 自动续签小技巧（iOS 快捷指令）

SideStore 免费账号证书每 7 天过期一次，可以在 iPhone「快捷指令」→「自动化」里建一条定时任务：
- 触发条件：每天凌晨（如 03:30）且已充电时；
- 执行动作：连接 SideStore 配对 VPN → 调用 SideStore 的 **Refresh All Apps** 动作 → 断开 VPN。

配好之后，你基本再也不用手动管证书过期问题，体验几乎等同于拥有自己的私人 App Store。
