import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_all/webview_all.dart';

import '../app_controller.dart';
import '../services/classroom_accounts.dart';
import '../services/classroom_materials.dart';
import '../services/classroom_webview.dart';
import 'classroom_assistant.dart';
import 'classroom_portal.dart';
import 'common.dart';
import 'live_schedule_dialog.dart';

class CourseHelperPage extends StatelessWidget {
  final AppController app;
  const CourseHelperPage({super.key, required this.app});

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 3,
    child: Column(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(color: context.palette.panel),
          child: const TabBar(
            tabs: [
              Tab(text: '平台课程'),
              Tab(text: '课件与答题'),
              Tab(text: '扫码与定时'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: TabBarView(
            children: [
              _PlatformCourses(app: app),
              _ClassroomMaterials(app: app),
              _LiveTools(app: app),
            ],
          ),
        ),
      ],
    ),
  );
}

class _PlatformCourses extends StatefulWidget {
  final AppController app;
  const _PlatformCourses({required this.app});

  @override
  State<_PlatformCourses> createState() => _PlatformCoursesState();
}

class _PlatformCoursesState extends State<_PlatformCourses> {
  static const _linksFile = 'classroom_links.json';
  final _links = <ClassroomLink>[];
  bool _saving = false;
  bool _accountsReady = false;
  bool _changingAccount = false;
  ClassroomAccounts _accounts = const ClassroomAccounts();
  late final _accountStore = ClassroomAccountStore(widget.app.storage);
  ClassroomLink? _portal;

  void _openPlatform(ClassroomLink entry) => setState(() => _portal = entry);

  @override
  void initState() {
    super.initState();
    _loadLinks();
    _loadAccounts();
  }

  Future<void> _loadAccounts() => guarded(context, () async {
    try {
      final accounts = await _accountStore.load();
      if (mounted) setState(() => _accounts = accounts);
    } finally {
      if (mounted) setState(() => _accountsReady = true);
    }
  });

  Future<void> _changeAccount(CoursePlatform platform, String choice) async {
    setState(() => _changingAccount = true);
    try {
      await guarded(context, () async {
        if (choice == 'new') {
          await prepareClassroomWebView(widget.app.storage);
          final support = await WebViewSession.getCapabilities().timeout(
            classroomWebViewTimeout,
          );
          if (!mounted) return;
          if (!support.namedProfiles ||
              !support.canClose ||
              !support.relatedControllers) {
            throw StateError('当前系统 WebView 暂不支持独立账号会话。');
          }
          final label = await _accountName(platform);
          if (!mounted || label == null) return;
          final accounts = await _accountStore.add(platform, label);
          if (!mounted) return;
          setState(() {
            _accounts = accounts;
            _portal = _platformHome(platform);
          });
        } else {
          final accounts = await _accountStore.select(
            platform,
            choice.isEmpty ? null : choice,
          );
          if (mounted) setState(() => _accounts = accounts);
        }
      });
    } finally {
      if (mounted) setState(() => _changingAccount = false);
    }
  }

