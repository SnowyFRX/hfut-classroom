import 'dart:async';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../../ui/common.dart';
import '../../../ui/course_search.dart';
import '../../api/api_service.dart';
import '../../api/course.dart';
import '../../models/active.dart';
import '../../models/course.dart';
import '../../platform.dart';
import '../../push/easemob.dart';
import '../../push/notification.dart';
import '../../session/account.dart';
import '../../utils/logger.dart';
import '../actives/evaluate.dart';
import '../actives/pick.dart';
import '../actives/questionnaire.dart';
import '../actives/quiz.dart';
import '../actives/sign_in/sign_in.dart';
import '../actives/topic_discuss.dart';
import '../actives/vote.dart';
import '../presentation/presentation.dart';
import '../push/groups.dart';
import '../../widgets/avatar.dart';
import '../../widgets/scan.dart';
import 'content.dart';

class CoursesPage extends StatefulWidget {
  const CoursesPage({super.key});

  @override
  State<CoursesPage> createState() => CoursesPageState();

  static Future<void> navigateToActive(
    BuildContext context,
    Active active,
    String courseId,
    String classId,
    String cpi,
  ) async {
    if (!active.status) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该活动已结束')),
      );
      return;
    }

    switch (active.activeType) {
      case ActiveType.signIn:
      case ActiveType.signOut:
      case ActiveType.scheduledSignIn:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => SignInPage(
              active: active,
              courseId: courseId,
              classId: classId,
              cpi: cpi,
            ),
          ),
        );
        break;

      case ActiveType.topicDiscuss:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => TopicDiscussPage(active: active),
          ),
        );
        break;

      case ActiveType.quiz:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => QuizPage(
              active: active,
              courseId: courseId,
              classId: classId,
            ),
          ),
        );
        break;

      case ActiveType.evaluation:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => EvaluatePage(
              active: active,
              courseId: courseId,
              classId: classId,
            ),
          ),
        );
        break;

      case ActiveType.vote:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => VotePage(
              active: active,
              courseId: courseId,
              classId: classId,
            ),
          ),
        );
        break;

      case ActiveType.questionnaire:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => QuestionnairePage(
              active: active,
              courseId: courseId,
              classId: classId,
            ),
          ),
        );
        break;

      case ActiveType.pick:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => PickPage(active: active),
          ),
        );
        break;

      default:
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('该活动类型暂不支持'),
          ),
        );
    }
  }
}

final GlobalKey<CoursesPageState> coursesPageKey =
    GlobalKey<CoursesPageState>();

class CoursesPageState extends State<CoursesPage> with WidgetsBindingObserver {
  List<Course> _courses = [];
  bool _isLoading = true;
  String _searchQuery = '';
  PlatformType? _platformFilter;
  bool _onlyOnLesson = false;
  StreamSubscription? _accountChangeSubscription;
  StreamSubscription? _messageStoreSubscription;
  Timer? _refreshTimer;
  List<dynamic> _lastOnLessonCourses = [];
  bool _hasInitialOnLessonData = false;
  bool _isVisible = false;

  void refreshCourses() {
    _loadCourses();
  }

  @visibleForTesting
  void setCoursesForTest(List<Course> courses) {
    setState(() {
      _courses = courses;
      _isLoading = false;
    });
  }

