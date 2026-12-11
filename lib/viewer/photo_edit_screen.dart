import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';

import '../l10n/app_localizations.dart';
import '../photos/photo_editor.dart';
import '../photos/smaller_export.dart';
import 'encoded_image_size.dart';

/// The editor's tabs; [PhotoEditScreen.mode] is the one it opens on.
enum PhotoEditMode { crop, rotate, resize }

/// The preview never needs more pixels than the screen has.
int _previewWidth(BuildContext context) =>
    (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context))
        .round();

/// The edited bytes, always meant to replace the original; or, with
/// [duplicate], a request for an identical copy instead.
class PhotoEditResult {
  const PhotoEditResult(this.bytes, this.extension) : duplicate = false;
  const PhotoEditResult.duplicate()
    : bytes = null,
      extension = null,
      duplicate = true;

  final Uint8List? bytes;
  final String? extension;
  final bool duplicate;
}

/// Edit mode over one still image: Crop, Rotate and Resize tabs whose
/// changes add up, and one Save. Pops a [PhotoEditResult], or `null` if the
/// user cancels.
class PhotoEditScreen extends StatefulWidget {
  const PhotoEditScreen({
    super.key,
    required this.file,
    required this.mode,
    this.readBytes,
  });

  final File file;
  final PhotoEditMode mode;

  /// Overridable for tests — real file I/O never completes under
  /// `testWidgets`' fake async.
  final Future<Uint8List> Function(File file)? readBytes;

  @override
  State<PhotoEditScreen> createState() => _PhotoEditScreenState();
}

class _PhotoEditScreenState extends State<PhotoEditScreen> {
  Uint8List? _bytes;
  Size? _imageSize;
  bool _saving = false;
  String? _error;

  late PhotoEditMode _tab = widget.mode;

  /// Rotate tab, in degrees clockwise.
  double _angle = 0;

  ExportSize _size = ExportSize.original;

  /// Crop mode, as 0..1 fractions of the source image.
  Rect _crop = const Rect.fromLTRB(0, 0, 1, 1);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final read = widget.readBytes ?? (file) => file.readAsBytes();
    Uint8List? bytes;
    Size? size;
    try {
      bytes = await read(widget.file);
      size = await encodedImageSize(bytes);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (size == null || size.isEmpty) {
        _error = AppLocalizations.of(context)!.editFailed;
        return;
      }
      _bytes = bytes;
      _imageSize = size;
    });
  }

  bool get _cropped => _crop != const Rect.fromLTRB(0, 0, 1, 1);
  bool get _rotated => _angle % 360 != 0;
  bool get _dirty => _cropped || _rotated || _size != ExportSize.original;

  Future<void> _save() async {
    final source = _bytes;
    if (source == null || _saving) return;
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _saving = true);
    var extension = _extensionOf(widget.file.path);
    Uint8List? edited = source;
    if (_cropped) {
      edited = await cropImage(
        bytes: edited,
        fraction: _crop,
        extension: extension,
      );
    }
    if (edited != null && _rotated) {
      edited = await rotateImage(
        bytes: edited,
        degrees: _angle,
        extension: extension,
      );
    }
    if (edited != null && _size != ExportSize.original) {
      final small = await shrinkPhoto(edited, _size);
      edited = small?.bytes;
      extension = small?.extension ?? extension;
    }
    if (!mounted) return;
    if (edited == null) {
      setState(() {
        _saving = false;
        _error = AppLocalizations.of(context)!.editFailed;
      });
      return;
    }
    Navigator.of(context).pop(PhotoEditResult(edited, extension));
  }

  /// As in Photos: an edit made isn't thrown away on one tap.
  Future<void> _cancel() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final discard = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (sheet) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(sheet).pop(true),
            child: Text(l10n.editDiscard),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheet).pop(false),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    if (discard == true && mounted) Navigator.of(context).pop();
  }

  String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    return dot == -1 ? '.jpg' : path.substring(dot);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final bytes = _bytes;
    final size = _imageSize;

    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    onPressed: _cancel,
                    child: Text(
                      l10n.actionCancel,
                      style: const TextStyle(color: CupertinoColors.white),
                    ),
                  ),
                  CupertinoButton(
                    key: const ValueKey('editSave'),
                    padding: EdgeInsets.zero,
                    onPressed: _saving ? null : _save,
                    child: Text(l10n.editSaveButton),
                  ),
                ],
              ),
            ),
            Expanded(
              child: bytes == null || size == null
                  ? (_error == null
                        ? const Center(child: CupertinoActivityIndicator())
                        : const SizedBox.shrink())
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: switch (_tab) {
                        PhotoEditMode.crop => _CropCanvas(
                          bytes: bytes,
                          imageSize: size,
                          crop: _crop,
                          onChanged: (value) => setState(() => _crop = value),
                        ),
                        _ => Center(
                          child: Transform.rotate(
                            angle: _angle * math.pi / 180,
                            child: Image.memory(
                              bytes,
                              cacheWidth: _previewWidth(context),
                            ),
                          ),
                        ),
                      },
                    ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(color: CupertinoColors.systemRed),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: switch (_tab) {
                PhotoEditMode.rotate => _RotationDial(
                  angle: _angle,
                  onChanged: (value) => setState(() => _angle = value),
                  onReset: () => setState(() => _angle = 0),
                ),
                PhotoEditMode.resize => _SizePicker(
                  size: _size,
                  onChanged: (value) => setState(() => _size = value),
                ),
                PhotoEditMode.crop => CupertinoButton(
                  onPressed: () =>
                      setState(() => _crop = const Rect.fromLTRB(0, 0, 1, 1)),
                  child: Text(l10n.editResetButton),
                ),
              },
            ),
            _Tabs(
              tab: _tab,
              onTab: (tab) => setState(() => _tab = tab),
              onDuplicate: () =>
                  Navigator.of(context).pop(const PhotoEditResult.duplicate()),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.tab,
    required this.onTab,
    required this.onDuplicate,
  });

  final PhotoEditMode tab;
  final ValueChanged<PhotoEditMode> onTab;
  final VoidCallback onDuplicate;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget item(
      Key key,
      IconData icon,
      String label,
      bool on,
      VoidCallback f,
    ) => Expanded(
      child: CupertinoButton(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 8),
        onPressed: f,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 22,
              color: on ? CupertinoColors.activeBlue : CupertinoColors.white,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: on ? CupertinoColors.activeBlue : CupertinoColors.white,
              ),
            ),
          ],
        ),
      ),
    );
    return Container(
      color: const Color(0xFF161618),
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          item(
            const ValueKey('editTabCrop'),
            CupertinoIcons.crop,
            l10n.detailEditCropOption,
            tab == PhotoEditMode.crop,
            () => onTab(PhotoEditMode.crop),
          ),
          item(
            const ValueKey('editTabRotate'),
            CupertinoIcons.rotate_right,
            l10n.detailEditRotateOption,
            tab == PhotoEditMode.rotate,
            () => onTab(PhotoEditMode.rotate),
          ),
          item(
            const ValueKey('editTabResize'),
            CupertinoIcons.arrow_down_right_arrow_up_left,
            l10n.resizeOption.replaceAll('…', ''),
            tab == PhotoEditMode.resize,
            () => onTab(PhotoEditMode.resize),
          ),
          item(
            const ValueKey('editDuplicate'),
            CupertinoIcons.doc_on_doc,
            l10n.detailEditDuplicateOption,
            false,
            onDuplicate,
          ),
        ],
      ),
    );
  }
}

