import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'mail_models.dart';
export 'mail_models.dart';

const origin = 'https://mail.neutbo.com';
const maxMailResponseBytes = 16 * 1024 * 1024;
const _expired = MailError('登录已失效，请重新登录。', 401);

typedef MailTransport = Future<Map<String, dynamic>> Function(
  String method,
  Uri uri,
  String? authorization,
  Map<String, dynamic>? body,
);

class MailApi {
  MailApi({MailTransport? transport, String server = origin})
    : server = checkedOrigin(server),
      _transport = transport ?? _nativeRequest;

  final Uri server;
  final MailTransport _transport;
  String? _token;
  MailAccount? _account;
  final _aliases = <int, MailAccount>{};
  int _generation = 0;
  int? _userId;
  static const pageSize = 20;
  static final _proof = RegExp(r'^[0-9a-f]{64}$');

  bool get signedIn => _account != null && _token != null;
  String? get session => signedIn ? _token : null;
  String get storageOwner =>
      _userId != null ? 'user:$_userId' : 'account:${_account?.id}';

  static Uri checkedOrigin(String value) {
    final uri = Uri.parse(value);
    if (uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('邮箱服务器必须使用 HTTPS 域名。');
    }
    return Uri(scheme: 'https', host: uri.host);
  }

  Uri endpoint(String path, [Map<String, String>? query]) =>
      server.replace(path: '/api/$path', queryParameters: query);

