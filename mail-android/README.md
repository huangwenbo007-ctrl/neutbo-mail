# Neutbo Mail Android 0.1.1

Flutter 安卓试用版，使用现有的 `https://mail.neutbo.com/api/`。
包含 Neutbo 邮箱密码登录、收件箱和翻页、纯文本读信、单收件人发信。
不包含 Google 登录、Turnstile 验证流程、外部邮箱、附件、推送和离线缓存。
会话只留在进程内，不保存密码；退出 App 后可能需要重新登录。
阅读邮件时不运行 HTML 或加载远程图片。

## 在 Windows 上运行
1. 解压，在 Android Studio 配好 Android SDK，安装 Flutter。
2. 终端进入本项目根目录，先执行 `flutter doctor`。
3. Android 模拟器开机后执行 `flutter pub get`，再执行 `flutter run`。
4. 生成 ARM64 内测 APK：`flutter build apk --release --target-platform android-arm64`。
   项目默认使用调试签名，只用于内测，不是 Google Play 的发布包。

## 验证
`flutter analyze`、`flutter test`。自动测试使用模拟接口，不访问邮箱、不发送真实邮件。
实机先用测试账号验收：登录 → 看收件箱 → 读信 → 给自己的测试邮箱发信 → 回信并下拉刷新。
如果网站要求额外验证，用网页版完成相应操作；不要把邮箱密码发到聊天里。

安全行为及范围见 [SECURITY_NOTES.md](SECURITY_NOTES.md)。内测版使用独立应用 ID，可与 0.1.0 并存。
