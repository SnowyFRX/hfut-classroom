/// 平台类型
enum HelperPlatform {
  chaoxing,
  rainClassroom;

  String get label => switch (this) {
        HelperPlatform.chaoxing => '学习通',
        HelperPlatform.rainClassroom => '雨课堂',
      };

  static HelperPlatform fromString(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    return switch (normalized) {
      'rainclassroom' || 'rain_classroom' || 'rain' || 'yuketang' =>
        HelperPlatform.rainClassroom,
      _ => HelperPlatform.chaoxing,
    };
  }
}

/// 雨课堂服务器节点
enum RainServer {
  yuketang,
  pro,
  changjiang,
  huanghe;

  String get host => switch (this) {
        RainServer.yuketang => 'www.yuketang.cn',
        RainServer.pro => 'pro.yuketang.cn',
        RainServer.changjiang => 'changjiang.yuketang.cn',
        RainServer.huanghe => 'huanghe.yuketang.cn',
      };

  String get baseUrl => 'https://$host';

  String get wsUrl => 'wss://$host/wsapp/';

  String get label => switch (this) {
        RainServer.yuketang => '雨课堂',
        RainServer.pro => '荷塘雨课堂',
        RainServer.changjiang => '长江雨课堂',
        RainServer.huanghe => '黄河雨课堂',
      };

  static RainServer fromString(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    return switch (normalized) {
      'pro' || '荷塘' || '荷塘雨课堂' => RainServer.pro,
      'changjiang' || '长江' || '长江雨课堂' => RainServer.changjiang,
      'huanghe' || '黄河' || '黄河雨课堂' => RainServer.huanghe,
      _ => RainServer.yuketang,
    };
  }

  static RainServer? fromUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    final host = uri?.host.toLowerCase() ?? '';
    for (final server in RainServer.values) {
      if (host == server.host) return server;
    }
    if (host.endsWith('.yuketang.cn')) {
      final sub = host.split('.').first;
      return switch (sub) {
        'pro' => RainServer.pro,
        'changjiang' => RainServer.changjiang,
        'huanghe' => RainServer.huanghe,
        _ => RainServer.yuketang,
      };
    }
    return null;
  }
}

/// 课程助手账号
class HelperAccount {
  final String uid;
  final String name;
  final String phone;
  final String school;
  final String avatar;
  final HelperPlatform platform;
  final RainServer? server;
  final bool status;
  final Map<String, dynamic>? deviceInfo;
  final Map<String, String>? imAccount;

  const HelperAccount({
    required this.uid,
    required this.name,
    this.phone = '',
    this.school = '',
    this.avatar = '',
    required this.platform,
    this.server,
    this.status = true,
    this.deviceInfo,
    this.imAccount,
  });

  RainServer get effectiveServer => server ?? RainServer.yuketang;

  HelperAccount copyWith({
    String? uid,
    String? name,
    String? phone,
    String? school,
    String? avatar,
    HelperPlatform? platform,
    RainServer? server,
    bool? status,
    Map<String, dynamic>? deviceInfo,
    Map<String, String>? imAccount,
  }) {
    return HelperAccount(
      uid: uid ?? this.uid,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      school: school ?? this.school,
      avatar: avatar ?? this.avatar,
      platform: platform ?? this.platform,
      server: server ?? this.server,
      status: status ?? this.status,
      deviceInfo: deviceInfo ?? this.deviceInfo,
      imAccount: imAccount ?? this.imAccount,
    );
  }

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'name': name,
        'phone': phone,
        'school': school,
        'avatar': avatar,
        'platform': platform.name,
        if (server != null) 'server': server!.name,
        'status': status,
        if (deviceInfo != null) 'deviceInfo': deviceInfo,
        if (imAccount != null) 'imAccount': imAccount,
      };

  factory HelperAccount.fromJson(Map<String, dynamic> json) {
    final platform = HelperPlatform.fromString(json['platform']?.toString());
    return HelperAccount(
      uid: (json['uid'] ?? '').toString(),
      name: (json['name'] ?? '未知用户').toString(),
      phone: (json['phone'] ?? '').toString(),
      school: (json['school'] ?? '').toString(),
      avatar: (json['avatar'] ?? '').toString(),
      platform: platform,
      server: platform == HelperPlatform.rainClassroom
          ? RainServer.fromString(json['server']?.toString())
          : null,
      status: json['status'] is bool ? json['status'] as bool : true,
      deviceInfo: json['deviceInfo'] is Map
          ? Map<String, dynamic>.from(json['deviceInfo'] as Map)
          : null,
      imAccount: json['imAccount'] is Map
          ? (json['imAccount'] as Map).map(
              (k, v) => MapEntry(k.toString(), v.toString()),
            )
          : null,
    );
  }
}

