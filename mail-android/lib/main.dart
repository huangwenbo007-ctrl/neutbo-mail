// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'mail_api.dart';
import 'mail_store.dart';
import 'mailbox_screen.dart';

const _configuredOrigin = String.fromEnvironment(
  'NEUTBO_MAIL_ORIGIN',
  defaultValue: origin,
);
const _accent = Color(0xff086b60);

void main() => runApp(
  NeutboMailApp(
    api: MailApi(server: _configuredOrigin),
    device: Platform.isAndroid ? const AndroidMailDevice() : MemoryMailDevice(),
  ),
);

class NeutboMailApp extends StatefulWidget {
  const NeutboMailApp({super.key, required this.api, this.device});
  final MailApi api;
  final MailDevice? device;

  @override
  State<NeutboMailApp> createState() => _NeutboMailAppState();
}

class _NeutboMailAppState extends State<NeutboMailApp> {
  late final MailDevice device = widget.device ?? MemoryMailDevice();

  ThemeData _theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _accent,
      brightness: brightness,
    );
    final shape = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: scheme.outlineVariant),
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scheme.surface,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        border: shape,
        enabledBorder: shape,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 13,
          horizontal: 14,
        ),
      ),
      navigationBarTheme: const NavigationBarThemeData(height: 69),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Neutbo Mail',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: _SessionScreen(api: widget.api, device: device),
  );
}

class _SessionScreen extends StatefulWidget {
  const _SessionScreen({required this.api, required this.device});
  final MailApi api;
  final MailDevice device;