class _SizePicker extends StatelessWidget {
  const _SizePicker({required this.size, required this.onChanged});

  final ExportSize size;
  final ValueChanged<ExportSize> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: double.infinity,
          child: CupertinoSlidingSegmentedControl<ExportSize>(
            groupValue: size,
            onValueChanged: (value) {
              if (value != null) onChanged(value);
            },
            children: {
              for (final value in ExportSize.values)
                value: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(switch (value) {
                    ExportSize.original => l10n.resizeSameSize,
                    ExportSize.large => l10n.exportSmallerLarge(value.maxEdge!),
                    ExportSize.medium => l10n.exportSmallerMedium(
                      value.maxEdge!,
                    ),
                    ExportSize.small => l10n.exportSmallerSmall(value.maxEdge!),
                  }, style: const TextStyle(fontSize: 12)),
                ),
            },
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.resizeBody,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: CupertinoColors.systemGrey,
            fontSize: 12,
          ),
        ),
      ],
    );
  }
}

/// The photo with a draggable crop rectangle over it: drag a corner to
/// resize, drag inside to move. Let go and the crop zooms to fill the view
/// with everything outside it nearly blacked out, as in Photos, so what
/// Save keeps is what's on screen. The framing holds still while a finger
/// is down, so the handle stays under it.
class _CropCanvas extends StatefulWidget {
  const _CropCanvas({
    required this.bytes,
    required this.imageSize,
    required this.crop,
    required this.onChanged,
  });

  final Uint8List bytes;
  final Size imageSize;

  /// 0..1 fractions of the image.
  final Rect crop;
  final ValueChanged<Rect> onChanged;

  @override
  State<_CropCanvas> createState() => _CropCanvasState();
}

/// Which part of the crop rect a drag grabbed.
enum _Grab { topLeft, topRight, bottomLeft, bottomRight, inside }

class _CropCanvasState extends State<_CropCanvas> {
  static const _handleTouchRadius = 44.0;
  static const _minSide = 0.08;

