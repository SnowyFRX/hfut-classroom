import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_baidu_mapapi_base/flutter_baidu_mapapi_base.dart';
import 'package:flutter_bmflocation/flutter_bmflocation.dart';

import 'platform.dart';
import 'push/easemob.dart';
import 'push/notification.dart';
import 'session/account.dart';
import 'session/cookie.dart';
import 'utils/logger.dart';
import 'utils/storage.dart';

const _baiduMapIosAk = 'ctB8LatQK24AeNLvBo2upeKtmTsYthdQ';

/// 课程助手全局 Navigator Key，用于在无 context 时展示弹窗/跳转。
/// 由主应用或课程助手局部 Navigator 挂载，不在此处创建嵌套 MaterialApp。
final GlobalKey<NavigatorState> courseHelperNavigatorKey =
    GlobalKey<NavigatorState>();

/// 兼容上游命名的别名
GlobalKey<NavigatorState> get navigatorKey => courseHelperNavigatorKey;

/// 可选的 API 层初始化钩子，由 api 层或主入口注入，避免基础层直接依赖 api/
Future<void> Function()? courseHelperApiInitializer;

Future<void>? _initFuture;
bool _initialized = false;

Future<void> _initBaiduMapForIOS() async {
  if (!Platform.isIOS) return;

  BMFMapSDK.setAgreePrivacy(true);
  BMFMapSDK.setApiKeyAndCoordType(_baiduMapIosAk, BMF_COORD_TYPE.BD09LL);

  // 定位 SDK 为独立鉴权
  final locationPlugin = LocationFlutterPlugin();
  await locationPlugin.setAgreePrivacy(true);
  await locationPlugin.authAK(_baiduMapIosAk);
}

/// 幂等初始化课程助手基础层服务。
Future<void> initializeCourseHelper() {
  if (_initialized) return Future.value();
  return _initFuture ??= _doInitialize();
}

Future<void> _doInitialize() async {
  try {
    WidgetsFlutterBinding.ensureInitialized();

    await initLogger();

    await _initBaiduMapForIOS();

    await StorageManager.initialize();

    if (courseHelperApiInitializer != null) {
      await courseHelperApiInitializer!.call();
    }

    await PlatformManager().initialize();

    await AccountManager.initialize();

    await CookieManager.initialize();

    try {
      await NotificationService().initialize();
    } catch (error, stack) {
      logger.w('课程助手通知初始化失败', error: error, stackTrace: stack);
    }

    await EasemobIM().initialize();

    await RainClassroomPushService().initialize();

    _initialized = true;
  } catch (e) {
    _initFuture = null;
    rethrow;
  }
}
