# Neutbo Mail

[English](README-en.md)

Neutbo Mail 是基于 Cloudflare 的自托管邮箱项目。你可以用自己的域名创建邮箱，通过网页、Windows 客户端或安卓客户端收发和整理邮件。

**[打开 Neutbo Mail](https://mail.neutbo.com/)** · **[查看全部发布版本](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases)**

## 选择客户端

| 平台 | 使用入口 | 功能与版本 |
| --- | --- | --- |
| 网页 | [登录邮箱](https://mail.neutbo.com/login) | 收发邮件、整理邮件和管理附件 |
| Windows | [0.8.2 正式版](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/v0.8.2) · [0.8.5 预览版](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/v0.8.5-preview) | 使用 WPF 构建的桌面客户端，支持账号切换和统一收件箱 |
| Android | [0.2.0 正式版](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/android-v0.2.0) | 适用于 Android 7.0 及以上的 ARM64 手机，支持统一收件箱、多选整理邮件和收发附件 |

安卓端可从右上角的「外部邮箱」添加 Gmail、Outlook.com、QQ 或 163 邮箱。各服务的授权方式及验证状态见 [安卓发布说明](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/android-v0.2.0)。Neutbo Mail 的 Google 登录用于登录 Neutbo Mail 账号，Gmail 收发通过「外部邮箱」单独配置。

## 源码与部署

| 目录 | 用途 |
| --- | --- |
| [mail-vue](mail-vue) | Vue 网页客户端 |
| [mail-worker](mail-worker) | Hono API 和 Cloudflare Worker |
| [mail-windows](mail-windows) | Windows WPF 客户端 |
| [mail-android](https://github.com/huangwenbo007-ctrl/neutbo-mail/tree/android-v0.2.0/mail-android) | 安卓 0.2.0 对应的 Flutter 源码和构建说明 |

自托管时，先配置域名、Cloudflare 的收信路由、数据库和附件存储，再按照 [Worker 配置](mail-worker/wrangler.toml) 配置资源绑定及发信服务。注册邮件验证码的配置见 [外部邮箱验证说明](docs/email-verification.md)。部分安卓功能依赖新版 Worker 接口，部署前请根据 [安卓构建说明](https://github.com/huangwenbo007-ctrl/neutbo-mail/tree/android-v0.2.0/mail-android) 检查配套服务。

## 许可证与致谢

本项目采用 [MIT 许可证](LICENSE)，基于 [Cloud Mail](https://github.com/maillab/cloud-mail) 开发。
