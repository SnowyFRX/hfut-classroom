import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:webview_all/webview_all.dart';
import 'package:webview_all_linux/webview_all_linux.dart';
import 'package:webview_all_windows/webview_all_windows.dart';

import 'storage.dart';

const classroomWebViewTimeout = Duration(seconds: 12);

Future<void> prepareClassroomWebView(AppStorage storage) async {
  final profile = p.join(storage.root.path, 'classroom_webview');
  if (Platform.isWindows) {
    await WindowsWebViewController.ensureEnvironment(
      userDataPath: profile,
    ).timeout(classroomWebViewTimeout);
  } else if (Platform.isLinux) {
    await LinuxWebViewController.ensureEnvironment(
      userDataPath: p.join(profile, 'data'),
      cachePath: p.join(profile, 'cache'),
    ).timeout(classroomWebViewTimeout);
  }
}

Future<T?> openClassroomWebView<T>(
  Future<T?> opening,
  Future<void> Function(T) close,
) async {
  try {
    return await opening.timeout(classroomWebViewTimeout);
  } on TimeoutException {
    opening.then((item) => item == null ? null : close(item)).ignore();
    rethrow;
  }
}

Future<WebViewSession?> openClassroomSession(WebViewProfile? profile) =>
    openClassroomWebView(
      profile == null
          ? WebViewSession.create(mode: WebViewSessionMode.shared)
          : profile.createSession(),
      (session) => session.close(),
    );

bool classroomNavigationWasCanceled(WebResourceError error) =>
    error.description == 'WebErrorStatusOperationCanceled' ||
    error.description == 'net::ERR_ABORTED';
