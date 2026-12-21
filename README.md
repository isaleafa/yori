# Yori

**一个单二进制自托管的个人数字中枢** —— 把闲置安卓备用机、iPhone、Mac 和家庭服务器连在一起。

集成了**双卡短信/验证码/取件码转发**、**端到端加密 Bark 推送**、**结构化 AI 信息播报**、**跨设备「发给自己」剪贴板/文件箱**、**话费流量监控**以及**可自由 DIY 扩展的个人工具箱**。

- **后端极简**：纯 Go 单二进制 + SQLite（WAL）+ `//go:embed` 内嵌 WebUI，常驻内存不到 30MB。
- **双端统一**：桌面宽屏工作台 + 移动端自适应 PWA + 原生 SwiftUI iOS 客户端（支持 SideStore 私有源免年费自动更新）。
- **工具可插拔**：通过 `ToolModule` 接口与声明式前端注册表，10 分钟即可接入你自己的专属工具。

![Yori 系统架构](docs/images/architecture.svg)

---

## 界面预览（桌面工作台）

### 短信收件箱（双栏主从视图 + 待取快递 + 一键复制验证码）
![短信收件箱](docs/images/01-sms-desktop.png)

### 结构化信息播报（资讯早报 / arXiv 论文 / 邮件摘要 / 运维健康快照）
![信息播报](docs/images/02-feed-desktop.png)

### 话费与流量 + 备用机远程控制
![话费与流量](docs/images/03-usage-desktop.png)

### 发给自己（拖拽上传 + 粘贴截图 + AI 摘要）
![发给自己](docs/images/04-pbox-desktop.png)

### 工具工作台（主机/GPU/AdGuard 监控 + DIY 快捷动作插件）
![工具总览](docs/images/05-tools-overview.png)
![DIY 工具示例](docs/images/06-tools-diy.png)

## 界面预览（iPhone 原生 SwiftUI 客户端）

<table>
  <tr>
    <td><img src="docs/images/ios-01-sms.png" alt="iOS 短信收件箱" width="210" /></td>
    <td><img src="docs/images/ios-02-feed.png" alt="iOS 播报文件夹" width="210" /></td>
    <td><img src="docs/images/ios-03-pbox.png" alt="iOS 发给自己" width="210" /></td>
    <td><img src="docs/images/ios-04-tools.png" alt="iOS 工具与 DIY 扩展" width="210" /></td>
  </tr>
  <tr>
    <td align="center">短信与待取快递</td>
    <td align="center">结构化播报</td>
    <td align="center">发给自己 &amp; AI 总结</td>
    <td align="center">工具箱 &amp; DIY 插件</td>
  </tr>
</table>

> 在 Xcode 中打开 `ios/Yori.xcodeproj` 即可在模拟器或真机编译运行；配合 `DEMO_MODE=1` 后端和启动环境变量 `YORI_API_ROOT=http://127.0.0.1:8080/api/` 即可直接体验无配置本地演示。

---

## 30 秒本地体验（无需证书、无需配置）

内置完整的脱敏演示模式，一行命令就能在本地打开体验全部功能：

```bash
cd web && npm install && npm run build && cd ..
DEMO_MODE=1 PORT=8080 go run .
```

启动后在浏览器打开 `http://127.0.0.1:8080` 即可直接进入工作台（自动登录并加载脱敏演示数据）。

---

## 核心特性

- **双卡短信与来电中转**：对接闲置安卓手机上的 SmsForwarder，自动去重入库、识别验证码与各大快递取件码、区分双卡尾号与已读/取件状态，SSE 秒级推送到网页和手机端。
- **端到端加密 Bark 推送**：支持 AES-128-CBC 加密推送内容，让 APNs 与中转节点全程不可见验证码和取件码明文；未配密钥时自动降级为脱敏提醒。
- **结构化 AI 信息播报**：暴露标准 `POST /api/feed/push` 接口，把你的爬虫、定时脚本、邮件汇总、论文追踪、服务器告警统统收进一个支持富文本结构化卡片的阅读器。
- **跨设备「发给自己」**：支持桌面拖拽文件、`Ctrl/⌘+V` 直接粘贴截图、以及接入本地 AI 总结队列。
- **备用机远程控制**：通过复用同一条 HTTPS/WSS 端口的 Frp 隧道，实现查备用机电量、远程发短信、局域网 Wake-on-LAN 唤醒与每日定时查话费流量。
- **模块化 DIY 工具箱**：内置 AdGuard Home 防护开关、主机/GPU/容器监控、AI 额度重置监控、纯本地 Canvas 一键洗图（去 EXIF），以及标准示例插件「快捷动作（Webhook）」。

---

## 生产部署（Docker Compose）

1. 复制配置模板并按需修改：

```bash
cp .env.example .env
cp compose.example.yaml compose.yaml
cp config/lines.example.json config/lines.json
cp config/quick_actions.example.json config/quick_actions.json
```

2. 准备 `private/` 密钥文件（每个文件至少 16 字节高熵随机串，可使用 `openssl rand -base64 32` 生成）：

| 文件 | 用途 | 是否必填 |
|---|---|---|
| `private/admin` | 网页端与 iOS 管理员登录密码 | 必填 |
| `private/device` | SmsForwarder Webhook 鉴权 Bearer Token | 必填 |
| `private/bark` | Bark Device Key | 可选（启用推送） |
| `private/bark_key` | 16 字节 ASCII 密钥，用于 Bark AES-128-CBC 端到端加密 | 可选（强烈推荐） |
| `private/frp` | Frp WSS 穿透认证令牌 | 可选（启用备用机远控） |
| `private/k40_sign` | SmsForwarder HttpServer 签名校验密钥 | 可选（启用备用机远控） |
| `private/app_dist` | SideStore 私有更新源访问令牌 | 可选（启用 iOS 私有源） |
| `private/dns` | DoH 代理路径令牌 | 可选 |

3. 放入 HTTPS 证书到 `certs/fullchain.pem` 和 `certs/key.pem`（支持每 15 分钟自动热重载）。

4. 编译前端与 Linux 二进制并启动：

```bash
(cd web && npm ci && npm run build)
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -ldflags="-s -w" -o yori .
docker compose up -d
curl -fsS https://yori.example.com:19443/health
```

---

## 进阶文档

- **[如何 DIY 扩展自己的工具插件](docs/DIY_TOOLS.md)**：3 步接入任何个人工具（以及如何用 `//go:build private` 把你的私人模块和开源主干干净隔离）。
- **[Bark 加密推送 & SideStore 私有更新源保姆级教程](docs/BARK_SIDESTORE_GUIDE.md)**：从零配通闲置安卓机、加密推送、以及免 $99 苹果开发者账号的 iOS 私有应用商店。

## 快捷键（桌面端）

- `1`–`5`：切换主栏目（短信 / 播报 / 话费流量 / 发给自己 / 工具）
- `/`：聚焦当前页面搜索框
- `J` / `K`：在播报双栏阅读器中切换上/下一条
- `R`：刷新当前视图
- `⌘/Ctrl + Enter`：在「发给自己」发送内容

## License

[MIT](LICENSE)
