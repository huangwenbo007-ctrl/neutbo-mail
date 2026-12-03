// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';

import 'compose_screen.dart';
import 'external_accounts_screen.dart';
import 'external_mail.dart';
import 'mail_api.dart';
import 'mail_store.dart';
import 'message_screen.dart';

class MailboxScreen extends StatefulWidget {
  const MailboxScreen({
    super.key,
    required this.api,
    required this.primary,
    required this.store,
    required this.onLogout,
  });

  final MailApi api;
  final MailAccount primary;
  final MailStore store;
  final Future<void> Function({required bool expired}) onLogout;

  @override
  State<MailboxScreen> createState() => _MailboxScreenState();
}

class _MailboxScreenState extends State<MailboxScreen> {
  late List<MailboxClient> accounts;
  late NeutboMailbox combinedNeutbo;
  late String? session;
  MailFolder folder = MailFolder.inbox;
  MailSearchField field = MailSearchField.subject;
  MailQuery query = const MailQuery();
  String? accountKey;
  final search = TextEditingController();
  final _rows = <String, _InboxRow>{};
  final _pages = <String, String?>{};
  final _failed = <String, String>{};
  final _selected = <String>{};
  List<MailDraft> drafts = [];
  bool busy = false, acting = false, accountLoading = false, signingOut = false;
  String? accountError, status;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    combinedNeutbo = NeutboMailbox(widget.api, widget.primary, all: true);
    accounts = [NeutboMailbox(widget.api, widget.primary)];
    session = widget.api.session;
    unawaited(_loadAccounts());
    unawaited(_load(refresh: true));
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  bool get active =>
      mounted &&
      !signingOut &&
      session != null &&
      widget.api.session == session;
  List<MailboxClient> get sources {
    if (accountKey == null) {
      return [combinedNeutbo, ...accounts.whereType<ExternalMailbox>()];
    }
    return accounts.where((source) => source.key == accountKey).toList();
  }

  MailboxClient get defaultSender =>
      accounts.where((source) => source.key == accountKey).firstOrNull ??
      accounts.first;

  void _requireActive() {
    if (!active) throw const MailError('请重新登录。', 401);
  }

  Future<void> _loadAccounts() async {
    if (!active || accountLoading) return;
    setState(() => accountLoading = true);
    List<MailAccount>? aliases;
    List<ExternalMailbox>? linked;
    final problems = <String>[];
    try {
      await Future.wait([
        () async {
          try {
            aliases = await widget.api.aliases();
          } catch (error) {
            if (error is! MailError || error.code != 401) {
              problems.add('别名暂时无法刷新');
            }
          }
        }(),
        () async {
          try {
            final rows = await widget.api.externalAccounts();
            final loaded = <ExternalMailbox>[];
            for (final row in rows) {
              final account = ExternalAccount.fromRow(row);
              if (account == null) continue;
              if (await ExternalCredential.read(widget.store, account) !=
                  null) {
                loaded.add(
                  ExternalMailbox(
                    account,
                    widget.store,
                    checkSession: _requireActive,
                  ),
                );
              }
            }
            linked = loaded;
          } catch (error) {
            if (error is! MailError || error.code != 401) {
              problems.add('外部邮箱暂时无法刷新');
            }
          }
        }(),
      ]);
      if (!active) {
        await _handleExpiry();
        return;
      }
      final oldKeys = accounts.map((source) => source.key).toSet();
      final updated = <MailboxClient>[
        if (aliases != null)
          ...aliases!.map((alias) => NeutboMailbox(widget.api, alias))
        else
          ...accounts.whereType<NeutboMailbox>(),
        ...(linked ?? accounts.whereType<ExternalMailbox>()),
      ];
      setState(() {
        accounts = updated;
        accountError = problems.isEmpty ? null : problems.join('。');
        final keys = updated.map((item) => item.key).toSet();
        _rows.removeWhere((_, entry) => !keys.contains(entry.source.key));
        _pages.removeWhere((key, _) => !keys.contains(key));
        _failed.removeWhere((key, _) => !keys.contains(key));
        if (accountKey != null && !keys.contains(accountKey)) accountKey = null;
      });
      final changed =
          oldKeys
              .difference(updated.map((item) => item.key).toSet())
              .isNotEmpty ||
          updated.any((item) => !oldKeys.contains(item.key));
      if (changed) await _load(refresh: true);
    } finally {
      if (mounted) setState(() => accountLoading = false);
    }
  }

