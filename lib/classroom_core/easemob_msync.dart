import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// 环信 Protobuf JID
class EasemobJid {
  final String appKey;
  final String name;
  final String domain;
  final String clientResource;
  final int unreadCount;

  const EasemobJid({
    this.appKey = '',
    this.name = '',
    this.domain = '',
    this.clientResource = '',
    this.unreadCount = 0,
  });

  String get queueKey => '$name|$domain';

  EasemobJid copyWith({int? unreadCount}) => EasemobJid(
    appKey: appKey,
    name: name,
    domain: domain,
    clientResource: clientResource,
    unreadCount: unreadCount ?? this.unreadCount,
  );
}

/// 从环信 MSYNC / 漫游解码出的学习通课程活动事件
class EasemobActivityEvent {
  final String activeId;
  final String courseId;
  final String classId;
  final String courseName;
  final String title;
  final String subTitle;
  final int atype;
  final String atypeName;
  final String url;
  final String msgId;
  final int serverTime;
  final Map<String, dynamic> rawExt;

  const EasemobActivityEvent({
    required this.activeId,
    required this.courseId,
    required this.classId,
    required this.courseName,
    required this.title,
    this.subTitle = '',
    required this.atype,
    required this.atypeName,
    required this.url,
    required this.msgId,
    this.serverTime = 0,
    this.rawExt = const {},
  });

  /// 签到类活动：atype ∈ {2:签到, 54:定时签到, 74:签退} 或名称包含签到/签退
  bool get isSignActivity {
    if (atype == 2 || atype == 74 || atype == 54) return true;
    final label = '$atypeName$title';
    return label.contains('签到') || label.contains('签退');
  }

  Map<String, dynamic> toJson() => {
    'activeId': activeId,
    'courseId': courseId,
    'classId': classId,
    'courseName': courseName,
    'title': title,
    'subTitle': subTitle,
    'atype': atype,
    'atypeName': atypeName,
    'url': url,
    'msgId': msgId,
    'serverTime': serverTime,
  };
}

/// 供群聊历史页使用的轻量消息体（与桌面端漫游回退对齐）
class EasemobMsyncMessage {
  final String id;
  final String from;
  final String to;
  final int time;
  final String type;
  final String msg;
  final String url;
  final String thumbUrl;
  final String filename;
  final int fileSize;
  final String secret;
  final String thumbSecret;
  final Map<String, dynamic> ext;

  const EasemobMsyncMessage({
    required this.id,
    this.from = '',
    this.to = '',
    this.time = 0,
    this.type = 'txt',
    this.msg = '',
    this.url = '',
    this.thumbUrl = '',
    this.filename = '',
    this.fileSize = 0,
    this.secret = '',
    this.thumbSecret = '',
    this.ext = const {},
  });
}

// ============================================================================
// 1. 极简 Protobuf 编解码（纯标准库，覆盖 easemob.pb MSync 全字段）
// ============================================================================

Uint8List encodePbVarint(int value) {
  var v = value;
  final out = <int>[];
  // 支持负值按 64 位无符号处理
  while (true) {
    final b = v & 0x7F;
    v = (v >> 7) & 0x01FFFFFFFFFFFFFF;
    if (value >= 0 ? v != 0 : out.length < 9) {
      out.add(b | 0x80);
    } else {
      out.add(b);
      break;
    }
    if (out.length >= 10) break;
  }
  return Uint8List.fromList(out);
}

Uint8List pbVarintField(int field, int value) {
  final b = BytesBuilder(copy: false)
    ..add(encodePbVarint((field << 3) | 0))
    ..add(encodePbVarint(value));
  return b.takeBytes();
}

Uint8List pbBytesField(int field, Uint8List data) {
  final b = BytesBuilder(copy: false)
    ..add(encodePbVarint((field << 3) | 2))
    ..add(encodePbVarint(data.length))
    ..add(data);
  return b.takeBytes();
}

Uint8List pbStringField(int field, String text) =>
    pbBytesField(field, Uint8List.fromList(utf8.encode(text)));

({int value, int nextPos}) decodePbVarint(Uint8List buf, int pos) {
  var shift = 0;
  var val = 0;
  while (pos < buf.length) {
    final b = buf[pos++];
    val |= (b & 0x7F) << shift;
    if ((b & 0x80) == 0) {
      return (value: val, nextPos: pos);
    }
    shift += 7;
    if (shift > 70) throw FormatException('Protobuf varint overflow');
  }
  throw FormatException('Truncated protobuf varint');
}

typedef PbField = ({int field, int wireType, int intVal, Uint8List bytesVal});

