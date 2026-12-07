import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../photos/photo_library_service.dart';
import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';

enum PlayStyle { plain, kenBurns, framed }

const playSecondsChoices = [2, 4, 6, 10];

const _styleKey = 'play_style';
const _secondsKey = 'play_seconds';

/// Plays an album's photos one after another. Stills only: a video has its
/// own length and a slideshow has no good answer for it.
class PlayScreen extends StatefulWidget {
  const PlayScreen({
    super.key,
    required this.records,
    required this.store,
    this.resolveFile,
  });

  final List<AssetRecord> records;
  final AssetRecordStore store;
  final Future<File?> Function(AssetRecord record)? resolveFile;

  @override
  State<PlayScreen> createState() => _PlayScreenState();
}

class _PlayScreenState extends State<PlayScreen> {
  late final List<AssetRecord> _photos = [
    for (final r in widget.records)
      if (!r.isVideo) r,
  ];
  final _files = <int, Future<File?>>{};

  PlayStyle _style = PlayStyle.kenBurns;
  int _seconds = 4;
  int _index = 0;
  File? _file;
  bool _playing = true;
  bool _chrome = false;
  bool _ended = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    final style = await widget.store.getAppState(_styleKey);
    final seconds = int.tryParse(
      await widget.store.getAppState(_secondsKey) ?? '',
    );
    if (!mounted) return;
    _style = PlayStyle.values.firstWhere(
      (s) => s.name == style,
      orElse: () => PlayStyle.kenBurns,
    );
    if (seconds != null && playSecondsChoices.contains(seconds)) {
      _seconds = seconds;
    }
    if (_photos.isNotEmpty) await _show(0, 1);
  }

  Future<File?> _fileOf(int i) => _files.putIfAbsent(i, () async {
    final r = _photos[i];
    final path = r.localDeleted ? r.thumbnailPath : r.sourcePath;
    if (path != null) return File(path);
    try {
      return await (widget.resolveFile ?? PhotoLibraryService.resolveFile)(r);
    } catch (_) {
      return null;
    }
  });

  int get _decodeWidth {
    final view = MediaQuery.of(context);
    return (view.size.width * view.devicePixelRatio).round();
  }

  /// Shows photo [i], or the next one in [step]'s direction that has a file.
  /// The slide stays put until the next one has decoded, so a slow photo
  /// never shows as a black frame.
  Future<void> _show(int i, int step) async {
    _timer?.cancel();
    for (var tried = 0; tried < _photos.length; tried++) {
      if (i < 0 || i >= _photos.length) {
        if (step > 0) _end();
        return;
      }
      final file = await _fileOf(i);
      if (!mounted) return;
      final exists = file != null && await file.exists();
      if (!mounted) return;
      if (exists) {
        // Bounded: a decode that never answers must not stop the show.
        await precacheImage(
              ResizeImage(FileImage(file), width: _decodeWidth),
              context,
            )
            .timeout(const Duration(seconds: 2), onTimeout: () {})
            .catchError((_) {});
        if (!mounted) return;
        setState(() {
          _index = i;
          _file = file;
        });
        unawaited(_warm(i + 1));
        _schedule();
        return;
      }
      i += step;
    }
    _end();
  }

  Future<void> _warm(int i) async {
    if (i < 0 || i >= _photos.length) return;
    final file = await _fileOf(i);
    if (!mounted || file == null) return;
    await precacheImage(
      ResizeImage(FileImage(file), width: _decodeWidth),
      context,
    ).catchError((_) {});
  }

  void _schedule() {
    _timer?.cancel();
    if (!_playing) return;
    _timer = Timer(Duration(seconds: _seconds), () => _show(_index + 1, 1));
  }

  void _end() {
    if (_ended || !mounted) return;
    _ended = true;
    Navigator.of(context).pop();
  }

  void _togglePlay() {
    setState(() => _playing = !_playing);
    _schedule();
  }

  Future<void> _options() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (_) => _PlayOptions(
        style: _style,
        seconds: _seconds,
        onStyle: (s) {
          setState(() => _style = s);
          unawaited(widget.store.setAppState(_styleKey, s.name));
        },
        onSeconds: (s) {
          setState(() => _seconds = s);
          unawaited(widget.store.setAppState(_secondsKey, '$s'));
          _schedule();
        },
      ),
    );
  }

  void _onSwipe(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (v.abs() < 200) return;
    unawaited(_show(_index + (v < 0 ? 1 : -1), v < 0 ? 1 : -1));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final file = _file;
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _chrome = !_chrome),
        onHorizontalDragEnd: _onSwipe,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_photos.isEmpty)
              Center(child: Text(l10n.playNothing))
            else if (file != null)
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 600),
                child: _Slide(
                  key: ValueKey(_index),
                  file: file,
                  style: _style,
                  width: _decodeWidth,
                  span: Duration(seconds: _seconds + 1),
                  flip: _index.isOdd,
                ),
              ),
            if (file != null && _style != PlayStyle.plain)
              _Caption(
                record: _photos[_index],
                position: '${_index + 1} / ${_photos.length}',
              ),
            AnimatedOpacity(
              opacity: _chrome ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: IgnorePointer(
                ignoring: !_chrome,
                child: _Controls(
                  playing: _playing,
                  onClose: _end,
                  onOptions: _options,
                  onPlay: _togglePlay,
                  onPrev: () => _show(_index - 1, -1),
                  onNext: () => _show(_index + 1, 1),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Slide extends StatefulWidget {
  const _Slide({
    super.key,
    required this.file,
    required this.style,
    required this.width,
    required this.span,
    required this.flip,
  });

  final File file;
  final PlayStyle style;
  final int width;
  final Duration span;
  final bool flip;

  @override
  State<_Slide> createState() => _SlideState();
}

class _SlideState extends State<_Slide> with SingleTickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: widget.span + const Duration(seconds: 1),
  );

  @override
  void initState() {
    super.initState();
    if (widget.style == PlayStyle.kenBurns) _drift.forward();
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  Widget _photo({BoxFit fit = BoxFit.contain, int? width}) => Image.file(
    widget.file,
    fit: fit,
    cacheWidth: width ?? widget.width,
    gaplessPlayback: true,
  );

  @override
  Widget build(BuildContext context) {
    switch (widget.style) {
      case PlayStyle.plain:
        return SizedBox.expand(child: _photo());
      case PlayStyle.kenBurns:
        return SizedBox.expand(
          child: AnimatedBuilder(
            animation: _drift,
            child: _photo(),
            builder: (context, child) {
              final t = Curves.easeInOut.transform(_drift.value);
              return Transform(
                alignment: Alignment.center,
                transform: Matrix4.identity()
                  ..translateByDouble(
                    (widget.flip ? 1 : -1) * 14 * t,
                    -8 * t,
                    0,
                    1,
                  )
                  ..scaleByDouble(1 + 0.12 * t, 1 + 0.12 * t, 1, 1),
                child: child,
              );
            },
          ),
        );
      case PlayStyle.framed:
        return Stack(
          fit: StackFit.expand,
          children: [
            // A 32 px decode stretched to the screen is its own blur, with
            // no blur filter to run.
            _photo(fit: BoxFit.cover, width: 32),
            const ColoredBox(color: Color(0x99000000)),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 72, 24, 120),
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  boxShadow: [
                    BoxShadow(color: Color(0xAA000000), blurRadius: 24),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: _photo(),
                ),
              ),
            ),
          ],
        );
    }
  }
}

