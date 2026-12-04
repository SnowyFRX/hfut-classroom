import 'dart:convert';

import 'package:dio/dio.dart';

/// 通用 Webhook 推送器（支持钉钉、企业微信、飞书/Lark、Server酱、PushPlus、Bark 及自定义 JSON）
class WebhookNotifier {
  final Dio dio;

  WebhookNotifier({Dio? dio})
    : dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              sendTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 8),
            ),
          );

  /// 根据目标 URL 自动识别渠道并构造对应 JSON body
  static ({String targetUrl, Map<String, dynamic> payload, String channel})
  buildPayload(
    String rawUrl, {
    required String title,
    required String content,
    String level = 'info',
    DateTime? now,
  }) {
    final url = rawUrl.trim();
    final low = url.toLowerCase();
    final text = content.trim().isNotEmpty ? '$title\n$content' : title;

    if (low.contains('oapi.dingtalk.com/robot/send')) {
      return (
        targetUrl: url,
        channel: 'dingtalk',
        payload: {
          'msgtype': 'text',
          'text': {'content': text},
        },
      );
    }

    if (low.contains('qyapi.weixin.qq.com/cgi-bin/webhook/send')) {
      return (
        targetUrl: url,
        channel: 'wecom',
        payload: {
          'msgtype': 'text',
          'text': {'content': text},
        },
      );
    }

    if (low.contains('open.feishu.cn/open-apis/bot/v2/hook') ||
        low.contains('open.larksuite.com')) {
      return (
        targetUrl: url,
        channel: 'feishu',
        payload: {
          'msg_type': 'text',
          'content': {'text': text},
        },
      );
    }

    if (low.contains('sctapi.ftqq.com')) {
      return (
        targetUrl: url,
        channel: 'serverchan',
        payload: {'title': title, 'desp': content.isNotEmpty ? content : title},
      );
    }

    if (low.contains('pushplus.plus')) {
      final uri = Uri.tryParse(url);
      final token = uri?.queryParameters['token'] ?? '';
      return (
        targetUrl: url,
        channel: 'pushplus',
        payload: {
          if (token.isNotEmpty) 'token': token,
          'title': title,
          'content': content.isNotEmpty ? content : title,
        },
      );
    }

    if (low.contains('api.day.app')) {
      return (
        targetUrl: url,
        channel: 'bark',
        payload: {'title': title, 'body': content.isNotEmpty ? content : title},
      );
    }

    final ts = ((now ?? DateTime.now()).millisecondsSinceEpoch / 1000).floor();
    return (
      targetUrl: url,
      channel: 'generic',
      payload: {
        'title': title,
        'content': content,
        'level': level,
        'source': 'hfut_classroom',
        'timestamp': ts,
      },
    );
  }

  /// 识别渠道人类可读名称（用于 UI 提示）
  static String detectChannelLabel(String rawUrl) {
    final low = rawUrl.trim().toLowerCase();
    if (low.isEmpty) return '未配置';
    if (low.contains('oapi.dingtalk.com')) return '钉钉机器人';
    if (low.contains('qyapi.weixin.qq.com')) return '企业微信机器人';
    if (low.contains('open.feishu.cn') || low.contains('open.larksuite.com')) {
      return '飞书 / Lark 机器人';
    }
    if (low.contains('sctapi.ftqq.com')) return 'Server酱';
    if (low.contains('pushplus.plus')) return 'PushPlus';
    if (low.contains('api.day.app')) return 'Bark';
    return '自定义 JSON Webhook';
  }

  /// 发送通知（仅允许 http/https，任何网络/HTTP 异常均吞掉转为返回状态）
  Future<({bool ok, String detail})> send({
    required String url,
    required String title,
    required String content,
    String level = 'info',
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return (ok: false, detail: '未配置 Webhook 地址');
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return (ok: false, detail: 'Webhook 地址必须以 http:// 或 https:// 开头');
    }

    final built = buildPayload(
      trimmed,
      title: title,
      content: content,
      level: level,
    );
    try {
      final resp = await dio.post<dynamic>(
        built.targetUrl,
        data: jsonEncode(built.payload),
        options: Options(
          headers: {
            'Content-Type': 'application/json; charset=utf-8',
            'User-Agent': 'HFUTClassroom-AutoSign/1.0',
          },
          validateStatus: (status) => status != null && status < 600,
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return (ok: true, detail: 'HTTP $code (${built.channel})');
      }
      return (ok: false, detail: 'HTTP $code');
    } catch (e) {
      return (ok: false, detail: '$e');
    }
  }
}
