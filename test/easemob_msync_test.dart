import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/easemob_msync.dart';

Uint8List _buildMeta({
  required int msgId,
  required int ns,
  required int timestamp,
  required Map<String, dynamic> attachment,
  Map<String, dynamic>? apnsExt,
  String fromName = '',
  String toName = '',
  String textBody = '',
}) {
  final bodyBuilder = BytesBuilder(copy: false);
  if (textBody.isNotEmpty) {
    final content = (BytesBuilder(copy: false)
          ..add(pbVarintField(1, 0)) // TEXT
          ..add(pbStringField(2, textBody)))
        .takeBytes();
    bodyBuilder.add(pbBytesField(4, content));
  }
  void addExtJson(String k, Object v) {
    final kv = (BytesBuilder(copy: false)
          ..add(pbStringField(1, k))
          ..add(pbVarintField(2, 8)) // JSON
          ..add(pbStringField(6, jsonEncode(v))))
        .takeBytes();
    bodyBuilder.add(pbBytesField(5, kv));
  }

  addExtJson('attachment', attachment);
  if (apnsExt != null) {
    addExtJson('em_apns_ext', apnsExt);
  }

  final meta = BytesBuilder(copy: false)..add(pbVarintField(1, msgId));
  if (fromName.isNotEmpty) {
    meta.add(pbBytesField(2, encodeEasemobJid(EasemobJid(name: fromName))));
  }
  if (toName.isNotEmpty) {
    meta.add(pbBytesField(3, encodeEasemobJid(EasemobJid(name: toName))));
  }
  meta
    ..add(pbVarintField(5, ns))
    ..add(pbBytesField(6, bodyBuilder.takeBytes()))
    ..add(pbVarintField(7, timestamp));
  return meta.takeBytes();
}

