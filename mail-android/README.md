# Neutbo Mail 安卓 0.2.0

安卓端可以登录 Neutbo Mail，按账号切换或在统一收件箱阅读邮件。底部可切换收件箱、未读、已发送、星标和草稿。支持搜索、多选标记已读或未读、回复、回复全部、转发，以及添加和保存附件。

## 添加外部邮箱

点击右上角的「外部邮箱」，选择服务并填写完整地址。每台设备首次连接时单独授权。邮箱地址和显示名称通过 Neutbo Mail 服务同步，授权码和授权令牌由手机加密保存。

- Gmail 使用 Google 账号生成的应用专用密码。
- QQ 和 163 邮箱先开启 IMAP 和 SMTP，再使用邮箱生成的授权码。
- Outlook.com 先开启 IMAP，再通过 Microsoft 授权。发布者可用 `NEUTBO_OUTLOOK_CLIENT_ID` 提供支持个人 Microsoft 账号的公开客户端 ID，并在应用注册中启用公开客户端流。也可以在界面填写客户端 ID。

「使用 Google 登录」用于登录已有的 Neutbo Mail 账号。首次绑定可在 Neutbo Mail 网页完成。本分支的 Worker 复用了 Windows 版的 Google 登录接口。

## 构建正式版

1. 配置 Flutter 3.47 或更新版本和 Android SDK。本项目最低使用 Dart 3.13.5。
2. 在 `mail-android` 目录执行 `flutter pub get`。
3. 执行 `flutter analyze` 和 `flutter test`，再使用测试设备执行 `flutter run`。
4. 使用 `flutter build apk --release --target-platform android-arm64` 生成待签名的 ARM64 APK，再用 Neutbo Mail 的正式密钥签名，并执行 `apksigner verify`。

正式应用 ID 为 `com.neutbo.mail`，首次安装可以和试用版并存。后续发布需要沿用正式签名，并递增版本号中的构建编号。

构建默认连接 `https://mail.neutbo.com`。测试可以通过 `--dart-define=NEUTBO_MAIL_ORIGIN=https://你的独立测试域名` 指向配套服务。附件安全下载和设置未读使用本分支新增的 Worker 接口。启用 Google 登录时，现有数据库需要应用 [客户端登录凭证表结构](../mail-worker/src/init/login-schema.js)，并配置与测试域名对应的 Google Web 客户端。新建测试库初始化时会建立这张表。上线前请在测试环境验证 Google 登录、四家外部邮箱的收发、附件下载、进程重启后的草稿和退出登录。

本地数据和权限设计见 [安全说明](SECURITY_NOTES.md)。
