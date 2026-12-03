import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

enum MailFolder {
  inbox('收件箱'),
  unread('未读'),
  sent('已发送'),
  starred('星标'),
  drafts('草稿');

  const MailFolder(this.label);
  final String label;
}

enum MailSearchField {
  subject('主题', 'subject'),
  sender('发件地址', 'senderAddress'),
  body('正文', 'content'),
  recipient('收件地址', 'recipientAddress');

  const MailSearchField(this.label, this.parameter);
  final String label, parameter;
}

class MailQuery {
  const MailQuery([this.text = '', this.field = MailSearchField.subject]);
  final String text;
  final MailSearchField field;
}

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

  static MailAccount? fromRow(Object? row, {String fallbackEmail = ''}) {
    if (row is! Map || row['accountId'] is! int || row['accountId'] <= 0) {
      return null;
    }
    return MailAccount(
      row['accountId'] as int,
      nonempty(row['email'], fallbackEmail),
      nonempty(row['name'], ''),
      row['allReceive'] == 1 ? 1 : 0,
    );
  }
}

class ExternalMessageLocation {
  const ExternalMessageLocation(this.folder, this.uidValidity);
  final String folder;
  final int uidValidity;
}

class MailMessage {
  MailMessage(Map<String, dynamic> row)
    : this.values(
        id: row['emailId'] as int,
        accountId: row['accountId'] is int ? row['accountId'] as int : 0,
        subject: nonempty(row['subject'], '（无主题）'),
        sender: nonempty(row['name'], nonempty(row['sendEmail'], '发件人')),
        address: nonempty(row['sendEmail'], ''),
        body: nonempty(row['text'], ''),
        htmlBody: nonempty(row['content'], ''),
        time: nonempty(row['createTime'], ''),
        preview: nonempty(row['listText'], ''),
        unread: row['unread'] == 0,
        starred: row['isStar'] == 1,
        sent: row['type'] == 1,
        to: readAddresses(row['recipient'] ?? row['toEmail']),
        cc: readAddresses(row['cc']),
      );

  MailMessage.values({
    required this.id,
    this.accountId = 0,
    required this.subject,
    required this.sender,
    required this.address,
    required this.time,
    this.body = '',
    this.htmlBody = '',
    this.preview = '',
    this.to = const [],
    this.cc = const [],
    this.replyTo = const [],
    this.messageId,
    this.unread = false,
    this.starred = false,
    this.sent = false,
    this.summary = false,
    this.external,
  });

  final int id, accountId;
  final String subject, sender, address, body, htmlBody, time, preview;
  final List<String> to, cc, replyTo;
  final String? messageId;
  final bool sent;
  final ExternalMessageLocation? external;
  bool unread, starred, summary;

  late final String plainBody = _plainBody();

  String _plainBody() {
    if (body.trim().isNotEmpty || htmlBody.isEmpty) return body;
    final document = html.parse(htmlBody);
    for (final hidden in document.querySelectorAll(
      'script, style, head, template',
    )) {
      hidden.remove();
    }
    for (final lineBreak in document.querySelectorAll('br')) {
      lineBreak.replaceWith(dom.Text('\n'));
    }
    for (final paragraph in document.querySelectorAll('p, blockquote, li')) {
      paragraph.append(dom.Text('\n'));
    }
    return document.body?.text.trim() ?? '';
  }