  Future<void> _handleExpiry() async {
    if (!mounted || signingOut || widget.api.signedIn) return;
    setState(() => signingOut = true);
    await widget.onLogout(expired: true);
  }

  Future<void> _load({required bool refresh}) async {
    if (!active || (busy && !refresh)) return;
    final request = ++generation;
    final selectedFolder = folder;
    final criteria = query;
    setState(() {
      busy = true;
      status = null;
      if (refresh) _selected.clear();
    });
    try {
      if (selectedFolder == MailFolder.drafts) {
        final list = await widget.store.drafts();
        if (active && request == generation) setState(() => drafts = list);
        return;
      }

      final planned = sources.where(
        (source) =>
            refresh ||
            _failed.containsKey(source.key) ||
            _pages[source.key] != null,
      );
      final results = await Future.wait(
        planned.map((source) async {
          try {
            final page = await source.page(
              selectedFolder,
              refresh ? null : _pages[source.key],
              criteria,
            );
            return (source, page, null as String?);
          } catch (error) {
            return (
              source,
              null as MailPage?,
              error is MailError ? error.message : '加载失败',
            );
          }
        }),
      );
      if (!mounted || request != generation) return;
      if (!active) {
        await _handleExpiry();
        return;
      }
      setState(() {
        for (final (source, page, error) in results) {
          if (page == null) {
            _failed[source.key] = error ?? '加载失败';
            // Retry a failed refresh at the first page.
            if (refresh) {
              _pages.remove(source.key);
              _rows.removeWhere((_, row) => row.source.key == source.key);
            }
          } else {
            _failed.remove(source.key);
            _pages[source.key] = page.next;
            if (refresh) {
              _rows.removeWhere((_, row) => row.source.key == source.key);
            }
            for (final message in page.rows) {
              final row = _InboxRow(source, message);
              _rows[row.key] = row;
            }
          }
        }
      });
    } catch (_) {
      if (mounted && request == generation) {
        setState(() => status = '无法读取草稿，请重试。');
      }
    } finally {
      if (mounted && request == generation) setState(() => busy = false);
    }
  }

  void _reset({
    MailFolder? folderChoice,
    MailQuery? searchChoice,
    String? key,
    bool changeAccount = false,
  }) {
    setState(() {
      if (folderChoice != null) folder = folderChoice;
      if (searchChoice != null) query = searchChoice;
      if (changeAccount) accountKey = key;
      _pages.clear();
      _failed.clear();
      _rows.clear();
      _selected.clear();
    });
    unawaited(_load(refresh: true));
  }

