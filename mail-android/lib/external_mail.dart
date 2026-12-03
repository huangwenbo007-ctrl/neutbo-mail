import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' as imap;

import 'mail_api.dart';
import 'mail_store.dart';
import 'outlook_auth.dart';

enum MailProvider {
  gmail(
    'Gmail',
    ['gmail.com', 'googlemail.com'],
    'imap.gmail.com',
    'smtp.gmail.com',
  ),
  outlook(
    'Outlook.com',
    ['outlook.com', 'hotmail.com', 'live.com', 'msn.com'],
    'outlook.office365.com',
    'smtp-mail.outlook.com',
  ),
  qq('QQ 邮箱', ['qq.com', 'foxmail.com'], 'imap.qq.com', 'smtp.qq.com'),
  netease('163 邮箱', ['163.com'], 'imap.163.com', 'smtp.163.com');

  const MailProvider(this.title, this.domains, this.imapHost, this.smtpHost);
  final String title, imapHost, smtpHost;
  final List<String> domains;
  bool get oauth => this == outlook;

  bool accepts(String value) {
    final match = RegExp(
      r"^([a-z0-9!#$%&'*+/=?^_~|-]+(?:\.[a-z0-9!#$%&'*+/=?^_~|-]+)*)@([a-z0-9.]+)$",
    ).firstMatch(value.toLowerCase());
    return match != null &&
        match.group(1)!.length <= 64 &&
        domains.contains(match.group(2));
  }

  String appPassword(String input) {
    final value = this == gmail
        ? input.replaceAll(RegExp(r'\s'), '')
        : input.trim();
    final pattern = this == gmail
        ? r'^[a-zA-Z0-9]{16}$'
        : r'^[a-zA-Z0-9]{4,128}$';
    if (oauth || !RegExp(pattern).hasMatch(value)) {
      throw const MailError('请输入邮箱服务生成的应用专用密码或授权码。');
    }
    return value;
  }
}

class ExternalAccount {
  const ExternalAccount(this.id, this.provider, this.email, this.name);
  final String id, email, name;
  final MailProvider provider;

  static ExternalAccount? fromRow(Map<String, dynamic> row) {
    final provider = MailProvider.values
        .where((item) => item.name == row['provider'])
        .firstOrNull;
    final id = nonempty(row['id'], '');
    final address = nonempty(row['email'], '');
    if (provider == null ||
        !provider.accepts(address) ||
        !RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$')
            .hasMatch(id)) {
      return null;
    }
    return ExternalAccount(id, provider, address, nonempty(row['name'], ''));
  }

  String get credentialKey => 'external:${email.toLowerCase()}';
}

class ExternalCredential {
  const ExternalCredential(this.secret, {this.clientId});
  final String secret;
  final String? clientId;

  static Future<ExternalCredential?> read(
    MailStore store,
    ExternalAccount account,
  ) async {
    final row = await store.json(account.credentialKey);
    if (row is! Map ||
        row['secret'] is! String ||
        (row['secret'] as String).isEmpty) {
      return null;
    }
    return ExternalCredential(
      row['secret'] as String,
      clientId: row['clientId'] as String?,
    );
  }

  Future<void> write(MailStore store, ExternalAccount account) => store.put(
    account.credentialKey,
    {'secret': secret, if (clientId != null) 'clientId': clientId},
  );
}

class ExternalMailbox implements MailboxClient {
  ExternalMailbox(this.account, this.store, {this.checkSession});
  final ExternalAccount account;
  final MailStore store;
  final void Function()? checkSession;
  Future<void> _pending = Future.value();
  OutlookToken? _access;
  DateTime? _accessExpires;

  @override
  String get key => 'external:${account.id}';
  @override
  String get address => account.email;
  @override
  String get label => account.name.isEmpty
      ? account.email
      : '${account.name} · ${account.email}';