List<PbField> parsePbFields(Uint8List buf) {
  final out = <PbField>[];
  var pos = 0;
  while (pos < buf.length) {
    final tag = decodePbVarint(buf, pos);
    pos = tag.nextPos;
    final field = tag.value >> 3;
    final wtype = tag.value & 0x07;
    if (wtype == 0) {
      final v = decodePbVarint(buf, pos);
      pos = v.nextPos;
      out.add((
        field: field,
        wireType: 0,
        intVal: v.value,
        bytesVal: Uint8List(0),
      ));
    } else if (wtype == 1) {
      if (pos + 8 > buf.length) break;
      out.add((
        field: field,
        wireType: 1,
        intVal: 0,
        bytesVal: buf.sublist(pos, pos + 8),
      ));
      pos += 8;
    } else if (wtype == 2) {
      final len = decodePbVarint(buf, pos);
      pos = len.nextPos;
      if (len.value < 0 || pos + len.value > buf.length) break;
      out.add((
        field: field,
        wireType: 2,
        intVal: 0,
        bytesVal: buf.sublist(pos, pos + len.value),
      ));
      pos += len.value;
    } else if (wtype == 5) {
      if (pos + 4 > buf.length) break;
      out.add((
        field: field,
        wireType: 5,
        intVal: 0,
        bytesVal: buf.sublist(pos, pos + 4),
      ));
      pos += 4;
    } else {
      break;
    }
  }
  return out;
}

Uint8List encodeEasemobJid(EasemobJid jid) {
  final b = BytesBuilder(copy: false);
  if (jid.appKey.isNotEmpty) b.add(pbStringField(1, jid.appKey));
  if (jid.name.isNotEmpty) b.add(pbStringField(2, jid.name));
  if (jid.domain.isNotEmpty) b.add(pbStringField(3, jid.domain));
  if (jid.clientResource.isNotEmpty) b.add(pbStringField(4, jid.clientResource));
  return b.takeBytes();
}

EasemobJid decodeEasemobJid(Uint8List buf) {
  var appKey = '';
  var name = '';
  var domain = '';
  var clientResource = '';
  for (final f in parsePbFields(buf)) {
    if (f.wireType != 2) continue;
    final s = utf8.decode(f.bytesVal, allowMalformed: true);
    switch (f.field) {
      case 1:
        appKey = s;
      case 2:
        name = s;
      case 3:
        domain = s;
      case 4:
        clientResource = s;
    }
  }
  return EasemobJid(
    appKey: appKey,
    name: name,
    domain: domain,
    clientResource: clientResource,
  );
}

Uint8List encodeMsync({
  required int command,
  Uint8List? payload,
  Uint8List? guid,
  String auth = '',
}) {
  final b = BytesBuilder(copy: false)..add(pbVarintField(1, 0)); // MSYNC_V1
  if (guid != null && guid.isNotEmpty) b.add(pbBytesField(2, guid));
  if (auth.isNotEmpty) b.add(pbStringField(3, auth));
  b.add(pbVarintField(8, command));
  if (payload != null && payload.isNotEmpty) b.add(pbBytesField(9, payload));
  b.add(pbVarintField(11, 0)); // ENCRYPT_NONE
  return b.takeBytes();
}

({Uint8List bytes, String resource}) encodeProvision(
  String uid,
  String token, {
  String appKey = EasemobMsyncClient.defaultAppKey,
  String domain = EasemobMsyncClient.defaultDomain,
}) {
  final ts = '${DateTime.now().millisecondsSinceEpoch}';
  final resource = 'webim_$ts';
  final auth = '\$t\$$token';
  final prov = (BytesBuilder(copy: false)
        ..add(pbVarintField(1, 16)) // OS_OTHER
        ..add(pbStringField(2, '3.6.3'))
        ..add(pbVarintField(5, 0)) // COMPRESS_NONE
        ..add(pbVarintField(6, 0)) // ENCRYPT_NONE
        ..add(pbStringField(9, ts))
        ..add(pbStringField(12, 'webim'))
        ..add(pbStringField(13, resource))
        ..add(pbStringField(14, auth)))
      .takeBytes();
  final guid = encodeEasemobJid(
    EasemobJid(
      appKey: appKey,
      name: uid,
      domain: domain,
      clientResource: resource,
    ),
  );
  return (
    bytes: encodeMsync(command: 3, payload: prov, guid: guid, auth: auth),
    resource: resource,
  );
}

Uint8List encodeUnread() => encodeMsync(command: 1);

Uint8List encodeRebuild() {
  final stat = pbVarintField(1, 0); // StatisticsBody.INFORMATION
  final meta = (BytesBuilder(copy: false)
        ..add(pbVarintField(1, DateTime.now().millisecondsSinceEpoch))
        ..add(pbVarintField(5, 0)) // NameSpace.STATISTIC
        ..add(pbBytesField(6, stat)))
      .takeBytes();
  return encodeMsync(command: 0, payload: pbBytesField(1, meta));
}

