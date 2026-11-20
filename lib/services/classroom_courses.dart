import 'dart:async';
import 'dart:convert';

import 'package:webview_all/webview_all.dart';

import 'classroom_materials.dart';
import 'classroom_webview.dart';

class PlatformCourse {
  final String name;
  final String teacher;
  final String classroom;

  const PlatformCourse(this.name, this.teacher, this.classroom);
}

/// The two read-only course lists used by course_helper. The browser attaches
/// whatever credentials the selected profile normally sends to this origin.
Uri platformCourseEndpoint(CoursePlatform platform, Uri portal) {
  if (!platform.owns(portal)) {
    throw StateError('请先在当前平台完成登录，再读取课程。');
  }
  return switch (platform) {
    CoursePlatform.chaoxing => Uri.https(
      'mooc1-api.chaoxing.com',
      '/mycourse/backclazzdata',
      {'view': 'json', 'getTchClazzType': '1', 'mcode': ''},
    ),
    CoursePlatform.rain => Uri.https(
      portal.host,
      '/v/course_meta/learning_list/',
    ),
  };
}

Future<List<PlatformCourse>> readPlatformCourses(
  CoursePlatform platform,
  Uri portal,
  WebViewProfile? profile,
) async {
  final endpoint = platformCourseEndpoint(platform, portal);
  final session = await openClassroomSession(profile);
  if (session == null) throw StateError('无法打开当前账号的课程会话。');
  try {
    final controller = session.controller;
    final finished = Completer<bool>();
    void complete(bool success) {
      if (!finished.isCompleted) finished.complete(success);
    }

    bool matches(String? url) => url != null && Uri.tryParse(url) == endpoint;
    await controller.setPopupPolicy(WebViewPopupWindowPolicy.deny);
    await controller.setDownloadDelegate(
      WebViewDownloadDelegate(
        onDownloadRequest: (_) {
          complete(false);
          return const WebViewDownloadDecision.cancel();
        },
      ),
    );
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) {
          if (matches(request.url) || request.url == 'about:blank') {
            return NavigationDecision.navigate;
          }
          if (request.isMainFrame) complete(false);
          return NavigationDecision.prevent;
        },
        onPageFinished: (url) {
          if (matches(url)) complete(true);
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame == true &&
              !classroomNavigationWasCanceled(error)) {
            complete(false);
          }
        },
      ),
    );
    await controller.loadRequest(endpoint).timeout(classroomWebViewTimeout);
    final loaded = await finished.future.timeout(classroomWebViewTimeout);
    if (!loaded || !matches(await controller.currentUrl())) {
      throw StateError('当前会话未返回课程。请确认已登录后重试。');
    }
    final data = await controller
        .runJavaScriptReturningResult(
          '(document.body?.textContent ?? "").slice(0, 2097153)',
        )
        .timeout(classroomWebViewTimeout);
    return parsePlatformCourses(platform, data);
  } on TimeoutException {
    throw StateError('读取课程超时，请重试。');
  } finally {
    await session.close().catchError((Object _) {});
  }
}

List<PlatformCourse> parsePlatformCourses(
  CoursePlatform platform,
  Object data,
) {
  const message = '平台未返回课程数据。请确认已登录，或在内嵌平台查看课程。';
  if (data is! String || data.length > 2097152) throw StateError(message);
  Object? payload;
  try {
    payload = jsonDecode(data);
    if (payload is String) payload = jsonDecode(payload);
  } on FormatException {
    throw StateError(message);
  }
  if (payload is! Map) throw StateError(message);

  String field(Object? value) => value is String ? value.trim() : '';
  final courses = <PlatformCourse>[];
  if (platform == CoursePlatform.chaoxing) {
    final channels = payload['channelList'];
    if (payload['result'] != 1 || channels is! List) throw StateError(message);
    for (final channel in channels.whereType<Map>()) {
      final content = channel['content'];
      if (content is! Map || content['state'] != 0) continue;
      final wrapper = content['course'];
      final data = wrapper is Map ? wrapper['data'] : null;
      final course = data is List ? data.whereType<Map>().firstOrNull : null;
      if (course == null) continue;
      final name = field(course['name']);
      if (name.isNotEmpty) {
        courses.add(
          PlatformCourse(
            name,
            field(course['teacherfactor']),
            field(content['name']),
          ),
        );
      }
    }
  } else {
    final entries = payload['data'];
    final code = payload['code'];
    if ((code != null && code != 0) || entries is! List) {
      throw StateError(message);
    }
    for (final course in entries.whereType<Map>()) {
      final name = field(course['course_name']);
      final teacher = course['teacher'];
      if (name.isNotEmpty) {
        courses.add(
          PlatformCourse(
            name,
            field(teacher is Map ? teacher['name'] : null),
            field(course['classroom_name']),
          ),
        );
      }
    }
  }
  return courses;
}
