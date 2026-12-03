import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:neutbo_mail/mail_api.dart';

const profile = {
  'code': 200,
  'data': {
    'account': {'accountId': 1},
  },
};
const inbox = {
  'code': 200,
  'data': {'list': <Map<String, dynamic>>[]},
};

void main() {
  test('旧请求完成后不会影响新会话', () async {
    final old = Completer<Map<String, dynamic>>();
    final api = MailApi(
      transport: (method, uri, auth, body) async {
        if (uri.path == '/api/login') {
          return {
            'code': 200,
            'data': {'token': body!['email']},
          };
        }
        if (uri.path == '/api/my/loginUserInfo') return profile;
        return auth == 'old@example.com' ? old.future : inbox;
      },
    );
    final first = await api.signIn('old@example.com', 'test-only');
    final pending = api.inbox(first);
    final rejection = expectLater(pending, throwsA(isA<MailError>()));
    final second = await api.signIn('new@example.com', 'test-only');
    old.complete({'code': 401});
    await rejection;
    expect(await api.inbox(second), isEmpty);
    await expectLater(api.inbox(first), throwsA(isA<MailError>()));
  });

  test('HTTP 401 使会话失效，下一次调用不联网', () async {
    var calls = 0;
    final api = MailApi(
      transport: (method, uri, auth, body) async {
        calls++;
        if (uri.path == '/api/login') {
          return {
            'code': 200,
            'data': {'token': 'session'},
          };
        }
        if (uri.path == '/api/my/loginUserInfo') return profile;
        throw const MailError('会话失效', 401);
      },
    );
    final account = await api.signIn('demo@example.com', 'test-only');
    await expectLater(api.inbox(account), throwsA(isA<MailError>()));
    await expectLater(api.inbox(account), throwsA(isA<MailError>()));
    expect(calls, 3);
  });

  test('发信连接中断后仅提示检查，不重复发送', () async {
    var attempts = 0;
    final api = MailApi(
      transport: (method, uri, auth, body) async {
        if (uri.path == '/api/login') {
          return {
            'code': 200,
            'data': {'token': 'session'},
          };
        }
        if (uri.path == '/api/my/loginUserInfo') return profile;
        attempts++;
        throw const MailError('连接中断', null, true);
      },
    );
    final account = await api.signIn('demo@example.com', 'test-only');
    await expectLater(
      api.send(account, 'test@example.com', '主题', '正文'),
      throwsA(
        isA<MailError>().having((e) => e.message, 'message', contains('已发送')),
      ),
    );
    expect(attempts, 1);
  });

  test('正常响应可读，超过声明或读取上限时停止', () async {
    final wire = utf8.encode('{"code":200}');
    expect(
      await readMailEnvelope(
        Stream.value(wire),
        declaredLength: wire.length,
        maxBytes: 32,
      ),
      {'code': 200},
    );
    await expectLater(
      readMailEnvelope(
        Stream.value(wire),
        declaredLength: wire.length,
        maxBytes: 4,
      ),
      throwsA(isA<MailError>()),
    );
    await expectLater(
      readMailEnvelope(
        Stream.fromIterable([wire.sublist(0, 4), wire.sublist(4)]),
        declaredLength: -1,
        maxBytes: 6,
      ),
      throwsA(isA<MailError>()),
    );
  });
}