  Future<String?> _accountName(CoursePlatform platform) {
    var label = '';
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('添加${platform.label}账号'),
        content: TextField(
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: '账号备注',
            helperText: '用来区分本机保存的登录会话',
          ),
          onChanged: (value) => label = value.trim(),
          onSubmitted: (_) {
            if (label.isNotEmpty) Navigator.pop(context, label);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (label.isNotEmpty) Navigator.pop(context, label);
            },
            child: const Text('添加并登录'),
          ),
        ],
      ),
    );
  }

  ClassroomLink _platformHome(CoursePlatform platform) =>
      ClassroomLink(platform, platform.label, Uri.parse(platform.home));

  Future<List<ClassroomLink>> _savedLinks() async {
    final raw = await widget.app.storage.readJson(_linksFile);
    return [
      if (raw is List)
        ...raw.map(ClassroomLink.fromJson).whereType<ClassroomLink>(),
    ];
  }

  Future<void> _loadLinks() => guarded(context, () async {
    final links = await _savedLinks();
    if (mounted && !_saving) setState(() => _links.addAll(links));
  });

  Future<void> _editLink([ClassroomLink? original]) async {
    final link = await showDialog<ClassroomLink>(
      context: context,
      builder: (_) => _LinkEditor(original: original),
    );
    if (!mounted || link == null) return;
    await _saveLink(original: original, added: link);
  }

  Future<void> _saveLink({
    ClassroomLink? original,
    ClassroomLink? added,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await guarded(context, () async {
        final storage = widget.app.storage;
        final updated = await storage.exclusive(
          'classroom_links:update',
          () async {
            final result = await _savedLinks();
            result.removeWhere(
              (link) => link.url == original?.url || link.url == added?.url,
            );
            if (added != null) result.add(added);
            await storage.writeJson(
              _linksFile,
              result.map((link) => link.toJson()).toList(),
            );
            return result;
          },
        );
        if (!mounted) return;
        setState(() {
          _links
            ..clear()
            ..addAll(updated);
        });
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final portal = _portal;
    if (portal != null && TickerMode.of(context)) {
      return ClassroomPortal(
        entry: portal,
        storage: widget.app.storage,
        account: _accounts.selected(portal.platform),
        onClose: () => setState(() => _portal = null),
      );
    }
    return _buildLinks(context);
  }

  Widget _buildLinks(BuildContext context) => ListView(
    key: const PageStorageKey('classroom-platforms'),
    children: [
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('账号与课程', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text('点击平台进入课程。使用右侧菜单添加账号或切换会话。'),
            const SizedBox(height: 12),
            for (final platform in CoursePlatform.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  platform == CoursePlatform.chaoxing
                      ? Icons.school_outlined
                      : Icons.co_present_outlined,
                ),
                title: Text(platform.label),
                subtitle: Text(
                  '当前会话：${_accounts.selected(platform)?.label ?? '默认会话'}',
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: '${platform.label}账号会话',
                  enabled: _accountsReady && !_changingAccount,
                  icon: const Icon(Icons.manage_accounts_outlined),
                  onSelected: (choice) => _changeAccount(platform, choice),
                  itemBuilder: (_) => [
                    CheckedPopupMenuItem(
                      value: '',
                      checked: _accounts.selected(platform) == null,
                      child: const Text('默认会话'),
                    ),
                    for (final account in _accounts.accounts.where(
                      (item) => item.platform == platform,
                    ))
                      CheckedPopupMenuItem(
                        value: account.id,
                        checked: _accounts.selected(platform)?.id == account.id,
                        child: Text(account.label),
                      ),
                    const PopupMenuDivider(),
                    const PopupMenuItem(value: 'new', child: Text('添加账号')),
                  ],
                ),
                onTap: !_accountsReady || _changingAccount
                    ? null
                    : () => _openPlatform(_platformHome(platform)),
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('常用课程与活动', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (_links.isEmpty) const Text('保存常用的课程或活动链接，下次可直接打开。'),
            for (final link in _links)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  link.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(link.platform.label),
                onTap: !_accountsReady || _changingAccount
                    ? null
                    : () => _openPlatform(link),
                trailing: PopupMenuButton<bool>(
                  tooltip: '管理链接',
                  enabled: !_saving,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('编辑')),
                    PopupMenuItem(value: false, child: Text('移除')),
                  ],
                  onSelected: (edit) =>
                      edit ? _editLink(link) : _saveLink(original: link),
                ),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _saving ? null : () => _editLink(),
              icon: const Icon(Icons.add_link),
              label: const Text('保存课程链接'),
            ),
          ],
        ),
      ),
    ],
  );
}

class _LinkEditor extends StatefulWidget {
  final ClassroomLink? original;
  const _LinkEditor({this.original});

  @override
  State<_LinkEditor> createState() => _LinkEditorState();
}

class _LinkEditorState extends State<_LinkEditor> {
  late final _title = TextEditingController(text: widget.original?.title);
  late final _url = TextEditingController(
    text: widget.original?.url.toString(),
  );
  String? _error;

  void _save() {
    final link = ClassroomLink.parse(_title.text, _url.text);
    if (link == null) {
      setState(() => _error = '填写名称与学习通或雨课堂的 HTTPS 链接。');
    } else {
      Navigator.pop(context, link);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.original == null ? '保存课程链接' : '编辑课程链接'),
    scrollable: true,
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _title,
            maxLength: 80,
            decoration: const InputDecoration(labelText: '名称', counterText: ''),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _url,
            maxLength: 2048,
            keyboardType: TextInputType.url,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: '官方课程或活动链接',
              helperText: '请勿粘贴含登录凭证的地址',
              errorText: _error,
              errorMaxLines: 2,
              counterText: '',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _save, child: const Text('保存')),
    ],
  );
}

class _ClassroomMaterials extends StatefulWidget {
  final AppController app;
  const _ClassroomMaterials({required this.app});

  @override
  State<_ClassroomMaterials> createState() => _ClassroomMaterialsState();
}

