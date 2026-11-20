import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:webview_all/webview_all.dart';
import 'package:webview_all_linux/webview_all_linux.dart';
import 'package:webview_all_windows/webview_all_windows.dart';

import '../services/classroom_materials.dart';
import '../services/storage.dart';
import 'common.dart';

class ClassroomPortal extends StatefulWidget {
  final ClassroomLink entry;
  final AppStorage storage;
  final VoidCallback onClose;

  const ClassroomPortal({
    super.key,
    required this.entry,
    required this.storage,
    required this.onClose,
  });

  @override
  State<ClassroomPortal> createState() => _ClassroomPortalState();
}

class _ClassroomPortalState extends State<ClassroomPortal> {
  static const _engineTimeout = Duration(seconds: 12);
  WebViewSession? _session;
  Timer? _loadTimer;
  late String _host = widget.entry.url.host;
  String? _error;
  int? _progress = 0;
  bool _initializing = true;
  bool _canGoBack = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    WebViewSession? pending;
    try {
      final profile = p.join(widget.storage.root.path, 'classroom_webview');
      if (Platform.isWindows) {
        await WindowsWebViewController.ensureEnvironment(
          userDataPath: profile,
        ).timeout(_engineTimeout);
      } else if (Platform.isLinux) {
        await LinuxWebViewController.ensureEnvironment(
          userDataPath: p.join(profile, 'data'),
          cachePath: p.join(profile, 'cache'),
        ).timeout(_engineTimeout);
      }
      if (!mounted) return;
      final opening = WebViewSession.create(mode: WebViewSessionMode.shared);
      try {
        pending = await opening.timeout(_engineTimeout);
      } on TimeoutException {
        opening.then((session) => session?.close()).ignore();
        rethrow;
      }
      if (pending == null) throw StateError('WebView unavailable');
      if (!mounted) return;
      final controller = pending.controller;
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _navigate,
          onPageStarted: (_) => _beginLoad(),
          onPageFinished: (_) {
            _endLoad();
            unawaited(_updateBackButton(controller));
          },
          onProgress: (progress) {
            if (mounted && _progress != null && progress != _progress) {
              setState(() => _progress = progress);
            }
          },
          onUrlChange: (change) {
            final url = Uri.tryParse(change.url ?? '');
            if (mounted && url != null && url.host.isNotEmpty) {
              setState(() => _host = url.host);
              unawaited(_updateBackButton(controller));
            }
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == true) {
              _endLoad('平台页面加载失败，请检查网络后重试。');
            }
          },
          onSslAuthError: (error) async {
            await error.cancel();
            _endLoad('平台证书验证失败。请检查网络和系统时间。');
          },
        ),
      );
      await controller.setPopupPolicy(WebViewPopupWindowPolicy.sameView);
      if (!mounted) return;
      final ready = pending;
      setState(() {
        _session = ready;
        _initializing = false;
      });
      pending = null;
      await _load(() => controller.loadRequest(widget.entry.url));
    } catch (_) {
      if (!mounted) return;
      setState(() => _initializing = false);
      _endLoad(
        Platform.isWindows
            ? '无法启动内嵌浏览器，请检查 Microsoft Edge WebView2 运行库。'
            : '无法启动内嵌浏览器，请检查系统 WebView 是否可用。',
      );
    } finally {
      await pending?.close().catchError((Object _) {});
    }
  }

  NavigationDecision _navigate(NavigationRequest request) {
    final uri = Uri.tryParse(request.url);
    if (uri != null &&
        widget.entry.platform.allowsPortalNavigation(
          uri,
          mainFrame: request.isMainFrame,
        )) {
      return NavigationDecision.navigate;
    }
    if (request.isMainFrame) {
      _endLoad('此链接超出课程平台的访问范围。');
    }
    return NavigationDecision.prevent;
  }

  void _beginLoad() {
    if (!mounted) return;
    _loadTimer?.cancel();
    _loadTimer = Timer(const Duration(seconds: 30), () {
      _endLoad('平台响应超时，请检查网络后重试。');
      _session?.controller.stopLoading().ignore();
    });
    setState(() {
      _progress = 0;
      _error = null;
    });
  }

  void _endLoad([String? error]) {
    _loadTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _progress = null;
      if (error != null) _error = error;
    });
  }

  Future<void> _load(Future<void> Function() action) async {
    _beginLoad();
    try {
      await action();
    } catch (_) {
      _endLoad('无法载入平台页面，请重试。');
    }
  }

  Future<void> _updateBackButton(WebViewController controller) async {
    try {
      final canGoBack = await controller.canGoBack();
      if (mounted && _canGoBack != canGoBack) {
        setState(() => _canGoBack = canGoBack);
      }
    } catch (_) {
      // The portal may have been closed while the history query was pending.
    }
  }

  Future<void> _refresh() async {
    final controller = _session?.controller;
    if (controller == null) {
      setState(() => _initializing = true);
      _beginLoad();
      await _initialize();
      return;
    }
    await _load(() async {
      final url = await controller.currentUrl();
      if (!mounted) return;
      if (url == null || url.startsWith('about:')) {
        await controller.loadRequest(widget.entry.url);
      } else {
        await controller.reload();
      }
    });
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _session?.close().ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _session?.controller;
    final progress = _progress;
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: context.palette.panel,
          child: Row(
            children: [
              IconButton(
                tooltip: '返回平台列表',
                onPressed: widget.onClose,
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      _host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '返回上一网页',
                onPressed: controller != null && _canGoBack
                    ? () => _load(controller.goBack)
                    : null,
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: '刷新平台页面',
                onPressed: _initializing ? null : _refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        if (progress != null)
          LinearProgressIndicator(value: progress > 0 ? progress / 100 : null),
        if (error != null)
          Material(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(child: Text(error)),
                  TextButton(
                    onPressed: _initializing ? null : _refresh,
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: controller == null
              ? ColoredBox(color: context.palette.canvas)
              : WebViewWidget(controller: controller),
        ),
      ],
    );
  }
}