  /// Room left around the fitted crop, so a corner can still be dragged out.
  static const _margin = 24.0;

  _Grab? _grab;

  /// The crop the view was fitted around when the finger went down.
  Rect? _held;

  /// Where the image sits in the box this frame, for mapping touches.
  Rect _image = Rect.zero;
  Size _box = Size.zero;

  Rect _imageRectFor(Rect framing, Size box) {
    final aspect = widget.imageSize.width / widget.imageSize.height;
    final width = math.min(
      (box.width - 2 * _margin) / framing.width,
      (box.height - 2 * _margin) * aspect / framing.height,
    );
    final height = width / aspect;
    final center = framing.center;
    return Rect.fromLTWH(
      box.width / 2 - center.dx * width,
      box.height / 2 - center.dy * height,
      width,
      height,
    );
  }

  Offset _toFraction(Offset local) => Offset(
    (local.dx - _image.left) / _image.width,
    (local.dy - _image.top) / _image.height,
  );

  Rect _onScreen(Rect fraction) => Rect.fromLTRB(
    _image.left + fraction.left * _image.width,
    _image.top + fraction.top * _image.height,
    _image.left + fraction.right * _image.width,
    _image.top + fraction.bottom * _image.height,
  );

  _Grab _grabAt(Offset point) {
    final rect = _onScreen(widget.crop);
    final corners = {
      _Grab.topLeft: rect.topLeft,
      _Grab.topRight: rect.topRight,
      _Grab.bottomLeft: rect.bottomLeft,
      _Grab.bottomRight: rect.bottomRight,
    };
    for (final entry in corners.entries) {
      if ((entry.value - point).distance <= _handleTouchRadius) {
        return entry.key;
      }
    }
    return _Grab.inside;
  }

  void _start(DragStartDetails details) => setState(() {
    _held = widget.crop;
    _grab = _grabAt(details.localPosition);
  });

  void _end() => setState(() {
    _held = null;
    _grab = null;
  });