Uint8List encodeSyncQueue(EasemobJid queueJid, {int key = 0}) {
  final q = encodeEasemobJid(queueJid);
  final b = BytesBuilder(copy: false);
  if (key != 0) b.add(pbVarintField(2, key));
  b.add(pbBytesField(3, q));
  return encodeMsync(command: 0, payload: b.takeBytes());
}

({int errorCode, String reason}) decodeMsyncStatus(Uint8List buf) {
  var ec = 0;
  var reason = '';
  for (final f in parsePbFields(buf)) {
    if (f.field == 1 && f.wireType == 0) ec = f.intVal;
    if (f.field == 2 && f.wireType == 2) {
      reason = utf8.decode(f.bytesVal, allowMalformed: true);
    }
  }
  return (errorCode: ec, reason: reason);
}

({int command, Uint8List payload}) decodeMsync(Uint8List buf) {
  var cmd = -1;
  var payload = Uint8List(0);
  for (final f in parsePbFields(buf)) {
    if (f.field == 8 && f.wireType == 0) cmd = f.intVal;
    if (f.field == 9 && f.wireType == 2) payload = f.bytesVal;
  }
  return (command: cmd, payload: payload);
}

({int errorCode, String reason, String resource}) decodeProvisionDl(
  Uint8List buf,
) {
  var status = (errorCode: 0, reason: '');
  var resource = '';
  for (final f in parsePbFields(buf)) {
    if (f.field == 8 && f.wireType == 2) status = decodeMsyncStatus(f.bytesVal);
    if (f.field == 13 && f.wireType == 2) {
      resource = utf8.decode(f.bytesVal, allowMalformed: true);
    }
  }
  return (errorCode: status.errorCode, reason: status.reason, resource: resource);
}

List<EasemobJid> decodeUnreadDl(Uint8List buf) {
  final queues = <EasemobJid>[];
  for (final f in parsePbFields(buf)) {
    if (f.field == 2 && f.wireType == 2) {
      EasemobJid? jid;
      var cnt = 0;
      for (final mf in parsePbFields(f.bytesVal)) {
        if (mf.field == 1 && mf.wireType == 2) {
          jid = decodeEasemobJid(mf.bytesVal);
        } else if (mf.field == 2 && mf.wireType == 0) {
          cnt = mf.intVal;
        }
      }
      if (jid != null) {
        queues.add(jid.copyWith(unreadCount: cnt));
      }
    }
  }
  return queues;
}

EasemobJid? decodeNotice(Uint8List buf) {
  for (final f in parsePbFields(buf)) {
    if (f.field == 1 && f.wireType == 2) {
      return decodeEasemobJid(f.bytesVal);
    }
  }
  return null;
}

class SyncDlFrame {
  final int errorCode;
  final String reason;
  final List<Uint8List> metas;
  final int nextKey;
  final EasemobJid? queue;
  final bool isLast;

  const SyncDlFrame({
    this.errorCode = 0,
    this.reason = '',
    this.metas = const [],
    this.nextKey = 0,
    this.queue,
    this.isLast = false, // 关键：Protobuf bool 默认值 false，不可改 true
  });
}

SyncDlFrame decodeSyncDl(Uint8List buf) {
  var status = (errorCode: 0, reason: '');
  final metas = <Uint8List>[];
  var nextKey = 0;
  EasemobJid? queue;
  var isLast = false;

  for (final f in parsePbFields(buf)) {
    switch (f.field) {
      case 1 when f.wireType == 2:
        status = decodeMsyncStatus(f.bytesVal);
      case 4 when f.wireType == 2:
        metas.add(f.bytesVal);
      case 5 when f.wireType == 0:
        nextKey = f.intVal;
      case 6 when f.wireType == 2:
        queue = decodeEasemobJid(f.bytesVal);
      case 7 when f.wireType == 0:
        isLast = f.intVal != 0;
    }
  }
  return SyncDlFrame(
    errorCode: status.errorCode,
    reason: status.reason,
    metas: metas,
    nextKey: nextKey,
    queue: queue,
    isLast: isLast,
  );
}

Map<String, dynamic> _extractExtFromMessageBody(Uint8List bodyBytes) {
  final ext = <String, dynamic>{};
  for (final f in parsePbFields(bodyBytes)) {
    if (f.field != 5 || f.wireType != 2) continue;
    var k = '';
    var ktype = 0;
    var sval = '';
    int? ival;
    for (final kf in parsePbFields(f.bytesVal)) {
      if (kf.field == 1 && kf.wireType == 2) {
        k = utf8.decode(kf.bytesVal, allowMalformed: true);
      } else if (kf.field == 2 && kf.wireType == 0) {
        ktype = kf.intVal;
      } else if (kf.field == 3 && kf.wireType == 0) {
        ival = kf.intVal;
      } else if (kf.field == 6 && kf.wireType == 2) {
        sval = utf8.decode(kf.bytesVal, allowMalformed: true);
      }
    }
    if (k.isEmpty) continue;
    if (ktype == 8 && sval.isNotEmpty) {
      try {
        ext[k] = jsonDecode(sval);
      } catch (_) {
        ext[k] = sval;
      }
    } else if (sval.isNotEmpty) {
      ext[k] = sval;
    } else if (ival != null) {
      ext[k] = ival;
    }
  }
  return ext;
}

