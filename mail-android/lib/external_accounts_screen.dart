// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';

import 'external_mail.dart';
import 'mail_api.dart';
import 'mail_store.dart';
import 'outlook_auth.dart';

class ExternalAccountsScreen extends StatefulWidget {
  const ExternalAccountsScreen({
    super.key,
    required this.api,
    required this.store,
  });
  final MailApi api;
  final MailStore store;

  @override
  State<ExternalAccountsScreen> createState() => _ExternalAccountsScreenState();
}

class _ExternalAccountsScreenState extends State<ExternalAccountsScreen> {
  List<(ExternalAccount, bool)> rows = [];
  bool busy = true;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final data = await widget.api.externalAccounts();
      final list = <(ExternalAccount, bool)>[];
      for (final row in data) {
        final mailbox = ExternalAccount.fromRow(row);
        if (mailbox == null) continue;
        list.add((
          mailbox,
          await ExternalCredential.read(widget.store, mailbox) != null,
        ));
      }
      if (mounted) setState(() => rows = list);
    } catch (failure) {
      if (mounted) {
        setState(
          () => error = failure is MailError ? failure.message : '无法读取外部邮箱列表。',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _edit(MailProvider provider, [ExternalAccount? account]) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _ExternalAccountEditor(
          api: widget.api,
          store: widget.store,
          provider: provider,
          account: account,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _remove(ExternalAccount account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除此邮箱？'),
        content: Text('${account.email} 将从 Neutbo Mail 的同步账号列表移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      await widget.api.removeExternalAccount(account.id);
      await widget.store.remove(account.credentialKey);
      if (mounted) await _load();
    } catch (failure) {
      if (mounted) {
        setState(() {
          busy = false;
          error = failure is MailError ? failure.message : '未能移除邮箱，请刷新后重试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('外部邮箱'),
      actions: [
        IconButton(
          tooltip: '刷新账号',
          icon: const Icon(Icons.refresh),
          onPressed: busy ? null : _load,
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 26),
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(error!),
            ),
          Text('添加邮箱', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final provider in MailProvider.values)
                OutlinedButton.icon(
                  onPressed: busy || error != null
                      ? null
                      : () => _edit(provider),
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(provider.title),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '账号资料会同步到 Neutbo Mail。授权保存在这台手机。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (rows.isNotEmpty) const Divider(height: 28),
          for (final (account, authorized) in rows)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                authorized ? Icons.mail_outline : Icons.lock_outline,
              ),
              title: Text(account.email),
              subtitle: Text(
                '${account.provider.title} · ${authorized ? '已授权' : '在此设备授权'}',
              ),
              onTap: busy ? null : () => _edit(account.provider, account),
              trailing: PopupMenuButton(
                tooltip: '邮箱选项',
                enabled: !busy,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'reconnect', child: Text('重新授权')),
                  PopupMenuItem(value: 'remove', child: Text('移除')),
                ],
                onSelected: (value) {
                  if (value == 'remove') {
                    unawaited(_remove(account));
                  } else {
                    unawaited(_edit(account.provider, account));
                  }
                },
              ),
            ),
        ],
      ),
    ),
  );
}

class _ExternalAccountEditor extends StatefulWidget {
  const _ExternalAccountEditor({
    required this.api,
    required this.store,
    required this.provider,
    this.account,
  });
  final MailApi api;
  final MailStore store;
  final MailProvider provider;
  final ExternalAccount? account;
  @override
  State<_ExternalAccountEditor> createState() => _ExternalAccountEditorState();
}

class _ExternalAccountEditorState extends State<_ExternalAccountEditor> {
  late final TextEditingController address, name;
  final credential = TextEditingController();
  final clientId = TextEditingController(text: outlookDefaultClientId);
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    address = TextEditingController(text: widget.account?.email ?? '');
    name = TextEditingController(text: widget.account?.name ?? '');
  }

  @override
  void dispose() {
    for (final input in [address, name, credential, clientId]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<OutlookToken?> _authorize(OutlookAuth auth) async {
    final code = await auth.begin();
    if (!mounted) return null;
    return showDialog<OutlookToken>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _OutlookAuthorization(
        auth: auth,
        code: code,
        device: widget.store.device,
      ),
    );
  }

  Future<void> _connect() async {
    if (busy) return;
    final provider = widget.provider;
    final email = address.text.trim().toLowerCase();
    final label = name.text.trim();
    if (!provider.accepts(email) ||
        label.length > 64 ||
        label.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      setState(() => error = '请填写${provider.title}的完整邮箱地址。显示名称最多 64 字。');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final ExternalCredential authorized;
      OutlookToken? token;
      if (provider.oauth) {
        final auth = OutlookAuth(clientId.text);
        token = await _authorize(auth);
        if (token == null || !mounted) return;
        authorized = ExternalCredential(token.refresh, clientId: auth.clientId);
      } else {
        authorized = ExternalCredential(provider.appPassword(credential.text));
      }
      final target = ExternalAccount('', provider, email, label);
      await ExternalMailbox.verify(target, authorized, token: token);
      if (!mounted || !widget.api.signedIn) return;
      final row = await widget.api.saveExternalAccount(
        provider.name,
        email,
        label,
      );
      final mailbox = ExternalAccount.fromRow(row);
      if (mailbox == null) throw const MailError('邮箱账号保存结果无效。');
      if (mounted && widget.api.signedIn) {
        await authorized.write(widget.store, mailbox);
      }
      credential.clear();
      if (mounted) Navigator.of(context).pop(true);
    } catch (failure) {
      if (mounted) {
        setState(
          () => error = failure is MailError ? failure.message : '无法连接或保存邮箱。',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider;
    final helper = switch (provider) {
      MailProvider.gmail => '请在 Google 帐号开启两步验证后生成应用专用密码。',
      MailProvider.outlook => '请在 Outlook.com 设置中启用 IMAP，再用 Microsoft 帐号授权。',
      _ => '请在邮箱设置中启用 IMAP/SMTP 并生成授权码。',
    };
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: Text(provider.title)),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(helper),
              const SizedBox(height: 14),
              TextField(
                controller: address,
                enabled: !busy && widget.account == null,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                decoration: const InputDecoration(labelText: '邮箱地址'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: name,
                enabled: !busy,
                maxLength: 64,
                decoration: const InputDecoration(labelText: '显示名称（可选）'),
              ),
              if (provider.oauth && outlookDefaultClientId.isEmpty)
                TextField(
                  controller: clientId,
                  enabled: !busy,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Microsoft 客户端 ID',
                  ),
                ),
              if (!provider.oauth)
                TextField(
                  controller: credential,
                  enabled: !busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: provider == MailProvider.gmail
                        ? '应用专用密码'
                        : '邮箱授权码',
                  ),
                ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: busy ? null : _connect,
                child: Text(provider.oauth ? '通过 Microsoft 授权' : '连接邮箱'),
              ),
              if (busy) const LinearProgressIndicator(),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Semantics(liveRegion: true, child: Text(error!)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OutlookAuthorization extends StatefulWidget {
  const _OutlookAuthorization({
    required this.auth,
    required this.code,
    required this.device,
  });
  final OutlookAuth auth;
  final OutlookDeviceCode code;
  final MailDevice device;
  @override
  State<_OutlookAuthorization> createState() => _OutlookAuthorizationState();
}

class _OutlookAuthorizationState extends State<_OutlookAuthorization> {
  final cancelled = Completer<void>();
  bool polling = false;
  String? error;

  @override
  void dispose() {
    if (!cancelled.isCompleted) cancelled.complete();
    super.dispose();
  }

  Future<void> _open() async {
    if (polling) return;
    setState(() {
      polling = true;
      error = null;
    });
    try {
      await widget.device.openBrowser(OutlookDeviceCode.page);
      final token = await widget.auth.wait(widget.code, cancelled.future);
      if (mounted) Navigator.of(context).pop(token);
    } catch (failure) {
      if (mounted) {
        setState(() {
          polling = false;
          error = failure is MailError ? failure.message : '无法打开 Microsoft 授权。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('在 Microsoft 完成授权'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('打开 Microsoft 授权网页后，输入本次设备代码。'),
        const SizedBox(height: 12),
        SelectableText(
          widget.code.code,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        if (polling) const LinearProgressIndicator(),
        if (error != null) Text(error!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: polling ? null : _open,
        child: const Text('打开 Microsoft'),
      ),
    ],
  );
}
