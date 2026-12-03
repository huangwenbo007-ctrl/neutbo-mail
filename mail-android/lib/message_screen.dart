// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';

import 'compose_screen.dart';
import 'mail_models.dart';
import 'mail_store.dart';

class MessageScreen extends StatefulWidget {
  const MessageScreen({
    super.key,
    required this.message,
    required this.source,
    required this.senders,
    required this.store,
  });
  final MailMessage message;
  final MailboxClient source;
  final List<MailboxClient> senders;
  final MailStore store;

  @override
  State<MessageScreen> createState() => _MessageScreenState();
}

class _MessageScreenState extends State<MessageScreen> {
  MailMessage? mail;
  List<MailAttachment> attachments = [];
  String? error, attachmentError;
  bool loading = true, actionBusy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  MailMessage get current => mail ?? widget.message;

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final item = await widget.source.detail(widget.message);
      if (!mounted) return;
      setState(() {
        mail = item;
        loading = false;
      });
      if (item.unread && !item.sent) {
        try {
          await widget.source.markRead(item, true);
          item.unread = false;
          widget.message.unread = false;
        } on MailError {
          // The message is still readable if updating its flag failed.
        }
      }
      if (mounted) {
        setState(() {});
        await _attachments();
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          loading = false;
          error = failure is MailError ? failure.message : '无法读取邮件，请重试。';
        });
      }
    }
  }

  Future<void> _attachments() async {
    try {
      final items = await widget.source.attachments(current);
      if (mounted) {
        setState(() {
          attachments = items;
          attachmentError = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => attachmentError = '附件列表暂时不可用。');
    }
  }

  Future<void> _action(Future<void> Function() run) async {
    if (actionBusy) return;
    setState(() => actionBusy = true);
    try {
      await run();
    } catch (failure) {
      _notice(failure is MailError ? failure.message : '操作未完成，请重试。');
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Future<void> _delete() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这封邮件？'),
        content: const Text('删除会同步到此邮箱服务。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || approved != true) return;
    await _action(() async {
      await widget.source.delete(current);
      if (mounted) Navigator.of(context).pop(true);
    });
  }

  Future<void> _compose({bool all = false, bool forward = false}) async {
    if (actionBusy || mail == null) return;
    final accountKey = current.accountId > 0
        ? 'neutbo:${current.accountId}'
        : widget.source.key;
    final sender =
        widget.senders.where((item) => item.key == accountKey).firstOrNull ??
        widget.source;
    var draft = MailDraft.reply(
      sender.key,
      sender.address,
      current,
      all: all,
      forward: forward,
      ownAddresses: widget.senders
          .where(
            (item) =>
                item.key.startsWith('neutbo:') ==
                sender.key.startsWith('neutbo:'),
          )
          .map((item) => item.address),
    );
    if (forward && attachments.isNotEmpty) {
      await _action(() async {
        final copied = <MailAttachment>[];
        var remaining = maxAttachmentBytes;
        var skipped = false;
        for (final file in attachments) {
          if (copied.length >= maxAttachmentCount || file.size > remaining) {
            skipped = true;
            continue;
          }
          try {
            final bytes = await widget.source.download(current, file);
            if (bytes.isEmpty || bytes.length > remaining) {
              skipped = true;
              continue;
            }
            copied.add(await widget.store.copyFile(file, bytes));
            remaining -= bytes.length;
          } on Exception {
            skipped = true;
          }
        }
        draft = MailDraft(
          id: draft.id,
          mailbox: draft.mailbox,
          subject: draft.subject,
          body: draft.body,
          replyId: draft.replyId,
          sendType: draft.sendType,
          attachments: copied,
        );
        await widget.store.saveDraft(draft);
        if (skipped) _notice('部分附件未能转发，请在写信页重新添加。');
      });
    }
    if (!mounted) return;
    final result = await Navigator.of(context).push<ComposeResult>(
      MaterialPageRoute(
        builder: (_) => ComposeScreen(
          store: widget.store,
          mailboxes: widget.senders,
          draft: draft,
        ),
      ),
    );
    if (!mounted) return;
    if (result == ComposeResult.sent) _notice('邮件已提交发送');
    if (result == ComposeResult.expired) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = current;
    return Scaffold(
      appBar: AppBar(
        title: const Text('邮件'),
        actions: [
          IconButton(
            tooltip: item.starred ? '取消星标' : '加星标',
            icon: Icon(item.starred ? Icons.star : Icons.star_border),
            onPressed: actionBusy || loading
                ? null
                : () => _action(() async {
                    await widget.source.setStar(item, !item.starred);
                    item.starred = !item.starred;
                    widget.message.starred = item.starred;
                  }),
          ),
          PopupMenuButton<String>(
            tooltip: '邮件操作',
            enabled: !actionBusy && !loading,
            onSelected: (value) {
              if (value == 'delete') {
                unawaited(_delete());
              } else if (value == 'read') {
                unawaited(
                  _action(() async {
                    final read = item.unread;
                    await widget.source.markRead(item, read);
                    item.unread = !read;
                    widget.message.unread = !read;
                  }),
                );
              } else {
                unawaited(
                  _compose(all: value == 'all', forward: value == 'forward'),
                );
              }
            },
            itemBuilder: (_) => [
              if (!item.sent)
                PopupMenuItem(
                  value: 'read',
                  child: Text(item.unread ? '标为已读' : '标为未读'),
                ),
              const PopupMenuItem(value: 'all', child: Text('回复全部')),
              const PopupMenuItem(value: 'forward', child: Text('转发')),
              const PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(error!),
                    TextButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : SafeArea(
              top: false,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                children: [
                  Text(
                    item.subject,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(item.sender, style: theme.textTheme.titleMedium),
                  if (item.address.isNotEmpty && item.address != item.sender)
                    SelectableText(
                      item.address,
                      style: theme.textTheme.bodySmall,
                    ),
                  if (item.to.isNotEmpty)
                    Text(
                      '收件人  ${item.to.join(', ')}',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (item.cc.isNotEmpty)
                    Text(
                      '抄送  ${item.cc.join(', ')}',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (item.time.isNotEmpty)
                    Text(item.time, style: theme.textTheme.bodySmall),
                  const SizedBox(height: 12),
                  const Divider(),
                  const SizedBox(height: 12),
                  SelectableText(
                    nonempty(item.plainBody, '（这封邮件没有可显示的正文）'),
                    style: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
                  ),
                  if (attachmentError != null)
                    TextButton(
                      onPressed: _attachments,
                      child: const Text('重新加载附件'),
                    ),
                  if (attachments.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      '附件 · ${attachments.length}',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final file in attachments)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.attach_file),
                        title: Text(
                          file.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: file.size > 0
                            ? Text('${(file.size / 1024).ceil()} KB')
                            : null,
                        trailing: IconButton(
                          tooltip: '保存附件',
                          icon: const Icon(Icons.download_outlined),
                          onPressed: actionBusy
                              ? null
                              : () => _action(() async {
                                  final data = await widget.source.download(
                                    item,
                                    file,
                                  );
                                  if (mounted &&
                                      await widget.store.device.save(
                                        file.name,
                                        data,
                                      )) {
                                    _notice('附件已保存');
                                  }
                                }),
                        ),
                      ),
                  ],
                ],
              ),
            ),
      bottomNavigationBar: mail == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: actionBusy ? null : () => _compose(),
                      icon: const Icon(Icons.reply),
                      label: const Text('回复'),
                    ),
                    OutlinedButton.icon(
                      onPressed: actionBusy ? null : () => _compose(all: true),
                      icon: const Icon(Icons.reply_all),
                      label: const Text('回复全部'),
                    ),
                    OutlinedButton.icon(
                      onPressed: actionBusy
                          ? null
                          : () => _compose(forward: true),
                      icon: const Icon(Icons.forward),
                      label: const Text('转发'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