/// 课程模型
class HelperCourse {
  final String courseId;
  final String classId;
  final String cpi;
  final String name;
  final String teacher;
  final String image;
  final String note;
  final HelperPlatform platform;
  final RainServer? server;
  final String? lessonId;

  const HelperCourse({
    required this.courseId,
    required this.classId,
    this.cpi = '',
    required this.name,
    this.teacher = '',
    this.image = '',
    this.note = '',
    required this.platform,
    this.server,
    this.lessonId,
  });

  bool get isOnLesson =>
      platform == HelperPlatform.rainClassroom &&
      lessonId != null &&
      lessonId!.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'courseId': courseId,
        'classId': classId,
        'cpi': cpi,
        'name': name,
        'teacher': teacher,
        'image': image,
        'note': note,
        'platform': platform.name,
        if (server != null) 'server': server!.name,
        if (lessonId != null) 'lessonId': lessonId,
        'isOnLesson': isOnLesson,
      };

  factory HelperCourse.fromJson(Map<String, dynamic> json) {
    final platform = HelperPlatform.fromString(json['platform']?.toString());
    return HelperCourse(
      courseId: (json['courseId'] ?? '').toString(),
      classId: (json['classId'] ?? '').toString(),
      cpi: (json['cpi'] ?? '').toString(),
      name: (json['name'] ?? '未知课程').toString(),
      teacher: (json['teacher'] ?? '').toString(),
      image: (json['image'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      platform: platform,
      server: json['server'] != null
          ? RainServer.fromString(json['server'].toString())
          : null,
      lessonId: json['lessonId']?.toString(),
    );
  }
}

/// 课程活动模型（学习通）
class HelperActivity {
  final String id;
  final int type;
  final String name;
  final String description;
  final String url;
  final bool status;
  final int attendNum;
  final int startTime;
  final String? signType;

  const HelperActivity({
    required this.id,
    required this.type,
    required this.name,
    this.description = '',
    this.url = '',
    this.status = false,
    this.attendNum = 0,
    this.startTime = 0,
    this.signType,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'name': name,
        'description': description,
        'url': url,
        'status': status,
        'attendNum': attendNum,
        'startTime': startTime,
        if (signType != null) 'signType': signType,
      };
}

/// 单账号签到结果
class AccountSignResult {
  final String uid;
  final String name;
  final bool success;
  final String message;
  final String? raw;

  const AccountSignResult({
    required this.uid,
    required this.name,
    required this.success,
    required this.message,
    this.raw,
  });

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'name': name,
        'success': success,
        'message': message,
        if (raw != null) 'raw': raw,
      };
}

/// 二维码签到汇总结果
class QrSignResult {
  final HelperPlatform platform;
  final RainServer? server;
  final String url;
  final String activeId;
  final List<AccountSignResult> results;
  final bool skippedByCooldown;

  const QrSignResult({
    required this.platform,
    this.server,
    required this.url,
    this.activeId = '',
    required this.results,
    this.skippedByCooldown = false,
  });

  int get successCount => results.where((r) => r.success).length;
  bool get allSuccess =>
      results.isNotEmpty && results.every((r) => r.success);

  Map<String, dynamic> toJson() => {
        'platform': platform.name,
        if (server != null) 'server': server!.name,
        'url': url,
        'activeId': activeId,
        'skippedByCooldown': skippedByCooldown,
        'successCount': successCount,
        'totalCount': results.length,
        'results': results.map((r) => r.toJson()).toList(),
      };
}

/// 自动答题事件
class AutoAnswerEvent {
  final String problemId;
  final String question;
  final String answer;
  final bool submitted;
  final String message;
  final DateTime time;

  AutoAnswerEvent({
    required this.problemId,
    required this.question,
    required this.answer,
    required this.submitted,
    required this.message,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'problemId': problemId,
        'question': question,
        'answer': answer,
        'submitted': submitted,
        'message': message,
        'time': time.toIso8601String(),
      };
}