  Future<void> _chooseAccount() async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.inbox_outlined),
              title: const Text('全部账号'),
              selected: accountKey == null,
              onTap: () => Navigator.pop(context, 'all'),
            ),
            for (final source in accounts)
              ListTile(
                leading: Icon(
                  source is ExternalMailbox
                      ? Icons.alternate_email
                      : Icons.mail_outline,
                ),
                title: Text(source.label),
                selected: accountKey == source.key,
                onTap: () => Navigator.pop(context, source.key),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: const Text('添加外部邮箱'),
              onTap: () => Navigator.pop(context, 'external'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    if (selected == 'external') {
      await _manageExternal();
    } else {
      _reset(key: selected == 'all' ? null : selected, changeAccount: true);
    }
  }

  Future<void> _manageExternal() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            ExternalAccountsScreen(api: widget.api, store: widget.store),
      ),
    );
    if (!mounted) return;
    if (!active) {
      await _handleExpiry();
    } else {
      await _loadAccounts();
      if (mounted) await _load(refresh: true);
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _compose([MailDraft? draft]) async {
    final result = await Navigator.of(context).push<ComposeResult>(
      MaterialPageRoute(
        builder: (_) => ComposeScreen(
          store: widget.store,
          mailboxes: accounts,
          draft: draft ?? MailDraft(mailbox: defaultSender.key),
        ),
      ),
    );
    if (!mounted) return;
    if (result == ComposeResult.sent) _notice('邮件已提交发送');
    if (!active) {
      await _handleExpiry();
    } else if (folder == MailFolder.drafts ||
        result == ComposeResult.sent && folder == MailFolder.sent) {
      await _load(refresh: true);
    }
  }

  Future<void> _read(_InboxRow row) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MessageScreen(
          message: row.message,
          source: row.source,
          senders: accounts,
          store: widget.store,
        ),
      ),
    );
    if (!mounted) return;
    if (!active) {
      await _handleExpiry();
      return;
    }
    setState(() {
      if (folder == MailFolder.unread && !row.message.unread ||
          folder == MailFolder.starred && !row.message.starred) {
        _rows.remove(row.key);
      }
    });
    if (changed == true) await _load(refresh: true);
  }

  void _toggle(String key) {
    setState(() {
      if (!_selected.remove(key)) _selected.add(key);
    });
  }

  Future<void> _bulkRead(bool isRead) async {
    if (acting) return;
    final rows = _selected
        .map((id) => _rows[id])
        .whereType<_InboxRow>()
        .where((row) => !row.message.sent)
        .toList();
    setState(() => acting = true);
    try {
      final native = rows.where((row) => row.source is NeutboMailbox).toList();
      if (native.isNotEmpty) {
        await widget.api.setRead(native.map((row) => row.message), isRead);
        for (final row in native) {
          row.message.unread = !isRead;
        }
      }
      final external = <ExternalMailbox, List<MailMessage>>{};
      for (final row in rows) {
        final source = row.source;
        if (source is ExternalMailbox) {
          external.putIfAbsent(source, () => []).add(row.message);
        }
      }
      for (final entry in external.entries) {
        await entry.key.markReadMany(entry.value, isRead);
        for (final message in entry.value) {
          message.unread = !isRead;
        }
      }
    } catch (error) {
      _notice(error is MailError ? error.message : '部分邮件操作失败，请刷新后重试。');
    } finally {
      if (mounted) {
        setState(() {
          acting = false;
          _selected.clear();
          if (folder == MailFolder.unread) {
            _rows.removeWhere((_, row) => !row.message.unread);
          }
        });
      }
      if (!active && mounted) await _handleExpiry();
    }
  }

  Future<void> _star(_InboxRow row) async {
    if (acting) return;
    setState(() => acting = true);
    try {
      final value = !row.message.starred;
      await row.source.setStar(row.message, value);
      if (mounted) {
        setState(() {
          row.message.starred = value;
          if (folder == MailFolder.starred && !value) _rows.remove(row.key);
        });
      }
    } catch (error) {
      _notice(error is MailError ? error.message : '无法更新星标。');
    } finally {
      if (mounted) setState(() => acting = false);
      if (!active && mounted) await _handleExpiry();
    }
  }

  Future<void> _deleteDraft(MailDraft draft) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这封本机草稿？'),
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
    if (!mounted || confirmed != true) return;
    try {
      await widget.store.deleteDraft(draft);
      if (mounted) await _load(refresh: true);
    } catch (_) {
      _notice('无法删除草稿，请重试。');
    }
  }

  Future<void> _logout() async {
    if (signingOut) return;
    setState(() => signingOut = true);
    await widget.onLogout(expired: false);
  }

  static const folders = [
    (MailFolder.inbox, Icons.inbox_outlined),
    (MailFolder.unread, Icons.mark_email_unread_outlined),
    (MailFolder.sent, Icons.send_outlined),
    (MailFolder.starred, Icons.star_outline),
    (MailFolder.drafts, Icons.drafts_outlined),
  ];

  String _date(MailMessage message) {
    final date = message.timestamp.toLocal();
    if (date.year == 1970 && message.time.isEmpty) return '';
    final now = DateTime.now();
    if (date.year == now.year &&
        date.month == now.month &&
        date.day == now.day) {
      return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    }
    return '${date.month}/${date.day}';
  }

  Widget _messageTile(_InboxRow row) {
    final message = row.message;
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      selected: _selected.contains(row.key),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: _selected.isNotEmpty
          ? Checkbox(
              value: _selected.contains(row.key),
              onChanged: acting ? null : (_) => _toggle(row.key),
            )
          : CircleAvatar(
              backgroundColor: message.unread
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHigh,
              child: Text(
                String.fromCharCodes(message.sender.runes.take(1))
                    .toUpperCase(),
              ),
            ),
      title: Text(
        message.sent && message.to.isNotEmpty
            ? message.to.join(', ')
            : message.sender,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: message.unread ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message.subject, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (message.preview.isNotEmpty)
            Text(message.preview, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (accountKey == null && row.source is ExternalMailbox)
            Text(
              row.source.address,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall,
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_date(message), style: Theme.of(context).textTheme.labelSmall),
          IconButton(
            tooltip: message.starred ? '取消星标' : '加星标',
            visualDensity: VisualDensity.compact,
            onPressed: acting || _selected.isNotEmpty ? null : () => _star(row),
            icon: Icon(
              message.starred ? Icons.star : Icons.star_border,
              size: 21,
              color: message.starred ? scheme.primary : null,
            ),
          ),
        ],
      ),
      onLongPress: acting ? null : () => _toggle(row.key),
      onTap: acting
          ? null
          : () => _selected.isEmpty ? _read(row) : _toggle(row.key),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final searchWords = query.text.toLowerCase();
    final shownDrafts = drafts.where((draft) {
      if (accountKey != null && draft.mailbox != accountKey) return false;
      if (searchWords.isEmpty) return true;
      return '${draft.subject} ${draft.to} ${draft.body}'
          .toLowerCase()
          .contains(searchWords);
    }).toList();
    final displayed = _rows.values.toList()
      ..sort((a, b) {
        final date = b.message.timestamp.compareTo(a.message.timestamp);
        return date == 0 ? b.message.id.compareTo(a.message.id) : date;
      });
    final hasMore =
        _pages.values.any((cursor) => cursor != null) || _failed.isNotEmpty;
    final scope =
        accounts
            .where((account) => account.key == accountKey)
            .firstOrNull
            ?.address ??
        '全部账号';

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _selected.isEmpty ? 'Neutbo Mail' : '已选 ${_selected.length} 封',
        ),
        leading: _selected.isEmpty
            ? null
            : IconButton(
                tooltip: '取消选择',
                onPressed: acting ? null : () => setState(_selected.clear),
                icon: const Icon(Icons.close),
              ),
        actions: _selected.isNotEmpty
            ? [
                IconButton(
                  tooltip: '标为已读',
                  onPressed: acting ? null : () => _bulkRead(true),
                  icon: const Icon(Icons.mark_email_read_outlined),
                ),
                IconButton(
                  tooltip: '标为未读',
                  onPressed: acting ? null : () => _bulkRead(false),
                  icon: const Icon(Icons.mark_email_unread_outlined),
                ),
              ]
            : [
                IconButton(
                  tooltip: '外部邮箱',
                  onPressed: signingOut ? null : _manageExternal,
                  icon: const Icon(Icons.person_add_alt_outlined),
                ),
                IconButton(
                  tooltip: '退出登录',
                  onPressed: signingOut ? null : _logout,
                  icon: const Icon(Icons.logout),
                ),
              ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            icon: const Icon(Icons.expand_more, size: 18),
                            label: Text(scope, overflow: TextOverflow.ellipsis),
                            onPressed: signingOut || acting
                                ? null
                                : _chooseAccount,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.icon(
                        onPressed: signingOut || acting
                            ? null
                            : () => _compose(),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('写邮件'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: search,
                    textInputAction: TextInputAction.search,
                    maxLength: 200,
                    onSubmitted: (value) =>
                        _reset(searchChoice: MailQuery(value.trim(), field)),
                    decoration: InputDecoration(
                      hintText: '搜索${folder.label}',
                      counterText: '',
                      prefixIcon: IconButton(
                        icon: const Icon(Icons.search),
                        tooltip: '搜索',
                        onPressed: () => _reset(
                          searchChoice: MailQuery(search.text.trim(), field),
                        ),
                      ),
                      suffixIcon: PopupMenuButton<MailSearchField>(
                        tooltip: '搜索范围',
                        icon: const Icon(Icons.tune, size: 20),
                        onSelected: (value) {
                          field = value;
                          _reset(
                            searchChoice: MailQuery(search.text.trim(), value),
                          );
                        },
                        itemBuilder: (_) => [
                          for (final item in MailSearchField.values)
                            CheckedPopupMenuItem(
                              value: item,
                              checked: item == field,
                              child: Text(item.label),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (busy || acting || signingOut)
              const LinearProgressIndicator(minHeight: 2),
            if (accountError != null)
              TextButton(
                onPressed: accountLoading ? null : _loadAccounts,
                child: Text('${accountError!}，点此重试'),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _load(refresh: true),
                child: ListView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 20),
                  children: [
                    if (status != null)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(status!),
                      ),
                    if (folder == MailFolder.drafts) ...[
                      if (!busy && shownDrafts.isEmpty)
                        const _EmptyFolder('暂无草稿'),
                      for (final draft in shownDrafts)
                        ListTile(
                          leading: const Icon(Icons.drafts_outlined),
                          title: Text(nonempty(draft.subject, '（无主题）')),
                          subtitle: Text(
                            draft.pendingSend
                                ? '发送状态待确认'
                                : nonempty(draft.to, '未填写收件人'),
                          ),
                          onTap: () => _compose(draft),
                          trailing: IconButton(
                            tooltip: '删除草稿',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _deleteDraft(draft),
                          ),
                        ),
                    ] else ...[
                      if (!busy && displayed.isEmpty && _failed.isEmpty)
                        _EmptyFolder(hasMore ? '本页没有符合条件的邮件' : '这里还没有邮件'),
                      for (final row in displayed) _messageTile(row),
                      for (final entry in _failed.entries)
                        Padding(
                          padding: const EdgeInsets.all(10),
                          child: Text(
                            '${sources.where((item) => item.key == entry.key).firstOrNull?.label ?? scope}：${entry.value}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      if (hasMore)
                        Center(
                          child: TextButton(
                            onPressed: busy
                                ? null
                                : () => _load(refresh: false),
                            child: Text(
                              _failed.isNotEmpty ? '重试或加载更多' : '加载更多',
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: folders.indexWhere((item) => item.$1 == folder),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: (value) {
          if (!acting && !signingOut) _reset(folderChoice: folders[value].$1);
        },
        destinations: [
          for (final item in folders)
            NavigationDestination(icon: Icon(item.$2), label: item.$1.label),
        ],
      ),
    );
  }
}

class _InboxRow {
  const _InboxRow(this.source, this.message);
  final MailboxClient source;
  final MailMessage message;

  String get key =>
      '${source.key}:${message.external?.folder ?? ''}:'
      '${message.external?.uidValidity ?? 0}:${message.id}';
}

class _EmptyFolder extends StatelessWidget {
  const _EmptyFolder(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 42, horizontal: 16),
    child: Column(
      children: [
        Icon(
          Icons.inbox_outlined,
          size: 32,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(height: 10),
        Text(label, textAlign: TextAlign.center),
      ],
    ),
  );
}
