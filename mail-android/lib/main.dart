// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'mail_api.dart';

const ink = Color(0xff142733);
const sea = Color(0xff076d65);
const pale = Color(0xfff6f8f5);
const line = Color(0xffdce7e1);

void main() => runApp(NeutboMailApp(api: MailApi()));

class NeutboMailApp extends StatelessWidget {
  const NeutboMailApp({super.key, required this.api});
  final MailApi api;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Neutbo Mail',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: sea),
      scaffoldBackgroundColor: pale,
      useMaterial3: true,
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: pale,
        foregroundColor: ink,
      ),
    ),
    home: MailHome(api: api),
  );
}

class MailHome extends StatefulWidget {
  const MailHome({super.key, required this.api});
  final MailApi api;
  @override
  State<MailHome> createState() => _MailHomeState();
}

class _MailHomeState extends State<MailHome> {
  MailAccount? account;
  final email = TextEditingController();
  final password = TextEditingController();
  final loginForm = GlobalKey<FormState>();
  List<MailMessage> rows = [];
  bool busy = false, more = false, hidden = true;
  String? error;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> signIn() async {
    if (busy || !loginForm.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final signedIn = await widget.api.signIn(
        email.text.trim(),
        password.text,
      );
      if (!mounted) return;
      password.clear();
      setState(() {
        account = signedIn;
        busy = false;
      });
      await load();
    } catch (e) {
      if (!mounted) return;
      password.clear();
      setState(() {
        busy = false;
        error = readable(e);
      });
    }
  }

  void logout([String? message]) {
    widget.api.clear();
    password.clear();
    setState(() {
      account = null;
      rows = [];
      more = false;
      busy = false;
      error = message;
    });
  }

  Future<void> load({bool next = false}) async {
    final a = account;
    if (a == null || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final page = await widget.api.inbox(
        a,
        before: next && rows.isNotEmpty ? rows.last.id : 0,
      );
      if (!mounted || a != account) return;
      final seen = next ? rows.map((r) => r.id).toSet() : <int>{};
      final fresh = page.where((r) => seen.add(r.id)).toList();
      setState(() {
        rows = [if (next) ...rows, ...fresh];
        more = page.length == MailApi.pageSize && fresh.isNotEmpty;
        busy = false;
      });
    } catch (e) {
      if (!mounted || a != account) return;
      if (e is MailError && e.code == 401) {
        logout('登录已过期，请重新登录。');
      } else {
        setState(() {
          busy = false;
          error = readable(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => account == null ? login() : inbox();

  Widget login() => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: loginForm,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: BrandMark(),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    'Neutbo Mail',
                    style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -1,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '打开你的 Neutbo 邮箱',
                    style: TextStyle(color: sea, fontSize: 16),
                  ),
                  const SizedBox(height: 30),
                  TextFormField(
                    controller: email,
                    enabled: !busy,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: '邮箱',
                      prefixIcon: Icon(Icons.alternate_email),
                    ),
                    validator: (v) =>
                        v == null || !v.contains('@') ? '请输入邮箱地址' : null,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: password,
                    enabled: !busy,
                    obscureText: hidden,
                    autocorrect: false,
                    enableSuggestions: false,
                    onFieldSubmitted: (_) => signIn(),
                    validator: (v) => v == null || v.isEmpty ? '请输入密码' : null,
                    decoration: InputDecoration(
                      labelText: '密码',
                      prefixIcon: const Icon(Icons.lock_outline),
                      suffixIcon: IconButton(
                        onPressed: busy
                            ? null
                            : () => setState(() => hidden = !hidden),
                        tooltip: hidden ? '显示密码' : '隐藏密码',
                        icon: Icon(
                          hidden
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Notice(error!),
                  ],
                  const SizedBox(height: 22),
                  FilledButton.icon(
                    onPressed: busy ? null : signIn,
                    icon: const Icon(Icons.arrow_forward),
                    label: Text(busy ? '登录中…' : '登录'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                  ),
                  const SizedBox(height: 17),
                  const Text(
                    '测试版 · 仅支持 Neutbo 邮箱密码登录',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xff48605a)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget inbox() => Scaffold(
    appBar: AppBar(
      title: const Text(
        'Neutbo Mail',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      actions: [
        IconButton(
          tooltip: '刷新',
          onPressed: busy ? null : () => load(),
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: '退出登录',
          onPressed: busy ? null : () => logout(),
          icon: const Icon(Icons.logout),
        ),
      ],
    ),
    body: RefreshIndicator(
      onRefresh: load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 104),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xffdceee7),
              borderRadius: BorderRadius.circular(22),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.inbox_outlined, color: sea),
                const SizedBox(height: 10),
                const Text(
                  '收件箱',
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: ink,
                  ),
                ),
                Text(
                  account!.email,
                  style: const TextStyle(color: sea),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: LinearProgressIndicator(),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Notice(error!),
            ),
          if (!busy && rows.isEmpty && error == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: Text('还没有邮件，下拉可刷新。')),
            ),
          const SizedBox(height: 10),
          ...rows.map(
            (m) => Card(
              color: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: line),
              ),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: m.unread ? const Color(0xffdceee7) : pale,
                  child: Icon(
                    m.unread
                        ? Icons.mark_email_unread_outlined
                        : Icons.mail_outline,
                    color: sea,
                    size: 20,
                  ),
                ),
                title: Text(
                  m.subject,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: m.unread ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  [m.sender, if (m.preview.isNotEmpty) m.preview].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => ReadMail(message: m)),
                ),
              ),
            ),
          ),
          if (more)
            TextButton(
              onPressed: busy ? null : () => load(next: true),
              child: const Text('加载更多'),
            ),
        ],
      ),
    ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () async {
        final a = account;
        if (a == null) return;
        final result = await Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (_) => ComposeMail(api: widget.api, account: a),
          ),
        );
        if (!mounted) return;
        if (result == 'expired') {
          logout('登录已过期，请重新登录。');
        } else if (result == 'sent') {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('邮件已提交发送')));
        }
      },
      icon: const Icon(Icons.edit_outlined),
      label: const Text('写邮件'),
    ),
  );
}

