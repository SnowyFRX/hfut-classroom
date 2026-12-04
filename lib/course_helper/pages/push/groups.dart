import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../ui/common.dart';
import '../../platform.dart';
import '../../push/easemob.dart';
import '../../push/easemob_webview_bridge.dart';
import '../../session/account.dart';
import '../../session/cookie.dart';
import '../../utils/logger.dart';
import '../../utils/time.dart';
import '../../widgets/avatar.dart';
import '../../widgets/sub_page_bar.dart';
import '../courses/list.dart';

enum _GroupFilter { all, nonCourse, course }

class GroupsPage extends StatefulWidget {
  const GroupsPage({super.key});

  @override
  State<GroupsPage> createState() => GroupsPageState();
}

class GroupsPageState extends State<GroupsPage> {
  List<EasemobGroup> _allGroups = [];
  _GroupFilter _filter = _GroupFilter.all;
  bool _isLoading = true;
  bool _isLoggingIn = false;
  String? _error;

  bool? _loggedInOverrideForTest;
  bool? _bridgeConnectedOverrideForTest;
  StreamSubscription<bool>? _bridgeConnSub;
  StreamSubscription<bool>? _msyncConnSub;

  bool get _isLoggedIn => _loggedInOverrideForTest ?? EasemobIM().isLoggedIn;
  bool get _isBridgeReady =>
      _bridgeConnectedOverrideForTest ??
      (!EasemobIM().isDesktopRestOnly || EasemobIM().isBridgeConnected);

  @visibleForTesting
  void setGroupsForTest(
    List<EasemobGroup> groups, {
    bool isLoggedIn = true,
    bool? isBridgeConnected,
  }) {
    setState(() {
      _allGroups = List<EasemobGroup>.from(groups);
      _loggedInOverrideForTest = isLoggedIn;
      _bridgeConnectedOverrideForTest = isBridgeConnected;
      _isLoading = false;
      _error = null;
    });
  }

  @override
  void initState() {
    super.initState();
    _bridgeConnSub = EasemobWebViewBridge().onConnectionChanged.listen((_) {
      if (mounted) setState(() {});
    });
    _msyncConnSub = EasemobIM().onConnectionStream.listen((_) {
      if (mounted) setState(() {});
    });
    _loadGroups();
  }

  @override
  void dispose() {
    unawaited(_bridgeConnSub?.cancel());
    unawaited(_msyncConnSub?.cancel());
    super.dispose();
  }

