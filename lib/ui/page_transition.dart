import 'package:flutter/material.dart';

/// Retains visited pages and fades through directly to the requested page.
/// A distant destination never builds or scrolls through intermediate pages.
class RetainedPageView extends StatefulWidget {
  final int index;
  final int pageCount;
  final IndexedWidgetBuilder pageBuilder;

  const RetainedPageView({
    super.key,
    required this.index,
    required this.pageCount,
    required this.pageBuilder,
  });

  @override
  State<RetainedPageView> createState() => _RetainedPageViewState();
}

class _RetainedPageViewState extends State<RetainedPageView>
    with SingleTickerProviderStateMixin {
  late final _pages = PageController(initialPage: widget.index);
  late final _motion = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 70),
  )..addStatusListener(_onStatus);
  late final _opacity = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeIn,
  );
  late int _displayed = widget.index;
  final _contents = <int, Widget>{};
  bool _reduceMotion = false;
  double _direction = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion && (_motion.isAnimating || _displayed != widget.index)) {
      _showTarget(animate: false);
    }
  }

  @override
  void didUpdateWidget(RetainedPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Hidden pages keep the same widget instances instead of rebuilding on
    // every navigation. A destination is refreshed before it is shown again.
    if (oldWidget.index == widget.index) {
      _contents.remove(_displayed);
      return;
    }
    _contents.remove(widget.index);
    if (_reduceMotion) {
      _showTarget(animate: false);
    } else if (_displayed != widget.index) {
      _direction = widget.index > _displayed ? 1 : -1;
      _motion.reverse();
    } else {
      // Navigating back during the exit simply brings the same page back.
      _motion.forward();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _showTarget();
  }

  void _showTarget({bool animate = true}) {
    _displayed = widget.index;
    if (_pages.hasClients) _pages.jumpToPage(_displayed);
    if (animate) {
      _motion.forward();
    } else {
      _motion.value = 1;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _opacity.dispose();
    _motion.dispose();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _motion,
    child: PageView.builder(
      controller: _pages,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: widget.pageCount,
      itemBuilder: (context, index) => _KeptPage(
        key: ValueKey(index),
        active: index == _displayed,
        child: _contents.putIfAbsent(
          index,
          () => widget.pageBuilder(context, index),
        ),
      ),
    ),
    builder: (context, child) => IgnorePointer(
      ignoring: _motion.isAnimating,
      child: FadeTransition(
        opacity: _opacity,
        child: Transform.translate(
          offset: Offset(
            (_motion.status == AnimationStatus.reverse ? -4 : 12) *
                (1 - _opacity.value) *
                _direction,
            0,
          ),
          child: child,
        ),
      ),
    ),
  );
}

class _KeptPage extends StatefulWidget {
  final bool active;
  final Widget child;
  const _KeptPage({super.key, required this.active, required this.child});

  @override
  State<_KeptPage> createState() => _KeptPageState();
}

class _KeptPageState extends State<_KeptPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ExcludeFocus(
      excluding: !widget.active,
      child: TickerMode(
        enabled: widget.active,
        child: RepaintBoundary(child: widget.child),
      ),
    );
  }
}
