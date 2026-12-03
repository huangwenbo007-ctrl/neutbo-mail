import 'dart:convert';
import 'dart:io';

const origin = 'https://mail.neutbo.com';
const maxMailResponseBytes = 16 * 1024 * 1024;

class MailError implements Exception {
  const MailError(this.message, [this.code, this.deliveryUnknown = false]);
  final String message;
  final int? code;
  final bool deliveryUnknown;
  @override
  String toString() => message;
}

class MailAccount {
  const MailAccount(this.id, this.email, this.name, this.allReceive);
  final int id, allReceive;
  final String email, name;
}

class MailMessage {
  MailMessage(Map<String, dynamic> row)
    : id = row['emailId'] as int,
      subject = _nonempty(row['subject'], '（无主题）'),
      sender = _nonempty(row['name'], _nonempty(row['sendEmail'], '发件人')),
      address = _nonempty(row['sendEmail'], ''),
      body = _nonempty(row['text'], ''),
      time = _nonempty(row['createTime'], ''),
      preview = _nonempty(row['listText'], ''),
      unread = row['unread'] == 0;
  final int id;
  final String subject, sender, address, body, time, preview;
  final bool unread;
  static String _nonempty(Object? value, String fallback) =>
      value is String && value.trim().isNotEmpty ? value : fallback;
}

typedef MailTransport = Future<Map<String, dynamic>> Function(
  String method,
  Uri uri,
  String? authorization,
  Map<String, dynamic>? body,
);

class MailApi {
  MailApi({MailTransport? transport})
    : _transport = transport ?? _nativeRequest;
  final MailTransport _transport;
  String? _token;
  MailAccount? _account;
  int _generation = 0;
  static const _expired = MailError('登录已失效，请重新登录。', 401);
  static const pageSize = 20;

  Future<dynamic> _call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool includeToken = true,
  }) async {
    final uri = Uri.parse('$origin/api/$path').replace(queryParameters: query);
    final generation = _generation;
    final token = includeToken ? _token : null;
    if (includeToken && token == null) throw _expired;
    late final Map<String, dynamic> envelope;
    try {
      envelope = await _transport(method, uri, token, body);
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
    if (_generation != generation) throw _expired;
    final token = data is Map ? data['token'] : null;
    if (token is! String || token.isEmpty) {
      throw const MailError('服务器没有返回登录凭证。');
    }
    _token = token;
    try {
      final profile = await _call('GET', 'my/loginUserInfo');
      if (_generation != generation) throw _expired;
      final account = profile is Map ? profile['account'] : null;
      if (account is! Map ||
          account['accountId'] is! int ||
          (account['accountId'] as int) <= 0) {
        throw const MailError('这个账号暂时没有可用的邮箱。');
      }
      final authenticated = MailAccount(
        account['accountId'] as int,
        (account['email'] ?? email).toString(),
        (account['name'] ?? '').toString(),
        account['allReceive'] is int ? account['allReceive'] as int : 0,
      );
      _account = authenticated;
      return authenticated;
    } catch (_) {
      if (_generation == generation) clear();
      rethrow;
    }
  }

  Future<List<MailMessage>> inbox(MailAccount account, {int before = 0}) async {
    if (!identical(account, _account)) throw _expired;
    final data = await _call(
      'GET',
      'email/list',
      query: {
        'accountId': '${account.id}',
        'allReceive': '${account.allReceive}',
        'emailId': '$before',
        'size': '$pageSize',
        'type': '0',
        'timeSort': '0',
        'full': '1',
      },
    );
    if (data is! Map || data['list'] is! List) {
      throw const MailError('收件箱响应格式不正确。');
    }
    return (data['list'] as List)
        .whereType<Map<String, dynamic>>()
        .where((row) => row['emailId'] is int)
        .map(MailMessage.new)
        .toList();
  }

  Future<void> send(
    MailAccount account,
    String recipient,
    String subject,
    String message,
  ) async {
    if (!identical(account, _account)) throw _expired;
    final to = recipient.trim();
    if (!RegExp(r'^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$').hasMatch(to)) {
      throw const MailError('请输入一个有效的收件邮箱。');
    }
    final html = const HtmlEscape()
        .convert(message)
        .replaceAll(RegExp(r'\r\n?|\n'), '<br>');
    if (subject.contains(RegExp(r'[\r\n]')) || subject.length > 255) {
      throw const MailError('主题必须为单行，最多 255 个字符。');
    }
    try {
      await _call(
        'POST',
        'email/send',
        body: {
          'accountId': account.id,
          'name': account.name,
          'receiveEmail': [to],
          'ccEmail': <String>[],
          'bccEmail': <String>[],
          'subject': subject.trim(),
          'content': '<div>$html</div>',
          'text': message,
          'sendType': '',
          'emailId': 0,
          'manyType': 'together',
          'attachments': <Object>[],
        },
      );
    } on MailError catch (error) {
      if (error.deliveryUnknown) {
        throw const MailError('未收到发信结果。请先到网页版「已发送」确认，再决定是否重发。', null, true);
      }
      rethrow;
    }
  }

  void clear() {
    _generation++;
    _token = null;
    _account = null;
  }

  static Future<Map<String, dynamic>> _nativeRequest(
    String method,
    Uri uri,
    String? token,
    Map<String, dynamic>? body,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    Future<Map<String, dynamic>> send() async {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      request.headers.set('Accept', 'application/json');
      request.headers.set('Accept-Language', 'zh');
      if (token != null) request.headers.set('Authorization', token);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw MailError(
          '邮箱服务暂时不可用（${response.statusCode}）。',
          response.statusCode,
          response.statusCode >= 500,
        );
      }
      return readMailEnvelope(response, declaredLength: response.contentLength);
    }

    try {
      return await send().timeout(
        const Duration(seconds: 22),
        onTimeout: () => throw const MailError('请求超时，请检查网络后再试。', null, true),
      );
    } on SocketException {
      throw const MailError('连不上邮件服务器，请检查网络。', null, true);
    } on TlsException {
      throw const MailError('无法建立安全连接，请检查网络。');
    } on HttpException {
      throw const MailError('网络连接意外中断。', null, true);
    } on FormatException {
      throw const MailError('服务器没有返回可读取的数据。', null, true);
    } finally {
      client.close(force: true);
    }
  }
}

// Check both the declared length and the decoded stream size.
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
  final decoded = jsonDecode(await utf8.decoder.bind(chunks).join());
  if (decoded is! Map<String, dynamic>) {
    throw const MailError('无法读取服务器响应。', null, true);
  }
  return decoded;
}