  Future<void> _loadGroups() async {
    if (!_isLoggedIn) {
      if (mounted) {
        setState(() {
          _allGroups = [];
          _isLoading = false;
          _error = null;
        });
      }
      return;
    }

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final groups = await EasemobIM().fetchJoinedGroups();

      if (!mounted) return;
      setState(() {
        _allGroups = groups;
        _isLoading = false;
      });
    } catch (e) {
      logger.e('加载群聊失败: $e');
      if (!mounted) return;
      setState(() {
        _allGroups = [];
        _isLoading = false;
        _error = '加载群聊失败，请下拉刷新重试';
      });
    }
  }

  List<EasemobGroup> get _visibleGroups {
    switch (_filter) {
      case _GroupFilter.all:
        final nonCourse = _allGroups.where((g) => !g.isCourseGroup);
        final course = _allGroups.where((g) => g.isCourseGroup);
        return [...nonCourse, ...course];
      case _GroupFilter.nonCourse:
        return _allGroups.where((g) => !g.isCourseGroup).toList();
      case _GroupFilter.course:
        return _allGroups.where((g) => g.isCourseGroup).toList();
    }
  }

  Future<void> _loginEasemob() async {
    if (_isLoggingIn) return;
    setState(() => _isLoggingIn = true);

    final ok = await EasemobIM().loginCurrentAccount();
    if (!mounted) return;

    setState(() => _isLoggingIn = false);
    if (ok) {
      await _loadGroups();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('登录环信失败，请确认已登录学习通账号且包含 IM 凭据'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final loggedIn = _isLoggedIn;
    final visibleGroups = _visibleGroups;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: courseHelperSubAppBar(
        context,
        title: '群聊',
        actions: [
          if (loggedIn && EasemobIM().isDesktopRestOnly)
            IconButton(
              icon: const Icon(Icons.logout_rounded),
              tooltip: '退出环信',
              onPressed: () async {
                await EasemobIM().logout();
                await _loadGroups();
              },
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadGroups,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : !loggedIn
                ? _buildLoggedOutState(p)
                : _allGroups.isEmpty
                    ? _buildEmptyState(p)
                    : Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                            child: _buildFilterToolbar(p),
                          ),
                          Expanded(
                            child: visibleGroups.isEmpty
                                ? ListView(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    children: [
                                      SizedBox(
                                        height:
                                            MediaQuery.of(context).size.height *
                                                0.45,
                                        child: Center(
                                          child: Text(
                                            '当前筛选下暂无群聊',
                                            style: TextStyle(
                                              fontSize: 15,
                                              color: p.mutedText,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : ListView.builder(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 8,
                                    ),
                                    itemCount: visibleGroups.length,
                                    itemBuilder: (context, index) {
                                      final group = visibleGroups[index];
                                      return _buildGroupCard(context, p, group);
                                    },
                                  ),
                          ),
                        ],
                      ),
      ),
    );
  }

  Widget _buildFilterToolbar(AppPalette p) {
    final totalCount = _allGroups.length;
    final nonCourseCount = _allGroups.where((g) => !g.isCourseGroup).length;
    final courseCount = _allGroups.where((g) => g.isCourseGroup).length;
    final bridgeReady = _isBridgeReady;

    return ToolbarSurface(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: Text('全部群聊 ($totalCount)'),
                  selected: _filter == _GroupFilter.all,
                  onSelected: (_) =>
                      setState(() => _filter = _GroupFilter.all),
                ),
                ChoiceChip(
                  label: Text('非课程群 ($nonCourseCount)'),
                  selected: _filter == _GroupFilter.nonCourse,
                  onSelected: (_) =>
                      setState(() => _filter = _GroupFilter.nonCourse),
                ),
                ChoiceChip(
                  label: Text('课程群 ($courseCount)'),
                  selected: _filter == _GroupFilter.course,
                  onSelected: (_) =>
                      setState(() => _filter = _GroupFilter.course),
                ),
              ],
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: bridgeReady
                    ? p.accent.withValues(alpha: 0.12)
                    : p.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: bridgeReady
                      ? p.accent.withValues(alpha: 0.35)
                      : p.lineColor,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: bridgeReady ? p.accent : p.mutedText,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    bridgeReady ? '实时连接已就绪' : '仅群聊列表',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: bridgeReady ? p.accent : p.mutedText,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupCard(
    BuildContext context,
    AppPalette p,
    EasemobGroup group,
  ) {
    final name = group.displayName;
    final tagText = group.isCourseGroup ? '课程群' : '群聊';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: courseHelperCardDecoration(context),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 6,
        ),
        leading: (group.avatarUrl?.isNotEmpty ?? false)
            ? AvatarWidget(
                imageUrl: group.avatarUrl,
                size: 46,
                borderRadius: 23,
                iconSize: 23,
              )
            : CircleAvatar(
                radius: 23,
                backgroundColor: p.accent.withValues(alpha: 0.14),
                child: Icon(
                  group.isCourseGroup
                      ? Icons.school_outlined
                      : Icons.forum_outlined,
                  color: p.accent,
                ),
              ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: p.ink,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: group.isCourseGroup
                    ? p.accent.withValues(alpha: 0.12)
                    : p.surface,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: group.isCourseGroup
                      ? p.accent.withValues(alpha: 0.3)
                      : p.lineColor,
                ),
              ),
              child: Text(
                tagText,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: group.isCourseGroup ? p.accent : p.mutedText,
                ),
              ),
            ),
          ],
        ),
        subtitle: group.memberCount != null
            ? Text(
                '${group.memberCount} 名成员',
                style: TextStyle(
                  fontSize: 12,
                  color: p.mutedText,
                ),
              )
            : null,
        trailing: Icon(
          Icons.chevron_right,
          color: p.mutedText,
        ),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => GroupMessagesPage(group: group),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLoggedOutState(AppPalette p) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        SizedBox(
          height: MediaQuery.of(context).size.height * 0.65,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.notifications_off_outlined,
                    size: 48,
                    color: p.mutedText,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '尚未登录环信 IM',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: p.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    EasemobIM().isDesktopRestOnly
                        ? '请登录环信以接收实时推送并查看群聊历史消息'
                        : '请登录环信以接收推送并查看群聊',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: p.mutedText),
                  ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: _isLoggingIn ? null : _loginEasemob,
                    style: FilledButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: Colors.white,
                    ),
                    icon: _isLoggingIn
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.login_rounded, size: 18),
                    label: Text(_isLoggingIn ? '正在登录...' : '一键登录环信'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(AppPalette p) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        if (!_isBridgeReady) _DesktopNoticeBanner(palette: p),
        SizedBox(
          height: MediaQuery.of(context).size.height * 0.55,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.forum_outlined, size: 46, color: p.mutedText),
                const SizedBox(height: 12),
                Text(
                  _error ?? '暂无群聊',
                  style: TextStyle(
                    fontSize: 15,
                    color: _error != null ? p.errorColor : p.mutedText,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DesktopNoticeBanner extends StatelessWidget {
  const _DesktopNoticeBanner({required this.palette});

  final AppPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.lineColor),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 18, color: palette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '桌面端环信 WebView 桥接连接中，就绪后支持群聊历史与实时活动推送。',
              style: TextStyle(fontSize: 12, color: palette.mutedText),
            ),
          ),
        ],
      ),
    );
  }
}