  static const _headerFields = '(UID FLAGS ENVELOPE RFC822.SIZE)';
  static const _structureFields =
      '(UID FLAGS ENVELOPE RFC822.SIZE BODYSTRUCTURE)';
  static const _detailsFields = '(UID FLAGS ENVELOPE RFC822.SIZE BODY.PEEK[])';
  static const _pageSize = 20;
  static const _headerLimit = 2 * 1024 * 1024;
  static final _partId = RegExp(r'^[1-9]\d*(?:\.[1-9]\d*)*$');

  static Future<void> verify(
    ExternalAccount account,
    ExternalCredential credential, {
    OutlookToken? token,
  }) async {
    final mail = _client(account, credential, token);
    try {
      await mail.connect(timeout: const Duration(seconds: 15));
      await mail.selectInbox();
    } on Exception {
      throw MailError('无法连接${account.provider.title}。请检查地址、授权以及 IMAP 设置。');
    } finally {
      await _disconnect(mail);
    }
  }

  static imap.MailClient _client(
    ExternalAccount account,
    ExternalCredential credential,
    OutlookToken? token,
  ) {
    final provider = account.provider;
    final imap.MailAuthentication auth;
    if (provider.oauth) {
      if (token == null) throw const MailError('请先完成 Outlook 授权。');
      auth = imap.OauthAuthentication(
        account.email,
        imap.OauthToken(
          accessToken: token.access,
          expiresIn: token.expiresIn,
          refreshToken: token.refresh,
          scope: OutlookAuth.scope,
          tokenType: 'Bearer',
          created: DateTime.now(),
        ),
      );
    } else {
      auth = imap.PlainAuthentication(
        account.email,
        provider.appPassword(credential.secret),
      );
    }

    imap.MailServerConfig server(
      imap.ServerType type,
      String host,
      int port,
      imap.SocketType socket,
    ) {
      return imap.MailServerConfig(
        serverConfig: imap.ServerConfig(
          type: type,
          hostname: host,
          port: port,
          socketType: socket,
          authentication: provider.oauth
              ? imap.Authentication.oauth2
              : imap.Authentication.plain,
          usernameType: imap.UsernameType.emailAddress,
        ),
        authentication: auth,
      );
    }

    return imap.MailClient(
      imap.MailAccount(
        name: account.name,
        email: account.email,
        userName: account.email,
        incoming: server(
          imap.ServerType.imap,
          provider.imapHost,
          993,
          imap.SocketType.ssl,
        ),
        outgoing: server(
          imap.ServerType.smtp,
          provider.smtpHost,
          provider.oauth ? 587 : 465,
          provider.oauth ? imap.SocketType.starttls : imap.SocketType.ssl,
        ),
        outgoingClientDomain: 'neutbo.com',
      ),
      isLogEnabled: false,
      defaultWriteTimeout: const Duration(seconds: 20),
      defaultResponseTimeout: const Duration(seconds: 35),
    );
  }

  static Future<void> _disconnect(imap.MailClient client) async {
    try {
      await client.disconnect().timeout(const Duration(seconds: 5));
    } on Exception {
      // The operation's result must not be hidden by a failed logout.
    }
  }