class _Caption extends StatelessWidget {
  const _Caption({required this.record, required this.position});

  final AssetRecord record;
  final String position;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat.yMMMd(Localizations.localeOf(context).toString())
        .format(record.createdAt);
    final place = record.location;
    const shadow = [Shadow(color: Color(0xAA000000), blurRadius: 8)];
    return Positioned(
      left: 20,
      right: 20,
      bottom: 56,
      child: IgnorePointer(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (place != null && place.isNotEmpty)
              Text(
                place,
                style: const TextStyle(
                  color: CupertinoColors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  shadows: shadow,
                ),
              ),
            Text(
              '$date · $position',
              style: const TextStyle(
                color: CupertinoColors.white,
                fontSize: 13,
                shadows: shadow,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.playing,
    required this.onClose,
    required this.onOptions,
    required this.onPlay,
    required this.onPrev,
    required this.onNext,
  });

  final bool playing;
  final VoidCallback onClose;
  final VoidCallback onOptions;
  final VoidCallback onPlay;
  final VoidCallback onPrev;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    Widget icon(IconData data, VoidCallback onTap, {double size = 28}) =>
        CupertinoButton(
          padding: const EdgeInsets.all(12),
          onPressed: onTap,
          child: Icon(data, size: size, color: CupertinoColors.white),
        );
    return SafeArea(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              icon(CupertinoIcons.xmark, onClose, size: 22),
              icon(CupertinoIcons.slider_horizontal_3, onOptions, size: 22),
            ],
          ),
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              icon(CupertinoIcons.backward_fill, onPrev),
              icon(
                playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                onPlay,
                size: 34,
              ),
              icon(CupertinoIcons.forward_fill, onNext),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlayOptions extends StatefulWidget {
  const _PlayOptions({
    required this.style,
    required this.seconds,
    required this.onStyle,
    required this.onSeconds,
  });

  final PlayStyle style;
  final int seconds;
  final ValueChanged<PlayStyle> onStyle;
  final ValueChanged<int> onSeconds;

  @override
  State<_PlayOptions> createState() => _PlayOptionsState();
}

class _PlayOptionsState extends State<_PlayOptions> {
  late PlayStyle _style = widget.style;
  late int _seconds = widget.seconds;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final names = {
      PlayStyle.plain: l10n.playStylePlain,
      PlayStyle.kenBurns: l10n.playStyleKenBurns,
      PlayStyle.framed: l10n.playStyleFramed,
    };
    return CupertinoPopupSurface(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.playStyle),
              const SizedBox(height: 8),
              CupertinoSlidingSegmentedControl<PlayStyle>(
                groupValue: _style,
                children: {
                  for (final s in PlayStyle.values) s: Text(names[s]!),
                },
                onValueChanged: (s) {
                  if (s == null) return;
                  setState(() => _style = s);
                  widget.onStyle(s);
                },
              ),
              const SizedBox(height: 20),
              Text(l10n.playSeconds),
              const SizedBox(height: 8),
              CupertinoSlidingSegmentedControl<int>(
                groupValue: _seconds,
                children: {for (final s in playSecondsChoices) s: Text('$s s')},
                onValueChanged: (s) {
                  if (s == null) return;
                  setState(() => _seconds = s);
                  widget.onSeconds(s);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
