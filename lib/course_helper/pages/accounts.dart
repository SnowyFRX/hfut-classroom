import 'dart:async';

import 'package:flutter/material.dart';

import '../../ui/common.dart';
import '../api/course.dart';
import '../api/login.dart';
import '../models/user.dart';
import '../platform.dart';
import '../push/easemob.dart';
import '../push/rain_classroom_push.dart';
import '../session/account.dart';
import '../session/cookie.dart';
import '../widgets/avatar.dart';
import 'login.dart';

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key});

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage>
    with TickerProviderStateMixin {
  List<User> _accounts = [];
  final Set<String> _selectedAccounts = <String>{};
  final Set<String> _refreshingUserIds = <String>{};
  bool _isMultiSelectMode = false;
  bool _isRefreshingAll = false;
  bool _isTogglingPush = false;
  String? _currentAccountId;
  PlatformType _selectedPlatform = PlatformManager().currentPlatform;
  StreamSubscription? _accountChangeSubscription;
  final Map<String, bool> _rainAppVerified = {};

  @override
  void initState() {
    super.initState();
    _loadAccounts();

    // 监听账户变更事件
    _accountChangeSubscription =
        AccountChangeNotifier().accountChanges.listen((_) {
      if (mounted) {
        _loadAccounts();
      }
    });

    // 监听环信连接状态变化
    EasemobIM().setConnectionCallback((connected) {
      if (mounted) {
        setState(() {});
      }
    });

    // 监听雨课堂消息推送状态变化
    RainClassroomPushService().setStateCallback(() {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _accountChangeSubscription?.cancel();
    EasemobIM().setConnectionCallback(null);
    RainClassroomPushService().setStateCallback(null);
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    final accounts = List<User>.from(AccountManager.allAccounts);
    final validIds = accounts.map((u) => u.uid).toSet();
    setState(() {
      _accounts = accounts;
      _currentAccountId = AccountManager.currentSessionId;
      _selectedPlatform = PlatformManager().currentPlatform;
      _selectedAccounts.removeWhere((id) => !validIds.contains(id));
      if (_accounts.isEmpty) {
        _isMultiSelectMode = false;
      }
    });
  }

  void _toggleSelection(String userId) {
    setState(() {
      if (_selectedAccounts.contains(userId)) {
        _selectedAccounts.remove(userId);
      } else {
        _selectedAccounts.add(userId);
      }
    });
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectedAccounts.length == _accounts.length) {
        _selectedAccounts.clear();
      } else {
        _selectedAccounts
          ..clear()
          ..addAll(_accounts.map((u) => u.uid));
      }
    });
  }

  void _toggleMultiSelect() {
    setState(() {
      _isMultiSelectMode = !_isMultiSelectMode;
      if (!_isMultiSelectMode) _selectedAccounts.clear();
    });
  }

  Future<void> _switchPlatform(PlatformType platform) async {
    if (platform == _selectedPlatform) return;
    setState(() {
      _selectedPlatform = platform;
      _isMultiSelectMode = false;
      _selectedAccounts.clear();
    });
    await PlatformManager().setPlatform(platform);
    if (mounted) {
      await _loadAccounts();
    }
  }

  Future<bool> _confirmRemoveDialog({
    required String title,
    required String content,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (BuildContext dialogCtx) {
        return AlertDialog(
          title: Text(title),
          content: Text(content),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogCtx).colorScheme.error,
                foregroundColor: Theme.of(dialogCtx).colorScheme.onError,
              ),
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: const Text('移除'),
            ),
          ],
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _removeSingleAccount(User user) async {
    final isCurrent = user.uid == _currentAccountId;
    final confirmed = await _confirmRemoveDialog(
      title: '移除账号',
      content: isCurrent
          ? '确定要移除当前账号「${user.name}」吗？移除后将退出当前会话并清理本地 Cookie。'
          : '确定要移除账号「${user.name}」吗？移除后将清理本地登录凭证与 Cookie。',
    );
    if (!confirmed || !mounted) return;

    await AccountManager.removeAccounts([user.uid]);
    await _loadAccounts();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已移除账号「${user.name}」')),
      );
    }
  }

  Future<void> _deleteSelectedAccounts() async {
    if (_selectedAccounts.isEmpty) return;
    final count = _selectedAccounts.length;
    final confirmed = await _confirmRemoveDialog(
      title: '批量移除账号',
      content: '确定要移除选中的 $count 个账号吗？移除后将清理本地登录凭证与 Cookie。',
    );
    if (!confirmed || !mounted) return;

    await AccountManager.removeAccounts(_selectedAccounts.toList());
    setState(() {
      _isMultiSelectMode = false;
      _selectedAccounts.clear();
    });
    await _loadAccounts();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已移除 $count 个账号')),
      );
    }
  }

  Future<bool> _refreshUserStatus(User user) async {
    try {
      final refreshed = user.isChaoxing
          ? await CXLoginApi(user).getUserInfo()
          : await RCLoginApi(user).getUserInfo();
      if (user.isRainClassroom) {
        final identity = await RCCourseApi(user).verifyAppIdentity();
        _rainAppVerified[user.uid] = identity.valid;
      }
      if (refreshed != null) {
        refreshed.setStatus(true);
        await AccountManager.addAccount(refreshed);
        return true;
      }
    } catch (_) {}

    user.setStatus(false);
    await AccountManager.addAccount(user);
    return false;
  }

  Future<void> _refreshSingleAccount(User user) async {
    if (_refreshingUserIds.contains(user.uid) || _isRefreshingAll) return;
    setState(() {
      _refreshingUserIds.add(user.uid);
    });
    try {
      final ok = await _refreshUserStatus(user);
      if (mounted) {
        await _loadAccounts();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                ok
                    ? '账号「${user.name}」状态正常'
                    : '账号「${user.name}」登录已失效，请重新登录',
              ),
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _refreshingUserIds.remove(user.uid);
        });
      }
    }
  }

  Future<void> _refreshAllAccounts() async {
    if (_isRefreshingAll || _accounts.isEmpty) return;
    setState(() {
      _isRefreshingAll = true;
    });

    int successCount = 0;
    int failedCount = 0;
    final snapshot = List<User>.from(_accounts);

    try {
      for (final user in snapshot) {
        final ok = await _refreshUserStatus(user);
        if (ok) {
          successCount++;
        } else {
          failedCount++;
        }
      }
      if (mounted) {
        await _loadAccounts();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('状态刷新完成：在线 $successCount 个，失效 $failedCount 个'),
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isRefreshingAll = false;
        });
      }
    }
  }

  Future<void> _switchToAccount(User user) async {
    if (user.uid == _currentAccountId) {
      return;
    }
    await AccountManager.setCurrentSession(user.uid);
  }

  void _onReorder(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    // 当前账号固定在首位
    final currentIndex =
        _accounts.indexWhere((u) => u.uid == _currentAccountId);
    final minIndex = currentIndex == -1 ? 0 : currentIndex + 1;
    if (newIndex < minIndex) newIndex = minIndex;
    if (oldIndex == newIndex) return;
    AccountManager.moveAccount(oldIndex, newIndex);
    setState(() {});
  }

  Future<void> _navigateToPasswordLogin() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const LoginPage(initialLoginType: 'password'),
      ),
    );
    if (result == true) {
      await _loadAccounts();
    }
  }

  Future<void> _navigateToCaptchaLogin() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const LoginPage(initialLoginType: 'captcha'),
      ),
    );
    if (result == true) {
      await _loadAccounts();
    }
  }

  Future<void> _showQRCodeLoginDialog() async {
    final qrState = QRCodeLoginState();

    if (!await qrState.initialize()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('获取二维码失败')),
        );
      }
      qrState.dispose();
      return;
    }

    BuildContext? dialogContext;

    qrState.startPolling((bool success) async {
      if (success && mounted && await handleLoginSuccess(context) && mounted) {
        final navContext = dialogContext;
        if (navContext != null && navContext.mounted) {
          final nav = Navigator.of(navContext);
          if (nav.canPop()) {
            nav.pop(true);
          }
        }
        await _loadAccounts();
      }
      qrState.dispose();
    });

    if (!mounted) {
      qrState.dispose();
      return;
    }

    await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: false,
      builder: (BuildContext dialogCtx) {
        dialogContext = dialogCtx;
        return StatefulBuilder(
          builder: (innerContext, setDialogState) {
            qrState.onRefresh = () {
              if (innerContext.mounted) {
                setDialogState(() {});
              }
            };

            return PopScope(
              canPop: true,
              onPopInvokedWithResult: (bool didPop, Object? result) {
                if (didPop) {
                  qrState.isLoginActive = false;
                  qrState.dispose();
                }
              },
              child: AlertDialog(
                title: const Text('二维码登录'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 220,
                      height: 220,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.grey.withValues(alpha: 0.1),
                            spreadRadius: 2,
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: qrState.qrImageBytes != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.memory(
                                qrState.qrImageBytes!,
                                fit: BoxFit.contain,
                              ),
                            )
                          : qrState.qrImageUrl != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: Image.network(
                                    qrState.qrImageUrl!,
                                    fit: BoxFit.contain,
                                  ),
                                )
                              : qrState.isLoading
                              ? const Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      CircularProgressIndicator(),
                                      SizedBox(height: 8),
                                      Text('生成中...', style: TextStyle(fontSize: 12)),
                                    ],
                                  ),
                                )
                              : const Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.error_outline,
                                        size: 48,
                                        color: Colors.grey,
                                      ),
                                      SizedBox(height: 8),
                                      Text(
                                        '二维码加载失败',
                                        style: TextStyle(color: Colors.grey),
                                      ),
                                    ],
                                  ),
                                ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      PlatformManager().isChaoxing
                          ? '使用学习通APP扫码登录'
                          : '使用微信扫码登录',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '二维码失效时会自动刷新',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    child: const Text('取消'),
                    onPressed: () {
                      qrState.isLoginActive = false;
                      qrState.dispose();
                      final nav = Navigator.of(dialogCtx);
                      if (nav.canPop()) {
                        nav.pop(false);
                      }
                    },
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    dialogContext = null;
    qrState.dispose();
  }

  Widget _buildStatusBadge(bool isOnline) {
    final p = context.palette;
    final color = isOnline ? p.successColor : p.errorColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        isOnline ? '在线' : '已失效',
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildTitle(User user, bool isCurrentAccount) {
    final p = context.palette;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: [
        Text(
          user.name,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (isCurrentAccount)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: p.accent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              '当前',
              style: TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        _buildStatusBadge(user.status),
        if (user.isRainClassroom) _buildRainIdentityBadge(user),
      ],
    );
  }

  Widget _buildRainIdentityBadge(User user) {
    final hasApp = CookieManager.hasRainAppCookie(user.uid);
    final verified = _rainAppVerified[user.uid];
    final isAppOk = verified ?? hasApp;
    final color = isAppOk ? Colors.indigo : context.palette.mutedText;
    final label = !hasApp
        ? '仅 Web'
        : verified == null
            ? 'App 身份'
            : verified
                ? 'App 免扫可用'
                : 'App 身份失效';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildPushToggleButton(BuildContext context) {
    if (_isTogglingPush) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    if (PlatformManager().isRainClassroom) {
      final rcPush = RainClassroomPushService();
      final enabled = rcPush.isEnabled;
      final serverName = rcPush.currentServerDisplayName;
      return IconButton(
        icon: Icon(
          enabled ? Icons.notifications : Icons.notifications_off,
          color: enabled ? context.palette.accent : context.palette.mutedText,
        ),
        tooltip: '$serverName消息推送',
        onPressed: () async {
          if (_isTogglingPush) return;
          final messenger = ScaffoldMessenger.of(context);
          setState(() => _isTogglingPush = true);
          try {
            final next = !rcPush.isEnabled;
            await rcPush.setEnabled(next);
            if (mounted) {
              messenger
                ..removeCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: Text(
                      next ? '已开启$serverName消息推送' : '已关闭$serverName消息推送',
                    ),
                  ),
                );
            }
          } finally {
            if (mounted) {
              setState(() => _isTogglingPush = false);
            }
          }
        },
      );
    }

    final loggedIn = EasemobIM().isLoggedIn;
    return IconButton(
      icon: Icon(
        loggedIn ? Icons.notifications : Icons.notifications_off,
        color: loggedIn ? context.palette.accent : context.palette.mutedText,
      ),
      tooltip: '消息推送',
      onPressed: () async {
        if (_isTogglingPush) return;
        final messenger = ScaffoldMessenger.of(context);
        setState(() => _isTogglingPush = true);
        try {
          if (EasemobIM().isLoggedIn) {
            await EasemobIM().logout();
            if (mounted) {
              messenger
                ..removeCurrentSnackBar()
                ..showSnackBar(
                  const SnackBar(content: Text('已关闭消息推送')),
                );
            }
          } else {
            final ok = await EasemobIM().loginCurrentAccount();
            if (mounted) {
              messenger
                ..removeCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: Text(
                      ok
                          ? EasemobIM().loginSuccessMessage
                          : '消息推送开启失败，请确认账号已绑定环信凭证',
                    ),
                  ),
                );
            }
          }
        } finally {
          if (mounted) {
            setState(() => _isTogglingPush = false);
          }
        }
      },
    );
  }

  Widget _buildListItemContent(
    BuildContext context,
    User user,
    bool isSelected,
    bool isCurrentAccount,
  ) {
    final isRefreshing = _refreshingUserIds.contains(user.uid);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      leading: AvatarWidget(key: ValueKey(user.avatar), imageUrl: user.avatar),
      title: _buildTitle(user, isCurrentAccount),
      subtitle: Text('${user.school} · ${user.phone}\nID: ${user.uid}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isMultiSelectMode)
            Checkbox(
              value: isSelected,
              onChanged: (bool? value) {
                if (value != null) _toggleSelection(user.uid);
              },
            )
          else ...[
            if (isRefreshing)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            if (isCurrentAccount) _buildPushToggleButton(context),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert),
              tooltip: '账号操作',
              onSelected: (value) async {
                switch (value) {
                  case 'set_current':
                    await _switchToAccount(user);
                  case 'refresh':
                    await _refreshSingleAccount(user);
                  case 'remove':
                    await _removeSingleAccount(user);
                }
              },
              itemBuilder: (context) => [
                if (!isCurrentAccount)
                  const PopupMenuItem<String>(
                    value: 'set_current',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.check_circle_outline),
                      title: Text('设为当前账号'),
                    ),
                  ),
                const PopupMenuItem<String>(
                  value: 'refresh',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.refresh),
                    title: Text('刷新登录状态'),
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'remove',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.logout,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      '移除账号',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      onTap: _isMultiSelectMode
          ? () => _toggleSelection(user.uid)
          : () => _switchToAccount(user),
    );
  }

  Widget _buildServerSelector() {
    const serverColors = {
      RainClassroomServerType.yuketang: Color(0xFF5096F5),
      RainClassroomServerType.pro: Color(0xFF7B3BB5),
      RainClassroomServerType.changjiang: Color(0xFFC21F30),
      RainClassroomServerType.huanghe: Color(0xFFB57232),
    };
    const serverNames = {
      RainClassroomServerType.yuketang: '雨课堂',
      RainClassroomServerType.pro: '荷塘·雨课堂',
      RainClassroomServerType.changjiang: '长江·雨课堂',
      RainClassroomServerType.huanghe: '黄河·雨课堂',
    };

    final current = PlatformManager().currentServer;
    final serverColor = serverColors[current];
    return PopupMenuButton<RainClassroomServerType>(
      tooltip: '切换服务器',
      onSelected: (RainClassroomServerType server) async {
        await PlatformManager().setServer(server);
        if (mounted) setState(() {});
      },
      itemBuilder: (context) => [
        for (final server in RainClassroomServerType.values)
          CheckedPopupMenuItem<RainClassroomServerType>(
            value: server,
            checked: server == current,
            child: Text(serverNames[server]!),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.dns, size: 18, color: serverColor),
            const SizedBox(width: 4),
            Text(
              serverNames[current]!,
              style: const TextStyle(fontSize: 13),
            ),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _buildAddAccountButton() {
    return PopupMenuButton<String>(
      tooltip: '添加账号',
      onSelected: (value) {
        switch (value) {
          case 'qr':
            _showQRCodeLoginDialog();
          case 'captcha':
            _navigateToCaptchaLogin();
          case 'password':
            _navigateToPasswordLogin();
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: 'qr',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.qr_code),
            title: Text('二维码登录'),
          ),
        ),
        PopupMenuItem(
          value: 'captcha',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.sms_outlined),
            title: Text('验证码登录'),
          ),
        ),
        PopupMenuItem(
          value: 'password',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.password),
            title: Text('密码登录'),
          ),
        ),
      ],
      child: IgnorePointer(
        child: FilledButton.icon(
          onPressed: () {},
          icon: const Icon(Icons.add, size: 18),
          label: const Text('添加账号'),
        ),
      ),
    );
  }

  Widget _buildTopToolbar(BuildContext context) {
    final p = context.palette;
    final allSelected =
        _accounts.isNotEmpty && _selectedAccounts.length == _accounts.length;

    return ToolbarSurface(
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<PlatformType>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment<PlatformType>(
                    value: PlatformType.chaoxing,
                    label: Text('学习通'),
                  ),
                  ButtonSegment<PlatformType>(
                    value: PlatformType.rainClassroom,
                    label: Text('雨课堂'),
                  ),
                ],
                selected: {_selectedPlatform},
                onSelectionChanged: (selection) {
                  if (selection.isNotEmpty) {
                    _switchPlatform(selection.first);
                  }
                },
              ),
              if (_selectedPlatform == PlatformType.rainClassroom)
                _buildServerSelector(),
            ],
          ),
          if (_isMultiSelectMode)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton(
                  onPressed: _accounts.isEmpty ? null : _toggleSelectAll,
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: p.errorColor,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _selectedAccounts.isEmpty
                      ? null
                      : _deleteSelectedAccounts,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text('移除(${_selectedAccounts.length})'),
                ),
                TextButton(
                  onPressed: _toggleMultiSelect,
                  child: const Text('完成'),
                ),
              ],
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildAddAccountButton(),
                OutlinedButton.icon(
                  onPressed: (_isRefreshingAll || _accounts.isEmpty)
                      ? null
                      : _refreshAllAccounts,
                  icon: _isRefreshingAll
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                          ),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  label: Text(_isRefreshingAll ? '刷新中' : '刷新状态'),
                ),
                OutlinedButton.icon(
                  onPressed: _accounts.isEmpty ? null : _toggleMultiSelect,
                  icon: const Icon(Icons.checklist, size: 18),
                  label: const Text('批量管理'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return EmptyState(
      icon: Icons.account_circle_outlined,
      title: '暂无账号',
      detail: '选择一种登录方式添加学习通或雨课堂账号。',
      action: Wrap(
        spacing: 10,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: _showQRCodeLoginDialog,
            icon: const Icon(Icons.qr_code, size: 18),
            label: const Text('二维码登录'),
          ),
          OutlinedButton.icon(
            onPressed: _navigateToCaptchaLogin,
            icon: const Icon(Icons.sms_outlined, size: 18),
            label: const Text('验证码登录'),
          ),
          OutlinedButton.icon(
            onPressed: _navigateToPasswordLogin,
            icon: const Icon(Icons.password, size: 18),
            label: const Text('密码登录'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTopToolbar(context),
          const SizedBox(height: 12),
          Expanded(
            child: _accounts.isEmpty
                ? _buildEmptyState()
                : ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    itemCount: _accounts.length,
                    onReorder: _onReorder,
                    itemBuilder: (context, index) {
                      final user = _accounts[index];
                      final isSelected = _selectedAccounts.contains(user.uid);
                      final isCurrent = user.uid == _currentAccountId;
                      final card = Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Material(
                          color: isCurrent
                              ? Color.alphaBlend(
                                  p.accent.withValues(alpha: 0.05),
                                  p.panel,
                                )
                              : p.panel,
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: isCurrent ? p.accent : p.lineColor,
                              ),
                            ),
                            child: _buildListItemContent(
                              context,
                              user,
                              isSelected,
                              isCurrent,
                            ),
                          ),
                        ),
                      );
                      if (isCurrent) {
                        return KeyedSubtree(
                          key: ValueKey(user.uid),
                          child: card,
                        );
                      }
                      return ReorderableDelayedDragStartListener(
                        key: ValueKey(user.uid),
                        index: index,
                        child: card,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