  @override
  State<_SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<_SessionScreen> {
  late final MailStore sessionStore = MailStore(
    widget.device,
    '${widget.api.server}:session',
  );
  final email = TextEditingController();
  final password = TextEditingController();
  final form = GlobalKey<FormState>();
  MailAccount? account;
  MailStore? accountStore;
  Completer<void>? googleCancel;
  bool busy = false,
      restoring = true,
      hidden = true,
      keep = true,
      webLogin = false;
  String? status;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  @override
  void dispose() {
    _stopGoogle();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  void _stopGoogle() {
    final operation = googleCancel;
    if (operation != null && !operation.isCompleted) {
      widget.api.clear();
      operation.complete();
    }
  }

  void _loadMailbox(MailAccount signedIn) {
    accountStore = MailStore(
      widget.device,
      '${widget.api.server}:${widget.api.storageOwner}',
    );
    setState(() {
      account = signedIn;
      status = null;
      webLogin = false;
    });
  }

  Future<void> _restore() async {
    try {
      final value = await sessionStore.json('active');
      if (value is String && value.isNotEmpty) {
        final restored = await widget.api.restore(value);
        if (mounted) _loadMailbox(restored);
      }
    } on MailError catch (error) {
      if (error.code == 401) {
        try {
          await sessionStore.remove('active');
        } catch (_) {
          // Login with fresh credentials can replace the saved entry.
        }
      }
      if (mounted) setState(() => status = error.message);
    } catch (_) {
      if (mounted) setState(() => status = '无法读取上次登录，请重新登录。');
    } finally {
      if (mounted) setState(() => restoring = false);
    }
  }

  Future<void> _login({bool google = false}) async {
    if (busy || !google && !(form.currentState?.validate() ?? false)) return;
    setState(() {
      busy = true;
      status = null;
      webLogin = false;
    });
    final cancel = google ? Completer<void>() : null;
    googleCancel = cancel;
    try {
      final authenticated = google
          ? await widget.api.signInWithGoogle(
              widget.device.openBrowser,
              cancel!.future,
            )
          : await widget.api.signIn(email.text.trim(), password.text);
      if (!mounted || cancel?.isCompleted == true) return;
      final token = widget.api.session;
      var storageFailed = false;
      try {
        if (keep && token != null) {
          await sessionStore.put('active', token);
        } else {
          await sessionStore.remove('active');
        }
      } catch (_) {
        storageFailed = true;
      }
      if (!mounted) return;
      _loadMailbox(authenticated);
      if (storageFailed) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('本次已登录，手机暂时无法保存登录状态。')));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          webLogin = error is MailError && (error.code == 428 || google);
          status = cancel?.isCompleted == true
              ? '已取消 Google 登录。'
              : error is MailError && error.code == 428
              ? '请先在网页版完成安全验证，或使用 Google 登录。'
              : error is MailError
              ? error.message
              : '无法登录，请检查网络后重试。';
        });
      }
    } finally {
      if (mounted) {
        password.clear();
        setState(() {
          busy = false;
          googleCancel = null;
        });
      }
    }
  }

  Future<void> _logout({required bool expired}) async {
    var savedFailure = false;
    try {
      await sessionStore.remove('active');
    } catch (_) {
      savedFailure = true;
    }
    var revokeFailed = false;
    try {
      if (expired) {
        widget.api.clear();
      } else {
        await widget.api.logout();
      }
    } catch (_) {
      revokeFailed = true;
    } finally {
      widget.api.clear();
    }
    if (mounted) {
      setState(() {
        account = null;
        accountStore = null;
        status = savedFailure
            ? '手机没有确认清除保存的登录状态。'
            : expired
            ? '登录已失效，重新登录后可以继续编辑草稿。'
            : revokeFailed
            ? '已退出此设备，未收到服务器的退出确认。'
            : null;
      });
    }
  }

  Future<void> _openWebLogin() async {
    try {
      await widget.device.openBrowser(
        widget.api.server.replace(path: '/login'),
      );
    } on PlatformException {
      if (mounted) setState(() => status = '无法打开系统浏览器。');
    } on MailError catch (error) {
      if (mounted) setState(() => status = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = account;
    if (signedIn != null) {
      return MailboxScreen(
        api: widget.api,
        primary: signedIn,
        store: accountStore!,
        onLogout: _logout,
      );
    }
    if (restoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 26),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Form(
                key: form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Image.asset(
                          'assets/neutbo-brand.png',
                          width: 56,
                          height: 56,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Neutbo Mail',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text('登录你的邮箱', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 18),
                    TextFormField(
                      controller: email,
                      enabled: !busy,
                      validator: (value) =>
                          validMailAddress((value ?? '').trim())
                          ? null
                          : '请输入完整邮箱地址。',
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.username],
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: '邮箱地址'),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: password,
                      enabled: !busy,
                      obscureText: hidden,
                      autocorrect: false,
                      enableSuggestions: false,
                      autofillHints: const [AutofillHints.password],
                      validator: (value) =>
                          (value ?? '').isEmpty ? '请输入密码。' : null,
                      onFieldSubmitted: (_) => _login(),
                      decoration: InputDecoration(
                        labelText: '密码',
                        suffixIcon: IconButton(
                          tooltip: hidden ? '显示密码' : '隐藏密码',
                          onPressed: () => setState(() => hidden = !hidden),
                          icon: Icon(
                            hidden
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('在这台设备保持登录'),
                      value: keep,
                      onChanged: busy
                          ? null
                          : (value) => setState(() => keep = value ?? false),
                    ),
                    FilledButton(
                      onPressed: busy ? null : _login,
                      child: const Text('登录'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: busy ? null : () => _login(google: true),
                      icon: const Icon(Icons.login, size: 18),
                      label: const Text('使用 Google 登录'),
                    ),
                    if (busy) ...[
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: LinearProgressIndicator(),
                      ),
                      if (googleCancel != null)
                        TextButton(
                          onPressed: _stopGoogle,
                          child: const Text('取消 Google 登录'),
                        ),
                    ],
                    if (status != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(status!),
                        ),
                      ),
                    if (webLogin)
                      TextButton(
                        onPressed: _openWebLogin,
                        child: const Text('打开 Neutbo Mail 网页'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