/// 将 `easemob.pb.Meta`（ns=1 CHAT）解析为学习通课程活动；非课程活动返回 null。
EasemobActivityEvent? decodeMetaToActivity(
  Uint8List metaBytes, {
  bool signOnly = false,
}) {
  var msgId = 0;
  var ns = -1;
  var timestamp = 0;
  var payload = Uint8List(0);
  for (final f in parsePbFields(metaBytes)) {
    if (f.field == 1 && f.wireType == 0) msgId = f.intVal;
    if (f.field == 5 && f.wireType == 0) ns = f.intVal;
    if (f.field == 6 && f.wireType == 2) payload = f.bytesVal;
    if (f.field == 7 && f.wireType == 0) timestamp = f.intVal;
  }
  if (ns != 1 || payload.isEmpty) return null;

  final ext = _extractExtFromMessageBody(payload);
  var att = ext['attachment'];
  if (att is String) {
    try {
      att = jsonDecode(att);
    } catch (_) {
      att = null;
    }
  }
  if (att is! Map) return null;
  final courseAtt = att['att_chat_course'];
  if (courseAtt is! Map) return null;

  final aid = (courseAtt['aid'] ?? '').toString().trim();
  if (aid.isEmpty) return null;

  final atypeRaw = courseAtt['atype'];
  final atype = atypeRaw is int
      ? atypeRaw
      : (int.tryParse('$atypeRaw') ?? -1);
  final atypeName = (courseAtt['atypeName'] ?? '').toString();
  final title = (courseAtt['title'] ?? '').toString();
  final subTitle = (courseAtt['subTitle'] ?? '').toString();
  final ciRaw = courseAtt['courseInfo'];
  final ci = ciRaw is Map ? ciRaw : const <String, dynamic>{};
  final apnsRaw = ext['em_apns_ext'];
  final apns = apnsRaw is Map ? apnsRaw : const <String, dynamic>{};

  final event = EasemobActivityEvent(
    activeId: aid,
    courseId: (ci['courseid'] ?? '').toString(),
    classId: (ci['classid'] ?? '').toString(),
    courseName: (ci['coursename'] ?? apns['em_push_title'] ?? '').toString(),
    title: title.isNotEmpty ? title : (atypeName.isNotEmpty ? atypeName : '活动'),
    subTitle: subTitle,
    atype: atype,
    atypeName: atypeName,
    url: (courseAtt['url'] ?? '').toString(),
    msgId: msgId > 0 ? '$msgId' : '',
    serverTime: timestamp,
    rawExt: ext,
  );
  if (signOnly && !event.isSignActivity) return null;
  return event;
}

/// 将 `easemob.pb.Meta` 解析为通用群聊历史消息（供桌面端无需 WebView 直接读取历史）
EasemobMsyncMessage? decodeMetaToGroupMessage(
  Uint8List metaBytes, {
  int serverTimeHint = 0,
}) {
  var msgId = 0;
  var ns = -1;
  var timestamp = 0;
  var fromName = '';
  var toName = '';
  var payload = Uint8List(0);

  for (final f in parsePbFields(metaBytes)) {
    if (f.field == 1 && f.wireType == 0) msgId = f.intVal;
    if (f.field == 2 && f.wireType == 2) fromName = decodeEasemobJid(f.bytesVal).name;
    if (f.field == 3 && f.wireType == 2) toName = decodeEasemobJid(f.bytesVal).name;
    if (f.field == 5 && f.wireType == 0) ns = f.intVal;
    if (f.field == 6 && f.wireType == 2) payload = f.bytesVal;
    if (f.field == 7 && f.wireType == 0) timestamp = f.intVal;
  }
  if (ns != 1 || payload.isEmpty) return null;

  final ext = _extractExtFromMessageBody(payload);
  var msgType = 'txt';
  var text = '';
  var url = '';
  var filename = '';
  var fileSize = 0;
  var secret = '';

  for (final f in parsePbFields(payload)) {
    if (f.field != 4 || f.wireType != 2) continue;
    var ctype = 0;
    for (final cf in parsePbFields(f.bytesVal)) {
      if (cf.field == 1 && cf.wireType == 0) ctype = cf.intVal;
      if (cf.field == 2 && cf.wireType == 2) {
        text = utf8.decode(cf.bytesVal, allowMalformed: true);
      } else if (cf.field == 4 && cf.wireType == 2) {
        url = utf8.decode(cf.bytesVal, allowMalformed: true);
      } else if (cf.field == 5 && cf.wireType == 2) {
        secret = utf8.decode(cf.bytesVal, allowMalformed: true);
      } else if (cf.field == 8 && cf.wireType == 2) {
        filename = utf8.decode(cf.bytesVal, allowMalformed: true);
      } else if (cf.field == 9 && cf.wireType == 0) {
        fileSize = cf.intVal;
      }
    }
    if (ctype == 1) msgType = 'img';
    if (ctype == 5) msgType = 'file';
  }

  return EasemobMsyncMessage(
    id: msgId > 0 ? '$msgId' : '${DateTime.now().microsecondsSinceEpoch}',
    from: fromName,
    to: toName,
    time: timestamp > 0 ? timestamp : serverTimeHint,
    type: msgType,
    msg: text.isNotEmpty ? text : filename,
    url: url,
    filename: filename,
    fileSize: fileSize,
    secret: secret,
    ext: ext,
  );
}