/// 群聊消息页面：统一拉取桌面端/移动端群聊历史消息，完整展示普通消息、多媒体附件与课程活动卡片。
class GroupMessagesPage extends StatefulWidget {
  const GroupMessagesPage({super.key, required this.group});

  final EasemobGroup group;

  @override
  State<GroupMessagesPage> createState() => GroupMessagesPageState();
}

class GroupMessagesPageState extends State<GroupMessagesPage> {
  static const int _pageSize = 20;

  List<EasemobGroupMessage> _messages = [];
  String? _cursor;
  bool _isLast = true;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  final Set<String> _downloadingIds = {};
  StreamSubscription<bool>? _bridgeConnSub;
  StreamSubscription<bool>? _msyncConnSub;

  @visibleForTesting
  void setMessagesForTest(List<EasemobGroupMessage> messages) {
    setState(() {
      _messages = List<EasemobGroupMessage>.from(messages)
        ..sort((a, b) => b.time.compareTo(a.time));
      _cursor = null;
      _isLast = true;
      _isLoading = false;
    });
  }

  @override
  void initState() {
    super.initState();
    _bridgeConnSub = EasemobWebViewBridge().onConnectionChanged.listen((
      connected,
    ) {
      if (connected && mounted && _messages.isEmpty && !_isLoading) {
        unawaited(_loadMessages());
      }
    });
    _msyncConnSub = EasemobIM().onConnectionStream.listen((connected) {
      if (connected && mounted && _messages.isEmpty && !_isLoading) {
        unawaited(_loadMessages());
      }
    });
    _loadMessages();
  }

  @override
  void dispose() {
    unawaited(_bridgeConnSub?.cancel());
    unawaited(_msyncConnSub?.cancel());
    super.dispose();
  }