  void onVisibilityChanged(bool visible) {
    _isVisible = visible;
    if (visible) {
      _startPeriodicRefresh();
      final hasAnySession =
          AccountManager.getSessionIdForPlatform(PlatformType.chaoxing) !=
              null ||
          AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom) !=
              null;
      if (!_isLoading && hasAnySession && _courses.isEmpty) {
        _loadCourses();
      }
    } else {
      _refreshTimer?.cancel();
    }
  }

  /// 使用在线课堂数据更新课程列表
  void updateWithOnLessonCourses(List<Map<String, dynamic>>? onLessonCourses) {
    _loadCourses(onLessonCourses);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isVisible = true;
    _loadCourses();
    _startPeriodicRefresh();

    // 消息未读变化时重绘
    _messageStoreSubscription = ActivityMessageStore().changes.listen((_) {
      if (mounted) setState(() {});
    });

    // 监听账户变更事件
    _accountChangeSubscription =
        AccountChangeNotifier().accountChanges.listen((_) {
      ActivityMessageStore().clearAll();
      if (mounted) {
        _lastOnLessonCourses = [];
        _hasInitialOnLessonData = false;
        _loadCourses();
      }
      _startPeriodicRefresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _refreshTimer?.cancel();
    if (state == AppLifecycleState.resumed) {
      _startPeriodicRefresh();
    }
  }

  void _startPeriodicRefresh() {
    final rcUid =
        AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom);
    if (!_isVisible || rcUid == null) return;

    if (_refreshTimer != null && _refreshTimer!.isActive) return;

    _refreshTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      final currentRcUid =
          AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom);
      if (!mounted || currentRcUid == null) return;

      try {
        final onLessonCourses =
            await RCCourseApi.getOnLesson(userId: currentRcUid);
        if (onLessonCourses != null && mounted) {
          if (!const DeepCollectionEquality()
              .equals(_lastOnLessonCourses, onLessonCourses)) {
            final newCourseIds = _hasInitialOnLessonData
                ? _diffNewCourseIds(_lastOnLessonCourses, onLessonCourses)
                : <String>[];
            _lastOnLessonCourses = onLessonCourses;
            _hasInitialOnLessonData = true;
            await _loadCourses(onLessonCourses);
            if (newCourseIds.isNotEmpty) {
              _notifyNewLessons(newCourseIds);
            }
          }
        }
      } catch (e) {
        logger.e('Periodic refresh error: $e');
      }
    });
  }

  List<String> _diffNewCourseIds(
    List<dynamic> previous,
    List<dynamic> current,
  ) {
    final previousIds =
        previous.map((e) => (e['courseId'] ?? '').toString()).toSet();
    return current
        .where((e) => !previousIds.contains((e['courseId'] ?? '').toString()))
        .map((e) => (e['courseId'] ?? '').toString())
        .toList();
  }

  void _notifyNewLessons(List<String> courseIds) {
    for (final courseId in courseIds) {
      final course = _courses.firstWhereOrNull((c) => c.courseId == courseId);
      final name = course?.name;
      NotificationService().show(
        title: '课堂开始',
        body: '$name 开始上课了',
        androidDetails: const AndroidNotificationDetails(
          'lesson_start_channel',
          '课堂开始',
          channelDescription: '雨课堂课堂开始上课通知',
          importance: Importance.high,
          priority: Priority.high,
          visibility: NotificationVisibility.public,
        ),
      );
    }
  }

  Future<void> _loadCourses([List<dynamic>? onLessonCourses]) async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
    });

    final cxUid = AccountManager.getSessionIdForPlatform(PlatformType.chaoxing);
    final rcUid =
        AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom);

    if (cxUid == null && rcUid == null) {
      if (!mounted) return;
      setState(() {
        _courses = [];
        _isLoading = false;
      });
      return;
    }

    try {
      final futures = <Future<List<Course>?>>[];
      if (cxUid != null) {
        futures.add(CXCourseApi.getCoursesList(userId: cxUid));
      }
      if (rcUid != null) {
        futures.add(RCCourseApi.getCoursesList(onLessonCourses, rcUid));
      }

      final results = await Future.wait(futures);
      final merged = <Course>[];
      for (final list in results) {
        if (list != null) {
          merged.addAll(list);
        }
      }

      if (!mounted) return;
      setState(() {
        _courses = merged;
        _isLoading = false;
      });
    } catch (e, stackTrace) {
      logger.e('加载课程列表失败: $e', stackTrace: stackTrace);
      if (!mounted) return;
      setState(() {
        _courses = [];
        _isLoading = false;
      });
    }
  }

  Future<void> handleScanContent(String result) async {
    if (!AccountManager.hasActiveSession()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showDialog(
          context: context,
          builder: (BuildContext context) {
            return AlertDialog(
              title: const Text('二维码内容'),
              content: SelectableText(result),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        );
      });
      return;
    }

    if (result.startsWith('http')) {
      try {
        final uri = Uri.parse(result);
        final baseUrl = uri.origin + uri.path;
        final params = uri.queryParameters;

        // 判断是否为签到 URL
        if (baseUrl == 'https://mobilelearn.chaoxing.com/widget/sign/e') {
          if (!PlatformManager().isChaoxing) {
            await PlatformManager().setPlatform(PlatformType.chaoxing);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('自动切换平台为学习通')),
            );
          }
          if (!AccountManager.hasActiveSession()) {
            if (!mounted) return;
            showDialog(
              context: context,
              builder: (BuildContext context) {
                return AlertDialog(
                  title: const Text('提示'),
                  content: const Text('没有可用账号'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('确定'),
                    ),
                  ],
                );
              },
            );
            return;
          }

          final activeId = params['id'];
          if (activeId != null) {
            final response = await ApiService.sendRequest(
              result,
              responseType: ResponseType.plain,
              allowRedirects: false,
            );
            if (response == null) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('请求失败')),
              );
              return;
            }
            final locationUrl = response.headers['location']?.first;

            final locationUri = Uri.parse(locationUrl!);
            final locationParams = locationUri.queryParameters;

            final classId = locationParams['classId'] ?? '';
            final decodedRcode = Uri.decodeComponent(locationParams['rcode']!);
            final RegExp encRegex = RegExp(r'enc=([^&\s]+)');
            final Match? match = encRegex.firstMatch(decodedRcode);

            if (match != null) {
              final enc = match.group(1);

              if (!mounted) return;
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => SignInPage(
                    active: Active(
                      type: 2,
                      id: activeId,
                      name: '二维码签到',
                      description: '',
                      startTime: 0,
                      url: '',
                      attendNum: 0,
                      status: true,
                      signType: SignType.qrCode,
                    ),
                    courseId: '',
                    classId: classId,
                    cpi: '',
                    enc: enc,
                  ),
                ),
              );
            } else {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('未找到 enc 参数')),
              );
            }
          }
        } else if (baseUrl
            .contains('.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code')) {
          if (!PlatformManager().isRainClassroom) {
            await PlatformManager().setPlatform(PlatformType.rainClassroom);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('自动切换平台为雨课堂')),
            );
          }
          if (!AccountManager.hasActiveSession()) {
            if (!mounted) return;
            showDialog(
              context: context,
              builder: (BuildContext context) {
                return AlertDialog(
                  content: const Text('没有可用账号'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('确定'),
                    ),
                  ],
                );
              },
            );
            return;
          }

          await _multiScan(context, result);
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            showDialog(
              context: context,
              builder: (BuildContext context) {
                return AlertDialog(
                  title: const Text('扫描到链接'),
                  content: SelectableText(result),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                  ],
                );
              },
            );
          });
        }
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('URL 解析失败：$e')),
        );
      }
    } else {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('扫描结果：$result')),
      );
    }
  }

  /// 为所有用户扫描
  Future<void> _multiScan(BuildContext context, String qrCodeUrl) async {
    final allAccounts = AccountManager.allAccounts;
    if (allAccounts.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有可用的账号进行签到')),
      );
      return;
    }

    setState(() {
      _isLoading = true;
    });

    int successCount = 0;
    final List<String> failedAccounts = [];

    final results = await ApiService.sendForEachUser(
      allAccounts,
      (user) async {
        final api = RCCourseApi(user);
        return await api.scan(qrCodeUrl);
      },
    );

    for (int i = 0; i < results.length; i++) {
      final status = results[i];
      final user = allAccounts[i];

      if (status == 0) {
        successCount++;
      } else if (status == 51203) {
        failedAccounts.add('${user.name} (动态二维码过期)');
      } else {
        failedAccounts.add('${user.name} (错误码：$status)');
      }
    }

    if (!mounted) return;
    setState(() {
      _isLoading = false;
    });

    _showMultiScanResult(
      this.context,
      successCount,
      allAccounts.length,
      failedAccounts,
    );
  }

  /// 显示所有签到结果
  void _showMultiScanResult(
    BuildContext context,
    int successCount,
    int totalCount,
    List<String> failedAccounts,
  ) {
    String message = '签到完成！\n成功: $successCount/$totalCount';
    if (failedAccounts.isNotEmpty) {
      message += '\n\n失败账号:\n${failedAccounts.join('\n')}';
    }

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          successCount == totalCount ? '全部签到成功' : '部分失败',
          style: TextStyle(
            color: successCount == totalCount ? Colors.green : Colors.orange,
          ),
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  List<Course> _filteredAndSortedCourses() {
    final query = _searchQuery.trim().toLowerCase();
    final filtered = _courses.where((c) {
      if (_platformFilter != null && c.platform != _platformFilter) {
        return false;
      }
      if (_onlyOnLesson && !c.isOnLesson) {
        return false;
      }
      if (query.isNotEmpty) {
        final haystack =
            '${c.name} ${c.teacher} ${c.note ?? ''} ${c.schools ?? ''}'
                .toLowerCase();
        if (!haystack.contains(query)) return false;
      }
      return true;
    }).toList();

    final unread = filtered
        .where((c) => ActivityMessageStore().countOf(c.courseId, c.classId) > 0)
        .toList();
    final rest = filtered
        .where(
          (c) => ActivityMessageStore().countOf(c.courseId, c.classId) == 0,
        )
        .toList();
    final onLesson = rest.where((c) => c.isOnLesson).toList();
    final notOnLesson = rest.where((c) => !c.isOnLesson).toList();
    return [...unread, ...onLesson, ...notOnLesson];
  }

  void _clearFilters() {
    setState(() {
      _searchQuery = '';
      _platformFilter = null;
      _onlyOnLesson = false;
    });
  }

  Future<void> _openCourse(Course course) async {
    ActivityMessageStore().clear(course.courseId, course.classId);
    if (PlatformManager().currentPlatform != course.platform) {
      await PlatformManager().setPlatform(course.platform);
    }
    if (!mounted) return;

    if (course.isChaoxing) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => CourseContentPage(
            courseId: course.courseId,
            courseName: course.name,
            classId: course.classId,
            cpi: course.cpi ?? '',
          ),
        ),
      );
    } else if (course.isOnLesson) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => PresentationPage(
            lessonId: course.lessonId!,
            title: course.name,
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该课程当前未上课')),
      );
    }
  }

  Widget _buildToolbar(BuildContext context) {
    final cxCount = _courses.where((c) => c.isChaoxing).length;
    final rcCount = _courses.where((c) => c.isRainClassroom).length;
    final onLessonCount = _courses.where((c) => c.isOnLesson).length;
    final hasFilter =
        _searchQuery.isNotEmpty || _platformFilter != null || _onlyOnLesson;

    return ToolbarSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 220, maxWidth: 420),
                child: CourseSearchField(
                  value: _searchQuery,
                  hint: '搜索课程、教师、班级或学校',
                  onChanged: (v) => setState(() => _searchQuery = v),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const GroupsPage(),
                    ),
                  );
                },
                icon: const Icon(Icons.group_outlined, size: 18),
                label: const Text('群聊'),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => ScanPage(
                        onScanResult: handleScanContent,
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.qr_code_scanner, size: 18),
                label: const Text('扫码'),
              ),
              OutlinedButton.icon(
                onPressed: _isLoading ? null : () => _loadCourses(),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('刷新'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: Text('全部 (${_courses.length})'),
                selected: _platformFilter == null,
                onSelected: (_) => setState(() => _platformFilter = null),
              ),
              ChoiceChip(
                label: Text('学习通 ($cxCount)'),
                selected: _platformFilter == PlatformType.chaoxing,
                onSelected: (_) => setState(() {
                  _platformFilter = PlatformType.chaoxing;
                  _onlyOnLesson = false;
                }),
              ),
              ChoiceChip(
                label: Text('雨课堂 ($rcCount)'),
                selected: _platformFilter == PlatformType.rainClassroom,
                onSelected: (_) => setState(() {
                  _platformFilter = PlatformType.rainClassroom;
                }),
              ),
              ChoiceChip(
                label: Text('仅上课中 ($onLessonCount)'),
                selected: _onlyOnLesson,
                onSelected: (selected) => setState(() {
                  _onlyOnLesson = selected;
                  if (selected && _platformFilter == PlatformType.chaoxing) {
                    _platformFilter = null;
                  }
                }),
              ),
              if (hasFilter)
                TextButton(
                  onPressed: _clearFilters,
                  child: const Text('清除筛选'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTag(
    BuildContext context,
    String text, {
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildCourseCard(BuildContext context, Course course) {
    final p = context.palette;
    final isOnLesson = course.isOnLesson;
    final count = ActivityMessageStore().countOf(
      course.courseId,
      course.classId,
    );

    final Widget avatar;
    if (course.image.isNotEmpty) {
      avatar = AvatarWidget(
        imageUrl: course.image,
        size: 48,
        borderRadius: 6,
        iconSize: 24,
      );
    } else {
      avatar = Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: p.accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(
          isOnLesson ? Icons.sensors : Icons.school_outlined,
          color: p.accent,
          size: 24,
        ),
      );
    }

    final metaParts = <String>[
      if (course.note != null && course.note!.isNotEmpty) course.note!,
      if (course.schools != null && course.schools!.isNotEmpty) course.schools!,
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: () => _openCourse(course),
          borderRadius: BorderRadius.circular(6),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: isOnLesson ? p.accent : p.lineColor,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (count > 0)
                  Badge(label: Text('$count'), child: avatar)
                else
                  avatar,
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              course.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _buildTag(
                            context,
                            course.isChaoxing ? '学习通' : '雨课堂',
                            color: p.accent,
                          ),
                          if (course.isRainClassroom) ...[
                            const SizedBox(width: 6),
                            _buildTag(
                              context,
                              isOnLesson ? '上课中' : '未上课',
                              color: isOnLesson ? p.successColor : p.mutedText,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        metaParts.isEmpty
                            ? course.teacher
                            : '${course.teacher} · ${metaParts.join(' · ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: p.mutedText),
                      ),
                      if (course.beginDate != null &&
                          course.beginDate!.isNotEmpty &&
                          course.endDate != null &&
                          course.endDate!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          '开课时间：${course.beginDate} 至 ${course.endDate}',
                          style: TextStyle(fontSize: 12, color: p.mutedText),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right, color: p.mutedText, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final hasAnySession =
        AccountManager.getSessionIdForPlatform(PlatformType.chaoxing) != null ||
        AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom) !=
            null;

    if (!hasAnySession) {
      return const EmptyState(
        icon: Icons.school_outlined,
        title: '暂无已登录账号',
        detail: '请先在「账号」页登录学习通或雨课堂账号后查看课程。',
      );
    }

    if (_courses.isEmpty) {
      return EmptyState(
        icon: Icons.book_outlined,
        title: '暂无课程',
        detail: '当前已登录账号下暂无课程，点击刷新重新拉取。',
        action: OutlinedButton.icon(
          onPressed: () => _loadCourses(),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('刷新课程'),
        ),
      );
    }

    return EmptyState(
      icon: Icons.search_off_outlined,
      title: '没有匹配的课程',
      detail: '换一个关键词或清除筛选条件。',
      action: TextButton(
        onPressed: _clearFilters,
        child: const Text('清除筛选'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final courses = _filteredAndSortedCourses();
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildToolbar(context),
          const SizedBox(height: 12),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadCourses,
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : courses.isEmpty
                  ? _buildEmptyState()
                  : ListView.builder(
                      itemCount: courses.length,
                      itemBuilder: (context, index) =>
                          _buildCourseCard(context, courses[index]),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _accountChangeSubscription?.cancel();
    _messageStoreSubscription?.cancel();
    _refreshTimer?.cancel();
    super.dispose();
  }
}
