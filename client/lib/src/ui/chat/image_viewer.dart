import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show kSecondaryMouseButton, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../cached_image.dart';
import 'attachment_actions.dart';

/// One image entry shown by [ImageViewer].
class ImageViewerItem {
  const ImageViewerItem({required this.message, required this.attachment});

  final Message message;
  final Attachment attachment;
}

/// QQ-style fullscreen image viewer: zoom / pan / rotate,
/// prev/next navigation and a floating bottom toolbar.
class ImageViewer extends StatefulWidget {
  const ImageViewer({
    super.key,
    required this.controller,
    required this.items,
    this.initialIndex = 0,
    this.onToast,
    this.onForward,
  });

  final AppController controller;
  final List<ImageViewerItem> items;
  final int initialIndex;
  final void Function(String message)? onToast;
  final void Function(Message message)? onForward;

  static Future<void> show(
    BuildContext context, {
    required AppController controller,
    required List<ImageViewerItem> items,
    int initialIndex = 0,
    void Function(String message)? onToast,
    void Function(Message message)? onForward,
  }) {
    if (items.isEmpty) return Future<void>.value();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierLabel: '图片查看器',
      barrierColor: Colors.black,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 200),
      pageBuilder: (ctx, _, __) => ImageViewer(
        controller: controller,
        items: items,
        initialIndex: initialIndex.clamp(0, items.length - 1),
        onToast: onToast,
        onForward: onForward,
      ),
      transitionBuilder: (ctx, animation, _, child) {
        if (reduceMotion) return child;
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  @override
  State<ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<ImageViewer> {
  static const double _maxZoom = 8.0;

  int _index = 0;
  int _rotation = 0; // quarter turns clockwise
  double _displayScale = 1.0; // screen pixels per natural image pixel
  double _fitScale = 1.0;
  Offset _offset = Offset.zero;
  bool _pendingFit = true;
  Size _viewport = Size.zero;

  final Map<int, Size> _sizes = <int, Size>{};
  final Set<int> _errors = <int>{};
  final Set<int> _resolving = <int>{};

  // Gesture bookkeeping.
  double _gestureStartScale = 1.0;
  Offset _gestureStartOffset = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;
  bool _gestureMultiTouch = false;
  bool _gestureStartedZoomed = false;
  double _swipeDx = 0;
  static const double _swipeFlingVelocity = 320.0;

  ImageViewerItem get _item => widget.items[_index];
  bool get _hasMultiple => widget.items.length > 1;
  double get _minScale => math.min(_fitScale, 1.0);
  double get _maxScale => math.max(_maxZoom, _fitScale);
  bool get _isZoomed => _displayScale > _fitScale * 1.02 + 0.0001;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.items.length - 1);
    _ensureResolved(_index);
  }