class _ClassroomMaterialsState extends State<_ClassroomMaterials>
    with AutomaticKeepAliveClientMixin {
  ClassroomDeck? _deck;
  bool _importing = false;
  bool _showCover = false;
  int _page = 0;

  @override
  bool get wantKeepAlive => true;

  Future<void> _load() async {
    setState(() => _importing = true);
    try {
      final json = await pickClassroomJson('导入雨课堂课件');
      if (json == null || !mounted) return;
      final deck = await compute(ClassroomDeck.parse, json);
      if (!mounted) return;
      setState(() {
        _deck = deck;
        _page = 0;
        _showCover = false;
      });
    } on FormatException {
      if (mounted) toast(context, '课件文件不是有效的 JSON。', error: true);
    } catch (error) {
      if (mounted) {
        toast(
          context,
          error is StateError ? error.message : '无法读取课件文件。',
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _jump(ClassroomDeck deck) async {
    final page = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('跳到课件页面'),
        content: SizedBox(
          width: 380,
          height: 300,
          child: ListView.builder(
            itemCount: deck.slides.length,
            itemBuilder: (_, index) {
              final slide = deck.slides[index];
              final preview = slide.question.isEmpty
                  ? slide.text
                  : slide.question;
              return ListTile(
                selected: index == _page,
                title: Text('第 ${index + 1} 页'),
                subtitle: preview.isEmpty
                    ? null
                    : Text(
                        preview,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                onTap: () => Navigator.pop(context, index),
              );
            },
          ),
        ),
      ),
    );
    if (mounted && page != null) _go(page);
  }

  void _go(int page) => setState(() {
    _page = page;
    _showCover = false;
  });

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final deck = _deck;
    final slide = deck?.slides[_page];
    return ListView(
      key: const PageStorageKey('classroom-deck'),
      children: [
        Panel(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _importing ? null : _load,
                icon: const Icon(Icons.file_open_outlined),
                label: Text(_importing ? '正在导入…' : '导入雨课堂课件 JSON'),
              ),
              OutlinedButton.icon(
                onPressed: () => showClassroomAnswer(context, widget.app),
                icon: const Icon(Icons.edit_note_outlined),
                label: const Text('课堂答题'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (deck == null || slide == null)
          const Panel(child: Text('导入课件可逐页浏览和选题，也可直接截取当前直播 PPT 或粘贴文字答题。'))
        else
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(deck.title, style: Theme.of(context).textTheme.titleLarge),
                Row(
                  children: [
                    IconButton(
                      tooltip: '上一页',
                      onPressed: _page == 0 ? null : () => _go(_page - 1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    TextButton(
                      onPressed: () => _jump(deck),
                      child: Text('${_page + 1} / ${deck.slides.length} 页'),
                    ),
                    IconButton(
                      tooltip: '下一页',
                      onPressed: _page + 1 == deck.slides.length
                          ? null
                          : () => _go(_page + 1),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
                if (slide.cover case final cover?)
                  if (_showCover)
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 520),
                        child: Image.network(
                          cover.toString(),
                          cacheWidth: 1400,
                          fit: BoxFit.contain,
                          frameBuilder: (_, child, frame, sync) =>
                              frame != null || sync
                              ? child
                              : const LinearProgressIndicator(),
                          errorBuilder: (_, _, _) => const Text('无法加载这一页的图片。'),
                        ),
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _showCover = true),
                      icon: const Icon(Icons.image_outlined),
                      label: const Text('显示本页图片'),
                    ),
                if (slide.text.isNotEmpty) SelectableText(slide.text),
                if (slide.note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: SelectableText(slide.note),
                  ),
                if (slide.question.isNotEmpty) ...[
                  const Divider(height: 24),
                  SelectableText(slide.question),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => showClassroomAnswer(
                      context,
                      widget.app,
                      question: slide.question,
                    ),
                    icon: const Icon(Icons.edit_note_outlined),
                    label: const Text('用 Agent 解答本页题目'),
                  ),
                ],
                if (slide.text.isEmpty &&
                    slide.note.isEmpty &&
                    slide.question.isEmpty &&
                    slide.cover == null)
                  const Text('此页没有可显示的内容。'),
              ],
            ),
          ),
      ],
    );
  }
}

class _LiveTools extends StatelessWidget {
  final AppController app;
  const _LiveTools({required this.app});

  @override
  Widget build(BuildContext context) => ListView(
    children: [
      Panel(
        child: ListenableBuilder(
          listenable: app.pptScanner,
          builder: (context, _) => Column(
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.qr_code_scanner_outlined),
                title: const Text('直播 PPT 扫码'),
                subtitle: Text(
                  app.pptScanner.code == null
                      ? '从正在播放的 PPT 通道识别动态码'
                      : '已识别到二维码',
                ),
                onTap: () => showLivePptScanner(context, app),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('后台识别'),
                value: app.pptScanner.background,
                onChanged: app.setBackgroundScan,
              ),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule_outlined),
                title: const Text('定时播放列表'),
                subtitle: const Text('从课程详情安排，开课时自动尝试播放'),
                onTap: () => showLiveSchedule(context, app),
              ),
              ListenableBuilder(
                listenable: app.playback,
                builder: (context, _) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  enabled: app.playback.tiles.isNotEmpty,
                  leading: const Icon(Icons.notifications_outlined),
                  title: const Text('检测并通知飞书'),
                  subtitle: const Text('使用设置中的飞书配置'),
                  onTap: app.playback.tiles.isEmpty
                      ? null
                      : () =>
                            guarded(context, () => app.qr.detect(force: true)),
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}
