import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../utils/logger.dart';

export 'rain_classroom_push.dart' show RainClassroomPushService;

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  int _nextId = 0;

  Future<void> initialize() async {
    if (_initialized) return;

    try {
      const androidSettings = AndroidInitializationSettings(
        '@mipmap/ic_launcher',
      );
      const iosSettings = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: androidSettings,
          iOS: iosSettings,
          linux: LinuxInitializationSettings(defaultActionName: '打开'),
          windows: WindowsInitializationSettings(
            appName: '工大课堂直播姬',
            appUserModelId: 'com.hfut.live.coursehelper',
            guid: 'F440F850-18B9-4E17-BB83-E34F10F039B1',
          ),
        ),
      );
      _initialized = true;
    } catch (e, stack) {
      logger.w('本地通知初始化失败，已降级跳过', error: e, stackTrace: stack);
    }
  }

  Future<void> show({
    required String title,
    required String body,
    String? payload,
    required AndroidNotificationDetails androidDetails,
  }) async {
    await initialize();
    if (!_initialized) return;

    try {
      const darwinDetails = DarwinNotificationDetails(
        presentSound: true,
        presentAlert: false,
        presentBanner: false,
        presentList: false,
      );

      await _plugin.show(
        id: _nextId++,
        title: title,
        body: body,
        payload: payload,
        notificationDetails: NotificationDetails(
          android: androidDetails,
          iOS: darwinDetails,
        ),
      );
    } catch (e, stack) {
      logger.w('发送本地通知失败', error: e, stackTrace: stack);
    }
  }
}