// ============================================================================
// 2. REST API（VIP6 集群）+ SockJS WebSocket MSYNC 守护客户端
// ============================================================================

typedef MsyncWsConnector = Future<WebSocket> Function(
  String url,
  Map<String, dynamic> headers,
);

/// 纯 Dart 环信 MSYNC 长连接与漫游客户端（桌面端、移动端与无头中继全端可用）
class EasemobMsyncClient {
  static const String defaultAppKey = 'cx-dev#cxstudy';
  static const String defaultDomain = 'easemob.com';
  static const String wsHost = 'im-api-vip6-v2.easecdn.com';
  static const String restBase = 'https://a1-vip6.easecdn.com/cx-dev/cxstudy';
  static const Duration heartbeatInterval = Duration(seconds: 20);
  static const Duration rxIdleTimeout = Duration(seconds: 50);

  final Dio dio;
  final MsyncWsConnector? _wsConnector;
  final void Function(List<EasemobActivityEvent> events, bool realtime)?
  onActivities;
  final void Function(String otherDeviceInfo)? onKicked;

  final _stateController = StreamController<bool>.broadcast();
  Stream<bool> get onConnectionChanged => _stateController.stream;

  bool _running = false;
  bool _connected = false;
  String _state = 'idle'; // idle | connecting | connected | backoff
  String _detail = '未连接';
  String _error = '';
  int _groupsCount = 0;
  int _receivedCount = 0;
  DateTime? _lastHeartbeat;
  DateTime? _lastMessage;

  String _uid = '';
  String _password = '';
  String _roamingDoneUid = '';
  String? _lastAccessToken;
  WebSocket? _ws;
  Timer? _hbTimer;
  Completer<void>? _wake;
  final LinkedHashSet<String> _seenMsgIds = LinkedHashSet();