  Future<dynamic> _call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool includeToken = true,
  }) async {
    final generation = _generation;
    final token = includeToken ? _token : null;
    if (includeToken && token == null) throw _expired;
    late final Map<String, dynamic> envelope;
    try {
      envelope = await _transport(method, endpoint(path, query), token, body);
    } on MailError catch (error) {
      if (_generation != generation) throw _expired;
      if (includeToken && error.code == 401) {
        clear();
        throw _expired;
      }
      rethrow;
    }
    if (_generation != generation) throw _expired;
    final code = envelope['code'];
    if (code == 401 && includeToken) {
      clear();
      throw _expired;
    }
    if (code != 200) {
      final raw = envelope['message'];
      throw MailError(
        raw is String && raw.trim().isNotEmpty ? raw : '请求未成功，请稍后再试。',
        code is int ? code : null,
        code is! int || code >= 500,
      );
    }
    return envelope['data'];
  }

  Future<MailAccount> signIn(String email, String password) async {
    clear();
    final generation = _generation;
    final data = await _call(
      'POST',
      'login',
      includeToken: false,
      body: {'email': email, 'password': password},
    );
    return _loadAccount(_sessionToken(data), generation, email);
  }

  Future<MailAccount> restore(String token) {
    clear();
    return _loadAccount(token, _generation, '');
  }

  static String _sessionToken(Object? data) {
    final token = data is Map ? data['token'] : null;
    if (token is! String || token.isEmpty) {
      throw const MailError('服务器没有返回登录凭证。');
    }
    return token;
  }

  Future<MailAccount> _loadAccount(
    String token,
    int generation,
    String email,
  ) async {
    if (_generation != generation) throw _expired;
    _token = token;
    try {
      final profile = await _call('GET', 'my/loginUserInfo');
      final account = MailAccount.fromRow(
        profile is Map ? profile['account'] : null,
        fallbackEmail: email,
      );
      if (account == null) throw const MailError('这个账号暂时没有可用的邮箱。');
      if (profile is Map && profile['userId'] is int) {
        _userId = profile['userId'] as int;
      }
      _account = account;
      _aliases[account.id] = account;
      return account;
    } catch (_) {
      if (_generation == generation) clear();
      rethrow;
    }
  }

  Future<MailAccount> signInWithGoogle(
    Future<void> Function(Uri uri) openBrowser,
    Future<void> cancelled,
  ) async {
    clear();
    final generation = _generation;
    const unavailable = MailError('当前邮箱服务器还没有启用客户端 Google 登录。', 503);
    final dynamic status;
    try {
      status = await _call('GET', 'oauth/desktop/status', includeToken: false);
    } on MailError catch (error) {
      if (error.code == 404) throw unavailable;
      rethrow;
    }
    if (status is! Map || status['enabled'] != true) throw unavailable;
    if (_generation != generation) throw _expired;

    final state = _randomProof();
    final verifier = _randomProof();
    final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    listener.idleTimeout = const Duration(seconds: 8);
    final callback = Completer<String>();
    listener.listen(
      (request) async {
        final match =
            request.method == 'GET' &&
            request.uri.path == '/' &&
            request.uri.queryParameters['state'] == state;
        final code = request.uri.queryParameters['code'];
        final error = request.uri.queryParameters['error'];
        request.response.headers
          ..contentType = ContentType('text', 'plain', charset: 'utf-8')
          ..set('Cache-Control', 'no-store')
          ..set('Referrer-Policy', 'no-referrer');
        request.response.statusCode = match ? 200 : 400;
        request.response.write(match ? '请返回 Neutbo Mail 查看登录结果。' : '登录请求无效。');
        if (match && !callback.isCompleted) {
          if (code != null && _proof.hasMatch(code) && error == null) {
            callback.complete(code);
          } else {
            callback.completeError(
              MailError(switch (error) {
                'bind_required' => '请先在 Neutbo Mail 网页完成一次 Google 登录和邮箱绑定。',
                'access_denied' => '已取消 Google 登录。',
                _ => 'Google 登录未完成，请重试。',
              }),
            );
          }
        }
        try {
          await request.response.close();
        } on IOException {
          // The app may have closed the listener after receiving the result.
        }
      },
      onError: (Object error, StackTrace _) {
        if (!callback.isCompleted) {
          callback.completeError(const MailError('本机无法接收浏览器登录结果。'));
        }
      },
    );

    final pendingCode =
        Future.any<String>([
          callback.future,
          cancelled.then<String>(
            (_) => throw const MailError('已取消 Google 登录。'),
          ),
        ]).timeout(
          const Duration(minutes: 5),
          onTimeout: () => throw const MailError('等待 Google 登录超时，请重试。'),
        );
    unawaited(pendingCode.then<void>((_) {}, onError: (Object _) {}));
    try {
      await openBrowser(
        endpoint('oauth/desktop/google/start', {
          'port': '${listener.port}',
          'state': state,
          'challenge': sha256.convert(ascii.encode(verifier)).toString(),
        }),
      );
      final code = await pendingCode;
      if (_generation != generation) throw _expired;
      final result = await _call(
        'POST',
        'oauth/desktop/exchange',
        includeToken: false,
        body: {'code': code, 'verifier': verifier},
      );
      return await _loadAccount(_sessionToken(result), generation, '');
    } finally {
      if (!callback.isCompleted) {
        callback.completeError(const MailError('登录已结束。'));
      }
      await listener.close(force: true);
    }
  }

  static String _randomProof() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<List<MailAccount>> aliases() async {
    if (!signedIn) throw _expired;
    final loaded = <int, MailAccount>{_account!.id: _account!};
    final query = <String, String>{'size': '30'};
    while (true) {
      final data = await _call('GET', 'account/list', query: query);
      if (data is! List) throw const MailError('邮箱账号响应格式不正确。');
      for (final row in data) {
        final account = MailAccount.fromRow(row);
        if (account != null && account.email.isNotEmpty) {
          loaded[account.id] = _aliases[account.id] ?? account;
        }
      }
      final last = data.isEmpty ? null : data.last;
      if (data.length < 30 ||
          last is! Map ||
          last['sort'] is! int ||
          last['accountId'] is! int ||
          query['accountId'] == '${last['accountId']}') {
        break;
      }
      query
        ..['accountId'] = '${last['accountId']}'
        ..['lastSort'] = '${last['sort']}';
    }
    _aliases.addAll(loaded);
    return loaded.values.toList();
  }

  void _checkAccount(MailAccount account) {
    if (!signedIn ||
        !identical(account, _aliases[account.id]) &&
            !identical(account, _account)) {
      throw _expired;
    }
  }

  Future<List<MailMessage>> inbox(MailAccount account, {int before = 0}) async {
    _checkAccount(account);
    return _list(
      account,
      before: before,
      all: account.allReceive == 1,
      full: true,
    );
  }

  Future<List<MailMessage>> _list(
    MailAccount account, {
    required int before,
    required bool all,
    MailQuery query = const MailQuery(),
    int size = pageSize,
    bool sent = false,
    bool full = false,
    bool starred = false,
  }) async {
    final keywords = query.text.trim();
    final data = await _call(
      'GET',
      starred ? 'star/list' : 'email/list',
      query: {
        'accountId': '${account.id}',
        'allReceive': all ? '1' : '0',
        'emailId': '$before',
        'size': '$size',
        if (!starred) 'type': sent ? '1' : '0',
        if (!starred) 'timeSort': '0',
        'full': full ? '1' : '0',
        if (keywords.isNotEmpty) 'searchType': query.field.parameter,
        if (keywords.isNotEmpty) 'text': keywords,
      },
    );
    if (data is! Map || data['list'] is! List) {
      throw const MailError('邮件列表响应格式不正确。');
    }
    if (starred && data['scoped'] != true && (!all || keywords.isNotEmpty)) {
      throw const MailError('当前服务器只支持查看全部账号的星标。');
    }
    return (data['list'] as List)
        .whereType<Map<String, dynamic>>()
        .where((row) => row['emailId'] is int && row['emailId'] > 0)
        .map((row) => MailMessage(row)..summary = !full)
        .toList();
  }

  Future<MailPage> page(
    MailAccount account,
    MailFolder folder,
    String? cursor,
    MailQuery query, {
    required bool all,
  }) async {
    _checkAccount(account);
    var before = int.tryParse(cursor ?? '') ?? 0;
    if (folder != MailFolder.unread) {
      final rows = await _list(
        account,
        before: before,
        all: all,
        query: query,
        sent: folder == MailFolder.sent,
        starred: folder == MailFolder.starred,
      );
      return MailPage(rows, rows.length < pageSize ? null : '${rows.last.id}');
    }

    // Advance even through batches containing only read messages.
    final unread = <MailMessage>[];
    for (var batch = 0; batch < 4; batch++) {
      final rows = await _list(
        account,
        before: before,
        all: all,
        query: query,
        size: 50,
      );
      if (rows.isEmpty || (before > 0 && rows.last.id >= before)) {
        return MailPage(unread, null);
      }
      for (final row in rows) {
        if (!row.unread) continue;
        unread.add(row);
        if (unread.length == pageSize) return MailPage(unread, '${row.id}');
      }
      if (rows.length < 50) return MailPage(unread, null);
      before = rows.last.id;
    }
    return MailPage(unread, '$before');
  }

  Future<MailMessage> detail(
    MailAccount account,
    MailMessage message, {
    required bool all,
  }) async {
    _checkAccount(account);
    if (!message.summary) return message;
    final rows = await _list(
      account,
      before: message.id + 1,
      all: all,
      sent: message.sent,
      full: true,
      size: 1,
    );
    if (rows.isEmpty || rows.first.id != message.id) {
      throw const MailError('找不到这封邮件，请刷新列表。', 404);
    }
    return rows.first;
  }

  Future<void> setStar(MailMessage message, bool starred) async {
    await _call(
      starred ? 'POST' : 'DELETE',
      starred ? 'star/add' : 'star/cancel',
      query: starred ? null : {'emailId': '${message.id}'},
      body: starred ? {'emailId': message.id} : null,
    );
  }

  Future<void> setRead(Iterable<MailMessage> messages, bool read) async {
    final ids = messages.map((message) => message.id).toSet().toList();
    for (var offset = 0; offset < ids.length; offset += 50) {
      await _call(
        'PUT',
        read ? 'email/read' : 'email/unread',
        body: {'emailIds': ids.skip(offset).take(50).toList()},
      );
    }
  }

  Future<void> delete(MailMessage message) async {
    await _call('DELETE', 'email/delete', query: {'emailIds': '${message.id}'});
  }

  Future<List<MailAttachment>> attachments(MailMessage message) async {
    final data = await _call(
      'GET',
      'email/attList',
      query: {'emailId': '${message.id}'},
    );
    if (data is! List) throw const MailError('附件列表响应格式不正确。');
    return data
        .whereType<Map<String, dynamic>>()
        .where((file) => file['attId'] is int && file['attId'] > 0)
        .map(
          (file) => MailAttachment(
            '${file['attId']}',
            attachmentName(nonempty(file['filename'], '附件')),
            attachmentType(nonempty(file['mimeType'], '')),
            file['size'] is int ? file['size'] as int : 0,
          ),
        )
        .toList();
  }

  Future<Uint8List> download(MailMessage message, MailAttachment file) async {
    final token = _token;
    if (!signedIn || token == null) throw _expired;
    if (file.size > maxAttachmentBytes) {
      throw const MailError('附件超过 18 MB，请在网页版下载。');
    }
    final generation = _generation;
    try {
      final bytes = await _request(
        'GET',
        endpoint('email/attachment', {
          'emailId': '${message.id}',
          'attId': file.id,
        }),
        token,
        null,
        binary: true,
      );
      if (generation != _generation) throw _expired;
      return bytes;
    } on MailError catch (error) {
      if (generation != _generation) throw _expired;
      if (error.code == 401) clear();
      if (error.code == 404) {
        throw const MailError('附件已不可用，或当前服务器尚未启用安全下载。', 404);
      }
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> externalAccounts() async {
    final data = await _call('GET', 'my/external-mailboxes');
    if (data is! List) throw const MailError('外部邮箱配置格式不正确。');
    return data.whereType<Map<String, dynamic>>().toList();
  }

  Future<Map<String, dynamic>> saveExternalAccount(
    String provider,
    String email,
    String name,
  ) async {
    final data = await _call(
      'PUT',
      'my/external-mailboxes',
      body: {'provider': provider, 'email': email, 'name': name},
    );
    if (data is! Map<String, dynamic>) throw const MailError('服务器没有返回外部邮箱配置。');
    return data;
  }

  Future<void> removeExternalAccount(String id) async {
    if (!RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(id)) {
      throw const MailError('邮箱配置无效。');
    }
    await _call('DELETE', 'my/external-mailboxes/$id');
  }

  // Preserve the single-address caller contract.
  Future<void> send(
    MailAccount account,
    String recipient,
    String subject,
    String message,
  ) async {
    _checkAccount(account);
    if (!validMailAddress(recipient.trim())) {
      throw const MailError('请输入一个有效的收件邮箱。');
    }
    await sendMail(
      account,
      OutgoingMail(
        to: [recipient.trim()],
        cc: [],
        bcc: [],
        subject: subject,
        body: message,
      ),
    );
  }

  Future<void> sendMail(MailAccount account, OutgoingMail mail) async {
    _checkAccount(account);
    final html = const HtmlEscape()
        .convert(mail.body)
        .replaceAll(RegExp(r'\r\n?|\n'), '<br>');
    try {
      await _call(
        'POST',
        'email/send',
        body: {
          'accountId': account.id,
          'name': account.name,
          'receiveEmail': mail.to,
          'ccEmail': mail.cc,
          'bccEmail': mail.bcc,
          'subject': mail.subject.trim(),
          'content': '<div>$html</div>',
          'text': mail.body,
          'sendType': mail.sendType,
          'emailId': mail.replyId,
          'manyType': 'together',
          'attachments': mail.attachments
              .map(
                (file) => {
                  'filename': attachmentName(file.name),
                  'content': base64Encode(file.bytes),
                  'contentType': attachmentType(file.type),
                  'type': attachmentType(file.type),
                  'size': file.bytes.length,
                },
              )
              .toList(),
        },
      );
    } on MailError catch (error) {
      if (error.deliveryUnknown) {
        throw const MailError('未收到发信结果。请先查看「已发送」，再决定是否重发。', null, true);
      }
      rethrow;
    }
  }

  void clear() {
    _generation++;
    _token = null;
    _account = null;
    _userId = null;
    _aliases.clear();
  }

  Future<void> logout() async {
    final generation = _generation;
    try {
      if (signedIn) await _call('DELETE', 'logout');
    } finally {
      if (_generation == generation) clear();
    }
  }

  static Future<Map<String, dynamic>> _nativeRequest(
    String method,
    Uri uri,
    String? token,
    Map<String, dynamic>? body,
  ) async {
    final bytes = await _request(method, uri, token, body);
    return readMailEnvelope(Stream.value(bytes), declaredLength: bytes.length);
  }

  static Future<Uint8List> _request(
    String method,
    Uri uri,
    String? token,
    Map<String, dynamic>? body, {
    bool binary = false,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..findProxy = (_) => 'DIRECT';

    Future<Uint8List> requestBytes() async {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      request.headers.set(
        'Accept',
        binary ? 'application/octet-stream' : 'application/json',
      );
      request.headers.set('Accept-Language', 'zh');
      if (token != null) request.headers.set('Authorization', token);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(jsonEncode(body)));
      }
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw MailError(
          '邮箱服务暂时不可用（${response.statusCode}）。',
          response.statusCode,
          response.statusCode >= 500 || response.statusCode < 400,
        );
      }
      final length = response.contentLength;
      final type = response.headers.contentType;
      if (binary && type?.mimeType != 'application/octet-stream') {
        if (type?.mimeType == 'application/json') {
          final envelope = await readMailEnvelope(
            response,
            declaredLength: length,
            maxBytes: 65536,
          );
          final code = envelope['code'];
          throw MailError('附件暂时无法下载。', code is int ? code : null);
        }
        throw const MailError('当前服务器没有返回附件。', 404);
      }
      final maxBytes = binary ? maxAttachmentBytes : maxMailResponseBytes;
      const tooLarge = MailError('邮件或附件超过读取上限，请使用网页版查看。', null, true);
      if (length > maxBytes) throw tooLarge;
      final output = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (output.length + chunk.length > maxBytes) throw tooLarge;
        output.add(chunk);
      }
      return output.takeBytes();
    }

    final files = body?['attachments'];
    try {
      return await requestBytes().timeout(
        Duration(
          seconds: binary || files is List && files.isNotEmpty ? 65 : 22,
        ),
        onTimeout: () => throw const MailError('请求超时，请检查网络后再试。', null, true),
      );
    } on SocketException {
      throw const MailError('连不上邮件服务器，请检查网络。', null, true);
    } on TlsException {
      throw const MailError('无法建立安全连接，请检查网络。');
    } on HttpException {
      throw const MailError('网络连接意外中断。', null, true);
    } finally {
      client.close(force: true);
    }
  }
}

