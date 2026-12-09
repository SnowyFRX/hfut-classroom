import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../classroom_core/models.dart';
import '../classroom_core/store.dart';
import '../cli/store.dart';
import '../course_helper/platform.dart';
import '../course_helper/session/account.dart';
import '../course_helper/session/cookie.dart';
import '../course_helper/utils/storage.dart';
import '../models/settings.dart';
import '../relay/server.dart';
import '../relay/tunnel_manager.dart';
import 'hfut_api.dart';
import 'storage.dart';

/// 桌面端（Win/Linux）胖客户端内置中继主机服务：
/// 在本地托管 `RelayServer` + EasyTier（`--no-tun` P2P 打洞发布）+ `frpc` 公网发布。
class DesktopRelayHostService extends ChangeNotifier {
  static const String ownerKeySecret = 'host_owner_key';
  static const String accessKeySecret = 'host_access_key';
  static const String p2pSecretKey = 'host_p2p_secret';
  static const String frpTokenSecret = 'host_frp_token';

  static const Set<String> defaultMediaHosts = {
    '172.31.241.177',
    '172.31.241.28',
  };

  final AppStorage storage;
  final HfutApi? mainApi;
  final Future<void> Function(bool active)? onHostStateChanged;

  RelayServer? _server;
  EasyTierTunnelManager? _easytier;
  FrpcTunnelManager? _frpc;
  TunnelRuntimeStatus _easytierStatus = const TunnelRuntimeStatus();
  TunnelRuntimeStatus _frpcStatus = const TunnelRuntimeStatus();
  bool _busy = false;
  bool _disposed = false;
  String? _lastError;
  Uri? _effectiveOrigin;
  int _lastSyncedAccounts = 0;

  DesktopRelayHostService({
    required this.storage,
    this.mainApi,
    this.onHostStateChanged,
  });

  bool get supported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  bool get busy => _busy;
  bool get running => _server?.running == true;
  int get listeningPort => _server?.listeningPort ?? 0;
  int get pairedDeviceCount => _server?.pairedDeviceCount ?? 0;
  int get syncedAccountCount => _lastSyncedAccounts;
  Uri? get effectiveOrigin => _effectiveOrigin;
  TunnelRuntimeStatus get easytierStatus => _easytierStatus;
  TunnelRuntimeStatus get frpcStatus => _frpcStatus;
  String? get lastError => _lastError;