  void _update(DragUpdateDetails details) {
    final grab = _grab;
    if (grab == null) return;
    // Only as far as the box shows: past it there is nothing to aim at.
    final visible = Rect.fromLTRB(
      math.max(0, -_image.left / _image.width),
      math.max(0, -_image.top / _image.height),
      math.min(1, (_box.width - _image.left) / _image.width),
      math.min(1, (_box.height - _image.top) / _image.height),
    );
    final minPx = _minSide * _image.shortestSide;
    final minX = minPx / _image.width;
    final minY = minPx / _image.height;
    final point = _toFraction(details.localPosition);
    final p = Offset(
      point.dx.clamp(visible.left, visible.right),
      point.dy.clamp(visible.top, visible.bottom),
    );
    var rect = widget.crop;
    switch (grab) {
      case _Grab.topLeft:
        rect = Rect.fromLTRB(
          math.min(p.dx, rect.right - minX),
          math.min(p.dy, rect.bottom - minY),
          rect.right,
          rect.bottom,
        );
      case _Grab.topRight:
        rect = Rect.fromLTRB(
          rect.left,
          math.min(p.dy, rect.bottom - minY),
          math.max(p.dx, rect.left + minX),
          rect.bottom,
        );
      case _Grab.bottomLeft:
        rect = Rect.fromLTRB(
          math.min(p.dx, rect.right - minX),
          rect.top,
          rect.right,
          math.max(p.dy, rect.top + minY),
        );
      case _Grab.bottomRight:
        rect = Rect.fromLTRB(
          rect.left,
          rect.top,
          math.max(p.dx, rect.left + minX),
          math.max(p.dy, rect.top + minY),
        );
      case _Grab.inside:
        final delta = Offset(
          details.delta.dx / _image.width,
          details.delta.dy / _image.height,
        );
        rect = rect.shift(delta);
        rect = rect.shift(
          Offset(
            rect.left.clamp(0.0, 1 - rect.width) - rect.left,
            rect.top.clamp(0.0, 1 - rect.height) - rect.top,
          ),
        );
    }
    widget.onChanged(
      Rect.fromLTRB(
        rect.left.clamp(0.0, 1.0),
        rect.top.clamp(0.0, 1.0),
        rect.right.clamp(0.0, 1.0),
        rect.bottom.clamp(0.0, 1.0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dragging = _held != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final box = constraints.biggest;
        final target = _held ?? widget.crop;
        // Decoded at the size it settles at, in steps, so a zoom doesn't
        // re-decode on every frame of the animation.
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final settledWidth = _imageRectFor(target, box).width * dpr;
        final cacheWidth = math.min(
          widget.imageSize.width.round(),
          ((settledWidth / 512).ceil() * 512),
        );
        return TweenAnimationBuilder<Rect?>(
          tween: RectTween(end: target),
          duration: dragging
              ? Duration.zero
              : const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
          builder: (context, framing, _) {
            _box = box;
            _image = _imageRectFor(framing ?? target, box);
            return GestureDetector(
              onPanStart: _start,
              onPanUpdate: _update,
              onPanEnd: (_) => _end(),
              onPanCancel: _end,
              child: ClipRect(
                child: Stack(
                  children: [
                    Positioned.fromRect(
                      rect: _image,
                      child: Image.memory(
                        widget.bytes,
                        fit: BoxFit.fill,
                        cacheWidth: cacheWidth,
                        gaplessPlayback: true,
                      ),
                    ),
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _CropPainter(
                          _onScreen(widget.crop),
                          scrim: dragging ? 0x99 : 0xE6,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.rect, {required this.scrim});

  final Rect rect;

  /// Alpha of the black outside the crop.
  final int scrim;

  @override
  void paint(Canvas canvas, Size size) {
    final shade = Paint()..color = Color.fromARGB(scrim, 0, 0, 0);
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Offset.zero & size),
        Path()..addRect(rect),
      ),
      shade,
    );

    final line = Paint()
      ..color = CupertinoColors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRect(rect, line);

    // Thirds guides, then the chunky corner brackets Photos uses.
    final guide = Paint()
      ..color = const Color(0x66FFFFFF)
      ..strokeWidth = 0.5;
    for (var i = 1; i < 3; i++) {
      final dx = rect.left + rect.width * i / 3;
      final dy = rect.top + rect.height * i / 3;
      canvas.drawLine(Offset(dx, rect.top), Offset(dx, rect.bottom), guide);
      canvas.drawLine(Offset(rect.left, dy), Offset(rect.right, dy), guide);
    }

    final bracket = Paint()
      ..color = CupertinoColors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    const arm = 20.0;
    for (final corner in [
      (rect.topLeft, const Offset(1, 0), const Offset(0, 1)),
      (rect.topRight, const Offset(-1, 0), const Offset(0, 1)),
      (rect.bottomLeft, const Offset(1, 0), const Offset(0, -1)),
      (rect.bottomRight, const Offset(-1, 0), const Offset(0, -1)),
    ]) {
      canvas.drawLine(corner.$1, corner.$1 + corner.$2 * arm, bracket);
      canvas.drawLine(corner.$1, corner.$1 + corner.$3 * arm, bracket);
    }
  }

  @override
  bool shouldRepaint(_CropPainter oldDelegate) =>
      oldDelegate.rect != rect || oldDelegate.scrim != scrim;
}

/// A full 360° dial: spin it with a finger to set any angle, tap the
/// readout to snap back to 0.
class _RotationDial extends StatelessWidget {
  const _RotationDial({
    required this.angle,
    required this.onChanged,
    required this.onReset,
  });

  final double angle;
  final ValueChanged<double> onChanged;
  final VoidCallback onReset;

  static const _size = 120.0;

  void _updateFrom(Offset local) {
    const center = Offset(_size / 2, _size / 2);
    final vector = local - center;
    if (vector.distance < 8) return;
    final degrees = math.atan2(vector.dy, vector.dx) * 180 / math.pi + 90;
    onChanged((degrees + 360) % 360);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onPanDown: (d) => _updateFrom(d.localPosition),
          onPanUpdate: (d) => _updateFrom(d.localPosition),
          child: CustomPaint(
            size: const Size(_size, _size),
            painter: _DialPainter(angle),
          ),
        ),
        const SizedBox(height: 8),
        CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: onReset,
          child: Text(
            l10n.editAngleDegrees(angle.round().toString()),
            style: const TextStyle(
              color: CupertinoColors.white,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _DialPainter extends CustomPainter {
  _DialPainter(this.angle);

  final double angle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 6;

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = const Color(0xFF2C2C2E)
        ..style = PaintingStyle.fill,
    );

    final tick = Paint()..color = const Color(0x66FFFFFF);
    for (var i = 0; i < 24; i++) {
      final a = i * 15 * math.pi / 180;
      final outer = center + Offset(math.sin(a), -math.cos(a)) * radius;
      final inner =
          center +
          Offset(math.sin(a), -math.cos(a)) * (radius - (i % 6 == 0 ? 10 : 5));
      canvas.drawLine(inner, outer, tick..strokeWidth = i % 6 == 0 ? 2 : 1);
    }

    final a = angle * math.pi / 180;
    final knob = center + Offset(math.sin(a), -math.cos(a)) * (radius - 6);
    canvas.drawLine(
      center,
      knob,
      Paint()
        ..color = CupertinoColors.activeBlue
        ..strokeWidth = 2,
    );
    canvas.drawCircle(knob, 8, Paint()..color = CupertinoColors.activeBlue);
  }

  @override
  bool shouldRepaint(_DialPainter oldDelegate) => oldDelegate.angle != angle;
}
