import 'dart:async';
import 'dart:io' show File, Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../services/qr_decode.dart';
import '../utils/logger.dart';
import 'sub_page_bar.dart';

class ScanPage extends StatefulWidget {
  final Function(String)? onScanResult;
  final String title;
  final String? hint;

  const ScanPage({
    super.key,
    this.onScanResult,
    this.title = '扫描二维码',
    this.hint,
  });

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const int animationTime = 2000;
  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  MobileScannerController? _controller;
  AnimationController? _animationController;
  final TextEditingController _manualController = TextEditingController();
  bool _decodingFile = false;

  bool isScan = false;
  bool _isInitializing = true;
  bool _handled = false;
  bool _torchOn = false;

  double _baseZoom = 0.0;
  double _currentZoom = 0.0;

  @override
  void initState() {
    super.initState();
    if (!_isMobile) {
      _isInitializing = false;
      return;
    }

    WidgetsBinding.instance.addObserver(this);

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: animationTime),
    )..addStatusListener(_onAnimationStatus);

    _controller = MobileScannerController(
      autoStart: false,
      cameraResolution: const Size(1920, 1080),
      detectionSpeed: DetectionSpeed.normal,
      detectionTimeoutMs: 500,
      formats: [BarcodeFormat.qrCode],
      autoZoom: true,
    );

    _initializeScanner();
  }

  @override
  void dispose() {
    _manualController.dispose();
    if (_isMobile) {
      WidgetsBinding.instance.removeObserver(this);
      _animationController?.dispose();
      _controller?.dispose();
      _controller = null;
    }
    isScan = false;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null) return;

    try {
      switch (state) {
        case AppLifecycleState.resumed:
          controller.start();
        case AppLifecycleState.inactive:
        case AppLifecycleState.paused:
        case AppLifecycleState.detached:
        case AppLifecycleState.hidden:
          controller.stop();
      }
    } catch (e) {
      logger.e('Lifecycle handling error: $e');
    }
  }

  Future<void> _initializeScanner() async {
    if (!mounted) return;

    try {
      await _controller?.start();
      if (!mounted) return;

      await _resetZoom();
      if (!mounted) return;

      setState(() => _isInitializing = false);
      startScan();
    } catch (e) {
      logger.e('initializeScanner error: $e');
      if (!mounted) return;
      setState(() => _isInitializing = false);
    }
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    final anim = _animationController;
    if (anim == null) return;

    if (status == AnimationStatus.completed) {
      Future.delayed(const Duration(seconds: 1), () {
        if (!mounted) return;
        if (anim.status != AnimationStatus.dismissed) {
          anim.reverse();
        }
      });
    } else if (status == AnimationStatus.dismissed) {
      Future.delayed(const Duration(seconds: 1), () {
        if (!mounted) return;
        if (anim.status != AnimationStatus.forward) {
          anim.forward();
        }
      });
    }
  }

  Future<void> _resetZoom() async {
    final controller = _controller;
    if (controller == null) return;

    _baseZoom = 0.0;
    _currentZoom = 0.0;
    try {
      await controller.resetZoomScale();
    } catch (e) {
      logger.e('resetZoomScale error: $e');
    }
  }

  void _onScaleStart(ScaleStartDetails details) {
    _baseZoom = _currentZoom;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final controller = _controller;
    if (controller == null) return;

    final target = (_baseZoom + (details.scale - 1.0)).clamp(0.0, 1.0);
    if ((target - _currentZoom).abs() < 0.005) return;

    _currentZoom = target;
    controller.setZoomScale(target).catchError((Object e) {
      logger.e('setZoomScale error: $e');
    });
  }

  Future<void> toggleTorch() async {
    try {
      await _controller?.toggleTorch();
      if (!mounted) return;
      setState(() => _torchOn = !_torchOn);
    } catch (e) {
      logger.e('toggleTorch error: $e');
    }
  }

  void startScan() {
    isScan = true;
    _handled = false;
    _animationController?.forward();
  }

  void stop() {
    if (!isScan) return;

    isScan = false;
    _controller?.stop();
    _animationController?.stop();
    _animationController?.reset();
  }

  Future<void> scanImage(String path) async {
    try {
      final barcodeCapture = await _controller?.analyzeImage(path);
      stop();
      if (!mounted) return;

      final barcodes = barcodeCapture?.barcodes;
      final code = (barcodes != null && barcodes.isNotEmpty)
          ? barcodes.first.rawValue
          : null;

      if (code != null) {
        _handleScanResult(code);
        return;
      }
      await _controller?.start();
      if (!mounted) return;
      startScan();
    } catch (e) {
      logger.e('Failed to analyze image: $e');
      if (!mounted) return;
      try {
        await _controller?.start();
        if (!mounted) return;
        startScan();
      } catch (err) {
        logger.e('Failed to restart scanner: $err');
      }
    }
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    if (capture.barcodes.isEmpty) return;

    final code = capture.barcodes.first.rawValue;
    if (code == null) return;

    _handled = true;
    _handleScanResult(code);
  }

  void _handleScanResult(String data) {
    if (!mounted) return;

    stop();

    if (!mounted) return;
    try {
      widget.onScanResult?.call(data);
      Navigator.of(context).pop(data);
    } catch (e) {
      logger.e('Navigator error: $e');
    }
  }

  /// 桌面端：选择图片识别二维码
  Future<void> _pickAndDecodeImageDesktop() async {
    setState(() => _decodingFile = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        dialogTitle: '选择包含二维码的图片',
      );
      final path = result?.files.single.path;
      if (path == null || !mounted) return;

      final bytes = await File(path).readAsBytes();
      final decoded = decodeQr(bytes);
      if (!mounted) return;

      if (decoded == null || decoded.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未在图片中识别到有效二维码')),
        );
        return;
      }
      _handleScanResult(decoded);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('图片识别失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _decodingFile = false);
    }
  }

  Widget _buildDesktopFallback(BuildContext context) {
    final palette = context.palette;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: courseHelperSubAppBar(context, title: widget.title),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Container(
              decoration: courseHelperCardDecoration(context),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.qr_code_scanner, color: palette.accent),
                        const SizedBox(width: 8),
                        Text(
                          '桌面端扫码工具',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.hint ?? '可选择本地二维码图片进行识别，或直接粘贴二维码链接/文本。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: palette.mutedText,
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed:
                          _decodingFile ? null : _pickAndDecodeImageDesktop,
                      icon: _decodingFile
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.photo_library_outlined),
                      label: Text(_decodingFile ? '正在识别...' : '选择图片识别二维码'),
                    ),
                    const SizedBox(height: 20),
                    const Divider(),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _manualController,
                      maxLines: 3,
                      minLines: 1,
                      decoration: const InputDecoration(
                        labelText: '手动输入 / 粘贴二维码文本',
                        hintText: 'https://...',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (value) {
                        final text = value.trim();
                        if (text.isNotEmpty) _handleScanResult(text);
                      },
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () {
                        final text = _manualController.text.trim();
                        if (text.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('请输入二维码文本')),
                          );
                          return;
                        }
                        _handleScanResult(text);
                      },
                      icon: const Icon(Icons.check),
                      label: const Text('确认提交'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isMobile) {
      return _buildDesktopFallback(context);
    }

    return Material(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final mediaQuery = MediaQuery.of(context);
          final qrScanSize = constraints.maxWidth * 0.7;

          final scanWindow = Rect.fromCenter(
            center: Offset(
              constraints.maxWidth / 2,
              constraints.maxHeight / 2,
            ),
            width: qrScanSize,
            height: qrScanSize,
          );

          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onScaleStart: _onScaleStart,
                  onScaleUpdate: _onScaleUpdate,
                  child: MobileScanner(
                    controller: _controller,
                    scanWindow: scanWindow,
                    fit: BoxFit.contain,
                    tapToFocus: true,
                    onDetect: _onDetect,
                    placeholderBuilder: (context) => const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                    errorBuilder: (context, error) => Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.error_outline,
                              color: Colors.white,
                              size: 48,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '相机启动失败：${error.errorCode}',
                              style: const TextStyle(color: Colors.white),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                    overlayBuilder: (context, overlayConstraints) {
                      final anim = _animationController;
                      if (anim == null) return const SizedBox.shrink();
                      return Center(
                        child: SizedBox(
                          width: scanWindow.width,
                          height: scanWindow.height,
                          child: AnimatedBuilder(
                            animation: anim,
                            builder: (context, child) {
                              return CustomPaint(
                                painter: QrScanBoxPainter(
                                  boxLineColor:
                                      Theme.of(context).colorScheme.primary,
                                  animationValue: anim.value,
                                  isForward:
                                      anim.status == AnimationStatus.forward,
                                ),
                                child: child,
                              );
                            },
                            child: const SizedBox.expand(),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              if (_isInitializing)
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              Positioned(
                left: 8,
                right: 48,
                top: mediaQuery.padding.top + 8,
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () {
                        stop();
                        Navigator.of(context).pop();
                      },
                      icon: const Icon(
                        Icons.arrow_back,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        widget.title,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.hint != null && widget.hint!.trim().isNotEmpty)
                Positioned(
                  left: 24,
                  right: 24,
                  top: mediaQuery.padding.top + 64,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.62),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        widget.hint!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: constraints.maxHeight == mediaQuery.size.height
                    ? 12 + mediaQuery.padding.bottom
                    : 12,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    IconButton(
                      onPressed: () async {
                        final XFile? image = await ImagePicker().pickImage(
                          source: ImageSource.gallery,
                        );
                        if (image == null) return;
                        scanImage(image.path);
                      },
                      icon: const Icon(
                        Icons.photo_library,
                        color: Colors.white,
                        size: 35,
                      ),
                    ),
                    IconButton(
                      onPressed: toggleTorch,
                      icon: Icon(
                        _torchOn ? Icons.flashlight_on : Icons.flashlight_off,
                        color: _torchOn ? Colors.yellow : Colors.white,
                        size: 35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class QrScanBoxPainter extends CustomPainter {
  final double animationValue;
  final bool isForward;
  final Color boxLineColor;

  QrScanBoxPainter({
    required this.animationValue,
    required this.isForward,
    required this.boxLineColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final borderRadius = const BorderRadius.all(Radius.circular(12)).toRRect(
      Rect.fromLTWH(0, 0, size.width, size.height),
    );
    canvas.drawRRect(
      borderRadius,
      Paint()
        ..color = Colors.white54
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    final path = Path();
    // leftTop
    path.moveTo(0, 50);
    path.lineTo(0, 12);
    path.quadraticBezierTo(0, 0, 12, 0);
    path.lineTo(50, 0);
    // rightTop
    path.moveTo(size.width - 50, 0);
    path.lineTo(size.width - 12, 0);
    path.quadraticBezierTo(size.width, 0, size.width, 12);
    path.lineTo(size.width, 50);
    // rightBottom
    path.moveTo(size.width, size.height - 50);
    path.lineTo(size.width, size.height - 12);
    path.quadraticBezierTo(
      size.width,
      size.height,
      size.width - 12,
      size.height,
    );
    path.lineTo(size.width - 50, size.height);
    // leftBottom
    path.moveTo(50, size.height);
    path.lineTo(12, size.height);
    path.quadraticBezierTo(0, size.height, 0, size.height - 12);
    path.lineTo(0, size.height - 50);

    canvas.drawPath(path, borderPaint);

    canvas.clipRRect(
      const BorderRadius.all(Radius.circular(12)).toRRect(Offset.zero & size),
    );

    final linePaint = Paint()
      ..color = boxLineColor
      ..strokeWidth = 2.0;
    final lineY = size.height * animationValue;
    canvas.drawLine(
      Offset(0, lineY),
      Offset(size.width, lineY),
      linePaint,
    );
  }

  @override
  bool shouldRepaint(QrScanBoxPainter oldDelegate) =>
      animationValue != oldDelegate.animationValue;

  @override
  bool shouldRebuildSemantics(QrScanBoxPainter oldDelegate) =>
      animationValue != oldDelegate.animationValue;
}