  Future<T> _run<T>(
    Future<T> Function(imap.MailClient client, imap.ImapClient incoming)
    action, {
    bool requireSessionOnReturn = true,
  }) {
    final result = _pending.then((_) async {
      checkSession?.call();
      final credential = await ExternalCredential.read(store, account);
      if (credential == null) throw const MailError('此设备还没有为这个邮箱授权。');
      OutlookToken? token;
      if (account.provider.oauth) {
        if (_access != null &&
            _access!.refresh == credential.secret &&
            _accessExpires!.isAfter(
              DateTime.now().add(const Duration(minutes: 1)),
            )) {
          token = _access;
        } else {
          final auth = OutlookAuth(credential.clientId ?? '');
          token = await auth.refresh(credential.secret);
          checkSession?.call();
          if (token.refresh != credential.secret) {
            await ExternalCredential(
              token.refresh,
              clientId: auth.clientId,
            ).write(store, account);
          }
          _access = token;
          _accessExpires = DateTime.now().add(
            Duration(seconds: token.expiresIn),
          );
        }
      }
      final client = _client(account, credential, token);
      try {
        await client.connect(timeout: const Duration(seconds: 15));
        checkSession?.call();
        final value = await action(
          client,
          client.lowLevelIncomingMailClient as imap.ImapClient,
        );
        if (requireSessionOnReturn) checkSession?.call();
        return value;
      } on MailError {
        rethrow;
      } on Exception {
        throw MailError('无法完成${account.provider.title}邮箱操作。请检查网络及授权状态。');
      } finally {
        await _disconnect(client);
      }
    });
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<imap.Mailbox> _selectFolder(
    imap.MailClient client,
    MailFolder folder,
  ) async {
    if (folder != MailFolder.sent) return client.selectInbox();
    final mailboxes = await client.listMailboxes();
    final mailbox =
        mailboxes.where((item) => item.isSent).firstOrNull ??
        mailboxes
            .where(
              (item) => const {
                'sent',
                'sent items',
                'sent messages',
                '已发送',
              }.contains(item.name.toLowerCase()),
            )
            .firstOrNull;
    if (mailbox == null) throw const MailError('这个邮箱服务没有提供「已发送」文件夹。', 404);
    return client.selectMailbox(mailbox);
  }

  @override
  Future<MailPage> page(
    MailFolder folder,
    String? cursor,
    MailQuery query,
  ) => _run((client, incoming) async {
    final mailbox = await _selectFolder(client, folder);
    final validity = mailbox.uidValidity;
    if (validity == null || validity <= 0) {
      throw const MailError('邮件服务没有提供可靠的邮件编号。');
    }
    final cursorParts = cursor?.split(':');
    if (cursorParts != null && int.tryParse(cursorParts.first) != validity) {
      throw const MailError('邮箱文件夹已变更，请刷新列表。');
    }
    if (mailbox.messagesExists == 0) return const MailPage([], null);

    var before = cursorParts == null
        ? mailbox.uidNext ?? 0
        : int.tryParse(cursorParts.last) ?? 0;
    if (before == 0) {
      final recent = await incoming.fetchRecentMessages(
        messageCount: 1,
        criteria: '(UID)',
      );
      before = (recent.messages.firstOrNull?.uid ?? 0) + 1;
    }
    final words = query.text.trim().replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
    final field = switch (query.field) {
      MailSearchField.subject => imap.SearchQueryType.subject,
      MailSearchField.sender => imap.SearchQueryType.from,
      MailSearchField.body => imap.SearchQueryType.body,
      MailSearchField.recipient => imap.SearchQueryType.to,
    };
    if (before <= 1) return const MailPage([], null);
    final upper = before - 1;
    // Bound the UID search scope even for very large or sparse mailboxes.
    final lower = (upper - 4095).clamp(1, upper).toInt();
    final range = imap.MessageSequence.fromRange(
      lower,
      upper,
      isUidSequence: true,
    );
    final search = imap.SearchQueryBuilder.from(words, field)
      ..add(imap.UidSearchTerm(range))
      ..add(const imap.SearchTermUndeleted());
    if (folder == MailFolder.unread) {
      search.add(const imap.SearchTermUnseen());
    }
    if (folder == MailFolder.starred) {
      search.add(const imap.SearchTermFlagged());
    }
    final result = await incoming.uidSearchMessagesWithQuery(search);
    final ids =
        (result.matchingSequence?.toList() ?? <int>[])
            .where((uid) => uid >= lower && uid <= upper)
            .toSet()
            .toList()
          ..sort((a, b) => b.compareTo(a));
    final selected = ids.take(_pageSize).toList();
    before = selected.length == _pageSize ? selected.last : lower;
    final next = before > 1 ? '$validity:$before' : null;
    if (selected.isEmpty) return MailPage(const [], next);
    final response = await incoming.uidFetchMessages(
      imap.MessageSequence.fromIds(selected, isUid: true),
      _headerFields,
    );
    final rows =
        response.messages
            .where((row) => selected.contains(row.uid))
            .map(
              (row) => _message(
                row,
                mailbox,
                sent: folder == MailFolder.sent,
                summary: true,
              ),
            )
            .toList()
          ..sort((a, b) => b.id.compareTo(a.id));
    return MailPage(rows, next);
  });

  Future<imap.Mailbox> _selectMessage(
    imap.MailClient client,
    MailMessage message,
  ) async {
    final ref = message.external;
    if (ref == null || message.id <= 0) throw const MailError('邮件编号无效。', 404);
    final mailbox = await client.selectMailboxByPath(ref.folder);
    if (mailbox.uidValidity != ref.uidValidity) {
      throw const MailError('邮箱文件夹已变更，请刷新列表。', 409);
    }
    return mailbox;
  }

  static MailMessage _message(
    imap.MimeMessage row,
    imap.Mailbox mailbox, {
    required bool sent,
    bool summary = false,
  }) {
    final from = row.from?.firstOrNull;
    final body = summary ? '' : row.decodeTextPlainPart() ?? '';
    return MailMessage.values(
      id: row.uid!,
      subject: nonempty(row.decodeSubject(), '（无主题）'),
      sender: nonempty(from?.personalName, nonempty(from?.email, '发件人')),
      address: from?.email ?? '',
      time: row.decodeDate()?.toUtc().toIso8601String() ?? '',
      body: body,
      htmlBody: summary || body.trim().isNotEmpty
          ? ''
          : row.decodeTextHtmlPart() ?? '',
      to: row.to?.map((address) => address.email).toList() ?? [],
      cc: row.cc?.map((address) => address.email).toList() ?? [],
      replyTo:
          row
              .decodeHeaderMailAddressValue('Reply-To')
              ?.map((address) => address.email)
              .toList() ??
          [],
      messageId: row.decodeHeaderValue('Message-ID'),
      unread: !(row.flags?.contains(r'\Seen') ?? false),
      starred: row.flags?.contains(r'\Flagged') ?? false,
      sent: sent,
      summary: summary,
      external: ExternalMessageLocation(mailbox.path, mailbox.uidValidity!),
    );
  }

  Future<imap.MimeMessage> _fetch(
    imap.ImapClient incoming,
    MailMessage message,
    String fields,
  ) async {
    final result = await incoming.uidFetchMessage(message.id, fields);
    final row = result.messages
        .where((item) => item.uid == message.id)
        .firstOrNull;
    if (row == null) throw const MailError('找不到这封邮件，请刷新列表。', 404);
    return row;
  }

  @override
  Future<MailMessage> detail(MailMessage message) =>
      _run((client, incoming) async {
        final mailbox = await _selectMessage(client, message);
        final header = await _fetch(incoming, message, _headerFields);
        if ((header.size ?? _headerLimit + 1) > _headerLimit) {
          // Use part-aware IMAP fetching for larger messages.
          final structure = await _fetch(incoming, message, _structureFields);
          final row = await client.fetchMessageContents(
            structure,
            maxSize: _headerLimit,
            markAsSeen: false,
            includedInlineTypes: [imap.MediaToptype.text],
          );
          return _message(row, mailbox, sent: message.sent);
        }
        return _message(
          await _fetch(incoming, message, _detailsFields),
          mailbox,
          sent: message.sent,
        );
      });

  imap.MessageSequence _uid(MailMessage message) =>
      imap.MessageSequence.fromId(message.id, isUid: true);

  @override
  Future<void> markRead(MailMessage message, bool read) =>
      markReadMany([message], read);

  Future<void> markReadMany(List<MailMessage> messages, bool read) => _run((
    client,
    incoming,
  ) async {
    final folders = <(String, int), List<MailMessage>>{};
    for (final message in messages) {
      final ref = message.external;
      if (ref == null || message.id <= 0) throw const MailError('邮件编号无效。');
      folders.putIfAbsent((ref.folder, ref.uidValidity), () => []).add(message);
    }
    for (final group in folders.values) {
      await _selectMessage(client, group.first);
      final ids = group.map((message) => message.id).toSet().toList();
      for (var i = 0; i < ids.length; i += 50) {
        final sequence = imap.MessageSequence.fromIds(
          ids.skip(i).take(50).toList(),
          isUid: true,
        );
        if (read) {
          await incoming.uidMarkSeen(sequence);
        } else {
          await incoming.uidMarkUnseen(sequence);
        }
      }
    }
  });

  @override
  Future<void> setStar(MailMessage message, bool starred) =>
      _run((client, incoming) async {
        await _selectMessage(client, message);
        if (starred) {
          await incoming.uidMarkFlagged(_uid(message));
        } else {
          await incoming.uidMarkUnflagged(_uid(message));
        }
      });

  @override
  Future<void> delete(MailMessage message) => _run((client, incoming) async {
    await _selectMessage(client, message);
    final row = await _fetch(incoming, message, _headerFields);
    await client.deleteMessage(row);
  });

  @override
  Future<List<MailAttachment>> attachments(MailMessage message) =>
      _run((client, incoming) async {
        await _selectMessage(client, message);
        final row = await _fetch(incoming, message, _structureFields);
        return row
            .findContentInfo()
            .where((part) => _partId.hasMatch(part.fetchId))
            .map(
              (part) => MailAttachment(
                part.fetchId,
                attachmentName(nonempty(part.fileName, '附件')),
                attachmentType(nonempty(part.mediaType?.toString(), '')),
                part.size ?? 0,
              ),
            )
            .toList();
      });

  @override
  Future<Uint8List> download(MailMessage message, MailAttachment file) => _run((
    client,
    incoming,
  ) async {
    if (!_partId.hasMatch(file.id)) throw const MailError('附件编号无效。');
    await _selectMessage(client, message);
    final row = await _fetch(incoming, message, _structureFields);
    final info = row
        .findContentInfo()
        .where((part) => part.fetchId == file.id)
        .firstOrNull;
    if (info == null || info.size == null || info.size! > maxAttachmentBytes) {
      throw const MailError('附件不可用或超过 18 MB。');
    }
    final part = await client.fetchMessagePart(row, info.fetchId);
    final bytes = part.decodeContentBinary();
    if (bytes == null || bytes.length > maxAttachmentBytes) {
      throw const MailError('附件不可用或超过 18 MB。');
    }
    return bytes;
  });

  @override
  Future<void> send(OutgoingMail mail) => _run((client, incoming) async {
    final builder = imap.MessageBuilder.prepareMultipartMixedMessage()
      ..from = [imap.MailAddress(account.name, address)]
      ..to = mail.to.map((value) => imap.MailAddress('', value)).toList()
      ..cc = mail.cc.map((value) => imap.MailAddress('', value)).toList()
      ..subject = mail.subject.trim()
      ..addTextPlain(mail.body);
    final parent = mail.inReplyTo;
    if (parent != null && RegExp(r'^<[^<>\s\x00-\x1f]+>$').hasMatch(parent)) {
      builder.addHeader('In-Reply-To', parent);
      builder.addHeader('References', parent);
    }
    for (final file in mail.attachments) {
      builder.addBinary(
        file.bytes,
        imap.MediaType.fromText(attachmentType(file.type)),
        filename: attachmentName(file.name),
      );
    }
    final recipients = {
      ...mail.to,
      ...mail.cc,
      ...mail.bcc,
    }.map((value) => imap.MailAddress('', value)).toList();
    checkSession?.call();
    try {
      // Gmail and Outlook keep their own sent copies. Avoid adding duplicates.
      final serverCopiesSent =
          account.provider == MailProvider.gmail ||
          account.provider == MailProvider.outlook;
      await client.sendMessageBuilder(
        builder,
        recipients: recipients,
        appendToSent: !serverCopiesSent,
      );
    } on Exception {
      throw const MailError('暂未收到发信结果，请先查看「已发送」再决定是否重发。', null, true);
    }
  }, requireSessionOnReturn: false);
}
