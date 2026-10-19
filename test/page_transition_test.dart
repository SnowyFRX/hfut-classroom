import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/ui/page_transition.dart';

void main() {
  testWidgets('navigation animates directly and retains visited page state', (
    tester,
  ) async {
    final index = ValueNotifier(0);
    final created = <int>[];
    final builds = <int, int>{};
    addTearDown(index.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<int>(
          valueListenable: index,
          builder: (context, value, _) => RetainedPageView(
            index: value,
            pageCount: 5,
            pageBuilder: (_, page) {
              builds.update(page, (value) => value + 1, ifAbsent: () => 1);
              return _ProbePage(
                index: page,
                onCreated: () => created.add(page),
              );
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '保留筛选');
    index.value = 4;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 35));
    final fade = tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byType(RetainedPageView),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(fade.opacity.value, inExclusiveRange(0, 1));
    expect(created, [0]);
    await tester.pumpAndSettle();
    expect(find.text('page 4'), findsOneWidget);
    expect(created, [0, 4]);
    expect(builds[0], 1);
    index.value = 0;
    await tester.pumpAndSettle();
    expect(find.text('保留筛选'), findsOneWidget);
    expect(created, [0, 4]);
    expect(builds[0], 2);
    expect(builds[4], 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid navigation settles on the latest destination', (
    tester,
  ) async {
    final index = ValueNotifier(0);
    addTearDown(index.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<int>(
          valueListenable: index,
          builder: (context, value, _) => RetainedPageView(
            index: value,
            pageCount: 5,
            pageBuilder: (_, page) => Center(child: Text('page $page')),
          ),
        ),
      ),
    );
    index.value = 4;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    index.value = 2;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    index.value = 1;
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('page 1'), findsOneWidget);
    index.value = 3;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    index.value = 1;
    await tester.pumpAndSettle();
    expect(find.text('page 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion switches pages immediately', (tester) async {
    final index = ValueNotifier(0);
    addTearDown(index.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: ValueListenableBuilder<int>(
            valueListenable: index,
            builder: (context, value, _) => RetainedPageView(
              index: value,
              pageCount: 5,
              pageBuilder: (_, page) => Center(child: Text('page $page')),
            ),
          ),
        ),
      ),
    );
    index.value = 4;
    await tester.pump();
    expect(find.text('page 4'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });
}

class _ProbePage extends StatefulWidget {
  final int index;
  final VoidCallback onCreated;
  const _ProbePage({required this.index, required this.onCreated});

  @override
  State<_ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<_ProbePage> {
  @override
  void initState() {
    super.initState();
    widget.onCreated();
  }

  @override
  Widget build(BuildContext context) => Material(
    child: Column(children: [Text('page ${widget.index}'), const TextField()]),
  );
}
