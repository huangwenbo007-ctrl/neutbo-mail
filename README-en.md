# Neutbo Mail

[简体中文](README.md)

Neutbo Mail is a self-hosted email project built for Cloudflare. Create mailboxes on your own domain and manage messages from the web, Windows, or Android.

**[Open Neutbo Mail](https://mail.neutbo.com/)** · **[Browse releases](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases)**

## Clients

| Platform | Get started | Features and versions |
| --- | --- | --- |
| Web | [Sign in](https://mail.neutbo.com/login) | Send, receive, and organize mail and attachments |
| Windows | [0.8.2 stable](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/v0.8.2) · [0.8.5 preview](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/v0.8.5-preview) | WPF desktop client with account switching and a unified inbox |
| Android | [0.2.0 stable](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/android-v0.2.0) | Android 7.0 or later on ARM64, with a unified inbox, bulk message actions, and attachments |

To add Gmail, Outlook.com, QQ Mail, or 163 Mail on Android, open **External mailboxes**. See the [Android release notes](https://github.com/huangwenbo007-ctrl/neutbo-mail/releases/tag/android-v0.2.0) for provider setup and verification status. Google sign-in opens your Neutbo Mail account. Configure Gmail separately through **External mailboxes** to send and receive Gmail messages.

## Source and deployment

| Directory | Purpose |
| --- | --- |
| [mail-vue](mail-vue) | Vue web client |
| [mail-worker](mail-worker) | Hono API and Cloudflare Worker |
| [mail-windows](mail-windows) | Windows WPF client |
| [mail-android](https://github.com/huangwenbo007-ctrl/neutbo-mail/tree/android-v0.2.0/mail-android) | Flutter source and build instructions for Android 0.2.0 |

For self-hosting, set up your domain, Cloudflare Email Routing, database, and attachment storage. Configure resource bindings and outbound email using the [Worker configuration](mail-worker/wrangler.toml). See the [registration email verification guide](docs/email-verification.md) for verification setup. Some Android features require newer Worker endpoints. Check the [Android build instructions](https://github.com/huangwenbo007-ctrl/neutbo-mail/tree/android-v0.2.0/mail-android) before deploying the companion backend.

## License and credits

Released under the [MIT License](LICENSE). Based on [Cloud Mail](https://github.com/maillab/cloud-mail).