  Future<void> _loadMessages() async {
    setState(() {
      _isLoading = true;
    });

    try {
      final page = await EasemobIM().fetchGroupMessages(
        widget.group.groupId,
        pageSize: _pageSize,
      );
      final sorted = List<EasemobGroupMessage>.from(page.messages)
        ..sort((a, b) => b.time.compareTo(a.time));

      if (!mounted) return;
      setState(() {
        _messages = sorted;
        _cursor = page.cursor;
        _isLast = page.isLast;
        _isLoading = false;
      });
    } catch (e) {
      logger.e('加载群历史消息失败: $e');
      if (!mounted) return;
      setState(() {
        _messages = [];
        _cursor = null;
        _isLast = true;
        _isLoading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || _isLast || _cursor == null || _cursor!.isEmpty) {
      return;
    }
    setState(() => _isLoadingMore = true);

    try {
      final page = await EasemobIM().fetchGroupMessages(
        widget.group.groupId,
        cursor: _cursor,
        pageSize: _pageSize,
      );

      final merged = <String, EasemobGroupMessage>{
        for (final m in _messages) m.id: m,
      };
      for (final m in page.messages) {
        merged[m.id] = m;
      }
      final sorted = merged.values.toList()
        ..sort((a, b) => b.time.compareTo(a.time));

      if (!mounted) return;
      setState(() {
        _messages = sorted;
        _cursor = page.cursor;
        _isLast = page.isLast;
        _isLoadingMore = false;
      });
    } catch (e) {
      logger.e('加载更多群历史消息失败: $e');
      if (!mounted) return;
      setState(() => _isLoadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final title = widget.group.displayName;
    final hasMore = !_isLast && _cursor != null && _cursor!.isNotEmpty;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: courseHelperSubAppBar(context, title: title),
      body: RefreshIndicator(
        onRefresh: _loadMessages,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _messages.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      SizedBox(
                        height: MediaQuery.of(context).size.height * 0.65,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              EasemobIM().isDesktopRestOnly &&
                                      !EasemobIM().isBridgeConnected
                                  ? '环信桥接连接中，请稍后下拉刷新获取群聊历史消息。'
                                  : '暂无群聊历史消息',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15,
                                color: p.mutedText,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    itemCount: _messages.length + (hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == _messages.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Center(
                            child: _isLoadingMore
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : TextButton.icon(
                                    onPressed: _loadMore,
                                    icon: const Icon(Icons.history, size: 18),
                                    label: const Text('加载更多历史消息'),
                                  ),
                          ),
                        );
                      }

                      final message = _messages[index];
                      final activity = message.courseActivity;
                      if (activity != null) {
                        return _buildActivityCard(context, p, message, activity);
                      }
                      final attachment = message.richAttachment;
                      if (attachment != null) {
                        switch (attachment.kind) {
                          case EasemobAttachmentKind.image:
                            return _buildImageMessageCard(
                              context,
                              p,
                              message,
                              attachment,
                            );
                          case EasemobAttachmentKind.file:
                            return _buildFileMessageCard(
                              context,
                              p,
                              message,
                              attachment,
                            );
                          case EasemobAttachmentKind.notice:
                          case EasemobAttachmentKind.link:
                            return _buildRichInfoCard(
                              context,
                              p,
                              message,
                              attachment,
                            );
                        }
                      }
                      return _buildTextMessageCard(p, message);
                    },
                  ),
      ),
    );
  }

  Widget _buildActivityCard(
    BuildContext context,
    AppPalette p,
    EasemobGroupMessage message,
    EasemobCourseActivity activity,
  ) {
    final active = activity.active;
    final title = active.name.isEmpty ? activity.activeTypeName : active.name;
    final timeStr = formatRelativeTime(
      DateTime.fromMillisecondsSinceEpoch(message.time),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: courseHelperCardDecoration(context),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: p.accent.withValues(alpha: 0.14),
          child: Icon(
            active.getIcon(),
            color: p.accent,
          ),
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: p.ink,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (activity.courseName.isNotEmpty)
              Text(
                activity.courseName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: p.mutedText,
                ),
              ),
            if (active.description.isNotEmpty)
              Text(
                active.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: p.mutedText,
                ),
              ),
          ],
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              timeStr,
              style: TextStyle(fontSize: 11, color: p.mutedText),
            ),
            const SizedBox(height: 4),
            Text(
              '立即参与',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: p.accent,
              ),
            ),
          ],
        ),
        onTap: () async {
          if (!mounted) return;
          await CoursesPage.navigateToActive(
            context,
            active,
            activity.courseId,
            activity.classId,
            activity.courseName,
          );
        },
      ),
    );
  }

  Widget _buildMessageContainer(
    AppPalette p,
    EasemobGroupMessage message, {
    required IconData icon,
    Color? iconColor,
    required Widget content,
  }) {
    final timeStr = formatRelativeTime(
      DateTime.fromMillisecondsSinceEpoch(message.time),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: courseHelperCardDecoration(context),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            backgroundColor: p.surface,
            child: Icon(
              icon,
              size: 18,
              color: iconColor ?? p.mutedText,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        message.senderDisplayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: p.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      timeStr,
                      style: TextStyle(fontSize: 11, color: p.mutedText),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                content,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImageMessageCard(
    BuildContext context,
    AppPalette p,
    EasemobGroupMessage message,
    EasemobRichAttachment attachment,
  ) {
    final useThumb = attachment.thumbUrl.isNotEmpty;
    final displayUrl = useThumb ? attachment.thumbUrl : attachment.url;
    final headers = EasemobIM().mediaHeadersFor(message, thumbnail: useThumb);

    return _buildMessageContainer(
      p,
      message,
      icon: Icons.image_outlined,
      iconColor: p.accent,
      content: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _showImagePreviewDialog(context, p, message, attachment),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220, maxWidth: 320),
            child: Image.network(
              displayUrl,
              headers: headers.isEmpty ? null : headers,
              fit: BoxFit.cover,
              loadingBuilder: (context, child, loadingProgress) {
                if (loadingProgress == null) return child;
                return Container(
                  height: 140,
                  width: 220,
                  color: p.surface,
                  alignment: Alignment.center,
                  child: const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                );
              },
              errorBuilder: (context, error, stackTrace) {
                return Container(
                  height: 100,
                  width: 220,
                  padding: const EdgeInsets.all(12),
                  color: p.surface,
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.broken_image_outlined,
                        color: p.mutedText,
                        size: 26,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '图片加载失败，点击尝试预览',
                        style: TextStyle(fontSize: 12, color: p.mutedText),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  void _showImagePreviewDialog(
    BuildContext context,
    AppPalette p,
    EasemobGroupMessage message,
    EasemobRichAttachment attachment,
  ) {
    final fullUrl =
        attachment.url.isNotEmpty ? attachment.url : attachment.thumbUrl;
    final headers = EasemobIM().mediaHeadersFor(message);

    showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => Dialog(
        backgroundColor: p.surface,
        insetPadding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(dialogContext).size.height * 0.72,
                  maxWidth: MediaQuery.of(dialogContext).size.width * 0.9,
                ),
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 4.0,
                  child: Image.network(
                    fullUrl,
                    headers: headers.isEmpty ? null : headers,
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) => Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.broken_image_outlined,
                            size: 40,
                            color: p.mutedText,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '原图加载失败',
                            style: TextStyle(color: p.mutedText),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(dialogContext).pop();
                      unawaited(
                        _downloadToLocal(
                          message,
                          fullUrl,
                          fallbackName: attachment.filename.isNotEmpty
                              ? attachment.filename
                              : 'image_${message.id.isNotEmpty ? message.id : message.time}.jpg',
                        ),
                      );
                    },
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('保存到本地'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFileMessageCard(
    BuildContext context,
    AppPalette p,
    EasemobGroupMessage message,
    EasemobRichAttachment attachment,
  ) {
    final filename =
        attachment.filename.isNotEmpty ? attachment.filename : '未命名文件';
    final sizeText =
        attachment.fileSize > 0 ? _formatFileSize(attachment.fileSize) : '';
    final isDownloading = _downloadingIds.contains(message.id);
    final externalLink =
        attachment.shareUrl.isNotEmpty ? attachment.shareUrl : '';

    return _buildMessageContainer(
      p,
      message,
      icon: Icons.insert_drive_file_outlined,
      iconColor: p.accent,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            filename,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: p.ink,
            ),
          ),
          if (sizeText.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              sizeText,
              style: TextStyle(fontSize: 12, color: p.mutedText),
            ),
          ],
          if (attachment.url.isNotEmpty || externalLink.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (attachment.url.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: isDownloading
                        ? null
                        : () => _downloadToLocal(
                              message,
                              attachment.url,
                              fallbackName: filename,
                            ),
                    icon: isDownloading
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded, size: 16),
                    label: Text(isDownloading ? '下载中...' : '下载'),
                  ),
                if (externalLink.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () => _openExternalUrl(externalLink),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: const Text('打开链接'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRichInfoCard(
    BuildContext context,
    AppPalette p,
    EasemobGroupMessage message,
    EasemobRichAttachment attachment,
  ) {
    final isNotice = attachment.kind == EasemobAttachmentKind.notice;
    final linkUrl =
        attachment.url.isNotEmpty ? attachment.url : attachment.shareUrl;

    return _buildMessageContainer(
      p,
      message,
      icon: isNotice ? Icons.campaign_outlined : Icons.link_rounded,
      iconColor: p.accent,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (attachment.title.isNotEmpty)
            Text(
              attachment.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: p.ink,
              ),
            ),
          if (attachment.subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              attachment.subtitle,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: p.mutedText),
            ),
          ],
          if (linkUrl.isNotEmpty) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _openExternalUrl(linkUrl),
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('打开'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTextMessageCard(AppPalette p, EasemobGroupMessage message) {
    final content =
        message.msg.isNotEmpty ? message.msg : '[${message.type}消息]';

    return _buildMessageContainer(
      p,
      message,
      icon: Icons.chat_bubble_outline,
      content: GestureDetector(
        onLongPress: () async {
          await Clipboard.setData(ClipboardData(text: content));
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已复制消息内容')),
          );
        },
        child: Text(
          content,
          style: TextStyle(fontSize: 14, color: p.ink),
        ),
      ),
    );
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<Map<String, String>> _buildDownloadHeaders(
    EasemobGroupMessage message,
    String url,
  ) async {
    final lower = url.toLowerCase();
    if (lower.contains('chaoxing.com')) {
      final cxUser =
          AccountManager.getActiveAccountForPlatform(PlatformType.chaoxing);
      if (cxUser != null) {
        final jar = CookieManager.getCookieJarForUser(cxUser.uid);
        final uri = Uri.tryParse(url);
        if (jar != null && uri != null) {
          final cookies = await jar.loadForRequest(uri);
          if (cookies.isNotEmpty) {
            return {
              'Cookie':
                  cookies.map((c) => '${c.name}=${c.value}').join('; '),
            };
          }
        }
      }
      return const {};
    }
    return EasemobIM().mediaHeadersFor(message);
  }

  Future<void> _downloadToLocal(
    EasemobGroupMessage message,
    String url, {
    required String fallbackName,
  }) async {
    if (url.isEmpty || _downloadingIds.contains(message.id)) return;
    setState(() => _downloadingIds.add(message.id));

    try {
      final headers = await _buildDownloadHeaders(message, url);
      final response = await Dio().get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: headers.isEmpty ? null : headers,
        ),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        throw StateError('下载内容为空');
      }

      final baseDir = await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      final targetDir = Directory(p.join(baseDir.path, 'course_helper_files'));
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }

      final safeName = fallbackName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final finalName = safeName.isNotEmpty
          ? safeName
          : 'file_${DateTime.now().millisecondsSinceEpoch}';
      final targetFile = File(p.join(targetDir.path, finalName));
      await targetFile.writeAsBytes(bytes);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已保存到: ${targetFile.path}')),
      );
    } catch (e) {
      logger.e('下载群聊附件失败: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _downloadingIds.remove(message.id));
      }
    }
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || !uri.hasScheme) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无效的链接地址')),
      );
      return;
    }

    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法打开外部链接')),
        );
      }
    } catch (e) {
      logger.w('打开外部链接失败: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('打开链接失败: $e')),
      );
    }
  }
}