String readable(Object e) => e is MailError ? e.message : '没能完成操作，请稍后再试。';

class BrandMark extends StatelessWidget {
  const BrandMark({super.key});
  @override
  Widget build(BuildContext context) => Container(
    width: 58,
    height: 58,
    decoration: BoxDecoration(
      color: sea,
      borderRadius: BorderRadius.circular(18),
    ),
    child: const Icon(
      Icons.mail_outline_rounded,
      color: Colors.white,
      size: 31,
    ),
  );
}

class Notice extends StatelessWidget {
  const Notice(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
    ),
  );
}

class ReadMail extends StatelessWidget {
  const ReadMail({super.key, required this.message});
  final MailMessage message;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('阅读邮件')),
    body: ListView(
      padding: const EdgeInsets.all(22),
      children: [
        Text(
          message.subject,
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        Text(
          message.sender,
          style: const TextStyle(color: sea, fontWeight: FontWeight.w700),
        ),
        if (message.address.isNotEmpty && message.address != message.sender)
          Text(message.address),
        if (message.time.isNotEmpty) Text(message.time),
        const SizedBox(height: 14),
        const Divider(),
        const SizedBox(height: 14),
        SelectableText(
          message.body.isNotEmpty ? message.body : '此邮件没有纯文本正文，可在网页版查看完整内容。',
        ),
      ],
    ),
  );
}

class ComposeMail extends StatefulWidget {
  const ComposeMail({super.key, required this.api, required this.account});
  final MailApi api;
  final MailAccount account;
  @override
  State<ComposeMail> createState() => _ComposeMailState();
}

class _ComposeMailState extends State<ComposeMail> {
  final to = TextEditingController(),
      subject = TextEditingController(),
      body = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    to.dispose();
    subject.dispose();
    body.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (busy) return;
    if (body.text.trim().isEmpty) {
      setState(() => error = '请填写邮件正文。');
      return;
    }
    final recipient = to.text.trim();
    final messageSubject = subject.text;
    final messageBody = body.text;
    final approved = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('发送这封邮件？'),
        content: Text('收件人：$recipient'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认发送'),
          ),
        ],
      ),
    );
    if (!mounted || approved != true || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.api.send(
        widget.account,
        recipient,
        messageSubject,
        messageBody,
      );
      if (!mounted) return;
      setState(() => busy = false);
      Navigator.of(context).pop('sent');
    } catch (e) {
      if (!mounted) return;
      if (e is MailError && e.code == 401) {
        setState(() => busy = false);
        Navigator.of(context).pop('expired');
      } else {
        setState(() {
          busy = false;
          error = readable(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('写邮件')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              '发件人：${widget.account.email}',
              style: const TextStyle(color: sea),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: to,
              enabled: !busy,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: '收件人'),
            ),
            const SizedBox(height: 13),
            TextField(
              controller: subject,
              enabled: !busy,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: '主题'),
            ),
            const SizedBox(height: 13),
            TextField(
              controller: body,
              enabled: !busy,
              minLines: 7,
              maxLines: 14,
              maxLength: 10000,
              decoration: const InputDecoration(
                labelText: '正文',
                alignLabelWithHint: true,
              ),
            ),
            if (error != null) ...[Notice(error!), const SizedBox(height: 12)],
            FilledButton.icon(
              onPressed: busy ? null : send,
              icon: const Icon(Icons.send_outlined),
              label: Text(busy ? '发送中…' : '发送'),
            ),
          ],
        ),
      ),
    ),
  );
}