  @override
  void didUpdateWidget(covariant ImageViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _index = _index.clamp(0, math.max(0, widget.items.length - 1));
      _pendingFit = true;
      _ensureResolved(_index);
    }
  }

  // ---------------------------------------------------------------------------
  // Image loading / geometry
  // ---------------------------------------------------------------------------

  void _ensureResolved(int i) {
    if (i < 0 || i >= widget.items.length) return;
    if (_sizes.containsKey(i) || _errors.contains(i) || !_resolving.add(i)) {
      return;
    }
    final att = widget.items[i].attachment;
    final url = attachmentUrl(widget.controller, att);
    if (url.isEmpty) {
      _resolving.remove(i);
      _errors.add(i);
      return;
    }
    final stream = cachedImageProvider(
      url,
      headers: attachmentAuthHeaders(widget.controller),
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        if (!mounted) return;
        setState(() {
          _sizes[i] = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          );
          _resolving.remove(i);
          if (i == _index) _pendingFit = true;
        });
      },
      onError: (Object error, StackTrace? stack) {
        stream.removeListener(listener);
        if (!mounted) return;
        setState(() {
          _resolving.remove(i);
          _errors.add(i);
        });
      },
    );
    stream.addListener(listener);
  }

  Size _available(Size viewport) {
    final chromeX = viewport.width < 640 ? 88.0 : 176.0;
    return Size(
      math.max(60.0, viewport.width - chromeX),
      math.max(60.0, viewport.height - 176.0),
    );
  }

  Size _rotatedSize(Size natural) =>
      _rotation.isOdd ? Size(natural.height, natural.width) : natural;

  double _computeFit(Size natural, Size viewport) {
    if (natural.width <= 0 || natural.height <= 0) return 1.0;
    final avail = _available(viewport);
    final rotated = _rotatedSize(natural);
    final scale = math.min(
      avail.width / rotated.width,
      avail.height / rotated.height,
    );
    if (!scale.isFinite || scale <= 0) return 1.0;
    return scale;
  }

  double _clampScale(double value) =>
      value.clamp(_minScale, _maxScale).toDouble();

  Offset _clampOffset(Offset value, Size natural) {
    if (_viewport.isEmpty) return value;
    final rotated = _rotatedSize(natural);
    final avail = _available(_viewport);
    final w = rotated.width * _displayScale;
    final h = rotated.height * _displayScale;
    final maxX = math.max(0.0, (w - avail.width) / 2) + 48.0;
    final maxY = math.max(0.0, (h - avail.height) / 2) + 48.0;
    return Offset(
      value.dx.clamp(-maxX, maxX).toDouble(),
      value.dy.clamp(-maxY, maxY).toDouble(),
    );
  }

  // ---------------------------------------------------------------------------
  // Zoom / pan / rotate actions
  // ---------------------------------------------------------------------------

  void _zoomTo(double next, {Offset? focal}) {
    final natural = _sizes[_index];
    if (natural == null) return;
    final target = _clampScale(next);
    if ((target - _displayScale).abs() < 0.0001) return;
    setState(() {
      if (focal != null && !_viewport.isEmpty) {
        final p = focal - Offset(_viewport.width / 2, _viewport.height / 2);
        final ratio = target / _displayScale;
        _offset = p - (p - _offset) * ratio;
      }
      _displayScale = target;
      _offset = _clampOffset(_offset, natural);
    });
  }

  void _zoomBy(double factor, {Offset? focal}) =>
      _zoomTo(_displayScale * factor, focal: focal);

  void _fit() {
    final natural = _sizes[_index];
    if (natural == null) return;
    setState(() {
      _fitScale = _computeFit(natural, _viewport);
      _displayScale = _fitScale;
      _offset = Offset.zero;
      _pendingFit = false;
    });
  }

  void _actualSize() {
    final natural = _sizes[_index];
    if (natural == null) return;
    setState(() {
      _fitScale = _computeFit(natural, _viewport);
      _displayScale = _clampScale(1.0);
      _offset = Offset.zero;
      _pendingFit = false;
    });
  }

  void _toggleZoom() {
    final natural = _sizes[_index];
    if (natural == null) return;
    final atFit = (_displayScale - _fitScale).abs() <= _fitScale * 0.02;
    if (!atFit) {
      _fit();
      return;
    }
    if (_fitScale > 1.0) {
      _zoomTo(1.0);
    } else {
      _zoomTo(math.min(2.0, _maxScale));
    }
  }

  void _rotate(int delta) {
    final natural = _sizes[_index];
    if (natural == null) return;
    setState(() {
      final wasFit = (_displayScale - _fitScale).abs() <= _fitScale * 0.02;
      _rotation = (_rotation + delta + 4) % 4;
      _fitScale = _computeFit(natural, _viewport);
      _displayScale = wasFit ? _fitScale : _clampScale(_displayScale);
      _offset = Offset.zero;
      _pendingFit = false;
    });
  }

  void _goTo(int next) {
    if (!_hasMultiple) return;
    final count = widget.items.length;
    final wrapped = ((next % count) + count) % count;
    if (wrapped == _index) return;
    final size = _sizes[wrapped];
    setState(() {
      _index = wrapped;
      _rotation = 0;
      _offset = Offset.zero;
      _swipeDx = 0;
      _gestureMultiTouch = false;
      _gestureStartedZoomed = false;
      if (size != null && !_viewport.isEmpty) {
        _fitScale = _computeFit(size, _viewport);
        _displayScale = _fitScale;
        _pendingFit = false;
      } else {
        _pendingFit = true;
      }
    });
    _ensureResolved(wrapped);
  }

  // ---------------------------------------------------------------------------
  // Input handling
  // ---------------------------------------------------------------------------

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    final factor = math.pow(1.0015, -dy).toDouble();
    _zoomBy(factor, focal: event.localPosition);
  }

  void _onScaleStart(ScaleStartDetails details) {
    _gestureStartScale = _displayScale;
    _gestureStartOffset = _offset;
    _gestureStartFocal = details.localFocalPoint;
    _gestureMultiTouch = details.pointerCount > 1;
    _gestureStartedZoomed = _isZoomed;
    _swipeDx = 0;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final natural = _sizes[_index];
    if (natural == null) return;
    if (details.pointerCount > 1) _gestureMultiTouch = true;
    final scaleChanged = (details.scale - 1.0).abs() > 0.001;
    if (!_gestureMultiTouch && !_gestureStartedZoomed && !scaleChanged) {
      // Single-finger drag at fit scale: horizontal swipe to page.
      final delta = details.localFocalPoint - _gestureStartFocal;
      final limit = math.min(72.0, _viewport.width * 0.2);
      setState(() {
        _swipeDx = delta.dx;
        if (_hasMultiple && delta.dx.abs() > delta.dy.abs()) {
          _offset = Offset(
            (delta.dx * 0.35).clamp(-limit, limit).toDouble(),
            0,
          );
        } else if (_offset != Offset.zero) {
          _offset = Offset.zero;
        }
      });
      return;
    }
    final nextScale = _clampScale(_gestureStartScale * details.scale);
    final center = Offset(_viewport.width / 2, _viewport.height / 2);
    final startP = _gestureStartFocal - center;
    final ratio = _gestureStartScale == 0
        ? 1.0
        : nextScale / _gestureStartScale;
    final offsetFromScale = startP - (startP - _gestureStartOffset) * ratio;
    final nextOffset =
        offsetFromScale + (details.localFocalPoint - _gestureStartFocal);
    setState(() {
      _displayScale = nextScale;
      _offset = _clampOffset(nextOffset, natural);
    });
  }

  void _onScaleEnd(ScaleEndDetails details) {
    final wasMultiTouch = _gestureMultiTouch;
    final startedZoomed = _gestureStartedZoomed;
    _gestureMultiTouch = false;
    _gestureStartedZoomed = false;
    final natural = _sizes[_index];
    if (natural == null) {
      _swipeDx = 0;
      return;
    }
    final vx = details.velocity.pixelsPerSecond.dx;
    if (startedZoomed || _isZoomed) {
      // Zoomed: panning has priority; a fling outward at the horizontal
      // boundary switches to the adjacent image when available.
      if (startedZoomed && _isZoomed && _hasMultiple && !wasMultiTouch) {
        final rotated = _rotatedSize(natural);
        final avail = _available(_viewport);
        final w = rotated.width * _displayScale;
        final maxX = math.max(0.0, (w - avail.width) / 2) + 48.0;
        final atLeft = _offset.dx <= -maxX + 1.0;
        final atRight = _offset.dx >= maxX - 1.0;
        if (vx >= _swipeFlingVelocity && atLeft) {
          _goTo(_index - 1);
          return;
        }
        if (vx <= -_swipeFlingVelocity && atRight) {
          _goTo(_index + 1);
          return;
        }
      }
      return;
    }

    final dx = _swipeDx;
    _swipeDx = 0;
    if (_hasMultiple) {
      final threshold = math.min(72.0, _viewport.width * 0.16);
      final flingRight = vx >= _swipeFlingVelocity;
      final flingLeft = vx <= -_swipeFlingVelocity;
      final swipeRight = dx >= threshold;
      final swipeLeft = dx <= -threshold;
      if ((flingRight || swipeRight) && !(flingLeft || swipeLeft)) {
        _goTo(_index - 1);
        return;
      }
      if ((flingLeft || swipeLeft) && !(flingRight || swipeRight)) {
        _goTo(_index + 1);
        return;
      }
    }
    if (_offset != Offset.zero) {
      setState(() => _offset = Offset.zero);
    }
  }

  void _onTapUp(TapUpDetails details) {
    if (_isZoomed) return;
    final natural = _sizes[_index];
    if (natural != null) {
      final rotated = _rotatedSize(natural);
      final center =
          Offset(_viewport.width / 2, _viewport.height / 2) + _offset;
      final imageRect = Rect.fromCenter(
        center: center,
        width: rotated.width * _displayScale,
        height: rotated.height * _displayScale,
      );
      if (imageRect.contains(details.localPosition)) return;
    }
    Navigator.of(context).maybePop();
  }

  void _onLongPressStart(LongPressStartDetails details) {
    HapticFeedback.selectionClick();
    unawaited(_showContextMenu(details.globalPosition));
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _goTo(_index - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _goTo(_index + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      _zoomBy(1.25);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      _zoomBy(0.8);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
      _fit();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
      _actualSize();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR) {
      _rotate(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int? _secondaryPointer;
  Offset _secondaryDown = Offset.zero;

  void _onPointerDown(PointerDownEvent event) {
    if ((event.buttons & kSecondaryMouseButton) != 0) {
      _secondaryPointer = event.pointer;
      _secondaryDown = event.position;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_secondaryPointer != event.pointer) return;
    _secondaryPointer = null;
    if ((event.position - _secondaryDown).distance <= 8) {
      final box = context.findRenderObject() as RenderBox?;
      final global = box?.localToGlobal(event.localPosition) ?? event.position;
      unawaited(_showContextMenu(global));
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_secondaryPointer == event.pointer) _secondaryPointer = null;
  }

  // ---------------------------------------------------------------------------
  // Toolbar actions
  // ---------------------------------------------------------------------------

  void _toast(String message) {
    final text = message.trim();
    if (text.isEmpty) return;
    if (widget.onToast != null) {
      widget.onToast!(text);
    } else if (mounted) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(text),
            duration: const Duration(milliseconds: 2200),
          ),
        );
    }
  }

  Future<void> _saveAs() async {
    await saveAttachmentWithDialog(
      context,
      widget.controller,
      _item.attachment,
      onToast: _toast,
    );
  }

  Future<void> _openExternally() async {
    await openAttachmentExternally(
      context,
      widget.controller,
      _item.attachment,
      onToast: _toast,
    );
  }

  Future<void> _copyLink() async {
    final url = attachmentUrl(widget.controller, _item.attachment);
    if (url.isEmpty) {
      _toast('图片链接为空');
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    _toast('图片链接已复制');
  }

  Future<void> _shareImage() async {
    final url = attachmentUrl(widget.controller, _item.attachment);
    if (url.isEmpty) {
      _toast('图片链接为空');
      return;
    }
    try {
      await Share.share(url);
    } catch (_) {
      // Share sheet unavailable or dismissed; fail silently.
    }
  }

  Future<void> _showContextMenu(Offset globalPosition) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) return;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromPoints(globalPosition, globalPosition),
        Offset.zero & overlay.size,
      ),
      color: const Color(0xFF25272C),
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      items: <PopupMenuEntry<String>>[
        _menuItem('copy', Icons.link_rounded, '复制图片链接'),
        _menuItem('share', Icons.share_rounded, '分享'),
        _menuItem('save', Icons.save_alt_rounded, '另存为'),
        _menuItem('open', Icons.open_in_new_rounded, '使用系统图片查看器打开'),
        _menuItem('forward', Icons.shortcut_rounded, '转发'),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'copy':
        await _copyLink();
        break;
      case 'share':
        await _shareImage();
        break;
      case 'save':
        await _saveAs();
        break;
      case 'open':
        await _openExternally();
        break;
      case 'forward':
        _forward();
        break;
    }
  }

  void _forward() {
    final message = _item.message;
    Navigator.of(context).maybePop();
    widget.onForward?.call(message);
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final natural = _sizes[_index];
    final failed = _errors.contains(_index);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _handleKey,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final viewport = Size(constraints.maxWidth, constraints.maxHeight);
            if (natural != null) {
              final newFit = _computeFit(natural, viewport);
              if (_viewport != viewport) {
                final wasFit =
                    (_displayScale - _fitScale).abs() <= _fitScale * 0.02;
                _viewport = viewport;
                _fitScale = newFit;
                if (_pendingFit || wasFit) {
                  _displayScale = newFit;
                  _offset = Offset.zero;
                  _pendingFit = false;
                } else {
                  _displayScale = _clampScale(_displayScale);
                  _offset = _clampOffset(_offset, natural);
                }
              } else if (_pendingFit) {
                _fitScale = newFit;
                _displayScale = newFit;
                _offset = Offset.zero;
                _pendingFit = false;
              }
            } else {
              _viewport = viewport;
            }
            final percent = (_displayScale * 100).round();
            final atFit = (_displayScale - _fitScale).abs() <= _fitScale * 0.02;
            final atActual = (_displayScale - 1.0).abs() <= 0.01;
            final narrow = viewport.width < 520;
            return Stack(
              children: [
                Positioned.fill(child: _buildStage(natural, failed)),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                      child: Row(
                        children: [
                          _Pill(
                            child: Text(
                              '${_index + 1} / ${widget.items.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                height: 1.2,
                              ),
                            ),
                          ),
                          const Spacer(),
                          _CircleButton(
                            icon: Icons.close_rounded,
                            tooltip: '关闭',
                            onTap: () => Navigator.of(context).maybePop(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_hasMultiple)
                  Positioned(
                    left: 12,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavArrow(
                        icon: Icons.chevron_left_rounded,
                        tooltip: '上一张',
                        onTap: () => _goTo(_index - 1),
                      ),
                    ),
                  ),
                if (_hasMultiple)
                  Positioned(
                    right: 12,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavArrow(
                        icon: Icons.chevron_right_rounded,
                        tooltip: '下一张',
                        onTap: () => _goTo(_index + 1),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: 12,
                        left: narrow ? 6 : 12,
                        right: narrow ? 6 : 12,
                      ),
                      child: Center(
                        child: narrow
                            ? _buildToolbar(
                                percent,
                                atFit,
                                atActual,
                                narrow: true,
                                viewportWidth: viewport.width,
                              )
                            : SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: _buildToolbar(
                                  percent,
                                  atFit,
                                  atActual,
                                  narrow: false,
                                  viewportWidth: viewport.width,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStage(Size? natural, bool failed) {
    final item = _item;
    final url = attachmentUrl(widget.controller, item.attachment);
    Widget content;
    if (failed) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.broken_image_outlined,
            size: 46,
            color: Colors.white54,
          ),
          const SizedBox(height: 10),
          const Text(
            '图片加载失败',
            style: TextStyle(color: Colors.white70, fontSize: 13.5),
          ),
          const SizedBox(height: 10),
          TextButton(
            onPressed: () {
              setState(() {
                _errors.remove(_index);
                _resolving.remove(_index);
                _pendingFit = true;
              });
              _ensureResolved(_index);
            },
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            child: const Text('重试'),
          ),
        ],
      );
    } else if (natural == null || url.isEmpty) {
      content = const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: Colors.white70,
            ),
          ),
          SizedBox(height: 12),
          Text('加载中…', style: TextStyle(color: Colors.white60, fontSize: 12.5)),
        ],
      );
    } else {
      content = Transform.translate(
        offset: _offset,
        child: Transform.rotate(
          angle: _rotation * math.pi / 2,
          child: Transform.scale(
            scale: _displayScale,
            child: SizedBox(
              width: natural.width,
              height: natural.height,
              child: Image(
                image: cachedImageProvider(
                  url,
                  headers: attachmentAuthHeaders(widget.controller),
                ),
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: true,
                loadingBuilder: (context, child, loadingProgress) {
                  if (loadingProgress == null) return child;
                  final total = loadingProgress.expectedTotalBytes;
                  final progress = total != null && total > 0
                      ? (loadingProgress.cumulativeBytesLoaded / total)
                            .clamp(0.0, 1.0)
                            .toDouble()
                      : null;
                  return ColoredBox(
                    color: Colors.black26,
                    child: Center(
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 2.4,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  );
                },
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: _onTapUp,
      onDoubleTap: _toggleZoom,
      onLongPressStart: _onLongPressStart,
      onScaleStart: _onScaleStart,
      onScaleUpdate: _onScaleUpdate,
      onScaleEnd: _onScaleEnd,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        onPointerSignal: _onPointerSignal,
        child: ClipRect(
          child: ColoredBox(
            color: Colors.black,
            child: Center(child: content),
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar(
    int percent,
    bool atFit,
    bool atActual, {
    required bool narrow,
    required double viewportWidth,
  }) {
    final showRotateInBar = !narrow || viewportWidth >= 400;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xD91C1E22),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ViewerToolButton(
            icon: Icons.remove_rounded,
            tooltip: '缩小',
            onTap: () => _zoomBy(0.8),
          ),
          SizedBox(
            width: narrow ? 46 : 52,
            child: Text(
              '$percent%',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.2,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
          _ViewerToolButton(
            icon: Icons.add_rounded,
            tooltip: '放大',
            onTap: () => _zoomBy(1.25),
          ),
          _toolbarDivider(narrow: narrow),
          if (!narrow) ...[
            _ViewerTextButton(
              label: '1:1',
              tooltip: '实际大小',
              active: atActual,
              onTap: _actualSize,
            ),
            const SizedBox(width: 2),
            _ViewerTextButton(
              label: '适屏',
              tooltip: '适应窗口',
              active: atFit,
              onTap: _fit,
            ),
            _toolbarDivider(),
            _ViewerToolButton(
              icon: Icons.rotate_left_rounded,
              tooltip: '向左旋转',
              onTap: () => _rotate(-1),
            ),
            _ViewerToolButton(
              icon: Icons.rotate_right_rounded,
              tooltip: '向右旋转',
              onTap: () => _rotate(1),
            ),
            _toolbarDivider(),
            _ViewerToolButton(
              icon: Icons.file_download_outlined,
              tooltip: '另存为',
              onTap: () => _saveAs(),
            ),
            _ViewerToolButton(
              icon: Icons.share_rounded,
              tooltip: '分享',
              onTap: () => _shareImage(),
            ),
            _buildMoreMenu(),
          ] else ...[
            _ViewerTextButton(
              label: '适屏',
              tooltip: '适应窗口',
              active: atFit,
              onTap: _fit,
            ),
            const SizedBox(width: 2),
            _ViewerTextButton(
              label: '1:1',
              tooltip: '实际大小',
              active: atActual,
              onTap: _actualSize,
            ),
            if (showRotateInBar) ...[
              _toolbarDivider(narrow: true),
              _ViewerToolButton(
                icon: Icons.rotate_right_rounded,
                tooltip: '旋转',
                onTap: () => _rotate(1),
              ),
            ],
            _toolbarDivider(narrow: true),
            _buildMoreMenu(narrow: true),
          ],
        ],
      ),
    );
  }

  Widget _toolbarDivider({bool narrow = false}) => Container(
    width: 1,
    height: 22,
    margin: EdgeInsets.symmetric(horizontal: narrow ? 3 : 5),
    color: Colors.white.withValues(alpha: 0.14),
  );

  Widget _buildMoreMenu({bool narrow = false}) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.over,
      color: const Color(0xFF25272C),
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      onSelected: (value) {
        switch (value) {
          case 'rotate_left':
            _rotate(-1);
            break;
          case 'rotate_right':
            _rotate(1);
            break;
          case 'open':
            _openExternally();
            break;
          case 'copy':
            _copyLink();
            break;
          case 'share':
            _shareImage();
            break;
          case 'forward':
            _forward();
            break;
          case 'save':
            _saveAs();
            break;
        }
      },
      itemBuilder: (ctx) => <PopupMenuEntry<String>>[
        if (narrow) ...[
          _menuItem('rotate_left', Icons.rotate_left_rounded, '向左旋转'),
          _menuItem('rotate_right', Icons.rotate_right_rounded, '向右旋转'),
        ],
        _menuItem('open', Icons.open_in_new_rounded, '使用系统图片查看器打开'),
        _menuItem('copy', Icons.link_rounded, '复制图片链接'),
        _menuItem('share', Icons.share_rounded, '分享'),
        _menuItem('forward', Icons.shortcut_rounded, '转发'),
        _menuItem('save', Icons.save_alt_rounded, '另存为'),
      ],
      child: const _ViewerToolbarIcon(icon: Icons.more_horiz_rounded),
    );
  }

  PopupMenuItem<String> _menuItem(String value, IconData icon, String label) {
    return PopupMenuItem<String>(
      value: value,
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: Colors.white70),
          const SizedBox(width: 9),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Small viewer widgets
// ---------------------------------------------------------------------------

class _Pill extends StatelessWidget {
  const _Pill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 13),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: child,
    );
  }
}

class _CircleButton extends StatefulWidget {
  const _CircleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_CircleButton> createState() => _CircleButtonState();
}

class _CircleButtonState extends State<_CircleButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hover
                  ? Colors.white.withValues(alpha: 0.2)
                  : Colors.black.withValues(alpha: 0.5),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: Icon(widget.icon, size: 21, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _NavArrow extends StatefulWidget {
  const _NavArrow({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_NavArrow> createState() => _NavArrowState();
}

class _NavArrowState extends State<_NavArrow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hover
                  ? Colors.black.withValues(alpha: 0.8)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: _hover ? 0.4 : 0.18),
              ),
            ),
            child: Icon(widget.icon, size: 34, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _ViewerToolbarIcon extends StatefulWidget {
  const _ViewerToolbarIcon({required this.icon});

  final IconData icon;

  @override
  State<_ViewerToolbarIcon> createState() => _ViewerToolbarIconState();
}

class _ViewerToolbarIconState extends State<_ViewerToolbarIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _hover
              ? Colors.white.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(widget.icon, size: 21, color: Colors.white),
      ),
    );
  }
}

class _ViewerToolButton extends StatefulWidget {
  const _ViewerToolButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_ViewerToolButton> createState() => _ViewerToolButtonState();
}

class _ViewerToolButtonState extends State<_ViewerToolButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hover
                  ? Colors.white.withValues(alpha: 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(widget.icon, size: 21, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _ViewerTextButton extends StatefulWidget {
  const _ViewerTextButton({
    required this.label,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  State<_ViewerTextButton> createState() => _ViewerTextButtonState();
}

class _ViewerTextButtonState extends State<_ViewerTextButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            height: 44,
            constraints: const BoxConstraints(minWidth: 44),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active
                  ? Colors.white.withValues(alpha: 0.2)
                  : (_hover
                        ? Colors.white.withValues(alpha: 0.14)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(9),
              border: active
                  ? Border.all(color: Colors.white.withValues(alpha: 0.3))
                  : null,
            ),
            child: Text(
              widget.label,
              style: TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                height: 1.1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
