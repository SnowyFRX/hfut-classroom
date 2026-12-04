import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/webhook_notifier.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);
}

void main() {
  group('WebhookNotifier 7 种渠道识别与推送校验', () {
    test('自动识别钉钉 / 企微 / 飞书 / Server酱 / PushPlus / Bark / 通用 JSON', () {
      const title = '签到提醒';
      const content = '高等数学已签到';

      final dd = WebhookNotifier.buildPayload(
        'https://oapi.dingtalk.com/robot/send?access_token=t1',
        title: title,
        content: content,
      );
      expect(dd.channel, 'dingtalk');
      expect(dd.payload['msgtype'], 'text');
      expect((dd.payload['text'] as Map)['content'], '$title\n$content');
      expect(WebhookNotifier.detectChannelLabel(dd.targetUrl), '钉钉机器人');

      final wc = WebhookNotifier.buildPayload(
        'https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=k1',
        title: title,
        content: content,
      );
      expect(wc.channel, 'wecom');
      expect(wc.payload['msgtype'], 'text');
      expect(WebhookNotifier.detectChannelLabel(wc.targetUrl), '企业微信机器人');

      final fs = WebhookNotifier.buildPayload(
        'https://open.feishu.cn/open-apis/bot/v2/hook/abc',
        title: title,
        content: content,
      );
      expect(fs.channel, 'feishu');
      expect(fs.payload['msg_type'], 'text');
      expect((fs.payload['content'] as Map)['text'], '$title\n$content');
      expect(WebhookNotifier.detectChannelLabel(fs.targetUrl), '飞书 / Lark 机器人');

      final lark = WebhookNotifier.buildPayload(
        'https://open.larksuite.com/open-apis/bot/v2/hook/xyz',
        title: title,
        content: content,
      );
      expect(lark.channel, 'feishu');

      final sc = WebhookNotifier.buildPayload(
        'https://sctapi.ftqq.com/SCT123.send',
        title: title,
        content: content,
      );
      expect(sc.channel, 'serverchan');
      expect(sc.payload['title'], title);
      expect(sc.payload['desp'], content);
      expect(WebhookNotifier.detectChannelLabel(sc.targetUrl), 'Server酱');

      final pp = WebhookNotifier.buildPayload(
        'https://www.pushplus.plus/send?token=abc123',
        title: title,
        content: content,
      );
      expect(pp.channel, 'pushplus');
      expect(pp.payload['token'], 'abc123');
      expect(pp.payload['title'], title);
      expect(pp.payload['content'], content);
      expect(WebhookNotifier.detectChannelLabel(pp.targetUrl), 'PushPlus');

      final bk = WebhookNotifier.buildPayload(
        'https://api.day.app/mykey/',
        title: title,
        content: content,
      );
      expect(bk.channel, 'bark');
      expect(bk.payload['title'], title);
      expect(bk.payload['body'], content);
      expect(WebhookNotifier.detectChannelLabel(bk.targetUrl), 'Bark');

      final gen = WebhookNotifier.buildPayload(
        'https://example.com/hook',
        title: title,
        content: content,
        level: 'warn',
        now: DateTime.fromMillisecondsSinceEpoch(1730000000000),
      );
      expect(gen.channel, 'generic');
      expect(gen.payload['level'], 'warn');
      expect(gen.payload['source'], 'hfut_classroom');
      expect(gen.payload['timestamp'], 1730000000);
      expect(WebhookNotifier.detectChannelLabel(gen.targetUrl), '自定义 JSON Webhook');
    });

    test('send 拦截非 http(s) 协议且合法地址正常投递', () async {
      String? capturedUrl;
      Map<String, dynamic>? capturedBody;

      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          capturedUrl = options.uri.toString();
          capturedBody =
              jsonDecode('${options.data}') as Map<String, dynamic>;
          return ResponseBody.fromString('{"errcode":0}', 200);
        });

      final notifier = WebhookNotifier(dio: dio);

      final emptyRes = await notifier.send(url: '', title: 't', content: 'c');
      expect(emptyRes.ok, isFalse);

      final fileRes = await notifier.send(
        url: 'file:///etc/passwd',
        title: 't',
        content: 'c',
      );
      expect(fileRes.ok, isFalse);

      final ftpRes = await notifier.send(
        url: 'ftp://example.com/hook',
        title: 't',
        content: 'c',
      );
      expect(ftpRes.ok, isFalse);

      final okRes = await notifier.send(
        url: 'https://www.pushplus.plus/send?token=tok_xyz',
        title: '测试标题',
        content: '测试正文',
      );
      expect(okRes.ok, isTrue);
      expect(okRes.detail, contains('pushplus'));
      expect(capturedUrl, 'https://www.pushplus.plus/send?token=tok_xyz');
      expect(capturedBody?['token'], 'tok_xyz');
      expect(capturedBody?['title'], '测试标题');
    });
  });
}
