// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'mail_models.dart';
import 'mail_store.dart';

enum ComposeResult { sent, saved, expired }

class ComposeScreen extends StatefulWidget {
  const ComposeScreen({
    super.key,
    required this.store,
    required this.mailboxes,
    required this.draft,
  });

  final MailStore store;
  final List<MailboxClient> mailboxes;
  final MailDraft draft;

  @override
  State<ComposeScreen> createState() => _ComposeScreenState();
}

class _ComposeScreenState extends State<ComposeScreen>
    with WidgetsBindingObserver {
  late final TextEditingController to, cc, bcc, subject, body;
  late List<MailAttachment> files;
  late String mailboxKey;
  late bool deliveryPending, showCopies;
  bool busy = false,
      confirming = false,
      expired = false,
      allowPop = false,
      touched = false;
  String? status;
  Timer? autosave;

  bool get isReply => widget.draft.sendType == 'reply';

  @override
  void initState() {
    super.initState();
    final draft = widget.draft;
    to = TextEditingController(text: draft.to);
    cc = TextEditingController(text: draft.cc);
    bcc = TextEditingController(text: draft.bcc);
    subject = TextEditingController(text: draft.subject);
    body = TextEditingController(text: draft.body);
    files = draft.attachments.toList();
    mailboxKey = draft.mailbox;
    deliveryPending = draft.pendingSend;
    showCopies = cc.text.isNotEmpty || bcc.text.isNotEmpty;
    for (final field in [to, cc, bcc, subject, body]) {
      field.addListener(_changed);
    }
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    autosave?.cancel();
    for (final field in [to, cc, bcc, subject, body]) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive && touched && !busy) {
      unawaited(_save(showStatus: false));
    }
  }

  MailboxClient? get mailbox =>
      widget.mailboxes.where((item) => item.key == mailboxKey).firstOrNull;

  MailDraft _snapshot() => MailDraft(
    id: widget.draft.id,
    mailbox: mailboxKey,
    to: to.text,
    cc: cc.text,
    bcc: bcc.text,
    subject: subject.text,
    body: body.text,
    replyId: widget.draft.replyId,
    sendType: widget.draft.sendType,
    inReplyTo: widget.draft.inReplyTo,
    attachments: files.toList(),
    pendingSend: deliveryPending,
  );

  void _changed() {
    touched = true;
    autosave?.cancel();
    autosave = Timer(const Duration(milliseconds: 450), () {
      if (!busy && mounted) unawaited(_save(showStatus: false));
    });
  }

  Future<bool> _save({required bool showStatus}) async {
    autosave?.cancel();
    try {
      await widget.store.saveDraft(_snapshot());
      if (showStatus && mounted) setState(() => status = '草稿已保存');
      return true;
    } catch (error) {
      if (mounted) setState(() => status = _message(error, '草稿保存失败，请检查手机存储。'));
      return false;
    }
  }

  String _message(Object error, String fallback) => switch (error) {
    MailError e => e.message,
    PlatformException e when e.message != null => e.message!,
    _ => fallback,
  };

  Future<void> _pickFile() async {
    if (busy) return;
    final remaining =
        maxAttachmentBytes - files.fold<int>(0, (sum, file) => sum + file.size);
    if (files.length >= maxAttachmentCount || remaining <= 0) {
      setState(() => status = '附件最多 10 个，合计不超过 18 MB。');
      return;
    }
    setState(() => busy = true);
    try {
      if (touched && !await _save(showStatus: false)) return;
      final file = await widget.store.pickFile(remaining);
      if (!mounted || file == null) return;
      setState(() {
        files.add(file);
        touched = true;
        status = null;
      });
      if (!await _save(showStatus: false)) {
        // Keep the attachment available in the editor if saving can be retried.
        return;
      }
    } catch (error) {
      if (mounted) setState(() => status = _message(error, '无法添加附件。'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _pop(ComposeResult result) {
    setState(() => allowPop = true);
    Navigator.of(context).pop(result);
  }

  Future<void> _close() async {
    if (busy) return;
    setState(() => busy = true);
    final saved =
        !touched && !_snapshot().hasContent || await _save(showStatus: false);
    if (!mounted) return;
    if (saved) {
      _pop(expired ? ComposeResult.expired : ComposeResult.saved);
    } else {
      setState(() => busy = false);
    }
  }

  Future<void> _releasePendingSend() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('继续编辑待确认的邮件'),
        content: const Text('请先在「已发送」中确认这封邮件的状态，避免重复发送。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('我已检查'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    setState(() {
      deliveryPending = false;
      status = null;
    });
    if (!await _save(showStatus: false) && mounted) {
      setState(() => deliveryPending = true);
    }
  }

  Future<void> _send() async {
    if (busy || expired || deliveryPending) return;
    final sender = mailbox;
    if (sender == null) {
      setState(() => status = '请先在账号列表连接这个发件邮箱。');
      return;
    }

    setState(() {
      busy = true;
      status = null;
    });
    var attempted = false;
    try {
      final mail = OutgoingMail(
        to: parseRecipients(to.text),
        cc: parseRecipients(cc.text),
        bcc: parseRecipients(bcc.text),
        subject: subject.text,
        body: body.text,
        replyId: widget.draft.replyId,
        sendType: widget.draft.sendType,
        inReplyTo: widget.draft.inReplyTo,
        attachments: [
          for (final file in files) await widget.store.readFile(file),
        ],
      );
      if (!mounted) return;
      setState(() => confirming = true);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('发送这封邮件？'),
          content: Text(
            '发件人 ${sender.address}\n收件人 ${mail.to.join(', ')}'
            '${mail.cc.isEmpty ? '' : '\n抄送 ${mail.cc.join(', ')}'}'
            '${mail.bcc.isEmpty ? '' : '\n密送 ${mail.bcc.join(', ')}'}'
            '${files.isEmpty ? '' : '\n附件 ${files.length} 个'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认发送'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => confirming = false);
      deliveryPending = true;
      if (!await _save(showStatus: false)) {
        deliveryPending = false;
        return;
      }
      attempted = true;
      await sender.send(mail);
      try {
        await widget.store.deleteDraft(_snapshot());
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('邮件已发送，草稿清理失败。请勿重复发送。')));
        }
      }
      if (mounted) _pop(ComposeResult.sent);
    } catch (error) {
      if (attempted) {
        deliveryPending = error is! MailError || error.deliveryUnknown;
        if (!deliveryPending) await _save(showStatus: false);
      }
      if (mounted) {
        setState(() {
          expired = error is MailError && error.code == 401;
          status = expired
              ? '登录已失效。关闭后可重新登录，从草稿继续。'
              : _message(error, '暂未收到发信结果，请查看「已发送」。');
        });
      }
    } finally {
      if (mounted && !allowPop) {
        setState(() {
          busy = false;
          confirming = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final draft = widget.draft;
    final label = isReply
        ? '回复邮件'
        : draft.sendType == 'forward'
        ? '转发邮件'
        : '写邮件';
    return PopScope(
      canPop: allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(label),
          leading: BackButton(onPressed: busy ? null : _close),
          actions: [
            IconButton(
              tooltip: '保存草稿',
              onPressed: busy ? null : () => _save(showStatus: true),
              icon: const Icon(Icons.save_outlined),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: FilledButton.icon(
                onPressed: busy || deliveryPending || expired ? null : _send,
                icon: const Icon(Icons.send_outlined, size: 18),
                label: const Text('发送'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              DropdownButtonFormField<String>(
                initialValue: mailbox?.key,
                decoration: const InputDecoration(labelText: '发件邮箱'),
                isExpanded: true,
                items: widget.mailboxes
                    .map(
                      (account) => DropdownMenuItem(
                        value: account.key,
                        child: Text(
                          account.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: busy || isReply || deliveryPending
                    ? null
                    : (value) {
                        if (value != null) {
                          setState(() => mailboxKey = value);
                          _changed();
                        }
                      },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: to,
                enabled: !busy && !deliveryPending,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '收件人',
                  hintText: '多个地址用逗号隔开',
                  suffixIcon: TextButton(
                    onPressed: () => setState(() => showCopies = !showCopies),
                    child: Text(showCopies ? '收起' : '抄送 / 密送'),
                  ),
                ),
              ),
              if (showCopies) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: cc,
                  enabled: !busy && !deliveryPending,
                  decoration: const InputDecoration(labelText: '抄送'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: bcc,
                  enabled: !busy && !deliveryPending,
                  decoration: const InputDecoration(labelText: '密送'),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: subject,
                enabled: !busy && !deliveryPending,
                inputFormatters: [LengthLimitingTextInputFormatter(255)],
                decoration: const InputDecoration(labelText: '主题'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: body,
                enabled: !busy && !deliveryPending,
                minLines: 6,
                maxLines: 18,
                keyboardType: TextInputType.multiline,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(maxDraftBodyLength),
                ],
                decoration: const InputDecoration(
                  labelText: '正文',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy || deliveryPending ? null : _pickFile,
                    icon: const Icon(Icons.attach_file),
                    label: const Text('添加附件'),
                  ),
                  for (final file in files)
                    InputChip(
                      label: Text(file.name, overflow: TextOverflow.ellipsis),
                      onDeleted: busy || deliveryPending
                          ? null
                          : () {
                              setState(() => files.remove(file));
                              _changed();
                            },
                    ),
                ],
              ),
              if (busy && !confirming) const LinearProgressIndicator(),
              if (deliveryPending) ...[
                const SizedBox(height: 12),
                const Text('这封邮件的发信结果待确认。'),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: busy ? null : _releasePendingSend,
                    child: const Text('检查后解除发送锁定'),
                  ),
                ),
              ],
              if (status != null) ...[
                const SizedBox(height: 10),
                Semantics(
                  liveRegion: true,
                  child: Text(status!, style: theme.textTheme.bodyMedium),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