  static String generateRandomHex([int bytes = 32]) {
    final rng = Random.secure();
    return List.generate(
      bytes,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// 启动本机中继服务端以及配置的 EasyTier / frpc 发布隧道
  Future<void> startHost(AppSettings settings) async {
    if (!supported) {
      throw StateError('仅桌面端（Windows / Linux / macOS）支持运行本机中继主机。');
    }
    if (_busy) return;
    _busy = true;
    _lastError = null;
    _notify();

    try {
      await _stopInternal(notify: false);

      var ownerKey = (await storage.secret(ownerKeySecret)).trim();
      if (ownerKey.length < 32) {
        throw StateError('本机中继管理密钥至少需要 32 位字符，请先生成或填写。');
      }
      final accessKey = (await storage.secret(accessKeySecret)).trim();
      final p2pSecret = (await storage.secret(p2pSecretKey)).trim();
      final frpToken = (await storage.secret(frpTokenSecret)).trim();

      final agentStore = AgentStore(storage.root.path);
      await agentStore.initialize();

      await syncCourseHelperAccounts();

      final hostApiSettings = AppSettings.fromJson({
        ...settings.toJson(),
        'external': false,
        'relayBase': '',
        'relayMode': RelayConnectionMode.direct.name,
      });
      final hostApi = HfutApi(hostApiSettings);
      final sessionToken = (await storage.secret('session_token')).trim();
      final fallbackToken = sessionToken.isNotEmpty
          ? sessionToken
          : (mainApi?.settings.usingRelay == false
                ? (mainApi?.sessionToken ?? '')
                : '');
      if (fallbackToken.isNotEmpty) {
        try {
          await hostApi.restoreToken(fallbackToken);
        } catch (_) {
          // 网络离线或学校会话已过期时仍允许启动纯中继和课程助手
        }
      }

      final publicOrigin =
          relayOrigin(settings.hostPublicUrl) ??
          Uri.parse('http://127.0.0.1:${settings.hostPort}');
      _effectiveOrigin = publicOrigin;

      final server = RelayServer(
        api: hostApi,
        store: agentStore,
        origin: publicOrigin,
        ownerKey: ownerKey,
        accessKey: accessKey,
        mediaHosts: defaultMediaHosts,
        readSecret: storage.secret,
      );
      await server.start(port: settings.hostPort);
      _server = server;

      if (settings.hostP2pEnabled &&
          settings.hostP2pNetworkName.trim().isNotEmpty &&
          p2pSecret.isNotEmpty) {
        final et = EasyTierTunnelManager(
          stateDir: storage.root.path,
          instanceTag: 'easytier-host',
          onStatusChanged: (st) {
            _easytierStatus = st;
            _notify();
          },
        );
        _easytier = et;
        try {
          await et.start(
            EasyTierConfig(
              role: EasyTierRole.host,
              instanceName: 'hfut-desktop-host',
              networkName: settings.hostP2pNetworkName.trim(),
              networkSecret: p2pSecret,
              peerUrls: [
                if (settings.hostP2pPeerUrl.trim().isNotEmpty)
                  settings.hostP2pPeerUrl.trim(),
              ],
              virtualIp: settings.hostP2pVirtualIp.trim(),
              hostname: settings.hostNodeName.trim(),
              rpcPortalPort: 15888,
              noTun: true,
            ),
            coreBinaryPath: settings.easytierCorePath,
            cliBinaryPath: settings.easytierCliPath,
          );
        } catch (e) {
          _easytierStatus = TunnelRuntimeStatus(
            running: false,
            state: 'error',
            summary: 'EasyTier 启动失败：$e',
            lastError: '$e',
          );
        }
      } else {
        _easytierStatus = TunnelRuntimeStatus(
          running: false,
          state: 'stopped',
          summary: settings.hostP2pEnabled ? '未填写 P2P 网络名称或密钥' : '未启用',
        );
      }

      if (settings.hostFrpEnabled && settings.hostFrpServer.trim().isNotEmpty) {
        final frpc = FrpcTunnelManager(
          stateDir: storage.root.path,
          instanceTag: 'frpc-host',
          onStatusChanged: (st) {
            _frpcStatus = st;
            _notify();
          },
        );
        _frpc = frpc;
        try {
          await frpc.start(
            FrpcConfig(
              serverAddr: settings.hostFrpServer.trim(),
              serverPort: settings.hostFrpPort,
              token: frpToken,
              proxyName: 'hfut-${settings.hostNodeName.trim()}',
              localPort: server.listeningPort,
              remotePort: settings.hostFrpRemotePort,
            ),
            binaryPath: settings.frpcPath,
          );
        } catch (e) {
          _frpcStatus = TunnelRuntimeStatus(
            running: false,
            state: 'error',
            summary: 'frpc 启动失败：$e',
            lastError: '$e',
          );
        }
      } else {
        _frpcStatus = TunnelRuntimeStatus(
          running: false,
          state: 'stopped',
          summary: settings.hostFrpEnabled ? '未填写 frps 服务器地址' : '未启用',
        );
      }

      await onHostStateChanged?.call(true);
    } catch (e) {
      _lastError = '$e';
      await _stopInternal(notify: false);
      rethrow;
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// 停止本机中继与发布隧道
  Future<void> stopHost() async {
    if (_busy) return;
    _busy = true;
    _notify();
    try {
      await _stopInternal(notify: false);
      await onHostStateChanged?.call(false);
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<void> _stopInternal({bool notify = true}) async {
    final frpc = _frpc;
    _frpc = null;
    if (frpc != null) {
      await frpc.stop();
    }
    _frpcStatus = const TunnelRuntimeStatus();

    final et = _easytier;
    _easytier = null;
    if (et != null) {
      await et.stop();
    }
    _easytierStatus = const TunnelRuntimeStatus();

    final srv = _server;
    _server = null;
    if (srv != null) {
      await srv.close();
    }
    _effectiveOrigin = null;
    if (notify) _notify();
  }

  /// 刷新 EasyTier 对端节点 P2P 状态
  Future<void> refreshTunnelStatus() async {
    final et = _easytier;
    if (et != null) {
      _easytierStatus = await et.refreshPeers();
      _notify();
    }
  }

  /// 将桌面端课程助手（学习通 / 雨课堂）已登录账号与 Cookie 同步到本机 `HelperStore`
  Future<int> syncCourseHelperAccounts() async {
    final agentStore = AgentStore(storage.root.path);
    await agentStore.initialize();
    final helperStore = HelperStore(agentStore);
    var count = 0;

    try {
      final prefs = StorageManager.prefs;
      for (final pType in [PlatformType.chaoxing, PlatformType.rainClassroom]) {
        final accounts = AccountManager.getAccountsForPlatform(pType);
        final activeUid = AccountManager.getSessionIdForPlatform(pType);
        final hPlatform = pType == PlatformType.chaoxing
            ? HelperPlatform.chaoxing
            : HelperPlatform.rainClassroom;

        for (final user in accounts) {
          RainServer? rainServer;
          if (pType == PlatformType.rainClassroom) {
            final serverStr = user.deviceInfo?['server']?.toString();
            rainServer = serverStr != null && serverStr.isNotEmpty
                ? RainServer.fromString(serverStr)
                : RainServer.fromString(PlatformManager().currentServer.name);
          }

          await helperStore.saveAccount(
            HelperAccount(
              uid: user.uid,
              name: user.name,
              phone: user.phone,
              school: user.school,
              avatar: user.avatar,
              platform: hPlatform,
              server: rainServer,
              status: user.status,
              deviceInfo: user.deviceInfo,
              imAccount: user.imAccount,
            ),
            setActive: user.uid == activeUid,
          );

          await _syncUserCookies(
            uid: user.uid,
            platform: hPlatform,
            rainServer: rainServer,
            prefsRaw: prefs.getString('cookies_${user.uid}'),
            helperStore: helperStore,
          );
          if (hPlatform == HelperPlatform.rainClassroom) {
            await _syncUserCookies(
              uid: user.uid,
              platform: hPlatform,
              rainServer: rainServer,
              prefsRaw: prefs.getString('cookies_app_${user.uid}'),
              helperStore: helperStore,
              slot: CookieSlot.app,
            );
          }
          count++;
        }
      }
    } catch (_) {
      // 测试环境或尚未初始化课程助手持久化时忽略
    }

    _lastSyncedAccounts = count;
    if (_server != null) {
      unawaited(_server!.autoSign.notifyAccountsChanged());
    }
    _notify();
    return count;
  }

  Future<void> _syncUserCookies({
    required String uid,
    required HelperPlatform platform,
    required RainServer? rainServer,
    required String? prefsRaw,
    required HelperStore helperStore,
    CookieSlot slot = CookieSlot.web,
  }) async {
    final targetUri = platform == HelperPlatform.chaoxing
        ? Uri.parse('https://mooc1-1.chaoxing.com/')
        : Uri.parse((rainServer ?? RainServer.yuketang).baseUrl);

    final jar = slot == CookieSlot.app
        ? CookieManager.getAppCookieJarForUser(uid)
        : CookieManager.getCookieJarForUser(uid);
    if (jar != null) {
      final memCookies = await jar.loadForRequest(targetUri);
      if (memCookies.isNotEmpty) {
        await helperStore.saveCookies(
          uid,
          targetUri,
          memCookies,
          platform: platform,
          server: rainServer,
          slot: slot,
        );
        return;
      }
    }

    if (prefsRaw == null || prefsRaw.trim().isEmpty) return;
    try {
      final list = jsonDecode(prefsRaw);
      if (list is! List) return;
      final byUri = <Uri, List<Cookie>>{};
      for (final item in list.whereType<Map>()) {
        final name = '${item['name'] ?? ''}'.trim();
        final value = '${item['value'] ?? ''}';
        if (name.isEmpty) continue;
        final cookie = Cookie(name, value)
          ..domain = item['domain']?.toString()
          ..path = item['path']?.toString() ?? '/'
          ..secure = item['secure'] == true
          ..httpOnly = item['httpOnly'] == true;
        final expRaw = item['expires']?.toString();
        if (expRaw != null && expRaw.isNotEmpty) {
          cookie.expires = DateTime.tryParse(expRaw);
        }
        final host = item['originHost']?.toString().trim() ?? '';
        final uri = host.isNotEmpty
            ? Uri(scheme: 'https', host: host)
            : targetUri;
        byUri.putIfAbsent(uri, () => []).add(cookie);
      }
      for (final entry in byUri.entries) {
        if (entry.value.isNotEmpty) {
          await helperStore.saveCookies(
            uid,
            entry.key,
            entry.value,
            platform: platform,
            server: rainServer,
            slot: slot,
          );
        }
      }
    } catch (_) {}
  }

  /// 签发配对码使用的一次性邀请 Token（15 分钟内未使用即作废）
  String? issueInviteToken() {
    final srv = _server;
    if (srv == null || !srv.running) return null;
    return srv.issueInviteToken();
  }

  /// 直接在本机签发一个可粘贴使用的设备 Token
  Future<String?> issueLocalDeviceToken() async {
    final srv = _server;
    if (srv == null || !srv.running) return null;
    final token = await srv.issueLocalDeviceToken();
    _notify();
    return token;
  }

  /// 生成客户端一键导入的连接口令 `hfut-relay://v1/...`
  Future<String> exportShareBundle(
    AppSettings settings, {
    bool includeSecrets = true,
    String deviceToken = '',
  }) async {
    final accessKey = includeSecrets
        ? (await storage.secret(accessKeySecret)).trim()
        : '';
    final p2pSecret = includeSecrets
        ? (await storage.secret(p2pSecretKey)).trim()
        : '';
    final bundle = RelayShareBundle(
      mode: settings.hostFrpEnabled && settings.hostP2pEnabled
          ? 'dual'
          : (settings.hostP2pEnabled ? 'p2p' : 'https'),
      relayUrl: settings.hostPublicUrl.trim(),
      accessKey: accessKey,
      p2pPeerUrl: settings.hostP2pPeerUrl.trim(),
      p2pNetworkName: settings.hostP2pNetworkName.trim(),
      p2pNetworkSecret: p2pSecret,
      p2pTargetVirtualIp: settings.hostP2pVirtualIp.trim(),
      p2pTargetPort: settings.hostPort,
      hostNodeName: settings.hostNodeName.trim(),
      deviceToken: includeSecrets ? deviceToken.trim() : '',
    );
    return bundle.encode(includeSecrets: includeSecrets);
  }

  /// 为移动端生成一次性扫码一键配对口令（含接入参数、网关/P2P 密钥与专属设备 Token）
  Future<String> createMobilePairBundle(AppSettings settings) async {
    if (!running) {
      throw StateError('请先点击「保存并启动本机主机」后再生成手机扫码配对码。');
    }
    final hasHttps = relayOrigin(settings.hostPublicUrl) != null;
    final p2pSecret = (await storage.secret(p2pSecretKey)).trim();
    final hasP2p =
        settings.hostP2pEnabled &&
        settings.hostP2pNetworkName.trim().isNotEmpty &&
        p2pSecret.isNotEmpty;
    if (!hasHttps && !hasP2p) {
      throw StateError(
        '请至少配置「公网 HTTPS 入口地址」或启用并填写「EasyTier P2P 网络名称与密钥」后再生成扫码配对码。',
      );
    }
    final token = await issueLocalDeviceToken();
    if (token == null || token.isEmpty) {
      throw StateError('本机中继主机未就绪，暂时无法签发设备凭证。');
    }
    return exportShareBundle(
      settings,
      includeSecrets: true,
      deviceToken: token,
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_stopInternal(notify: false));
    super.dispose();
  }
}