  DateTime get timestamp {
    final parsed = DateTime.tryParse(time);
    if (parsed == null) {
      return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
    // Cloud Mail stores SQLite's UTC time without an offset.
    return time.contains(' ') && !parsed.isUtc
        ? DateTime.tryParse('${time}Z') ?? parsed
        : parsed;
  }
}

String nonempty(Object? value, String fallback) =>
    value is String && value.trim().isNotEmpty ? value : fallback;

final _emailPattern = RegExp(
  r'^[^\s@,;<>\x00-\x1f\x7f]+@[^\s@,;<>\x00-\x1f\x7f]+\.[^\s@,;<>\x00-\x1f\x7f]+$',
);
bool validMailAddress(String address) =>
    address.length <= 254 && _emailPattern.hasMatch(address);

List<String> readAddresses(Object? value) {
  if (value is List) {
    return value.expand(readAddresses).toList();
  }
  if (value is Map) return readAddresses(value['address'] ?? value['email']);
  if (value is! String || value.isEmpty) return const [];
  if (value.startsWith('[')) {
    try {
      return readAddresses(jsonDecode(value));
    } on FormatException {
      return const [];
    }
  }
  return value
      .split(RegExp(r'[,;，；\n]+'))
      .map((item) {
        final formatted = RegExp(r'<([^<>]+)>\s*$').firstMatch(item);
        return (formatted?.group(1) ?? item).trim();
      })
      .where(validMailAddress)
      .toList();
}

List<String> parseRecipients(String value) {
  final addresses = value
      .split(RegExp(r'[,;，；\n]+'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty);
  final unique = <String, String>{};
  for (final address in addresses) {
    if (!validMailAddress(address)) {
      throw const MailError('请检查收件地址，多个地址用逗号隔开。');
    }
    unique.putIfAbsent(address.toLowerCase(), () => address);
  }
  return unique.values.toList();
}

const maxAttachmentBytes = 18 * 1024 * 1024;
const maxAttachmentCount = 10;
const maxDraftBodyLength = 150000;

String attachmentName(String value) {
  final clean = value
      .replaceAll(RegExp(r'[/\\\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'), '_')
      .trim();
  if (clean.isEmpty || clean == '.' || clean == '..') return '附件';
  return clean.runes.length > 180
      ? String.fromCharCodes(clean.runes.take(180))
      : clean;
}

String attachmentType(String value) =>
    RegExp(r'^[a-zA-Z0-9+._-]+/[a-zA-Z0-9+._-]+$').hasMatch(value) &&
        value.length <= 100
    ? value
    : 'application/octet-stream';

class MailAttachment {
  const MailAttachment(this.id, this.name, this.type, this.size);
  final String id, name, type;
  final int size;
}

class OutgoingAttachment {
  const OutgoingAttachment(this.name, this.type, this.bytes);
  final String name, type;
  final Uint8List bytes;
}

class OutgoingMail {
  OutgoingMail({
    required this.to,
    required this.cc,
    required this.bcc,
    required this.subject,
    required this.body,
    this.replyId = 0,
    this.sendType = '',
    this.inReplyTo,
    this.attachments = const [],
  }) {
    final recipients = [...to, ...cc, ...bcc];
    if (to.isEmpty ||
        recipients.length > 50 ||
        !recipients.every(validMailAddress)) {
      throw const MailError('请填写收件人。收件、抄送和密送合计最多 50 个地址。');
    }
    if (subject.contains(RegExp(r'[\x00-\x1f\x7f]')) || subject.length > 255) {
      throw const MailError('主题必须为单行，最多 255 个字符。');
    }
    if (body.length > maxDraftBodyLength) {
      throw const MailError('邮件正文太长，请精简正文或改为附件。');
    }
    if (attachments.length > maxAttachmentCount ||
        attachments.any((file) => file.bytes.isEmpty) ||
        attachments.fold(0, (sum, file) => sum + file.bytes.length) >
            maxAttachmentBytes) {
      throw const MailError('一封邮件最多可附 10 个文件，合计不超过 18 MB。');
    }
  }

  final List<String> to, cc, bcc;
  final String subject, body, sendType;
  final int replyId;
  final String? inReplyTo;
  final List<OutgoingAttachment> attachments;
}

class MailPage {
  const MailPage(this.rows, this.next);
  final List<MailMessage> rows;
  final String? next;
}

abstract interface class MailboxClient {
  String get key;
  String get address;
  String get label;
  Future<MailPage> page(MailFolder folder, String? cursor, MailQuery query);
  Future<MailMessage> detail(MailMessage message);
  Future<void> markRead(MailMessage message, bool read);
  Future<void> setStar(MailMessage message, bool starred);
  Future<void> delete(MailMessage message);
  Future<List<MailAttachment>> attachments(MailMessage message);
  Future<Uint8List> download(MailMessage message, MailAttachment file);
  Future<void> send(OutgoingMail mail);
}