void main() {
  group('环信 MSYNC Protobuf 编解码', () {
    test('Varint 正负整数与 MSYNC 外层封包往返一致', () {
      for (final n in [0, 1, 127, 128, 65535, 1730000000000, -1]) {
        final enc = encodePbVarint(n);
        final dec = decodePbVarint(enc, 0);
        expect(dec.value, n);
        expect(dec.nextPos, enc.length);
      }

      final prov = encodeProvision('stu_1001', 'tok_abc');
      final outer = decodeMsync(prov.bytes);
      expect(outer.command, 3);
      expect(outer.payload, isNotEmpty);

      // 构造 ProvisionDL：field 8 = status(code=0, reason="ok"), field 13 = resource
      final statusBytes = (BytesBuilder(copy: false)
            ..add(pbVarintField(1, 0))
            ..add(pbStringField(2, 'ok')))
          .takeBytes();
      final provDl = (BytesBuilder(copy: false)
            ..add(pbBytesField(8, statusBytes))
            ..add(pbStringField(13, prov.resource)))
          .takeBytes();
      final decodedProvDl = decodeProvisionDl(provDl);
      expect(decodedProvDl.errorCode, 0);
      expect(decodedProvDl.reason, 'ok');
      expect(decodedProvDl.resource, prov.resource);
    });

    test('UnreadDL、CommNotice 与 SyncDL 解码（含 isLast 缺省为 false）', () {
      final qJid = encodeEasemobJid(
        const EasemobJid(
          appKey: EasemobMsyncClient.defaultAppKey,
          name: '987654321',
          domain: 'conference.easemob.com',
        ),
      );

      // UnreadDL: repeated field 2 -> { field 1: jid, field 2: count }
      final mq = (BytesBuilder(copy: false)
            ..add(pbBytesField(1, qJid))
            ..add(pbVarintField(2, 3)))
          .takeBytes();
      final queues = decodeUnreadDl(pbBytesField(2, mq));
      expect(queues.length, 1);
      expect(queues.first.name, '987654321');
      expect(queues.first.domain, 'conference.easemob.com');
      expect(queues.first.unreadCount, 3);

      // Notice
      final noticed = decodeNotice(pbBytesField(1, qJid));
      expect(noticed?.queueKey, '987654321|conference.easemob.com');

      // SyncDL 未显式写入 field 7 (isLast) 时必须默认为 false
      final dummyMeta = pbVarintField(1, 555);
      final syncDlDefault = (BytesBuilder(copy: false)
            ..add(pbBytesField(4, dummyMeta))
            ..add(pbVarintField(5, 888999))
            ..add(pbBytesField(6, qJid)))
          .takeBytes();
      final parsedDefault = decodeSyncDl(syncDlDefault);
      expect(parsedDefault.isLast, isFalse);
      expect(parsedDefault.nextKey, 888999);
      expect(parsedDefault.metas.length, 1);
      expect(parsedDefault.queue?.name, '987654321');

      // 显式写入 field 7 = 1 时 isLast 为 true
      final syncDlLast = (BytesBuilder(copy: false)
            ..add(syncDlDefault)
            ..add(pbVarintField(7, 1)))
          .takeBytes();
      expect(decodeSyncDl(syncDlLast).isLast, isTrue);
    });

    test('Meta 解码正确识别学习通签到活动并过滤非签到消息', () {
      final signMeta = _buildMeta(
        msgId: 10001,
        ns: 1,
        timestamp: 1730000100000,
        attachment: {
          'att_chat_course': {
            'aid': '901234',
            'atype': 2,
            'atypeName': '签到',
            'title': '第 3 周课堂签到',
            'subTitle': '位置签到',
            'url': 'https://mobilelearn.chaoxing.com/widget/sign/e?id=901234',
            'courseInfo': {
              'courseid': '2001',
              'classid': '3001',
              'coursename': '高等数学',
            },
          },
        },
      );

      final signEv = decodeMetaToActivity(signMeta, signOnly: true);
      expect(signEv, isNotNull);
      expect(signEv!.isSignActivity, isTrue);
      expect(signEv.activeId, '901234');
      expect(signEv.courseId, '2001');
      expect(signEv.classId, '3001');
      expect(signEv.courseName, '高等数学');
      expect(signEv.url, contains('id=901234'));

      // 签退 atype=74 也属于签到类活动
      final checkoutMeta = _buildMeta(
        msgId: 10002,
        ns: 1,
        timestamp: 1730000200000,
        attachment: {
          'att_chat_course': {
            'aid': '901235',
            'atype': 74,
            'atypeName': '签退',
            'title': '下课签退',
            'courseInfo': {'courseid': '2001', 'classid': '3001'},
          },
        },
        apnsExt: {'em_push_title': '操作系统'},
      );
      final checkoutEv = decodeMetaToActivity(checkoutMeta, signOnly: true);
      expect(checkoutEv, isNotNull);
      expect(checkoutEv!.isSignActivity, isTrue);
      expect(checkoutEv.courseName, '操作系统');

      // 主题讨论 (atype=4) 不包含签到关键字，signOnly: true 应被过滤
      final discussMeta = _buildMeta(
        msgId: 10003,
        ns: 1,
        timestamp: 1730000300000,
        attachment: {
          'att_chat_course': {
            'aid': '901236',
            'atype': 4,
            'atypeName': '主题讨论',
            'title': '随堂讨论',
            'courseInfo': {'courseid': '2001', 'classid': '3001'},
          },
        },
      );
      expect(decodeMetaToActivity(discussMeta, signOnly: true), isNull);
      final rawDiscuss = decodeMetaToActivity(discussMeta, signOnly: false);
      expect(rawDiscuss, isNotNull);
      expect(rawDiscuss!.isSignActivity, isFalse);

      // 群聊消息体解码验证
      final groupMsgMeta = _buildMeta(
        msgId: 10004,
        ns: 1,
        timestamp: 1730000400000,
        fromName: 'teacher_01',
        toName: 'group_88',
        textBody: '请大家及时签到',
        attachment: const {},
      );
      final gMsg = decodeMetaToGroupMessage(groupMsgMeta);
      expect(gMsg, isNotNull);
      expect(gMsg!.from, 'teacher_01');
      expect(gMsg.to, 'group_88');
      expect(gMsg.msg, '请大家及时签到');
    });
  });
}
