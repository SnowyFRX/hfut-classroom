import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/models.dart';
import 'package:hfut_live/classroom_core/qr_sign_dispatcher.dart';
import 'package:hfut_live/classroom_core/store.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/services/qr_decode.dart';

void main() {
  late Directory tempDir;
  late AgentStore agentStore;
  late HelperStore helperStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('classroom_core_test_');
    agentStore = AgentStore(tempDir.path);
    await agentStore.initialize();
    helperStore = HelperStore(agentStore);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('HelperStore 多账号与 Cookie 隔离', () {
    test('支持多平台多账号持久化与活跃账号切换', () async {
      const cx1 = HelperAccount(
        uid: 'cx_1001',
        name: '张三',
        phone: '13800000001',
        school: '合肥工业大学',
        platform: HelperPlatform.chaoxing,
      );
      const rc1 = HelperAccount(
        uid: 'rc_2001',
        name: '李四',
        phone: '13800000002',
        school: '合肥工业大学',
        platform: HelperPlatform.rainClassroom,
        server: RainServer.changjiang,
      );

      await helperStore.saveAccount(cx1);
      await helperStore.saveAccount(rc1);

      final all = await helperStore.loadAccounts();
      expect(all.length, 2);

      final cxActive = await helperStore.activeAccount(HelperPlatform.chaoxing);
      expect(cxActive?.uid, 'cx_1001');

      final rcActive = await helperStore.activeAccount(
        HelperPlatform.rainClassroom,
      );
      expect(rcActive?.uid, 'rc_2001');
      expect(rcActive?.effectiveServer, RainServer.changjiang);

      final cjAccounts = await helperStore.accountsFor(
        HelperPlatform.rainClassroom,
        server: RainServer.changjiang,
      );
      expect(cjAccounts.length, 1);

      final proAccounts = await helperStore.accountsFor(
        HelperPlatform.rainClassroom,
        server: RainServer.pro,
      );
      expect(proAccounts, isEmpty);

      await helperStore.removeAccount('cx_1001');
      expect(await helperStore.activeAccount(HelperPlatform.chaoxing), isNull);
    });

    test('学习通与雨课堂 Cookie 按账号和域名严格隔离', () async {
      final cxUri = Uri.parse('https://mobilelearn.chaoxing.com/widget/sign/e');
      final rcUri = Uri.parse('https://changjiang.yuketang.cn/api/v3/lesson');

      await helperStore.saveCookies(
        'u_same',
        cxUri,
        [Cookie('cx_sid', 'alpha')..domain = '.chaoxing.com'],
        platform: HelperPlatform.chaoxing,
      );
      await helperStore.saveCookies(
        'u_same',
        rcUri,
        [Cookie('sessionid', 'beta')..domain = 'changjiang.yuketang.cn'],
        platform: HelperPlatform.rainClassroom,
        server: RainServer.changjiang,
      );

      // 学习通 jar 只能读到 chaoxing.com 的 Cookie，读不到 yuketang.cn
      final cxJar = await helperStore.cookieJarFor(
        'u_same',
        HelperPlatform.chaoxing,
      );
      expect((await cxJar.loadForRequest(cxUri)).map((c) => c.name), ['cx_sid']);
      expect(await cxJar.loadForRequest(rcUri), isEmpty);

      // 雨课堂 jar 只能读到对应服务器的 Cookie，读不到 chaoxing.com
      final rcJar = await helperStore.cookieJarFor(
        'u_same',
        HelperPlatform.rainClassroom,
        server: RainServer.changjiang,
      );
      expect(
        (await rcJar.loadForRequest(rcUri)).map((c) => c.name),
        ['sessionid'],
      );
      expect(await rcJar.loadForRequest(cxUri), isEmpty);

      // 荷塘雨课堂 jar 读不到长江雨课堂的 host-only Cookie
      final proJar = await helperStore.cookieJarFor(
        'u_same',
        HelperPlatform.rainClassroom,
        server: RainServer.pro,
      );
      expect(
        await proJar.loadForRequest(
          Uri.parse('https://pro.yuketang.cn/api/v3/lesson'),
        ),
        isEmpty,
      );

      // 不同 uid 之间完全隔离
      final otherCxJar = await helperStore.cookieJarFor(
        'u_other',
        HelperPlatform.chaoxing,
      );
      expect(await otherCxJar.loadForRequest(cxUri), isEmpty);

      // Cookie 持久化文件名为 helper-cookies-<uid>.json
      expect(
        File(helperStore.cookieFilePath('u_same')).existsSync(),
        isTrue,
      );
    });
  });

  group('QrSignDispatcher 分类、冷却与解码', () {
    test('正确识别学习通与 4 种雨课堂动态二维码', () {
      final dispatcher = QrSignDispatcher(helperStore);

      final cx = dispatcher.classifyQr(
        'https://mobilelearn.chaoxing.com/widget/sign/e?id=998877&c=1',
      );
      expect(cx.kind, QrSignKind.chaoxing);
      expect(cx.activeId, '998877');

      final servers = <RainServer, String>{
        RainServer.yuketang:
            'https://www.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?t=1',
        RainServer.pro:
            'https://pro.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?t=2',
        RainServer.changjiang:
            'https://changjiang.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?t=3',
        RainServer.huanghe:
            'https://huanghe.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?t=4',
      };

      for (final entry in servers.entries) {
        final cls = dispatcher.classifyQr(entry.value);
        expect(cls.kind, QrSignKind.rainClassroom);
        expect(cls.server, entry.key);
      }

      final unknown = dispatcher.classifyQr('https://example.com/hello');
      expect(unknown.kind, QrSignKind.unknown);
    });

    test('signFromText 在冷却期内防重跳过', () async {
      final dispatcher = QrSignDispatcher(
        helperStore,
        cooldown: const Duration(seconds: 30),
      );
      const qr =
          'https://changjiang.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?token=abc';

      final first = await dispatcher.signFromText(qr);
      expect(first.skippedByCooldown, isFalse);
      expect(first.platform, HelperPlatform.rainClassroom);
      expect(first.server, RainServer.changjiang);

      final second = await dispatcher.signFromText(qr);
      expect(second.skippedByCooldown, isTrue);
      expect(second.results, isEmpty);
    });

    test('signFromPng 可解码 PNG 二维码并支持 autoSign 开关', () async {
      final dispatcher = QrSignDispatcher(helperStore);
      const qr = 'https://pro.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?k=1';
      final png = encodeQrPreview(qr);

      final previewOnly = await dispatcher.signFromPng(png, autoSign: false);
      expect(previewOnly.found, isTrue);
      expect(previewOnly.decodedText, qr);
      expect(previewOnly.classification?.kind, QrSignKind.rainClassroom);
      expect(previewOnly.classification?.server, RainServer.pro);
      expect(previewOnly.signResult, isNull);

      final autoSigned = await dispatcher.signFromPng(png, autoSign: true);
      expect(autoSigned.found, isTrue);
      expect(autoSigned.signResult, isNotNull);
      expect(autoSigned.signResult?.skippedByCooldown, isFalse);
      expect(autoSigned.signResult?.server, RainServer.pro);

      // 冷却期内再次识别同一图片会触发防重
      final deduped = await dispatcher.signFromPng(png, autoSign: true);
      expect(deduped.signResult?.skippedByCooldown, isTrue);
    });
  });
}
