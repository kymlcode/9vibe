# TAO 正式上线前域名迁移提醒清单

> **当前状态（2026-12-01）**：产品品牌、App 显示名称（iOS / macOS `CFBundleDisplayName = TAO`）、全平台 Logo 与中英双语界面文案已全部切换为 **TAO（掏）**，并融入「开掏！」品牌交互。
> 按计划，**域名暂保持 `9vibe.cc`**；正式上线前申请新域名后，按以下清单一次性切换即可。

## 1. 需要同步替换的域名位点
- **自动化脚本**：运行 `node shared/tools/apply-domain.mjs <new-domain>`（先核对脚本覆盖范围），再人工复核以下核心位置：
  - **iOS**：
    - `ios/App/Sources/AppModel.swift`（`defaultBackendURL = URL(string: "https://9vibe.cc")!`）
    - `ios/App/Sources/Views/AddHostView.swift`（`downloadURLString = "https://9vibe.cc/download"`）
    - `ios/App/project.yml`（如需启用新 URL Scheme `tao://`，可与 `ninevibe://` 双注册平滑过渡）
  - **macOS**：
    - `mac/App/Sources/Workbench/WorkbenchModel.swift` / `MacAuthPlatformBridge.swift`（默认后端 URL）
    - `mac/App/project.yml`（`CFBundleURLSchemes`）
  - **Backend**：
    - `backend/constants.js`（`AUTH_ISSUER_DEFAULT`）
    - `backend/deploy/Caddyfile`、`backend/deploy/backend.env.example`（`AUTH_ISSUER`、`AUTH_EMAIL_FROM=TAO <auth@<new-domain>>`）
  - **Web & Host**：
    - `web/app/layout.js`（`expoRedirectScript`）、`web/shared/utils/tunnelService.js`、`web/features/landing/components/Navbar.js` & `Footer.js`、`web/shared/i18n/locales/*.js`（`headerTitle`）
    - `host/` 中转 / 隧道默认域名配置

## 2. 第三方平台与线上配置（上线前必查）
1. **DNS & HTTPS**：将新域名解析到后端服务器并更新 Caddyfile 自动签发 TLS 证书；`9vibe.cc` 可先保留 301 重定向或双域名并行一段时间以兼容旧测试包。
2. **邮件发信（Resend / SMTP）**：验证新域名的 SPF / DKIM / DMARC，更新 `AUTH_EMAIL_FROM=TAO <auth@<new-domain>>`。
3. **OAuth 回调地址**：
   - Google Cloud Console：新增 `https://<new-domain>/api/auth/oauth/google/callback`
   - GitHub OAuth App：更新 Authorization callback URL 为 `https://<new-domain>/api/auth/oauth/github/callback`
   - Apple Developer（Sign in with Apple）：如使用 Web Services ID，添加新域名与 Return URL
4. **App Store Connect / TestFlight**：
   - 保持 `PRODUCT_BUNDLE_IDENTIFIER`（`cc.9vibe.ios` / `cc.9vibe.mac`）不变可平滑沿用现有 App 记录、签名证书与已授权用户的 Keychain/TCC 权限；商店展示名称直接设为 **TAO**。
   - 若决定启用全新 Bundle ID（如 `app.tao.ios`），需同步更新 `APPLE_AUTH_CLIENT_IDS` 并新建 App Store Connect 应用条目。

## 3. 刻意保留不变的底层兼容标识
为确保已配对主机、加密协议、本地 Keychain 与测试向量零中断，以下内部标识保持兼容未改：
- 加密协议与 HTTP 头：`9vibe-tail-seal-v1`、`9vibe-session-v1`、`9vibe-relay-v1`、`9vibe-vault-v1`、`9vibe-otp-hmac-v1`、`x-9vibe-*`、`9VSYNC`
- 环境变量与本地状态目录：`VIBE9_*`、`~/.9vibe/`、`Application Support/9Vibe/`、`Caches/9Vibe/`
- Bundle ID 与深度链接：`cc.9vibe.ios`、`cc.9vibe.mac`、`cc.9vibe.desktop`、`ninevibe://`
