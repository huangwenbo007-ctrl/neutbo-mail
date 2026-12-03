// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neutbo_mail/mail_api.dart';
import 'package:neutbo_mail/main.dart';

void main() {
  testWidgets('登录、获取收件箱、读信、取消发信、确认发信、退出', (tester) async {
    var sent = 0;
    final api = MailApi(
      transport: (method, uri, auth, data) async {
        expect(uri.scheme, 'https');
        expect(uri.host, 'mail.neutbo.com');
        switch (uri.path) {
          case '/api/login':
            expect(method, 'POST');
            expect(auth, isNull);
            expect(data, {
              'email': 'demo@example.com',
              'password': 'test-only',
            });
            return {
              'code': 200,
              'data': {'token': 'example-session'},
            };
          case '/api/my/loginUserInfo':
            expect(auth, 'example-session');
            return {
              'code': 200,
              'data': {
                'account': {
                  'accountId': 7,
                  'email': 'demo@example.com',
                  'name': '演示',
                  'allReceive': 1,
                },
              },
            };
          case '/api/account/list':
          case '/api/my/external-mailboxes':
          case '/api/email/attList':
            return {'code': 200, 'data': <Object>[]};
          case '/api/email/read':
          case '/api/logout':
            return {'code': 200};
          case '/api/email/list':
            expect(auth, 'example-session');
            expect(uri.queryParameters['accountId'], '7');
            expect(
              uri.queryParameters['full'],
              uri.queryParameters['emailId'] == '0' ? '0' : '1',
            );
            return {
              'code': 200,
              'data': {
                'list': [
                  {
                    'emailId': 21,
                    'subject': '欢迎使用',
                    'sendEmail': 'hello@example.com',
                    'text': '这是一封测试邮件',
                    'listText': '欢迎',
                    'unread': 0,
                  },
                ],
              },
            };
          case '/api/email/send':
            expect(method, 'POST');
            expect(auth, 'example-session');
            expect(data?['receiveEmail'], ['test@example.com']);
            expect(data?['text'], '测试 <内容>');
            expect(data?['content'], '<div>测试 &lt;内容&gt;</div>');
            sent++;
            return {'code': 200};
          default:
            throw StateError(uri.path);
        }
      },
    );
    await tester.pumpWidget(NeutboMailApp(api: api));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField).at(0),
      'demo@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'test-only');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.text('收件箱'), findsOneWidget);
    await tester.tap(find.text('欢迎使用'));
    await tester.pumpAndSettle();
    expect(find.text('这是一封测试邮件'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('写邮件'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'test@example.com');
    await tester.enterText(find.byType(TextField).at(1), '主题');
    await tester.enterText(find.byType(TextField).at(2), '测试 <内容>');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.ensureVisible(find.text('发送'));
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(sent, 0);
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认发送'));
    await tester.pumpAndSettle();
    expect(sent, 1);
    expect(find.text('邮件已提交发送'), findsOneWidget);
    await tester.tap(find.byTooltip('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('登录'), findsOneWidget);
  });

  test('拒绝无效收件人，且失效会话不会继续发送令牌', () async {
    final seen = <String?>[];
    final api = MailApi(
      transport: (method, uri, auth, data) async {
        seen.add(auth);
        if (uri.path == '/api/login') {
          return {
            'code': 200,
            'data': {'token': 'session'},
          };
        }
        if (uri.path == '/api/my/loginUserInfo') {
          return {
            'code': 200,
            'data': {
              'account': {'accountId': 1, 'email': 'demo@example.com'},
            },
          };
        }
        return {'code': 401, 'message': '登录已过期'};
      },
    );
    final account = await api.signIn('demo@example.com', 'test-only');
    await expectLater(
      api.send(account, 'a@example.com,b@example.com', '主题', '正文'),
      throwsA(isA<MailError>()),
    );
    expect(seen, [null, 'session']);
    await expectLater(api.inbox(account), throwsA(isA<MailError>()));
    await expectLater(api.inbox(account), throwsA(isA<MailError>()));
    expect(seen, [null, 'session', 'session']);
  });
}