  EasemobMsyncClient({
    Dio? dio,
    MsyncWsConnector? wsConnector,
    this.onActivities,
    this.onKicked,
  }) : dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 20),
             ),
           ),
       _wsConnector = wsConnector;

  bool get connected => _connected;
  bool get running => _running;
  String get state => _state;
  String get detail => _detail;
  String get error => _error;
  int get groupsCount => _groupsCount;
  int get receivedCount => _receivedCount;
  DateTime? get lastHeartbeat => _lastHeartbeat;
  DateTime? get lastMessage => _lastMessage;
  String? get accessToken => _lastAccessToken;

  Map<String, dynamic> statusPayload() => {
    'connected': _connected,
    'state': _state,
    'detail': _detail,
    if (_error.isNotEmpty) 'error': _error,
    'groupsCount': _groupsCount,
    'receivedCount': _receivedCount,
    if (_lastHeartbeat != null)
      'lastHeartbeat': _lastHeartbeat!.toIso8601String(),
    if (_lastMessage != null) 'lastMessage': _lastMessage!.toIso8601String(),
  };

  /// 使用 VIP6 REST 接口换取环信 access_token
  Future<({String token, String error})> loginToken(
    String username,
    String password,
  ) async {
    final u = username.trim();
    if (u.isEmpty || password.isEmpty) {
      return (token: '', error: '缺少环信账号或密码');
    }
    try {
      final resp = await dio.post<dynamic>(
        '$restBase/token',
        data: {'grant_type': 'password', 'username': u, 'password': password},
        options: Options(headers: {'Accept': 'application/json'}),
      );
      final map = _asMap(resp.data);
      final tok = (map?['access_token'] ?? '').toString();
      if (tok.isEmpty) {
        return (
          token: '',
          error: (map?['error_description'] ?? map?['error'] ?? '环信登录失败')
              .toString(),
        );
      }
      _lastAccessToken = tok;
      return (token: tok, error: '');
    } catch (e) {
      return (token: '', error: '$e');
    }
  }

  /// 通过 REST 拉取加入的群聊 ID 列表
  Future<List<String>> fetchJoinedGroupIds(String token, String uid) async {
    if (token.isEmpty || uid.isEmpty) return const [];
    try {
      final resp = await dio.get<dynamic>(
        '$restBase/users/${Uri.encodeComponent(uid)}/joined_chatgroups',
        options: Options(
          headers: {
            'Accept': 'application/json',
            'Authorization': 'Bearer $token',
          },
        ),
      );
      final map = _asMap(resp.data);
      final list = map?['data'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => (e['groupid'] ?? e['groupId'] ?? '').toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 并发拉取各班级群最近漫游消息并解码出学习通活动
  Future<List<EasemobActivityEvent>> fetchRoamingActivities(
    String token,
    String uid,
    List<String> groupIds, {
    int maxGroups = 20,
    bool signOnly = true,
  }) async {
    if (token.isEmpty || uid.isEmpty || groupIds.isEmpty) return const [];
    final url = '$restBase/users/${Uri.encodeComponent(uid)}/messageroaming';
    final headers = {
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    };
    final out = <EasemobActivityEvent>[];
    final seenAid = <String>{};

    final target = groupIds.take(maxGroups).toList();
    // 每批 6 路并发，兼顾速度与连接池压力
    for (var i = 0; i < target.length; i += 6) {
      final batch = target.skip(i).take(6).toList();
      final results = await Future.wait(
        batch.map((gid) async {
          try {
            final resp = await dio.post<dynamic>(
              url,
              data: {
                'queue': '$gid@conference.easemob.com',
                'start': -1,
                'end': -1,
              },
              options: Options(headers: headers),
            );
            final map = _asMap(resp.data);
            final data = map?['data'];
            final msgs = data is Map ? data['msgs'] : null;
            if (msgs is! List) return const <EasemobActivityEvent>[];

            final found = <EasemobActivityEvent>[];
            for (final entry in msgs.whereType<Map>()) {
              final b64 = (entry['msg'] ?? '').toString();
              if (b64.isEmpty) continue;
              try {
                final act = decodeMetaToActivity(
                  base64Decode(b64),
                  signOnly: signOnly,
                );
                if (act != null) found.add(act);
              } catch (_) {}
            }
            return found;
          } catch (_) {
            return const <EasemobActivityEvent>[];
          }
        }),
      );
      for (final list in results) {
        for (final act in list) {
          if (seenAid.add(act.activeId)) out.add(act);
        }
      }
    }
    return out;
  }

  /// 通过漫游接口拉取单个群聊历史消息（供桌面端无需 WebView bridge 时展示历史）
  Future<List<EasemobMsyncMessage>> fetchGroupRoamingMessages(
    String token,
    String uid,
    String groupId,
  ) async {
    if (token.isEmpty || uid.isEmpty || groupId.isEmpty) return const [];
    try {
      final resp = await dio.post<dynamic>(
        '$restBase/users/${Uri.encodeComponent(uid)}/messageroaming',
        data: {
          'queue': '$groupId@conference.easemob.com',
          'start': -1,
          'end': -1,
        },
        options: Options(
          headers: {
            'Accept': 'application/json',
            'Authorization': 'Bearer $token',
          },
        ),
      );
      final map = _asMap(resp.data);
      final data = map?['data'];
      final msgs = data is Map ? data['msgs'] : null;
      if (msgs is! List) return const [];
      final out = <EasemobMsyncMessage>[];
      for (final entry in msgs.whereType<Map>()) {
        final b64 = (entry['msg'] ?? '').toString();
        if (b64.isEmpty) continue;
        final tsHint = int.tryParse('${entry['time'] ?? 0}') ?? 0;
        try {
          final parsed = decodeMetaToGroupMessage(
            base64Decode(b64),
            serverTimeHint: tsHint,
          );
          if (parsed != null) out.add(parsed);
        } catch (_) {}
      }
      out.sort((a, b) => b.time.compareTo(a.time));
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 更新凭据并启动/重启后台长连接守护
  Future<void> start(String uid, String password) async {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty || password.isEmpty) return;
    final changed = _uid != cleanUid || _password != password;
    _uid = cleanUid;
    _password = password;
    if (changed) _roamingDoneUid = '';

    if (_running) {
      if (changed) {
        await _closeActiveWs();
        _wakeUp();
      }
      return;
    }

    _running = true;
    unawaited(_runLoop());
  }

  Future<void> stop() async {
    _running = false;
    _uid = '';
    _password = '';
    _roamingDoneUid = '';
    _hbTimer?.cancel();
    _hbTimer = null;
    await _closeActiveWs();
    _wakeUp();
    _setState(false, 'idle', '未连接');
  }

  Future<void> _closeActiveWs() async {
    final ws = _ws;
    _ws = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  void _wakeUp() {
    final w = _wake;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<void> _waitOrWake(Duration d) {
    final c = _wake = Completer<void>();
    return Future.any([
      c.future,
      Future<void>.delayed(d),
    ]).whenComplete(() {
      if (identical(_wake, c)) _wake = null;
    });
  }

  void _setState(bool connected, String state, String detail, [String error = '']) {
    final changed = _connected != connected;
    _connected = connected;
    _state = state;
    _detail = detail;
    _error = error;
    if (changed && !_stateController.isClosed) {
      _stateController.add(connected);
    }
  }

  static String _sockjsPath() {
    final rnd = math.Random();
    final srvId = rnd.nextInt(1000).toString().padLeft(3, '0');
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final sessId = List.generate(
      8,
      (_) => chars[rnd.nextInt(chars.length)],
    ).join();
    return 'wss://$wsHost/ws/$srvId/$sessId/websocket';
  }

  Future<void> _runLoop() async {
    var backoffSec = 3;
    while (_running) {
      final uid = _uid;
      final pwd = _password;
      if (uid.isEmpty || pwd.isEmpty) {
        _setState(false, 'idle', '未配置 IM 凭据');
        await _waitOrWake(const Duration(seconds: 15));
        continue;
      }

      _setState(false, 'connecting', '正在登录环信…');
      final tokRes = await loginToken(uid, pwd);
      if (!_running) break;
      if (tokRes.token.isEmpty) {
        _setState(
          false,
          'backoff',
          '环信登录失败，${backoffSec}s 后重试',
          tokRes.error,
        );
        await _waitOrWake(Duration(seconds: backoffSec));
        backoffSec = math.min(60, backoffSec * 2);
        continue;
      }

      final groups = await fetchJoinedGroupIds(tokRes.token, uid);
      _groupsCount = groups.length;
      if (!_running) break;

      try {
        final okSession = await _sessionOnce(uid, tokRes.token, groups);
        if (okSession) backoffSec = 3;
      } catch (e) {
        if (_running) {
          _setState(
            false,
            'backoff',
            '连接断开，${backoffSec}s 后重连',
            '$e',
          );
        }
      } finally {
        _hbTimer?.cancel();
        _hbTimer = null;
        await _closeActiveWs();
      }

      if (!_running) break;
      await _waitOrWake(Duration(seconds: backoffSec));
      backoffSec = math.min(60, backoffSec * 2);
    }
  }

  void _sendPb(WebSocket ws, Uint8List raw) {
    ws.add(jsonEncode([base64Encode(raw)]));
  }

  bool _rememberMsgId(String mid, {int limit = 500}) {
    if (mid.isEmpty) return true;
    if (_seenMsgIds.contains(mid)) return false;
    _seenMsgIds.add(mid);
    while (_seenMsgIds.length > limit) {
      _seenMsgIds.remove(_seenMsgIds.first);
    }
    return true;
  }

  Future<bool> _sessionOnce(
    String uid,
    String token,
    List<String> groups,
  ) async {
    final url = _sockjsPath();
    final headers = {'Origin': 'https://$wsHost'};
    final ws = await (_wsConnector != null
            ? _wsConnector(url, headers)
            : WebSocket.connect(url, headers: headers))
        .timeout(const Duration(seconds: 12));
    _ws = ws;

    var provisioned = false;
    var opened = false;
    var firstUnreadDone = false;
    var lastRx = DateTime.now();
    final lastSyncAt = <String, DateTime>{};
    final pageHops = <String, int>{};
    final lastNextKey = <String, int>{};
    final done = Completer<void>();

    void syncQueueNow(EasemobJid q, {int key = 0, bool force = false}) {
      if (q.name.isEmpty) return;
      final qkey = q.queueKey;
      final now = DateTime.now();
      if (!force &&
          key == 0 &&
          lastSyncAt[qkey] != null &&
          now.difference(lastSyncAt[qkey]!) < const Duration(seconds: 2)) {
        return;
      }
      lastSyncAt[qkey] = now;
      if (key == 0) {
        pageHops[qkey] = 0;
        lastNextKey.remove(qkey);
      }
      _sendPb(ws, encodeSyncQueue(q, key: key));
    }

    _hbTimer?.cancel();
    _hbTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_running || !identical(_ws, ws)) return;
      final now = DateTime.now();
      if (now.difference(lastRx) > rxIdleTimeout) {
        if (!done.isCompleted) {
          done.completeError(
            StateError('心跳超时（${rxIdleTimeout.inSeconds}s 无下行）'),
          );
        }
        unawaited(ws.close());
        return;
      }
      if (provisioned &&
          (_lastHeartbeat == null ||
              now.difference(_lastHeartbeat!) >= heartbeatInterval)) {
        try {
          _sendPb(ws, encodeUnread());
          _lastHeartbeat = now;
        } catch (_) {}
      }
    });

    final openTimeout = Timer(const Duration(seconds: 10), () {
      if (!opened && !done.isCompleted) {
        done.completeError(StateError('等待 SockJS open 帧超时'));
        unawaited(ws.close());
      }
    });

    ws.listen(
      (rawData) {
        lastRx = DateTime.now();
        final frame = rawData.toString();
        if (frame == 'o') {
          opened = true;
          openTimeout.cancel();
          final prov = encodeProvision(uid, token);
          _sendPb(ws, prov.bytes);
          return;
        }
        if (frame == 'h') {
          _lastHeartbeat = lastRx;
          return;
        }
        if (frame.startsWith('c')) {
          if (frame.toLowerCase().contains('conflict') ||
              frame.toLowerCase().contains('kicked')) {
            onKicked?.call(frame);
          }
          if (!done.isCompleted) {
            done.completeError(StateError('服务端关闭连接: $frame'));
          }
          return;
        }
        if (!frame.startsWith('a[')) return;

        List<dynamic> items;
        try {
          final parsed = jsonDecode(frame.substring(1));
          if (parsed is! List) return;
          items = parsed;
        } catch (_) {
          return;
        }

        for (final entry in items) {
          if (entry is! String) continue;
          try {
            final ms = decodeMsync(base64Decode(entry));
            final cmd = ms.command;
            final pl = ms.payload;

            if (cmd == 3) {
              final pdl = decodeProvisionDl(pl);
              if (pdl.errorCode != 0) {
                if (!done.isCompleted) {
                  done.completeError(
                    StateError('Provision 失败 code=${pdl.errorCode} ${pdl.reason}'),
                  );
                }
                return;
              }
              provisioned = true;
              _lastHeartbeat = lastRx;
              _setState(true, 'connected', '实时在线（$_groupsCount 个群）');
              _sendPb(ws, encodeUnread());
              _sendPb(ws, encodeRebuild());

              if (groups.isNotEmpty && _roamingDoneUid != uid) {
                _roamingDoneUid = uid;
                unawaited(
                  fetchRoamingActivities(token, uid, groups).then((acts) {
                    final fresh = <EasemobActivityEvent>[];
                    for (final a in acts) {
                      if (_rememberMsgId(a.msgId)) fresh.add(a);
                    }
                    if (fresh.isNotEmpty) {
                      _receivedCount += fresh.length;
                      _lastMessage = DateTime.now();
                      onActivities?.call(fresh, false);
                    }
                  }),
                );
              }
            } else if (cmd == 1) {
              final queues = decodeUnreadDl(pl);
              var pulled = 0;
              for (final q in queues) {
                if (!firstUnreadDone || q.unreadCount > 0) {
                  syncQueueNow(q, force: !firstUnreadDone);
                  pulled++;
                }
              }
              firstUnreadDone = true;
              if (pulled > 0) _sendPb(ws, encodeRebuild());
            } else if (cmd == 2) {
              final q = decodeNotice(pl);
              if (q != null && q.name.isNotEmpty) {
                syncQueueNow(q, force: true);
              }
            } else if (cmd == 0) {
              final sdl = decodeSyncDl(pl);
              final acts = <EasemobActivityEvent>[];
              for (final meta in sdl.metas) {
                final act = decodeMetaToActivity(meta, signOnly: false);
                if (act == null) continue;
                if (!_rememberMsgId(act.msgId)) continue;
                acts.add(act);
              }
              if (acts.isNotEmpty) {
                _receivedCount += acts.length;
                _lastMessage = DateTime.now();
                onActivities?.call(acts, true);
              }

              // 多页未读游标推进（直到 isLast=true，防止未读滞留导致漏推）
              final qDone = sdl.queue;
              if (qDone != null && qDone.name.isNotEmpty) {
                final qkey = qDone.queueKey;
                final nkey = sdl.nextKey;
                if (sdl.isLast) {
                  pageHops.remove(qkey);
                  lastNextKey.remove(qkey);
                } else if (nkey != 0 && lastNextKey[qkey] != nkey) {
                  final hops = (pageHops[qkey] ?? 0) + 1;
                  if (hops <= 30) {
                    lastNextKey[qkey] = nkey;
                    pageHops[qkey] = hops;
                    syncQueueNow(qDone, key: nkey, force: true);
                  }
                }
              }
            }
          } catch (_) {}
        }
      },
      onDone: () {
        openTimeout.cancel();
        if (!done.isCompleted) done.complete();
      },
      onError: (Object err) {
        openTimeout.cancel();
        if (!done.isCompleted) done.completeError(err);
      },
      cancelOnError: true,
    );

    await done.future;
    return provisioned;
  }

  void dispose() {
    unawaited(stop());
    unawaited(_stateController.close());
  }

  static Map<String, dynamic>? _asMap(dynamic data) {
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }
}
