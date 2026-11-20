import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:webview_all/webview_all.dart';

import '../services/classroom_accounts.dart';
import '../services/classroom_courses.dart';
import '../services/classroom_materials.dart';
import '../services/classroom_webview.dart';
import '../services/storage.dart';
import 'common.dart';

class ClassroomPortal extends StatefulWidget {
  final ClassroomLink entry;
  final AppStorage storage;
  final VoidCallback onClose;
  final ClassroomAccount? account;

  const ClassroomPortal({
    super.key,
    required this.entry,
    required this.storage,
    required this.onClose,
    this.account,
  });

  @override
  State<ClassroomPortal> createState() => _ClassroomPortalState();
}

class _ClassroomPortalState extends State<ClassroomPortal> {
  WebViewSession? _session;
  WebViewProfile? _profile;
  Future<List<PlatformCourse>>? _courses;
  Timer? _loadTimer;
  late Uri _currentUrl = widget.entry.url;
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
    WebViewProfile? pendingProfile;
    try {
      await prepareClassroomWebView(widget.storage);
      if (!mounted) return;
      if (widget.account case final account?) {
        pendingProfile = await openClassroomWebView(
          WebViewProfile.create(name: account.profileName),
          (profile) => profile.close(),
        );
        if (pendingProfile == null) {
          throw StateError('当前系统 WebView 无法打开独立账号会话。');
        }
      }
      if (!mounted) return;
      pending = await openClassroomSession(pendingProfile);
      if (pending == null) throw StateError('无法打开当前账号的会话。');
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
              setState(() => _currentUrl = url);
              unawaited(_updateBackButton(controller));
            }
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == true &&
                !classroomNavigationWasCanceled(error)) {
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
        _profile = pendingProfile;
        _initializing = false;
      });
      pending = null;
      pendingProfile = null;
      await _load(() => controller.loadRequest(widget.entry.url));
    } catch (error) {
      if (!mounted) return;
      setState(() => _initializing = false);
      _endLoad(
        error is StateError
            ? error.message
            : Platform.isWindows
            ? '无法启动内嵌浏览器，请检查 Microsoft Edge WebView2 运行库。'
            : '无法启动内嵌浏览器，请检查系统 WebView 是否可用。',
      );
    } finally {
      await pending?.close().catchError((Object _) {});
      await pendingProfile?.close().catchError((Object _) {});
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

  void _readCourses() {
    final courses = readPlatformCourses(
      widget.entry.platform,
      _currentUrl,
      _profile,
    );
    courses.ignore();
    setState(() => _courses = courses);
  }

  void _back() {
    if (_courses == null) {
      widget.onClose();
    } else {
      setState(() => _courses = null);
    }
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _session?.close().ignore();
    _profile?.close().ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _session?.controller;
    final progress = _progress;
    final error = _error;
    final courses = _courses;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: context.palette.panel,
          child: Row(
            children: [
              IconButton(
                tooltip: courses == null ? '返回平台列表' : '返回平台网页',
                onPressed: _back,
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
                      '${_currentUrl.host} · ${widget.account?.label ?? '默认会话'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (courses == null) ...[
                IconButton(
                  tooltip: '读取平台课程',
                  onPressed: controller != null && progress == null
                      ? _readCourses
                      : null,
                  icon: const Icon(Icons.format_list_bulleted),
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
            ],
          ),
        ),
        if (courses == null && progress != null)
          LinearProgressIndicator(value: progress > 0 ? progress / 100 : null),
        if (courses == null && error != null)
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
          child: courses != null
              ? _CourseResults(future: courses, onRetry: _readCourses)
              : controller == null
              ? ColoredBox(color: context.palette.canvas)
              : WebViewWidget(controller: controller),
        ),
      ],
    );
  }
}

class _CourseResults extends StatelessWidget {
  final Future<List<PlatformCourse>> future;
  final VoidCallback onRetry;

  const _CourseResults({required this.future, required this.onRetry});

  @override
  Widget build(BuildContext context) => FutureBuilder<List<PlatformCourse>>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      final courses = snapshot.data;
      if (courses == null || courses.isEmpty) {
        final error = snapshot.error;
        return EmptyState(
          icon: Icons.list_alt_outlined,
          title: courses == null ? '课程读取失败' : '当前账号暂无课程',
          detail: error is StateError ? error.message : '课程由当前平台账号提供。',
          action: OutlinedButton(onPressed: onRetry, child: const Text('重新读取')),
        );
      }
      return ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: courses.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (_, index) {
          final course = courses[index];
          final subtitle = [
            course.teacher,
            course.classroom,
          ].where((value) => value.isNotEmpty).join(' · ');
          return Material(
            color: context.palette.panel,
            child: ListTile(
              title: Text(course.name),
              subtitle: subtitle.isEmpty ? null : Text(subtitle),
            ),
          );
        },
      );
    },
  );
}
