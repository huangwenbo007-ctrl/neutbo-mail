import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:neutbo_mail/mail_api.dart';
import 'package:neutbo_mail/mail_store.dart';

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
  test('草稿按账号隔离并保留待确认的发信状态', () async {
    final device = MemoryMailDevice();
    final first = MailStore(device, 'server-A:user:1');
    final draft = MailDraft(
      mailbox: 'neutbo:1',
      subject: '邮件主题',
      body: '尚未确认',
      pendingSend: true,
    );
    await first.saveDraft(draft);
    expect(await MailStore(device, 'server-A:user:2').drafts(), isEmpty);
    expect(await MailStore(device, 'server-B:user:1').drafts(), isEmpty);
    final restored = (await MailStore(
      device,
      'server-A:user:1',
    ).drafts()).single;
    expect(restored.id, draft.id);
    expect(restored.body, '尚未确认');
    expect(restored.pendingSend, isTrue);
  });

  test('未读视图跨越全是已读的批次且保持分页位置', () async {
    var listRequests = 0;
    final api = MailApi(
      transport: (method, uri, auth, body) async {
        switch (uri.path) {
          case '/api/login':
            return {
              'code': 200,
              'data': {'token': 'fixture-session'},
            };
          case '/api/my/loginUserInfo':
            return profile;
          case '/api/email/list':
            expect(uri.queryParameters['full'], '0');
            final cursor = int.parse(uri.queryParameters['emailId']!);
            final first = cursor == 0 ? 300 : cursor - 1;
            final batch = listRequests++;
            return {
              'code': 200,
              'data': {
                'list': [
                  for (var i = 0; i < 50; i++)
                    {'emailId': first - i, 'unread': batch < 4 ? 1 : 0},
                ],
              },
            };
          default:
            throw StateError(uri.path);
        }
      },
    );
    final account = await api.signIn('demo@example.com', 'test-only');
    final first = await api.page(
      account,
      MailFolder.unread,
      null,
      const MailQuery(),
      all: false,
    );
    expect(first.rows, isEmpty);
    expect(first.next, '101');
    final second = await api.page(
      account,
      MailFolder.unread,
      first.next,
      const MailQuery(),
      all: false,
    );
    expect(second.rows.map((item) => item.id), [
      for (var id = 100; id > 80; id--) id,
    ]);
    expect(second.next, '81');
  });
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
