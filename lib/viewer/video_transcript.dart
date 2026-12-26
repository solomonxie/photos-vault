import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../l10n/app_localizations.dart';

class TranscriptLine {
  const TranscriptLine(this.start, this.end, this.text);

  factory TranscriptLine.fromJson(Map<dynamic, dynamic> json) => TranscriptLine(
    (json['start'] as num).toDouble(),
    (json['end'] as num).toDouble(),
    json['text'] as String,
  );

  final double start;
  final double end;
  final String text;

  Map<String, Object> toJson() => {'start': start, 'end': end, 'text': text};
}

String transcriptText(List<TranscriptLine> lines) =>
    '${lines.map((l) => l.text).join('\n')}\n';

/// The video the viewer is playing now, for the transcript to follow and seek.
final activeVideo = ValueNotifier<VideoPlayerController?>(null);

/// On-device speech to text of a video's audio. Derived data: cached in
/// Caches and made again if the cache is purged, so it is not backed up.
class VideoTranscript {
  VideoTranscript({MethodChannel? channel, Future<Directory> Function()? cache})
    : _channel = channel ?? const MethodChannel('byo.photos/transcript'),
      _cache = cache ?? getApplicationCacheDirectory;

  final MethodChannel _channel;
  final Future<Directory> Function() _cache;

  Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<File> _file(String localId) async => File(
    p.join(
      (await _cache()).path,
      'transcripts',
      '${base64Url.encode(utf8.encode(localId))}.json',
    ),
  );

  /// Null when it could not be made; empty when the video has no speech.
  /// [onLine] receives each phrase as soon as it is recognised.
  Future<List<TranscriptLine>?> load(
    String localId,
    String path, {
    void Function(TranscriptLine line)? onLine,
  }) async {
    final file = await _file(localId);
    try {
      if (await file.exists()) {
        return [
          for (final j in jsonDecode(await file.readAsString()) as List)
            TranscriptLine.fromJson(j as Map),
        ];
      }
      final lines = <TranscriptLine>[];
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'line') return;
        final line = TranscriptLine.fromJson(call.arguments as Map);
        lines.add(line);
        onLine?.call(line);
      });
      try {
        await _channel.invokeMethod<void>('transcribe', {'path': path});
      } finally {
        _channel.setMethodCallHandler(null);
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode([for (final l in lines) l.toJson()]));
      return lines;
    } catch (_) {
      return null;
    }
  }
}

/// Where the Share sheet's "Save to Files" lets the user pick the folder.
Future<void> exportTranscript(List<TranscriptLine> lines, String name) async {
  final dir = await getTemporaryDirectory();
  final file = File(
    p.join(dir.path, '${p.basenameWithoutExtension(name)}.txt'),
  );
  await file.writeAsString(transcriptText(lines));
  await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
}

class TranscriptSheet extends StatefulWidget {
  const TranscriptSheet({
    super.key,
    required this.localId,
    required this.path,
    required this.service,
    required this.onClose,
    required this.onInfo,
  });

  final VoidCallback onClose;
  final VoidCallback onInfo;
  final String localId;
  final String path;
  final VideoTranscript service;

  @override
  State<TranscriptSheet> createState() => _TranscriptSheetState();
}

class _TranscriptSheetState extends State<TranscriptSheet> {
  List<TranscriptLine> _lines = [];
  bool _done = false;
  bool _failed = false;
  int _current = -1;
  final _scroll = ScrollController();
  VideoPlayerController? _video;

  @override
  void initState() {
    super.initState();
    _video = activeVideo.value?..addListener(_follow);
    _make();
  }

  @override
  void dispose() {
    _video?.removeListener(_follow);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final lines = await widget.service.load(
      widget.localId,
      widget.path,
      onLine: (line) {
        if (mounted) setState(() => _lines = [..._lines, line]);
      },
    );
    if (!mounted) return;
    setState(() {
      if (lines != null) _lines = lines;
      _done = true;
      _failed = lines == null && _lines.isEmpty;
    });
  }

  void _follow() {
    final lines = _lines;
    final video = _video;
    if (video == null) return;
    final now = video.value.position.inMilliseconds / 1000;
    var at = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].start <= now) at = i;
    }
    if (at == _current) return;
    setState(() => _current = at);
    if (at >= 0 && _scroll.hasClients) {
      _scroll.animateTo(
        (at * 44.0 - 88).clamp(0, _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  static String _stamp(double s) {
    final t = s.floor();
    return '${t ~/ 60}:${(t % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final lines = _lines;
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF1C1C1E),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
      child: DefaultTextStyle(
        style: const TextStyle(color: CupertinoColors.white, fontSize: 17),
        child: Column(
          children: [
            GestureDetector(
              key: const ValueKey('transcriptGrab'),
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              onVerticalDragEnd: (d) {
                if ((d.primaryVelocity ?? 0) > 0) widget.onClose();
              },
              child: Container(
                width: double.infinity,
                height: 18,
                alignment: Alignment.center,
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF555555),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: CupertinoSlidingSegmentedControl<int>(
                    key: const ValueKey('transcriptTabs'),
                    groupValue: 1,
                    children: {
                      0: Text(l10n.detailInfoAction),
                      1: Text(l10n.transcriptTitle),
                    },
                    onValueChanged: (v) {
                      if (v == 0) widget.onInfo();
                    },
                  ),
                ),
                if (_done && lines.isNotEmpty)
                  CupertinoButton(
                    key: const ValueKey('transcriptExport'),
                    padding: EdgeInsets.zero,
                    onPressed: () => exportTranscript(lines, widget.path),
                    child: Text(l10n.transcriptExport),
                  ),
              ],
            ),
            Expanded(
              child: lines.isEmpty && !_done
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CupertinoActivityIndicator(),
                          const SizedBox(height: 10),
                          Text(
                            l10n.transcriptWorking,
                            style: const TextStyle(
                              color: Color(0xFF8E8E93),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    )
                  : _failed
                  ? Center(child: Text(l10n.transcriptFailed))
                  : lines.isEmpty
                  ? Center(child: Text(l10n.transcriptEmpty))
                  : ListView.builder(
                      controller: _scroll,
                      itemCount: lines.length,
                      itemBuilder: (_, i) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _video?.seekTo(
                          Duration(
                            milliseconds: (lines[i].start * 1000).round(),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '${_stamp(lines[i].start)}  ',
                                  style: const TextStyle(
                                    color: Color(0xFF0A84FF),
                                    fontSize: 11,
                                  ),
                                ),
                                TextSpan(
                                  text: lines[i].text,
                                  style: TextStyle(
                                    color: i == _current
                                        ? CupertinoColors.white
                                        : i < _current
                                        ? const Color(0xFF98989D)
                                        : const Color(0xFF6E6E73),
                                    fontWeight: i == _current
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    fontSize: i == _current ? 19 : 17,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 6,
                top: 6,
              ),
              child: Text(
                l10n.transcriptNote,
                style: const TextStyle(color: Color(0xFF8E8E93), fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