Future<Map<String, dynamic>> readMailEnvelope(
  Stream<List<int>> response, {
  required int declaredLength,
  int maxBytes = maxMailResponseBytes,
}) async {
  const tooLarge = MailError('邮件响应太大，请使用网页版查看。', null, true);
  if (declaredLength > maxBytes) throw tooLarge;
  var received = 0;
  final chunks = response.map((chunk) {
    received += chunk.length;
    if (received > maxBytes) throw tooLarge;
    return chunk;
  });
  try {
    final decoded = jsonDecode(await utf8.decoder.bind(chunks).join());
    if (decoded is Map<String, dynamic>) return decoded;
  } on FormatException {
    throw const MailError('服务器没有返回可读取的数据。', null, true);
  }
  throw const MailError('无法读取服务器响应。', null, true);
}

class NeutboMailbox implements MailboxClient {
  NeutboMailbox(this.api, this.account, {this.all = false});
  final MailApi api;
  final MailAccount account;
  final bool all;

  @override
  String get key => 'neutbo:${account.id}';
  @override
  String get address => account.email;
  @override
  String get label => account.email;
  @override
  Future<MailPage> page(MailFolder folder, String? cursor, MailQuery query) =>
      api.page(account, folder, cursor, query, all: all);
  @override
  Future<MailMessage> detail(MailMessage message) =>
      api.detail(account, message, all: all);
  @override
  Future<void> markRead(MailMessage message, bool read) {
    api._checkAccount(account);
    return api.setRead([message], read);
  }

  @override
  Future<void> setStar(MailMessage message, bool starred) {
    api._checkAccount(account);
    return api.setStar(message, starred);
  }

  @override
  Future<void> delete(MailMessage message) {
    api._checkAccount(account);
    return api.delete(message);
  }

  @override
  Future<List<MailAttachment>> attachments(MailMessage message) {
    api._checkAccount(account);
    return api.attachments(message);
  }

  @override
  Future<Uint8List> download(MailMessage message, MailAttachment file) {
    api._checkAccount(account);
    return api.download(message, file);
  }

  @override
  Future<void> send(OutgoingMail mail) => api.sendMail(account, mail);
}
