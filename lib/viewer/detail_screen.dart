import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../upload/network_policy.dart';
import '../photos/image_pipeline.dart';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../l10n/app_localizations.dart';
import '../photos/library_metadata.dart';
import '../photos/derived_asset.dart';
import '../photos/person.dart';
import '../photos/person_store.dart';
import '../photos/ai_analysis_store.dart';
import '../photos/date_guess.dart';
import '../upload/capture_date.dart';
import '../photos/face_crops.dart';
import '../photos/face_identity.dart';
import '../photos/photo_library_service.dart';
import '../photos/photo_location.dart';
import '../photos/travel_store.dart';
import '../photos/temp_renders.dart';
import '../settings/backup_targets_store.dart';
import '../settings/bucket_location.dart';
import 'asset_grid.dart';
import '../sync/cloud_sync.dart';
import '../sync/merge.dart';
import '../storage/album.dart';
import '../storage/album_store.dart';
import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';
import '../upload/original_restore.dart';
import 'person_avatar.dart';
import 'person_page_screen.dart';
import '../photos/smaller_export.dart';
import 'resize_photos.dart';
import 'encoded_image_size.dart';
import 'gif_view.dart';
import 'live_photo_view.dart';
import 'motion_playback.dart';
import 'link_text.dart';
import 'photo_edit_screen.dart';
import 'person_picker_sheet.dart';
import 'search_picker_sheet.dart';
import 'video_controls.dart';
import 'video_transcript.dart';
import 'date_editor.dart';

/// Matches `CupertinoThemeData.scaffoldBackgroundColor` in app.dart — pure
/// black looked out of place next to every other screen's dark grey.
const _screenBackground = Color(0xFF1C1C1E);

/// Still-image re-encode formats offered by "Export As…" — decoding and
/// re-encoding is pure Dart (the `image` package), so this only ever
/// touches still images; videos share their original file as-is (no
/// bundled transcoder).
enum _ExportFormat {
  heic('HEIF', 'heic'),
  jpg('JPEG', 'jpg'),
  png('PNG', 'png'),
  webp('WebP', 'webp');

  const _ExportFormat(this.label, this.extension);

  final String label;
  final String extension;
}

/// What the share sheet offers. The last two only once the photo has an
/// object in a bucket — sharing is "where else can this go", and by then
/// it is already somewhere else.
enum _ShareChoice { original, exportAs, openInBrowser }

/// Runs off the UI isolate via [compute] — decode+encode of a full-size
/// photo is heavy enough to jank a frame otherwise.
Uint8List? _reencode((Uint8List bytes, _ExportFormat format) args) {
  final decoded = decodePhoto(args.$1);
  if (decoded == null) return null;
  return switch (args.$2) {
    // Native first (see [_exportAndShare]); these are the fallbacks.
    _ExportFormat.heic => null,
    _ExportFormat.jpg => Uint8List.fromList(img.encodeJpg(decoded)),
    _ExportFormat.png => Uint8List.fromList(img.encodePng(decoded)),
    _ExportFormat.webp => Uint8List.fromList(img.encodeWebP(decoded)),
  };
}

/// Photos with no row, held only as an album's carrier in the bucket: a
/// hidden album's. The viewer draws and pages them like any other and turns
/// each into a real record once it is on screen.
class CloudOnlySource {
  const CloudOnlySource({
    required this.has,
    required this.thumbnail,
    required this.fetch,
  });

  final bool Function(AssetRecord record) has;
  final Future<Uint8List?> Function(AssetRecord record) thumbnail;

  /// The record it has become; or only its bytes, where it can't be given
  /// one; or neither, [lost] when no bucket has it anymore.
  final Future<({AssetRecord? record, Uint8List? bytes, bool lost})> Function(
    AssetRecord record,
  )
  fetch;
}

/// Full-screen, swipe-between-items viewer — the Photos-app pattern: black
/// background, "Done" to dismiss, a bottom action bar, and — scroll down
/// past the photo — an info panel (date, size, dimensions, format,
/// location, backup status). Not the full thumbnail->medium->original
/// progressive load (T4.2, needs the derivative pipeline from Phase 2); it
/// opens the original file directly.
class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.records,
    required this.initialIndex,
    required this.onDelete,
    this.deleteLabel,
    this.onToggleFavorite,
    this.onToggleArchive,
    required this.assetRecordStore,
    this.onReplaceOriginals,
    this.onReplaceWithCopies,
    this.personStore,
    this.albumStore,
    this.resolvePhotoManagerFile,
    this.resolveLivePhotoVideo,
    this.resolvePlaceName,
    this.restoreOriginal,
    this.restoreThumbnail,
    this.travelStore,
    this.cloudOnly,
  });

  final CloudOnlySource? cloudOnly;

  /// Puts "Write About This Place" under a photo's location. Null: not
  /// offered (viewers opened where there's no travel diary to hand).
  final TravelStore? travelStore;

  final List<AssetRecord> records;
  final int initialIndex;

  /// Returns whether the delete actually happened — `false` if the user
  /// cancelled the confirmation, in which case nothing here should change.
  final Future<bool> Function(AssetRecord record) onDelete;

  /// The delete button's text; "Delete" when absent.
  final String? deleteLabel;

  /// Absent for hidden photos: a heart there would file a hidden photo in
  /// the library's Favorites, and means nothing inside the album.
  final Future<void> Function(AssetRecord record)? onToggleFavorite;

  /// Flips [AssetRecord.isArchived]; null leaves the button off.
  final Future<void> Function(AssetRecord record)? onToggleArchive;

  /// Bins originals a resize replaced, without asking again. Absent: the
  /// viewer's own [onDelete], which does ask.
  final Future<void> Function(List<AssetRecord> originals)? onReplaceOriginals;

  /// Wins over [onReplaceOriginals], for a replace that must know which
  /// copy (`localId`) stands in for each original's `localId`: a hidden
  /// original's backup waits for its copy's.
  final Future<void> Function(
    List<AssetRecord> originals,
    Map<String, String> copies,
  )?
  onReplaceWithCopies;

  /// Backs the info panel's editable fields (date/time, location,
  /// description, tags). Required since every caller already holds one.
  final AssetRecordStore assetRecordStore;

  /// Backs the info panel's People section. Self-constructed (same `?? `
  /// pattern as `LibraryScreen`'s own) when a caller doesn't already have
  /// one to pass.
  final PersonStore? personStore;

  /// Lets the info panel show and edit which albums the photo is in. The
  /// viewer works without one — that section just isn't offered.
  final AlbumStore? albumStore;

  /// Resolves a `photoManager` record's on-disk file. Defaults to
  /// [PhotoLibraryService.resolveFile]; overridable so widget tests never
  /// touch the real `photo_manager` platform channel.
  final Future<File?> Function(AssetRecord record)? resolvePhotoManagerFile;

  /// Resolves the `.mov` half of a Live Photo for hold-to-play. Defaults to
  /// [PhotoLibraryService.resolveLivePhotoVideo]; overridable so widget
  /// tests never touch the real `photo_manager` platform channel.
  final Future<File?> Function(AssetRecord record)? resolveLivePhotoVideo;

  /// Reverse-geocodes a photo's GPS tag into a place name, to fill an empty
  /// Location. Defaults to a real [PhotoLocationService]; overridable so
  /// widget tests never touch the geocoder plugin.
  final Future<String?> Function(AssetRecord record)? resolvePlaceName;

  /// Re-downloads a cloud-only asset's original ([AssetRecord.localDeleted]).
  /// Defaults to a real [OriginalRestore]; overridable so widget tests never
  /// make a network call.
  final Future<String?> Function(AssetRecord record)? restoreOriginal;

  /// Re-downloads just the cached thumbnail — see
  /// [OriginalRestore.restoreThumbnail]. Same defaulting, same reason.
  final Future<String?> Function(AssetRecord record)? restoreThumbnail;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;
  late List<AssetRecord> _records = widget.records;
  late final PersonStore _personStore = widget.personStore ?? PersonStore();

  /// One setting shared by every page in the pager: swiping from one Live
  /// Photo to the next must not change how they play.
  late final MotionPlaybackSetting _motionPlayback = MotionPlaybackSetting(
    settings: widget.assetRecordStore,
  )..load();

  /// One per visited page (keyed by `localId`), so the info-circle button
  /// can reveal the *current* page's info panel without needing a fresh
  /// controller lookup through the `PageView`.
  final _scrollControllers = <String, ScrollController>{};

  ScrollController _scrollControllerFor(AssetRecord record) =>
      _scrollControllers.putIfAbsent(record.localId, () => ScrollController());

  /// Whether the photo on screen is zoomed in — see the pager's `physics`.
  bool _zoomed = false;

  /// Whether a pull-to-dismiss is under way on the current page. The pager
  /// stands down while it is: one drag, one meaning.
  bool _pulling = false;

  /// Two fingers are down: the pager must leave the arena to the pinch, or a
  /// sideways pinch is taken as a swipe.
  bool _pinching = false;

  void _onPinchChanged(bool pinching) {
    // Locking part-way through a swipe would strand the pager between pages.
    final page = _pageController.hasClients ? _pageController.page : null;
    if (pinching && page != null && (page - page.round()).abs() > 0.001) return;
    if (pinching != _pinching) setState(() => _pinching = pinching);
  }

  /// How far that pull has got, 0 to 1 — `null` when there isn't one.
  ///
  /// A notifier rather than state because it changes every frame of the
  /// drag, and rebuilding the pager (and with it both pages and their info
  /// panels) sixty times a second to fade a toolbar is how a gesture that
  /// should feel attached to the finger starts to stutter. Only the chrome
  /// and the backdrop listen.
  final ValueNotifier<double?> _pull = ValueNotifier(null);

  /// The backdrop, warmed on touch rather than on drag — see
  /// `_MediaPageState._onPointerDown`. A pull in progress owns it: letting
  /// a finger lift put it back mid-drag would cover the grid again halfway
  /// through dragging the photo off it.
  void _onPullMayStart(bool possible) {
    if (_pulling && !possible) return;
    _setBackdropVisible(possible);
  }

  void _onPull(double? progress) {
    _pull.value = progress;
    final pulling = progress != null;
    if (pulling == _pulling) return;
    setState(() => _pulling = pulling);
    // What's underneath has to be *there* to be dragged away from. The
    // route is opaque the rest of the time so the grid below isn't being
    // painted under a photo that covers it.
    _setBackdropVisible(pulling);
    // The pager had already taken a few pixels of this drag before it
    // turned out to be a pull, and cancelling its drag leaves it parked
    // off-centre. Put it back on the page it was on.
    if (!pulling) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_pageController.hasClients) return;
        _pageController.animateToPage(
          _index,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      });
    }
  }

  void _setBackdropVisible(bool visible) {
    final route = ModalRoute.of(context);
    if (route == null || route.overlayEntries.isEmpty) return;
    // Mid-transition the route is already see-through and owns the flag —
    // taking it back here would cut the opening animation short.
    if (!(route.animation?.isCompleted ?? true)) return;
    route.overlayEntries.first.opaque = visible ? false : route.opaque;
  }

  @override
  void initState() {
    super.initState();
    if (_records.any((r) => r.isVideo)) {
      VideoTranscript().available().then((ok) {
        if (ok && mounted) setState(() => _transcriptReady = true);
      });
    }
    // The one tapped; the rest as they are swiped to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_bringDown(asked: true));
    });
  }

  final _fetching = <String>{};
  final _cloudBytes = <String, Uint8List>{};

  /// Whether each that failed is gone from every bucket.
  final _cloudFailed = <String, bool>{};
  Timer? _bringWait;

  static const _bringSettle = Duration(milliseconds: 300);

  void _bringDownSoon() {
    _bringWait?.cancel();
    _bringWait = Timer(_bringSettle, () {
      if (mounted) unawaited(_bringDown());
    });
  }

  /// The photo on screen, if only the bucket has it, made an ordinary one
  /// in place. Unless [asked], not on cellular and not again once failed.
  Future<void> _bringDown({bool asked = false}) async {
    final source = widget.cloudOnly;
    if (source == null || _records.isEmpty) return;
    final id = _records[_index].localId;
    if (!source.has(_records[_index]) ||
        _fetching.contains(id) ||
        _cloudBytes.containsKey(id)) {
      return;
    }
    if (!asked && (NetworkPolicy.blocked || _cloudFailed.containsKey(id))) {
      return;
    }
    setState(() {
      _fetching.add(id);
      _cloudFailed.remove(id);
    });
    ({AssetRecord? record, Uint8List? bytes, bool lost}) got;
    try {
      got = await source.fetch(_records[_index]);
    } catch (_) {
      got = (record: null, bytes: null, lost: false);
    }
    if (!mounted) return;
    _fetching.remove(id);
    final at = _records.indexWhere((r) => r.localId == id);
    final record = got.record;
    if (at < 0) return;
    if (record == null) {
      setState(() {
        if (got.bytes case final bytes?) {
          _cloudBytes[id] = bytes;
        } else {
          _cloudFailed[id] = got.lost;
        }
      });
      return;
    }
    // It may prove to be a photo already among these: shown once.
    final current = at == _index ? record.localId : _records[_index].localId;
    setState(() {
      _records = [
        for (final (i, r) in _records.indexed)
          if (i == at) record else if (r.localId != record.localId) r,
      ];
      final now = _records.indexWhere((r) => r.localId == current);
      if (now >= 0 && now != _index) {
        _index = now;
        _pageController.jumpToPage(now);
      }
    });
  }

  @override
  void dispose() {
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    _bringWait?.cancel();
    _pull.dispose();
    _motionPlayback.dispose();
    super.dispose();
  }

  /// Same effect as dragging the photo up: scrolls exactly one viewport's
  /// worth, landing on the info panel's top instead of anywhere within it.
  void _revealInfoPanel() {
    final controller = _scrollControllers[_records[_index].localId];
    if (controller == null || !controller.hasClients) return;
    controller.animateTo(
      controller.position.viewportDimension,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  void _updateRecord(AssetRecord updated) {
    setState(() {
      _records = [..._records];
      final i = _records.indexWhere((r) => r.localId == updated.localId);
      if (i != -1) _records[i] = updated;
    });
  }

  Future<void> _delete() async {
    final record = _records[_index];
    final deleted = await widget.onDelete(record);
    if (!deleted || !mounted) return;
    _dropCurrent();
  }

  void _dropCurrent() {
    if (_records.length <= 1) {
      Navigator.of(context).pop();
      return;
    }
    // The page that reported zoom or a pull is gone and never reports its
    // end, which left the pager locked for every page after it.
    _pull.value = null;
    setState(() {
      _zoomed = false;
      _pulling = false;
      _records = [..._records]..removeAt(_index);
      if (_index >= _records.length) _index = _records.length - 1;
    });
    _bringDownSoon();
  }

  Future<void> _toggleFavorite() async {
    final record = _records[_index];
    await widget.onToggleFavorite?.call(record);
    if (!mounted) return;
    setState(
      () =>
          _records = [..._records]
            ..[_index] = record.withFavorite(!record.isFavorite),
    );
  }

  Future<void> _toggleArchive() async {
    final record = _records[_index];
    await widget.onToggleArchive?.call(record);
    if (!mounted) return;
    setState(
      () =>
          _records = [..._records]
            ..[_index] = record.withArchived(!record.isArchived),
    );
  }

  void _showMessage(String message) {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        message: Text(message),
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(AppLocalizations.of(context)!.actionOk),
        ),
      ),
    );
  }

  /// `manualFile` records already have a `sourcePath`; `photoManager` ones
  /// are resolved on demand (same as `_MediaPageState` does for display) —
  /// this doesn't share that widget's cached path since Share/Edit live in
  /// this state, not that one's.
  bool _transcriptReady = false;

  final _transcripts = VideoTranscript();
  bool _transcriptOpen = false;
  String? _transcriptPath;

  Future<void> _showTranscript() async {
    final path = await _resolvePath(_records[_index]);
    if (path == null || !mounted) return;
    setState(() {
      _transcriptPath = path;
      _transcriptOpen = true;
    });
  }

  void _closeTranscript() => setState(() => _transcriptOpen = false);

  void _transcriptToInfo() {
    _closeTranscript();
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealInfoPanel());
  }

  Future<String?> _resolvePath(AssetRecord record) async {
    final direct = record.sourcePath;
    if (direct != null) return direct;
    if (record.sourceType != AssetSourceType.photoManager) return null;
    final resolver =
        widget.resolvePhotoManagerFile ?? PhotoLibraryService.resolveFile;
    try {
      return (await resolver(record))?.path;
    } catch (_) {
      return null;
    }
  }

  /// "Share Original" (as-is, any media type), "Export As…" (stills only,
  /// re-encoded into another format), and — once the photo has landed in a
  /// bucket — the two ways to the object it landed as.
  ///
  /// The bucket options don't need the local file, which is the point: a
  /// photo whose bytes are gone from this phone is exactly when somebody
  /// wants to know where the copy is.
  Future<void> _showShareSheet() async {
    final l10n = AppLocalizations.of(context)!;
    final record = _records[_index];
    final original = record.stateOf(DerivativeKind.original);
    final objectKey = original.status == UploadStatus.uploaded
        ? original.destinationKey
        : null;
    final path = await _resolvePath(record);
    if (!mounted) return;
    if (path == null && objectKey == null) {
      _showMessage(l10n.detailFileUnavailable);
      return;
    }
    final choice = await showCupertinoModalPopup<_ShareChoice>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          if (path != null) ...[
            CupertinoActionSheetAction(
              onPressed: () => Navigator.of(context).pop(_ShareChoice.original),
              child: Text(l10n.detailShareOriginalOption),
            ),
            if (!record.countsAsVideo) ...[
              CupertinoActionSheetAction(
                onPressed: () =>
                    Navigator.of(context).pop(_ShareChoice.exportAs),
                child: Text(l10n.detailExportAsOption),
              ),
            ],
          ],
          if (objectKey != null)
            CupertinoActionSheetAction(
              onPressed: () =>
                  Navigator.of(context).pop(_ShareChoice.openInBrowser),
              child: Text(l10n.bucketOpenInBrowser),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case _ShareChoice.original:
        await SharePlus.instance.share(ShareParams(files: [XFile(path!)]));
      case _ShareChoice.exportAs:
        await _exportAndShare(path!);
      case _ShareChoice.openInBrowser:
        await openObjectInSystemBrowser(context, objectKey: objectKey!);
    }
  }

  Future<void> _exportAndShare(String path) async {
    final l10n = AppLocalizations.of(context)!;
    final format = await showCupertinoModalPopup<_ExportFormat>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(l10n.detailExportAsOption),
        actions: [
          for (final format in _ExportFormat.values)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.of(context).pop(format),
              child: Text(format.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    if (format == null || !mounted) return;
    try {
      final bytes = await File(path).readAsBytes();
      // HEIF and JPEG through ImageIO: it reads a HEIC original, which
      // the `image` package can't, and keeps the date and place.
      final encoded =
          switch (format) {
            _ExportFormat.heic || _ExportFormat.jpg => await encodeNatively(
              bytes,
              format: format == _ExportFormat.heic ? 'heic' : 'jpeg',
            ),
            _ => null,
          } ??
          await compute(_reencode, (bytes, format));
      if (encoded == null) throw const FormatException('decode failed');
      final dir = await getTemporaryDirectory();
      final outPath = p.join(
        dir.path,
        '${p.basenameWithoutExtension(path)}.${format.extension}',
      );
      await File(outPath).writeAsBytes(encoded);
      if (!mounted) return;
      await SharePlus.instance.share(ShareParams(files: [XFile(outPath)]));
    } catch (_) {
      if (mounted) _showMessage(l10n.detailExportFailed);
    }
  }

  /// Crop, rotate and resize all run on the phone, and all land as a *new* library item ([createDerivedAsset]) — the
  /// photo being edited, and whatever is already backed up under its key,
  /// stays as it is.
  Future<void> _showEditMenu() async {
    final l10n = AppLocalizations.of(context)!;
    // An edit here only ever writes a *new* library item, so a locked
    // photo could not be harmed by one. It is still refused: "locked"
    // that lets you open the editor and then quietly files the result
    // somewhere else is a lock that has to be explained every time.
    if (_records[_index].isLocked) {
      _showMessage(l10n.lockBlockedEdit);
      return;
    }
    if (_records[_index].countsAsVideo) {
      _showMessage(l10n.detailEditVideoUnsupported);
      return;
    }
    await _runLocalEdit(PhotoEditMode.crop);
  }

  Future<void> _runLocalEdit(PhotoEditMode mode) async {
    final l10n = AppLocalizations.of(context)!;
    final record = _records[_index];
    final path = await _resolvePath(record);
    if (!mounted) return;
    if (path == null) {
      _showMessage(l10n.detailFileUnavailable);
      return;
    }
    final result = await Navigator.of(context).push<PhotoEditResult>(
      CupertinoPageRoute(
        builder: (_) => PhotoEditScreen(file: File(path), mode: mode),
      ),
    );
    if (result == null || !mounted) return;
    try {
      final created = await createDerivedAsset(
        source: record,
        bytes: result.bytes,
        extension: result.extension,
        store: widget.assetRecordStore,
        personStore: _personStore,
      );
      if (!mounted) return;
      await _finishEdit(record, created, SaveMode.replace, '');
    } catch (_) {
      if (mounted) _showMessage(l10n.editFailed);
    }
  }

  Future<void> _replaceOriginals(
    List<AssetRecord> originals, [
    Map<String, String> copies = const {},
  ]) async {
    final withCopies = widget.onReplaceWithCopies;
    if (withCopies != null) return withCopies(originals, copies);
    final replace = widget.onReplaceOriginals;
    if (replace != null) {
      await replace(originals);
    } else {
      for (final original in originals) {
        await widget.onDelete(original);
      }
    }
  }

  /// Shows [created]: in [original]'s place when replacing, beside it
  /// otherwise.
  Future<void> _finishEdit(
    AssetRecord original,
    AssetRecord created,
    SaveMode mode,
    String copiedMessage,
  ) async {
    // The copy on screen is the confirmation; a sheet saying so on top of
    // it was one more thing to dismiss.
    if (mode == SaveMode.copy) {
      _showEdited(created);
      return;
    }
    await _replaceOriginals([original], {original.localId: created.localId});
    if (!mounted) return;
    // Looked up again: the edit may land after a swipe.
    final at = _records.indexWhere((r) => r.localId == original.localId);
    setState(() {
      _records = [..._records];
      if (at >= 0) {
        _records[at] = created;
      } else {
        _records.insert(_index + 1, created);
      }
    });
  }

  /// Swipes to the freshly created photo, so the edit is what's on screen.
  void _showEdited(AssetRecord created) {
    setState(() {
      _records = [..._records]..insert(_index + 1, created);
    });
    _pageController.animateToPage(
      _index + 1,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  Widget _topButton(
    IconData icon,
    VoidCallback onPressed, {
    Key? key,
    String? label,
  }) => Semantics(
    label: label,
    button: true,
    child: CupertinoButton(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(44, 44),
      onPressed: onPressed,
      child: Icon(icon, size: 26, color: CupertinoColors.white),
    ),
  );

  Future<void> _showMore() async {
    final l10n = AppLocalizations.of(context)!;
    final record = _records[_index];
    final action = await showCupertinoModalPopup<VoidCallback>(
      context: context,
      builder: (sheet) {
        Widget item(
          IconData icon,
          String text,
          VoidCallback run, {
          Key? key,
          bool destructive = false,
        }) => CupertinoActionSheetAction(
          key: key,
          isDestructiveAction: destructive,
          onPressed: () => Navigator.of(sheet).pop(run),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Text(text),
            ],
          ),
        );
        return CupertinoActionSheet(
          actions: [
            item(CupertinoIcons.share, l10n.detailShareAction, _showShareSheet),
            if (widget.onToggleArchive != null && record.passcodeHash == null)
              item(
                record.isArchived
                    ? CupertinoIcons.archivebox_fill
                    : CupertinoIcons.archivebox,
                record.isArchived ? l10n.archiveUndoAction : l10n.archiveAction,
                _toggleArchive,
                key: const ValueKey('detailArchiveButton'),
              ),
            item(
              CupertinoIcons.info_circle,
              l10n.detailInfoAction,
              _revealInfoPanel,
            ),
            if (record.isVideo && _transcriptReady)
              item(
                CupertinoIcons.captions_bubble,
                l10n.transcriptAction,
                _showTranscript,
                key: const ValueKey('detailTranscriptButton'),
              ),
            item(
              CupertinoIcons.trash,
              widget.deleteLabel ?? l10n.actionDelete,
              _delete,
              key: const ValueKey('detailDeleteButton'),
              destructive: true,
            ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(sheet).pop(),
            child: Text(l10n.actionCancel),
          ),
        );
      },
    );
    action?.call();
  }

  /// Live pages sit next to the current one: looked for there first, so a
  /// rebuild doesn't scan the whole list.
  int? _pageOf(String localId) {
    for (var d = 0; d <= 2; d++) {
      for (final i in {_index - d, _index + d}) {
        if (i >= 0 && i < _records.length && _records[i].localId == localId) {
          return i;
        }
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<double?>(
      valueListenable: _pull,
      builder: (context, pull, child) => CupertinoPageScaffold(
        // The backdrop clears as the photo is pulled off it, so what the
        // photo is going back to is there underneath rather than appearing
        // once it's gone.
        backgroundColor: _screenBackground.withValues(alpha: 1 - (pull ?? 0)),
        // The keyboard must not relayout the page under it. Resizing
        // shrinks the full-height media sliver, which drags the photo and
        // everything under it upward the moment a caption field takes
        // focus — the field scrolls into view on its own (see the info
        // panel's keyboard padding), so nothing here needs to move.
        resizeToAvoidBottomInset: false,
        child: child!,
      ),
      // The bar sits partly in the home-indicator inset, like Photos: the
      // full inset under it was dead space a thumb had to reach over.
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _ChromeFade(
              pull: _pull,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(
                        l10n.detailDoneButton,
                        style: const TextStyle(color: CupertinoColors.white),
                      ),
                    ),
                    const Spacer(),
                    if (widget.onToggleFavorite != null &&
                        _records[_index].passcodeHash == null)
                      _topButton(
                        _records[_index].isFavorite
                            ? CupertinoIcons.heart_fill
                            : CupertinoIcons.heart,
                        _toggleFavorite,
                      ),
                    _topButton(
                      CupertinoIcons.ellipsis_circle,
                      _showMore,
                      key: const ValueKey('detailMoreButton'),
                      label: l10n.detailMoreButton,
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                itemCount: _records.length,
                // A zoomed photo owns every drag on it. Panning around
                // one and swiping to the next are the same gesture, and
                // the pager wins that fight by default — which made a
                // zoomed photo impossible to look around.
                // A zoomed photo, or one being pulled down, owns every
                // drag on it: one drag, one meaning.
                physics: _zoomed || _pulling || _pinching
                    ? const NeverScrollableScrollPhysics()
                    : null,
                onPageChanged: (i) {
                  setState(() {
                    _index = i;
                    _transcriptOpen = false;
                  });
                  _bringDownSoon();
                },
                // Keyed by photo: after a delete the next page must not
                // inherit the deleted one's loaded file or video.
                findChildIndexCallback: (key) =>
                    key is ValueKey<String> ? _pageOf(key.value) : null,
                itemBuilder: (context, i) => _MediaPage(
                  key: ValueKey(_records[i].localId),
                  record: _records[i],
                  current: i == _index,
                  onPull: _onPull,
                  onPullMayStart: _onPullMayStart,
                  cloudOnly: widget.cloudOnly?.has(_records[i]) ?? false
                      ? widget.cloudOnly
                      : null,
                  cloudFetching: _fetching.contains(_records[i].localId),
                  cloudBytes: _cloudBytes[_records[i].localId],
                  cloudLost: _cloudFailed[_records[i].localId],
                  onBringDown: () => _bringDown(asked: true),
                  albumStore: widget.albumStore,
                  resolveFile: widget.resolvePhotoManagerFile,
                  resolveLiveVideo: widget.resolveLivePhotoVideo,
                  motionPlayback: _motionPlayback,
                  resolvePlaceName: widget.resolvePlaceName,
                  travelStore: widget.travelStore,
                  restoreOriginal: widget.restoreOriginal,
                  restoreThumbnail: widget.restoreThumbnail,
                  assetRecordStore: widget.assetRecordStore,
                  personStore: _personStore,
                  onRecordChanged: _updateRecord,
                  onEdit: _showEditMenu,
                  scrollController: _scrollControllerFor(_records[i]),
                  onPinchChanged: _onPinchChanged,
                  onZoomChanged: (zoomed) {
                    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
                  },
                ),
              ),
            ),
            if (_transcriptOpen && _transcriptPath != null)
              SizedBox(
                height: MediaQuery.sizeOf(context).height * 0.45,
                child: TranscriptSheet(
                  key: ValueKey('transcript-${_records[_index].localId}'),
                  localId: _records[_index].localId,
                  path: _transcriptPath!,
                  service: _transcripts,
                  onClose: _closeTranscript,
                  onInfo: _transcriptToInfo,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The toolbars get out of the way while the photo is being dragged —
/// they belong to the screen, and the screen is on its way out. Quick, so
/// they're gone by the time the photo has moved any real distance rather
/// than trailing it down the page.
class _ChromeFade extends StatelessWidget {
  const _ChromeFade({required this.pull, required this.child});

  final ValueListenable<double?> pull;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double?>(
      valueListenable: pull,
      child: child,
      builder: (context, progress, child) {
        final opacity = (1 - (progress ?? 0) * 5).clamp(0.0, 1.0);
        if (opacity == 1) return child!;
        return IgnorePointer(
          ignoring: opacity == 0,
          child: Opacity(opacity: opacity, child: child),
        );
      },
    );
  }
}

class _MediaPage extends StatefulWidget {
  const _MediaPage({
    super.key,
    required this.record,
    required this.assetRecordStore,
    required this.personStore,
    required this.onRecordChanged,
    required this.onEdit,
    required this.scrollController,
    required this.albumStore,
    required this.onPull,
    required this.onPullMayStart,
    required this.onZoomChanged,
    required this.onPinchChanged,
    required this.motionPlayback,
    required this.onBringDown,
    this.cloudOnly,
    this.cloudFetching = false,
    this.cloudBytes,
    this.cloudLost,
    this.current = true,
    this.resolveFile,
    this.resolveLiveVideo,
    this.resolvePlaceName,
    this.travelStore,
    this.restoreOriginal,
    this.restoreThumbnail,
  });

  final TravelStore? travelStore;
  final AssetRecord record;

  /// Set when [record] only stands for a photo in the bucket.
  final CloudOnlySource? cloudOnly;
  final bool cloudFetching;
  final Uint8List? cloudBytes;

  /// Non-null once a fetch failed: whether no bucket has it anymore.
  final bool? cloudLost;
  final VoidCallback onBringDown;

  /// The page the pager is on. A Photos video is only exported for it —
  /// one swiped past is an iCloud download nobody watches.
  final bool current;
  final VoidCallback onEdit;
  final Future<File?> Function(AssetRecord record)? resolveFile;

  /// See [DetailScreen.resolveLivePhotoVideo].
  final Future<File?> Function(AssetRecord record)? resolveLiveVideo;

  /// See [DetailScreen.resolvePlaceName].
  final Future<String?> Function(AssetRecord record)? resolvePlaceName;
  final AssetRecordStore assetRecordStore;
  final PersonStore personStore;
  final AlbumStore? albumStore;
  final ValueChanged<AssetRecord> onRecordChanged;

  /// Re-downloads a cloud-only asset's original ([AssetRecord.localDeleted])
  /// and returns its new local path. Defaults to a real [OriginalRestore];
  /// overridable for tests so they never make a network call.
  final Future<String?> Function(AssetRecord record)? restoreOriginal;

  /// Re-downloads just the small `thumbnails/` object — see
  /// [OriginalRestore.restoreThumbnail]. Same defaulting and the same
  /// reason for being injectable.
  final Future<String?> Function(AssetRecord record)? restoreThumbnail;

  /// Owned by `_DetailScreenState` — the info-circle button in the bottom
  /// bar drives it directly, so this page's `CustomScrollView` just needs
  /// to use it.
  final ScrollController scrollController;

  /// How far the photo has been pulled down, 0 to 1, or `null` when it
  /// isn't being pulled. The pager stands down while it is, and the chrome
  /// fades out of the way of what's being dragged.
  final ValueChanged<double?> onPull;

  /// A pull is now possible, or is no longer possible — which is the cue to
  /// uncover what is behind the photo, ahead of anyone dragging it. Separate
  /// from [onPull] because it fires on a touch that may still turn out to be
  /// a tap, and nothing about the photo itself moves for it.
  final ValueChanged<bool> onPullMayStart;

  /// Tells the pager this page is zoomed, so it stops taking the drags that
  /// are meant to move the photo around.
  final ValueChanged<bool> onZoomChanged;

  /// Fires as a second finger lands, and when the last one lifts.
  final ValueChanged<bool> onPinchChanged;

  /// How Live Photos and GIFs behave, shared by every page in the pager
  /// and remembered between launches.
  final MotionPlaybackSetting motionPlayback;

  @override
  State<_MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<_MediaPage>
    with SingleTickerProviderStateMixin {
  VideoPlayerController? _videoController;
  Object? _error;

  /// Whether the Live Photo / GIF is moving right now — lights the badge.
  bool _motionPlaying = false;

  /// `photoManager` records carry no `sourcePath` — it's resolved on demand
  /// here via `photo_manager`, same as the library grid does. `null` while
  /// still resolving; stays `null` for good if the asset's gone from the
  /// library or was never resolvable.
  String? _path;
  bool _resolvingPath = false;

  bool _dismissed = false;

  /// Drag the photo down and it comes with the finger — sideways too — and
  /// goes back to the grid when let go of far enough down. Let go of it
  /// short of that and it springs back. Same as real Photos, and the same
  /// bargain: the first direction decides what the drag means. Sideways is
  /// the pager's; downward from the top of the page is the photo's.
  ///
  /// Read straight off the pointer rather than off the scroll view's
  /// overscroll, because that reading was never really about the pull: the
  /// pager and the scroll view both watch for a drag, Flutter's drag
  /// recognisers measure the *length of the path* travelled rather than
  /// its direction, so the two tie on anything diagonal — and the pager
  /// took the tie. Only a pull whose sideways component was exactly zero
  /// ever reached the scroll view.
  ///
  /// Settling that fight by giving the pager a longer threshold doesn't
  /// work: the two accumulate at the same rate, so *any* consistent lean,
  /// even a few degrees, would go to the page instead of the pager and
  /// swiping between photos would stop working. So the fight is left alone
  /// and the drag is read from the pointer, outside the arena, where the
  /// only question that matters can be asked directly: did this go down
  /// far enough, and more down than sideways?
  static const _dragStartDistance = 16.0;

  /// Past this, letting go dismisses; short of it, the photo springs back.
  static const _dismissPullDistance = 64.0;

  /// A flick lets go early — the photo is already on its way out, and
  /// holding it to the full distance would feel like it caught on
  /// something.
  static const _dismissFlickVelocity = 500.0;
  static const _dismissFlickDistance = 28.0;

  /// How much of the drag is allowed to be sideways. A thumb pulling down
  /// swings through an arc, so demanding it go down further than it goes
  /// across ruled out most real pulls; at 0.45 anything steeper than about
  /// 24 degrees off horizontal counts (it was 35, and pulls in the
  /// natural thumb arc fell outside it), which still leaves a swipe to the
  /// next photo unmistakable.
  static const _dismissPullLean = 0.45;

  /// The distance over which the photo shrinks and the backdrop clears.
  /// Longer than the dismiss threshold on purpose: the photo should still
  /// be growing smaller in the hand well past the point of no return.
  static const _dragVisualRun = 240.0;

  int _pointers = 0;

  /// Where the downward part of this gesture began — not where the finger
  /// landed. Re-anchored (see [_onPointerMove]) for as long as the finger
  /// isn't going down, so a pull that starts part-way through a sideways
  /// swipe is measured from the turn rather than from the start.
  Offset? _pullOrigin;
  VelocityTracker? _velocity;

  /// Where the photo currently sits under the finger. A notifier, not
  /// state: only the transform around the page needs to rebuild per frame,
  /// not the page (and its info panel) inside it.
  final ValueNotifier<Offset> _drag = ValueNotifier(Offset.zero);

  /// True once the drag has been claimed — the pager and the scroll view
  /// both stand down for the rest of it.
  bool _dragging = false;

  late final AnimationController _settle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  Animation<Offset>? _settleTween;

  /// Only from the top of the page: further down, a drag downward is the
  /// info panel being put back, not the photo being let go of.
  bool get _atTop {
    final controller = widget.scrollController;
    return !controller.hasClients || controller.position.pixels <= 0;
  }

  double _progressOf(Offset drag) => (drag.dy / _dragVisualRun).clamp(0.0, 1.0);

  /// Two fingers are down — see [_onPointerDown].
  bool _pinching = false;

  void _setPinching(bool pinching) {
    if (pinching == _pinching) return;
    if (pinching && widget.scrollController.hasClients) {
      // Ends any scroll properly before the physics swap, as the pull does.
      final position = widget.scrollController.position;
      position.jumpTo(position.pixels);
    }
    setState(() => _pinching = pinching);
    widget.onPinchChanged(pinching);
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers++;
    if (_pointers == 2 && !_dragging) _setPinching(true);
    // A second finger means a pinch — nobody dismisses a photo with two.
    if (_pointers > 1 || _zoomed || !_atTop) {
      _pullOrigin = null;
      return;
    }
    _settle.stop();
    _pullOrigin = event.position;
    _velocity = VelocityTracker.withKind(event.kind);
    // Ask for the grid behind now, while the finger is still deciding what
    // this gesture is. Uncovering the route below is a first paint of the
    // whole library grid, and doing it at the moment the drag is claimed
    // put that paint in the first frame of the pull — the one frame the
    // gesture is judged on. Asked for here it lands during the touch, with
    // nothing moving yet. Put back in [_onPointerDone] if this turns out
    // to have been a tap or a swipe.
    widget.onPullMayStart(true);
  }

  void _onPointerMove(PointerMoveEvent event) {
    var origin = _pullOrigin;
    if (origin == null || _dismissed) return;
    _velocity?.addPosition(event.timeStamp, event.position);
    if (!_dragging) {
      // The anchor follows the finger back up to the highest point it has
      // reached. A swipe sideways holds its height, so it re-anchors every
      // frame and never accumulates a sideways component to be measured
      // against; the moment the finger turns downward, the pull is read
      // from there. Without this, an L — swipe to the next photo, then
      // pull it down — could never satisfy the lean test, because the
      // sideways run was still counted against the downward one.
      if (event.position.dy <= origin.dy) {
        _pullOrigin = origin = event.position;
        return;
      }
    }
    final moved = event.position - origin;
    if (!_dragging) {
      if (moved.dy < _dragStartDistance ||
          moved.dy <= moved.dx.abs() * _dismissPullLean) {
        return;
      }
      if (!_atTop) {
        _pullOrigin = null;
        return;
      }
      // End the scroll view's own drag rather than yanking the physics out
      // from under it. Swapping to [NeverScrollableScrollPhysics] replaces
      // the position mid-gesture, so the drag it had started never ends
      // and never says so — and whoever is listening for the end of a
      // scroll (the app-wide `ScrollStopGuard`) waits for a notification
      // that is never coming. `jumpTo` where it already is stops the
      // activity and posts the end.
      final position = widget.scrollController.hasClients
          ? widget.scrollController.position
          : null;
      position?.jumpTo(position.pixels);
      setState(() => _dragging = true);
    }
    // The distance it took to claim the drag comes back off, so the photo
    // doesn't jump out from under the finger the moment it's picked up.
    _setDrag(moved - const Offset(0, _dragStartDistance));
  }

  void _onPointerDone(PointerEvent event) {
    if (_pointers > 0) _pointers--;
    if (_pointers == 0) _setPinching(false);
    _pullOrigin = null;
    // Only the pull itself keeps the grid behind visible past this point.
    if (!_dragging) widget.onPullMayStart(false);
    final velocity = _velocity?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _velocity = null;
    if (!_dragging || _dismissed) return;
    final pulled = _drag.value.dy + _dragStartDistance;
    final flicked =
        velocity.dy > _dismissFlickVelocity && pulled > _dismissFlickDistance;
    if (pulled >= _dismissPullDistance || flicked) {
      // Carried on in the direction it was thrown while the route fades,
      // rather than hanging where the finger left it. A photo that stops
      // dead and then dissolves reads as the app thinking about it; one
      // that keeps going reads as gone the moment it was let go of.
      _dismissed = true;
      _carryOn(velocity.dy);
      Navigator.of(context).pop();
      return;
    }
    _springBack();
  }

  void _setDrag(Offset value) {
    _drag.value = value;
    widget.onPull(_progressOf(value));
  }

  /// The last of the gesture, run out over the route's own fade: down by
  /// a little, or by a lot if it was flicked.
  void _carryOn(double velocity) {
    _settle.duration = const Duration(milliseconds: 140);
    _settleTween = Tween<Offset>(
      begin: _drag.value,
      end: _drag.value + Offset(0, (velocity * 0.12).clamp(40.0, 180.0)),
    ).animate(CurvedAnimation(parent: _settle, curve: Curves.easeOutCubic));
    _settle
      ..value = 0
      ..forward();
  }

  void _springBack() {
    _settle.duration = const Duration(milliseconds: 240);
    _settleTween = Tween<Offset>(
      begin: _drag.value,
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _settle, curve: Curves.easeOutCubic));
    _settle
      ..value = 0
      ..forward();
  }

  void _onSettleTick() {
    final tween = _settleTween;
    if (tween != null) _setDrag(tween.value);
  }

  void _onSettleStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    // A photo on its way out has nothing to put back: the page is going
    // with the route, and rebuilding it to un-drag it only puts the
    // stand-in back under a photo that is already fading.
    if (_dismissed) return;
    _settleTween = null;
    if (mounted) setState(() => _dragging = false);
    widget.onPull(null);
  }

  /// True while the photo is zoomed in. Everything that scrolls has to
  /// stand down: panning a zoomed photo is the same drag as swiping to the
  /// next one, or as dragging the info panel up.
  bool _zoomed = false;

  void _onZoomChanged(bool zoomed) {
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomChanged(zoomed);
  }

  /// Starts from the record and flips false once [_restoreOriginal] has
  /// pulled the full-resolution copy back down.
  late bool _localDeleted = widget.record.localDeleted;
  bool _restoring = false;

  /// A thumbnail fetched back out of the bucket, and whether that has been
  /// tried — see [_fetchThumbnail].
  String? _thumbnailPath;
  bool _fetchedThumbnail = false;
  bool _fetchingThumbnail = false;

  @override
  void initState() {
    super.initState();
    _settle
      ..addListener(_onSettleTick)
      ..addStatusListener(_onSettleStatus);
    // Cloud-only: nothing local to resolve, and `sourcePath` still points
    // at the deleted file. The cached thumbnail carries the page until the
    // user asks for the original back.
    if (_localDeleted) return;
    final direct = widget.record.sourcePath;
    if (direct != null) {
      _path = direct;
      _initVideoIfNeeded();
    } else if (widget.record.sourceType == AssetSourceType.photoManager) {
      // Set directly rather than via setState: this runs synchronously
      // during initState, before the first build, so the field's starting
      // value is picked up without needing to mark the tree dirty.
      _resolvingPath = true;
      if (!widget.record.isVideo || widget.current) _resolvePath();
    }
  }

  /// A video that became current waits for the swipe to rest on it.
  static const _videoSettle = Duration(milliseconds: 250);
  Timer? _videoWait;

  @override
  void didUpdateWidget(_MediaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.current) {
      _videoWait?.cancel();
      _videoWait = null;
      return;
    }
    if (oldWidget.current || !_resolvingPath || _resolveStarted) return;
    _videoWait ??= Timer(_videoSettle, () {
      _videoWait = null;
      if (mounted && widget.current) _resolvePath();
    });
  }

  bool _resolveStarted = false;

  Future<void> _resolvePath() async {
    if (_resolveStarted) return;
    _resolveStarted = true;
    final resolver = widget.resolveFile ?? PhotoLibraryService.resolveFile;
    File? file;
    try {
      file = await resolver(widget.record);
    } catch (_) {}
    if (!mounted) return;
    // On screen: the tmp sweep leaves this render alone until the page goes.
    TempRenders.hold(file?.path);
    setState(() {
      _resolvingPath = false;
      _path = file?.path;
      // Not in this phone's Photos (a record restored from another phone)
      // but backed up: shown as cloud-only, with Download, not as lost.
      if (file == null &&
          widget.record.stateOf(DerivativeKind.original).destinationKey !=
              null) {
        _localDeleted = true;
      }
    });
    _initVideoIfNeeded();
  }

  void _initVideoIfNeeded() {
    final path = _path;
    if (path == null || !widget.record.isVideo) return;
    final controller = VideoPlayerController.file(File(path));
    _videoController = controller;
    controller
        .initialize()
        .then((_) {
          if (widget.current) activeVideo.value = controller;
          if (mounted) setState(() {});
        })
        .catchError((Object e) {
          if (mounted) setState(() => _error = e);
        });
  }

  @override
  void dispose() {
    _videoWait?.cancel();
    if (activeVideo.value == _videoController) activeVideo.value = null;
    _videoController?.dispose();
    _settle.dispose();
    _drag.dispose();
    unawaited(TempRenders.release(_path));
    super.dispose();
  }

  /// The bucket's thumbnail object, pulled down once for a cloud-only
  /// photo that has no local picture of itself left.
  ///
  /// Once per page, whatever the answer: a photo small enough that its
  /// thumbnail upload was skipped has nothing up there to fetch, and
  /// re-asking on every rebuild would be a request per frame.
  Future<void> _fetchThumbnail() async {
    if (_fetchedThumbnail) return;
    _fetchedThumbnail = true;
    _fetchingThumbnail = true;
    final restore =
        widget.restoreThumbnail ??
        (record) => OriginalRestore(
          targetsStore: BackupTargetsStore(),
          recordStore: widget.assetRecordStore,
        ).restoreThumbnail(record);
    String? path;
    try {
      path = await restore(widget.record);
    } catch (_) {
      path = null;
    }
    _fetchingThumbnail = false;
    if (!mounted) return;
    if (path == null) {
      setState(() {});
      return;
    }
    setState(() => _thumbnailPath = path);
    widget.onRecordChanged(widget.record.withThumbnailPath(path));
  }

  Future<void> _restoreOriginal() async {
    if (widget.cloudOnly != null) return widget.onBringDown();
    final fallback = OriginalRestore(
      targetsStore: BackupTargetsStore(),
      recordStore: widget.assetRecordStore,
    );
    final restore = widget.restoreOriginal ?? fallback.restore;
    setState(() => _restoring = true);
    String? restored;
    String? problem;
    try {
      restored = await restore(widget.record);
      problem = fallback.lastProblem;
    } catch (e) {
      restored = null;
      problem = '$e';
    }
    if (!mounted) return;
    setState(() {
      _restoring = false;
      if (restored != null) {
        _path = restored;
        _localDeleted = false;
      }
    });
    if (restored == null) {
      // Said, not swallowed: a button that spins and stops reads as broken.
      final l10n = AppLocalizations.of(context)!;
      await showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: Text(l10n.detailRestoreFailedTitle),
          content: Text(problem ?? l10n.detailRestoreFailedUnknown),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.actionOk),
            ),
          ],
        ),
      );
      return;
    }
    widget.onRecordChanged(
      widget.record
          .withSourcePath(restored, DateTime.now())
          .withLocalDeleted(false),
    );
    _initVideoIfNeeded();
  }

  /// The cached thumbnail, plus the offer to pull the full-resolution copy
  /// back down from the bucket — what a cloud-only asset shows instead of
  /// its (deleted) original.
  ///
  /// With no thumbnail to draw either, the bucket's own `thumbnails/` copy
  /// is fetched once (see [_fetchThumbnail]) — it is a few kilobytes, and
  /// the alternative is a grey triangle where a picture should be. Only
  /// when even that comes back with nothing does it say what is actually
  /// true — the bucket still has it — rather than "no longer available",
  /// which is the one thing this state is not, and read as a contradiction
  /// next to a Download button and a row saying Backed Up.
  Widget _cloudOnly(AppLocalizations l10n) {
    if (widget.cloudOnly case final source?) {
      final bytes = widget.cloudBytes;
      if (bytes != null) {
        return _ZoomableImage(
          file: File(''),
          onZoomChanged: _onZoomChanged,
          errorBuilder: (_, _, _) =>
              _MissingFileNote(message: l10n.detailFileUnavailable),
          child: Image.memory(bytes, fit: BoxFit.contain),
        );
      }
      return _CloudStandIn(
        record: widget.record,
        source: source,
        fetching: widget.cloudFetching,
        lost: widget.cloudLost,
        onRetry: widget.onBringDown,
      );
    }
    final thumbnail = _thumbnailPath ?? widget.record.thumbnailPath;
    if (thumbnail == null) unawaited(_fetchThumbnail());
    return Stack(
      fit: StackFit.expand,
      children: [
        if (thumbnail != null)
          // Not wrapped in a `Center`: that hands the image loose
          // constraints, so it draws at the thumbnail's own 320px in the
          // middle of the screen and `contain` has nothing to fit. As the
          // stack's own child it gets tight ones and fills the screen —
          // blurry, but a blurry photo you can see beats a sharp stamp of
          // one you can't.
          Image.file(
            File(thumbnail),
            fit: BoxFit.contain,
            // A 4x upscale through the default bilinear filter is visibly
            // blocky; this costs one static image, not a scrolling grid.
            filterQuality: FilterQuality.medium,
            errorBuilder: (context, error, stackTrace) {
              unawaited(_fetchThumbnail());
              return _fetchingThumbnail
                  ? const Center(child: CupertinoActivityIndicator())
                  : _MissingFileNote(message: l10n.detailNoThumbnailNote);
            },
          )
        else if (_fetchingThumbnail)
          const Center(child: CupertinoActivityIndicator())
        else
          _MissingFileNote(message: l10n.detailNoThumbnailNote),
      ],
    );
  }

  /// The photo, with the cached thumbnail held underneath it until the
  /// full-size file has painted.
  ///
  /// Underneath, not cross-faded against: two half-transparent copies of
  /// the same picture composited over black come out *dimmer* than either
  /// of them, so a cross-fade between a photo and itself reads as a flash
  /// in the middle of it. The stand-in simply stays put and the real photo
  /// arrives on top of it.
  /// Always the same two-child stack, even when there is no stand-in to
  /// draw. Collapsing to the content alone changes the tree's shape, and
  /// the `InteractiveViewer` underneath is then rebuilt from scratch
  /// rather than matched — which threw away the zoom at the exact moment
  /// the stand-in went, i.e. on zooming in.
  Widget _media(AppLocalizations l10n) => Stack(
    fit: StackFit.expand,
    children: [_standIn() ?? const SizedBox.shrink(), _mediaContent(l10n)],
  );

  /// The same picture the grid was just showing, screen-sized and
  /// *contained* — drawn cover, the stand-in is cropped differently from
  /// the photo that replaces it, so the swap reads as a jump rather than a
  /// photo sharpening.
  ///
  /// `fittedThumbnail` is what makes that true of the pixels and not just
  /// of the `BoxFit`: the OS hands back a centre-cropped square otherwise,
  /// and a square drawn `contain` under a photo drawn `contain` is the
  /// flash — the picture arrives, then re-frames.
  ///
  /// Only for stills: a video's controls sit under the frame, and a
  /// thumbnail behind those is a thumbnail showing through them.
  Widget? _standIn() {
    if (widget.record.isVideo || _localDeleted || _error != null) return null;
    // Not while the photo is being dragged: by then the real one has
    // certainly painted, and a second full-screen image under it is one
    // more screen of pixels for the GPU to sample on every frame of a
    // gesture that has to keep up with a finger.
    if (_dragging) return null;
    // Nor once it has been zoomed. The stand-in doesn't zoom or pan with
    // the photo — it is a separate widget outside the InteractiveViewer —
    // so panning a zoomed photo slid the real one off its stand-in and
    // showed both at once, one letterboxed behind the other. The same
    // "it has certainly painted by now" applies: nobody zooms a photo
    // that isn't up yet.
    if (_zoomed) return null;
    return Center(
      child: assetImage(
        widget.record,
        fit: BoxFit.contain,
        thumbnailSize: 1200,
        fittedThumbnail: true,
        placeholder: () => const ColoredBox(color: CupertinoColors.black),
      ),
    );
  }

  Widget _mediaContent(AppLocalizations l10n) {
    if (_localDeleted) return _cloudOnly(l10n);
    final path = _path;
    if (path == null) {
      // The stand-in behind this is already showing the photo — see
      // [_standIn]. Anything drawn here would be drawn on top of it.
      if (_resolvingPath) return const SizedBox.shrink();
      return _MissingFileNote(message: l10n.detailFileUnavailable);
    }
    if (_error != null) {
      return _MissingFileNote(message: l10n.detailFileUnavailable);
    }
    final controller = _videoController;
    if (controller != null) {
      if (!controller.value.isInitialized) {
        return const Center(
          child: CupertinoActivityIndicator(color: CupertinoColors.white),
        );
      }
      return Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: controller.value.aspectRatio,
                child: GestureDetector(
                  onTap: () => setState(() {
                    controller.value.isPlaying
                        ? controller.pause()
                        : controller.play();
                  }),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      VideoPlayer(controller),
                      ValueListenableBuilder<VideoPlayerValue>(
                        valueListenable: controller,
                        builder: (context, value, _) => value.isPlaying
                            ? const SizedBox.shrink()
                            : const Icon(
                                CupertinoIcons.play_circle,
                                size: 64,
                                color: CupertinoColors.white,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          VideoControls(controller: controller),
        ],
      );
    }
    errorBuilder(BuildContext context, Object error, StackTrace? stack) =>
        _MissingFileNote(message: l10n.detailFileUnavailable);

    // A GIF is the only still this app draws that moves on its own, so it
    // gets the animation itself rather than a plain `Image` — see
    // `gif_view.dart` for why stopping one takes two widgets.
    if (widget.record.isGif) {
      return _motion(
        label: l10n.detailGifBadge,
        icon: CupertinoIcons.photo_on_rectangle,
        child: (mode) => _ZoomableImage(
          onZoomChanged: _onZoomChanged,
          errorBuilder: errorBuilder,
          file: File(path),
          child: GifView(
            file: File(path),
            mode: mode,
            errorBuilder: errorBuilder,
            onPlayingChanged: _onMotionPlayingChanged,
          ),
        ),
      );
    }

    if (!widget.record.isLivePhoto) {
      return _ZoomableImage(
        file: File(path),
        onZoomChanged: _onZoomChanged,
        errorBuilder: errorBuilder,
      );
    }
    return _motion(
      label: l10n.detailLivePhotoBadge,
      icon: CupertinoIcons.smallcircle_circle,
      child: (mode) => _ZoomableImage(
        file: File(path),
        onZoomChanged: _onZoomChanged,
        errorBuilder: errorBuilder,
        frame: (still) => LivePhotoView(
          still: still,
          mode: mode,
          onPlayingChanged: _onMotionPlayingChanged,
          resolveVideo: () =>
              (widget.resolveLiveVideo ??
              PhotoLibraryService.resolveLivePhotoVideo)(widget.record),
        ),
      ),
    );
  }

  /// A moving picture plus the two things that belong over one: the badge
  /// saying what it is, and the three buttons saying how it should behave.
  Widget _motion({
    required String label,
    required IconData icon,
    required Widget Function(MotionPlayMode mode) child,
  }) {
    final setting = widget.motionPlayback;
    return ValueListenableBuilder<MotionPlayMode>(
      valueListenable: setting.mode,
      builder: (context, mode, _) => Stack(
        fit: StackFit.expand,
        children: [
          child(mode),
          Positioned(
            top: 12,
            left: 12,
            child: MotionBadge(
              label: label,
              icon: icon,
              active: _motionPlaying,
            ),
          ),
          Positioned(
            top: 10,
            right: 12,
            child: MotionPlayModeBar(mode: mode, onChanged: setting.set),
          ),
        ],
      ),
    );
  }

  void _onMotionPlayingChanged(bool playing) {
    if (!mounted || playing == _motionPlaying) return;
    setState(() => _motionPlaying = playing);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerDone,
      onPointerCancel: _onPointerDone,
      child: ValueListenableBuilder<Offset>(
        valueListenable: _drag,
        // The photo follows the finger and shrinks as it goes — the
        // shrinking is what says "this is leaving" while it's still in
        // hand and can still be put back.
        builder: (context, drag, child) => drag == Offset.zero
            ? child!
            : Transform.translate(
                offset: drag,
                child: Transform.scale(
                  scale: 1 - 0.3 * _progressOf(drag),
                  // Inside the transform on purpose: the page is painted
                  // once into its own layer and the drag then moves and
                  // scales that layer, rather than repainting a
                  // full-screen photo sixty times a second.
                  child: RepaintBoundary(child: child),
                ),
              ),
        child: LayoutBuilder(
          builder: (context, constraints) => CustomScrollView(
            controller: widget.scrollController,
            physics: _zoomed || _dragging || _pinching
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: SizedBox(
                  height: constraints.maxHeight,
                  child: _media(l10n),
                ),
              ),
              SliverToBoxAdapter(
                child: _InfoPanel(
                  record: widget.record,
                  cloudOnly: _localDeleted && widget.cloudBytes == null,
                  standIn: widget.cloudOnly != null,
                  restoring: _restoring || widget.cloudFetching,
                  onRestoreOriginal: _restoreOriginal,
                  resolvePlaceName: widget.resolvePlaceName,
                  travelStore: widget.travelStore,
                  resolvedPath: _path,
                  videoController: _videoController,
                  assetRecordStore: widget.assetRecordStore,
                  personStore: widget.personStore,
                  albumStore: widget.albumStore,
                  onRecordChanged: widget.onRecordChanged,
                  onEdit: widget.onEdit,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A bucket-only photo's tile, screen-sized, while the photo itself is on
/// its way; or why it isn't coming.
class _CloudStandIn extends StatefulWidget {
  const _CloudStandIn({
    required this.record,
    required this.source,
    required this.fetching,
    required this.lost,
    required this.onRetry,
  });

  final AssetRecord record;
  final CloudOnlySource source;
  final bool fetching;
  final bool? lost;
  final VoidCallback onRetry;

  @override
  State<_CloudStandIn> createState() => _CloudStandInState();
}

class _CloudStandInState extends State<_CloudStandIn> {
  late final Future<Uint8List?> _tile = widget.source.thumbnail(widget.record);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final lost = widget.lost;
    return Stack(
      fit: StackFit.expand,
      children: [
        FutureBuilder(
          future: _tile,
          builder: (_, tile) => switch (tile.data) {
            final bytes? => Image.memory(
              bytes,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
            ),
            _ => const SizedBox.shrink(),
          },
        ),
        if (widget.fetching)
          const Positioned(
            left: 0,
            right: 0,
            bottom: 28,
            child: CupertinoActivityIndicator(
              radius: 12,
              color: CupertinoColors.white,
            ),
          )
        else if (lost != null)
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.all(20),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              decoration: BoxDecoration(
                color: const Color(0xE62C2C2E),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    lost ? l10n.vaultCarrierMissing : l10n.vaultNeedsNetwork,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
                      color: CupertinoColors.white,
                    ),
                  ),
                  CupertinoButton(
                    key: const ValueKey('detailCloudRetry'),
                    onPressed: widget.onRetry,
                    child: Text(l10n.actionRetry),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _MissingFileNote extends StatelessWidget {
  const _MissingFileNote({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            CupertinoIcons.exclamationmark_triangle,
            size: 48,
            color: CupertinoColors.systemGrey,
          ),
          const SizedBox(height: 12),
          Text(
            message,
            style: const TextStyle(color: CupertinoColors.systemGrey),
          ),
        ],
      ),
    );
  }
}

/// Pinch (via [InteractiveViewer]) and double-tap to zoom, same as Photos —
/// double-tap zooms in centered on the tap point, or back out if already
/// zoomed. `panEnabled` tracks the current scale rather than staying on:
/// left on permanently, dragging while unzoomed would fight the page's own
/// pull-down-to-dismiss gesture on [_MediaPage]'s `CustomScrollView`.
class _ZoomableImage extends StatefulWidget {
  const _ZoomableImage({
    required this.file,
    required this.errorBuilder,
    this.onZoomChanged,
    this.child,
    this.frame,
  });

  final File file;
  final ImageErrorWidgetBuilder errorBuilder;

  /// Drawn instead of a plain `Image` of [file] — a GIF, which needs its
  /// own widget to be stoppable. Zooming and double-tap work the same
  /// either way.
  final Widget? child;

  /// Wraps the still inside the zoom — a Live Photo's video over it, so
  /// the two zoom as one.
  final Widget Function(Widget still)? frame;

  /// Fires when the photo becomes zoomed, or stops being. Everything that
  /// scrolls around this image has to get out of the way while it is:
  /// a pan on a zoomed photo and a swipe to the next one are the same
  /// gesture, and the pager wins it.
  final ValueChanged<bool>? onZoomChanged;

  @override
  State<_ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<_ZoomableImage>
    with SingleTickerProviderStateMixin {
  static const _zoomedScale = 3.0;

  /// The double-tap stops at [_zoomedScale]; a pinch goes on from there.
  static const _pinchLimit = 1000.0;

  final _transformation = TransformationController();
  late final AnimationController _animController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  Animation<Matrix4>? _animation;
  Offset _doubleTapPosition = Offset.zero;
  bool _reportedZoom = false;

  bool get _isZoomed => _transformation.value.getMaxScaleOnAxis() > 1.01;

  static int _decodeWidth(BuildContext context) =>
      (MediaQuery.sizeOf(context).width *
              MediaQuery.devicePixelRatioOf(context))
          .round();

  @override
  void initState() {
    super.initState();
    _transformation.addListener(_onTransformChanged);
    _animController.addListener(() {
      final animation = _animation;
      if (animation != null) _transformation.value = animation.value;
    });
  }

  /// Watches the transform itself rather than gesture callbacks, so a
  /// double-tap zoom (which animates) counts the same as a pinch.
  void _onTransformChanged() {
    final zoomed = _isZoomed;
    if (zoomed == _reportedZoom) return;
    setState(() => _reportedZoom = zoomed);
    widget.onZoomChanged?.call(zoomed);
  }

  @override
  void dispose() {
    _transformation.removeListener(_onTransformChanged);
    _animController.dispose();
    _transformation.dispose();
    super.dispose();
  }

  void _onDoubleTap() {
    final end = _isZoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(
              -_doubleTapPosition.dx * (_zoomedScale - 1),
              -_doubleTapPosition.dy * (_zoomedScale - 1),
              0,
              1,
            )
            ..scaleByDouble(_zoomedScale, _zoomedScale, _zoomedScale, 1));
    _animation = Matrix4Tween(
      begin: _transformation.value,
      end: end,
    ).animate(CurvedAnimation(parent: _animController, curve: Curves.easeOut));
    _animController.forward(from: 0);
  }

  /// The photo, screen-sized, with the full-resolution copy laid *over* it
  /// once it is zoomed into — never in place of it.
  ///
  /// Swapping one `Image`'s `cacheWidth` was the obvious way to do this and
  /// is the flash on the first double-tap: a different `cacheWidth` is a
  /// different image key, so the decoded picture is thrown away, the new
  /// decode starts from disk, and the `frameBuilder` has nothing to draw in
  /// between — several frames of black, right in the middle of the zoom.
  /// Two images means the screen-sized one is still there to be looked at
  /// while the sharp one decodes, and the sharpening is all you see.
  Widget _still(BuildContext context) {
    final screenSized = _file(width: _decodeWidth(context));
    if (!_isZoomed) return screenSized;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        screenSized,
        // Never more than the zoom can show; ResizeImage doesn't upscale.
        Positioned.fill(
          child: _file(width: _decodeWidth(context) * _zoomedScale.toInt()),
        ),
      ],
    );
  }

  /// Decoded to [width]: a 12 MP photo is a 48 MB texture, and drawn into
  /// a 1170-pixel-wide phone it is the same picture at an eighth of the
  /// cost. The big one exists only while zoomed, and goes when the zoom does.
  Widget _file({required int width}) => Image.file(
    widget.file,
    fit: BoxFit.contain,
    cacheWidth: width,
    errorBuilder: widget.errorBuilder,
    // Already decoded (a photo swiped back to) paints at once; anything
    // else comes up over what is behind it rather than appearing between
    // two frames.
    frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
        wasSynchronouslyLoaded
        ? child
        : AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            child: child,
          ),
  );

  static Widget _bare(Widget still) => still;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (details) => _doubleTapPosition = details.localPosition,
      onDoubleTap: _onDoubleTap,
      child: InteractiveViewer(
        transformationController: _transformation,
        minScale: 1,
        maxScale: _pinchLimit,
        panEnabled: _isZoomed,
        child: Center(
          child: widget.child ?? (widget.frame ?? _bare)(_still(context)),
        ),
      ),
    );
  }
}

/// The "swipe/scroll up for details" panel real Photos shows below the
/// image — date/time header, then a plain list of file facts, then
/// Description/Tags/People. Date/time, location, description, tags, and
/// tagged people are all editable in place.
class _InfoPanel extends StatefulWidget {
  const _InfoPanel({
    required this.record,
    required this.cloudOnly,
    required this.standIn,
    required this.restoring,
    required this.onRestoreOriginal,
    required this.resolvePlaceName,
    required this.travelStore,
    required this.resolvedPath,
    required this.videoController,
    required this.assetRecordStore,
    required this.personStore,
    required this.albumStore,
    required this.onRecordChanged,
    required this.onEdit,
  });

  final AssetRecord record;

  /// At the foot of the panel, not in the bar: the bar is what a thumb hits
  /// while flicking through photos, and delete is the one tap there that
  /// costs something.
  final VoidCallback onEdit;

  /// Whether the original is gone and only the bucket has it. Read from
  /// `_MediaPage` rather than [record] because a restore that has just
  /// landed hasn't reached the record yet.
  final bool cloudOnly;

  /// No row to keep an edit in yet, so none is offered.
  final bool standIn;
  final bool restoring;
  final VoidCallback onRestoreOriginal;

  /// Same value `_MediaPage` resolved and rendered — `photoManager` records
  /// have no `record.sourcePath` of their own.
  final String? resolvedPath;

  /// See [DetailScreen.resolvePlaceName].
  final Future<String?> Function(AssetRecord record)? resolvePlaceName;

  /// See [DetailScreen.travelStore].
  final TravelStore? travelStore;

  final VideoPlayerController? videoController;
  final AssetRecordStore assetRecordStore;
  final PersonStore personStore;

  /// Optional: the viewer opens from places with no album store of their own
  /// (a person's page, a smart collection), and this is the only section
  /// that needs one.
  final AlbumStore? albumStore;
  final ValueChanged<AssetRecord> onRecordChanged;

  @override
  State<_InfoPanel> createState() => _InfoPanelState();
}

class _InfoPanelState extends State<_InfoPanel> {
  static String? _bucketKey(AssetRecord record) {
    final original = record.stateOf(DerivativeKind.original);
    return original.status == UploadStatus.uploaded
        ? original.destinationKey
        : null;
  }

  int? _bytes;
  int? _width;
  int? _height;
  List<Person> _people = const [];
  late final TextEditingController _description = TextEditingController(
    text: widget.record.description,
  );

  /// Captions or places this photo was given on two devices at once.
  List<Conflict> _conflicts = const [];

  Future<void> _loadConflicts() async {
    final sync = CloudSync.instance;
    if (sync == null) return;
    final id = widget.record.localId;
    try {
      final found = await sync.conflictsFor('asset', id);
      if (!mounted || widget.record.localId != id) return;
      setState(() => _conflicts = found);
    } catch (_) {
      // No sync database (a test, or sync never turned on).
    }
  }

  Future<void> _resolve(Conflict c, {required bool useOther}) async {
    final sync = CloudSync.instance;
    if (sync == null) return;
    final value = useOther
        ? c.x
        : (c.f == 'description'
              ? widget.record.description
              : widget.record.location);
    if (useOther) {
      if (c.f == 'description') {
        final text = c.x as String? ?? '';
        _description.text = text;
        _saveDescription(text);
      } else {
        await widget.assetRecordStore.setLocation(
          widget.record.localId,
          c.x as String?,
        );
        widget.onRecordChanged(widget.record.withLocation(c.x as String?));
      }
    }
    await sync.resolve(c, value);
    await _loadConflicts();
  }

  Widget _conflictCard(AppLocalizations l10n, Conflict c) {
    final here = c.f == 'description'
        ? widget.record.description
        : widget.record.location ?? '';
    const muted = TextStyle(color: CupertinoColors.systemGrey, fontSize: 13);
    const body = TextStyle(color: CupertinoColors.white);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      decoration: const BoxDecoration(
        color: Color(0xFF2C2C2E),
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                CupertinoIcons.exclamationmark_triangle_fill,
                size: 16,
                color: CupertinoColors.systemYellow,
              ),
              const SizedBox(width: 6),
              Text(l10n.syncConflictTitle, style: body),
            ],
          ),
          const SizedBox(height: 8),
          Text(l10n.syncConflictHere, style: muted),
          Text(here.isEmpty ? '—' : here, style: body),
          const SizedBox(height: 6),
          Text(l10n.syncConflictOther, style: muted),
          Text('${c.x ?? '—'}', style: body),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: () => _resolve(c, useOther: false),
                child: Text(l10n.syncConflictKeep),
              ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: () => _resolve(c, useOther: true),
                child: Text(l10n.syncConflictUseOther),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
    _loadConflicts();
    _loadPeopleThenFaces();
    _loadAlbums();
    _fillLocationFromMetadata();
  }

  /// Faces come after the people: whether to show them at all depends on
  /// whether anyone here is already named (see [_loadFoundFaces]).
  Future<void> _loadPeopleThenFaces() async {
    await _loadPeople();
    await _loadFoundFaces();
    await _loadNamedFaces();
  }

  @override
  void didUpdateWidget(_InfoPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // `resolvedPath` starts null for `photoManager` records and arrives
    // once `_MediaPage` finishes resolving it — reload when that happens.
    if (oldWidget.resolvedPath != widget.resolvedPath) {
      _load();
      // The path arrives after the panel is built for a camera-roll photo,
      // and there is nothing to cut a face out of until it does.
      _loadFoundFaces();
      _loadNamedFaces();
    }
    if (oldWidget.record.localId != widget.record.localId) {
      _description.text = widget.record.description;
      _conflicts = const [];
      _loadConflicts();
      _faces = const [];
      _faceRects = const [];
      _loadPeopleThenFaces();
      _loadAlbums();
      _fillLocationFromMetadata();
    }
  }

  /// Names the place from the photo's own GPS tag the first time it's
  /// opened, so Places populates itself. Only ever fills an empty field —
  /// see [PhotoLocationService], which is also where the "on view, not in
  /// bulk" reasoning lives.
  Future<void> _fillLocationFromMetadata() async {
    final record = widget.record;
    if (record.passcodeHash != null || record.isHidden) return;
    final existing = record.location;
    if (existing != null && existing.isNotEmpty) return;
    final resolve =
        widget.resolvePlaceName ??
        (AssetRecord r) => PhotoLocationService().placeNameFor(
          r,
          store: widget.assetRecordStore,
        );
    final name = await resolve(record);
    if (name == null || name.isEmpty || !mounted) return;
    // Raced by a hand-typed value while the geocoder was working: theirs wins.
    final current = widget.record.location;
    if (current != null && current.isNotEmpty) return;
    await widget.assetRecordStore.setLocation(record.localId, name);
    if (!mounted) return;
    widget.onRecordChanged(widget.record.withLocation(name));
  }

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  /// Face thumbnails waiting to be named. The crops themselves aren't
  /// stored — cutting them again costs one decode — but the boxes are, so
  /// a photo the analyze pass has already been over shows its faces the
  /// moment it opens, without looking again.
  List<Uint8List> _faces = const [];

  /// Where each of [_faces] sits in the photo, same order — what makes the
  /// tapped face become *that* person's picture rather than the whole
  /// group shot.
  /// Faces in this photo already given a name, with whose: shown so a
  /// wrong name can be put right, which a hidden face never could.
  List<({Uint8List crop, FaceRect rect, String personId})> _named = const [];
  Map<String, String> _namesById = const {};

  Future<void> _loadNamedFaces() async {
    final path = widget.resolvedPath;
    if (path == null) return;
    final Map<FaceRect, String> named;
    try {
      named = await _analysisStore.namedFacesIn(widget.record.localId);
    } catch (_) {
      return;
    }
    final rects = named.keys.toList();
    final crops = rects.isEmpty
        ? const <Uint8List>[]
        : await FaceCrops.of(path, rects);
    final names = {
      for (final p in await widget.personStore.listAll()) p.id: p.name,
    };
    if (!mounted) return;
    setState(() {
      _namesById = names;
      _named = [
        for (var i = 0; i < crops.length; i++)
          (crop: crops[i], rect: rects[i], personId: named[rects[i]]!),
      ];
    });
  }

  /// Faces, named and not, read again: after a name was given or taken.
  Future<void> _reloadFaces() async {
    setState(() {
      _faces = const [];
      _faceRects = const [];
    });
    await _loadPeople();
    await _loadFoundFaces();
    await _loadNamedFaces();
  }

  /// Takes [personId]'s name off this photo's face, and the photo off them
  /// if the face is what put it there. [byHand]: untagged outright.
  Future<void> _unname(String personId, {bool byHand = false}) async {
    try {
      await _analysisStore.forgetPersonOn(personId, [widget.record.localId]);
    } catch (_) {}
    if (byHand) {
      await widget.personStore.removeAsset(personId, widget.record.localId);
    } else {
      await widget.personStore.removeFaceTags(personId, [
        widget.record.localId,
      ]);
    }
  }

  Future<void> _fixNamedFace(int index) async {
    final l10n = AppLocalizations.of(context)!;
    final face = _named[index];
    final name = _namesById[face.personId] ?? '?';
    final action = await showCupertinoModalPopup<String>(
      context: context,
      builder: (sheet) => CupertinoActionSheet(
        title: Text(name),
        actions: [
          CupertinoActionSheetAction(
            key: const ValueKey('faceOpenPerson'),
            onPressed: () => Navigator.of(sheet).pop('open'),
            child: Text(l10n.detailFaceOpenPerson),
          ),
          CupertinoActionSheetAction(
            key: const ValueKey('faceChangePerson'),
            onPressed: () => Navigator.of(sheet).pop('change'),
            child: Text(l10n.detailFaceChangePerson),
          ),
          CupertinoActionSheetAction(
            key: const ValueKey('faceNotThem'),
            isDestructiveAction: true,
            onPressed: () => Navigator.of(sheet).pop('not'),
            child: Text(l10n.detailFaceNotThem(name)),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheet).pop(),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'open') {
      final person = _people.where((p) => p.id == face.personId).firstOrNull;
      if (person != null) await _openPerson(person);
      return;
    }
    Person? into;
    if (action == 'change') {
      into = await _pickForFace();
      if (into == null || !mounted) return;
    }
    await _unname(face.personId);
    if (into != null) {
      await widget.personStore.addAssets(
        into.id,
        [widget.record.localId],
        fillAvatar: widget.record.isVisibleInLibrary,
        viaFace: true,
      );
      if (widget.record.isVisibleInLibrary) {
        await _faceIdentity.remember(
          record: widget.record,
          face: face.rect,
          personId: into.id,
        );
      }
    }
    if (mounted) await _reloadFaces();
  }

  List<FaceRect> _faceRects = const [];

  late final AiAnalysisStore _analysisStore = AiAnalysisStore();

  /// Remembers which face is whose once it's named.
  late final FaceIdentityService _faceIdentity = FaceIdentityService(
    analysisStore: _analysisStore,
  );

  /// [faces] minus those already named here: asking again about a face
  /// that's somebody is asking a settled question.
  Future<List<FaceRect>> _unnamed(List<FaceRect> faces) async {
    try {
      final named = await _analysisStore.namedFacesIn(widget.record.localId);
      return [
        for (final f in faces)
          if (!named.containsKey(f)) f,
      ];
    } catch (_) {
      return faces;
    }
  }

  /// The faces stored for this photo (from the face import) that nobody
  /// is named on yet, cut out to be named.
  Future<void> _loadFoundFaces() async {
    final path = widget.resolvedPath;
    // Named faces are left out below, so anyone tagged here with a named
    // face isn't asked about again; the rest still are.
    if (path == null || _faces.isNotEmpty) return;
    final List<FaceRect> stored;
    try {
      stored = await _analysisStore.facesFor(widget.record.localId);
    } catch (_) {
      // No analysis database (a widget test, a fresh install) — the button
      // is the fallback, same as for a photo never scanned.
      return;
    }
    final open = await _unnamed(stored);
    if (open.isEmpty || !mounted) return;
    final crops = await FaceCrops.of(path, open);
    if (crops.isEmpty || !mounted) return;
    setState(() {
      _faces = crops;
      _faceRects = open.take(crops.length).toList();
    });
  }

  /// A named face: its name under it in blue; a tap to put it right.
  Widget _namedFaceTile(int i) {
    final face = _named[i];
    return GestureDetector(
      key: ValueKey('namedFace-$i'),
      onTap: () => _fixNamedFace(i),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipOval(
            child: Image.memory(
              face.crop,
              width: 60,
              height: 60,
              fit: BoxFit.cover,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              _namesById[face.personId] ?? '?',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: CupertinoColors.activeBlue,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A face with a name on it is a person; until then it's a question.
  ///
  /// The face that was tapped becomes their picture, not the photo it came
  /// out of — a group shot would otherwise give everyone in it the same
  /// avatar, and whoever stood centre-frame would become the face of all of
  /// them.
  Future<void> _nameFace(int index) async {
    final person = await _pickForFace();
    if (person != null && !_people.any((p) => p.id == person.id)) {
      await widget.personStore.addAssets(
        person.id,
        [widget.record.localId],
        fillAvatar: widget.record.isVisibleInLibrary,
        viaFace: true,
      );
    }
    if (person != null && index < _faceRects.length) {
      final latest = await widget.personStore.getById(person.id);
      // Only when they haven't got one already, same as linking any photo,
      // and never from a hidden photo.
      if (latest != null &&
          latest.avatarFace == null &&
          widget.record.isVisibleInLibrary) {
        await widget.personStore.update(
          latest.copyWith(
            avatarLocalId: widget.record.localId,
            avatarFace: () => _faceRects[index],
          ),
        );
      }
      // A hidden photo's face is kept out of every face search.
      if (widget.record.isVisibleInLibrary) {
        await _faceIdentity.remember(
          record: widget.record,
          face: _faceRects[index],
          personId: person.id,
        );
      }
    }
    if (!mounted) return;
    if (person == null) return;
    // Named, so it stops being an open question.
    setState(() {
      _faces = [..._faces]..removeAt(index);
      _faceRects = [..._faceRects]..removeAt(index);
    });
    await _loadPeople();
  }

  /// Everyone, as a list to look down; typing is there but not forced.
  Future<Person?> _pickForFace() async {
    final l10n = AppLocalizations.of(context)!;
    final all = await widget.personStore.listAll();
    if (!mounted) return null;
    return showPersonPickerSheet(
      context: context,
      candidates: all,
      personStore: widget.personStore,
      title: l10n.detailPeopleTagPickerTitle,
      autofocus: false,
    );
  }

  /// Which albums this photo is in — shown as chips, tapped off to leave.
  List<Album> _albums = const [];

  Future<void> _loadAlbums() async {
    final store = widget.albumStore;
    if (store == null) return;
    final ids = await store.albumIdsContaining(widget.record.localId);
    final albums = [
      for (final album in await store.listAll())
        if (ids.contains(album.id)) album,
    ];
    if (!mounted) return;
    setState(() => _albums = albums);
  }

  /// Same picker as the library's, for the same reason: adding one photo to
  /// an album is the same decision as adding forty, and a photo you're
  /// already looking at is the likeliest one to want filed.
  Future<void> _addToAlbum() async {
    final l10n = AppLocalizations.of(context)!;
    final store = widget.albumStore;
    if (store == null) return;
    final albums = await store.listAll();
    if (!mounted) return;
    final album = await showSearchPickerSheetOf<Album>(
      context: context,
      title: l10n.albumAddToAction,
      options: albums.where((a) => !_albums.any((m) => m.id == a.id)).toList(),
      labelOf: (a) => a.name,
      emptyHint: l10n.albumsNewNamePlaceholder,
      createLabel: (query) =>
          query.isEmpty ? null : '${l10n.albumsNewTitle} "$query"',
      onCreate: (query) => store.upsert(id: store.newId(), name: query),
    );
    if (album == null) return;
    await store.addAssets(album.id, [widget.record.localId]);
    await _loadAlbums();
  }

  Future<void> _removeFromAlbum(Album album) async {
    final store = widget.albumStore;
    if (store == null) return;
    await store.removeAsset(album.id, widget.record.localId);
    await _loadAlbums();
  }

  Future<void> _loadPeople() async {
    final people = await widget.personStore.peopleFor(widget.record.localId);
    if (!mounted) return;
    setState(() => _people = people);
  }

  Future<List<DateGuess>> _dateGuesses() async {
    final l10n = AppLocalizations.of(context)!;
    final record = widget.record;
    return [
      if (originalFileName(record) case final name?)
        if (dateInFileName(name) case final at?)
          (label: l10n.dateGuessFileName, date: at),
      if (await _cameraDate() case final at?)
        (label: l10n.dateGuessCamera, date: at),
    ];
  }

  Future<void> _saveDate(DateTime picked) async {
    final record = widget.record;
    await setCreatedAtEverywhere(widget.assetRecordStore, {record: picked});
    if (mounted) widget.onRecordChanged(record.withCreatedAt(picked));
  }

  /// The camera's own date from the file's EXIF, where it's on the phone.
  /// Its head only: the date sits in the first few hundred kilobytes.
  Future<DateTime?> _cameraDate() async {
    final path = widget.resolvedPath;
    if (path == null || widget.record.isVideo) return null;
    try {
      final file = await File(path).open();
      try {
        return stillCaptureDate(await file.read(512 * 1024));
      } finally {
        await file.close();
      }
    } catch (_) {
      return null;
    }
  }

  /// Same "search existing, or type to create" drop-down used for education/
  /// job titles and relationship organizations — fuzzy-matches locations
  /// already used on other photos, no separate "create" affordance needed.
  /// Opens where the photo was taken, on the map, from its own GPS tag —
  /// not from the place name, which is a label someone may have typed.
  ///
  /// A `geo:` URL would let the phone pick its own map app, which sounds
  /// better and isn't: iOS has no handler for it, so it silently fails.
  /// The https form opens Google Maps where it's installed and the
  /// browser where it isn't, which is a working answer either way.
  Future<void> _openOnMap() async {
    final record = widget.record;
    final latitude = record.latitude;
    final longitude = record.longitude;
    if (latitude == null || longitude == null) return;
    final url = Uri.parse(
      'https://www.google.com/maps/search/?api=1'
      '&query=$latitude,$longitude',
    );
    try {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      // No browser, no map, no handler. Nothing was lost — the
      // coordinates are still on the row above.
    }
  }

  Future<void> _editLocation() async {
    final l10n = AppLocalizations.of(context)!;
    final options = await widget.assetRecordStore.allLocations();
    if (!mounted) return;
    final value = await showSearchPickerSheet(
      context: context,
      title: l10n.detailInfoLocation,
      options: options,
      selected: widget.record.location,
      clearLabel: widget.record.location == null
          ? null
          : l10n.detailInfoNoLocation,
    );
    if (value == null) return;
    final normalized = value.trim().isEmpty ? null : value.trim();
    await widget.assetRecordStore.setLocation(
      widget.record.localId,
      normalized,
    );
    widget.onRecordChanged(widget.record.withLocation(normalized));
  }

  void _saveDescription(String value) {
    widget.assetRecordStore.setDescription(widget.record.localId, value);
    widget.onRecordChanged(widget.record.withDescription(value));
  }

  /// Fuzzy search-or-create, scoped to tags already used on other photos
  /// and not already on this one.
  Future<void> _addTag() async {
    final l10n = AppLocalizations.of(context)!;
    final allTags = await widget.assetRecordStore.allTags();
    final options = allTags.difference(widget.record.tags.toSet());
    if (!mounted) return;
    final tag = await showSearchPickerSheet(
      context: context,
      title: l10n.detailTagsHeader,
      options: options,
    );
    if (tag == null || tag.isEmpty || widget.record.tags.contains(tag)) return;
    final updated = [...widget.record.tags, tag];
    await widget.assetRecordStore.setTags(widget.record.localId, updated);
    widget.onRecordChanged(widget.record.withTags(updated));
  }

  Future<void> _removeTag(String tag) async {
    final updated = widget.record.tags.where((t) => t != tag).toList();
    await widget.assetRecordStore.setTags(widget.record.localId, updated);
    widget.onRecordChanged(widget.record.withTags(updated));
  }

  /// Returns whoever was picked or created, so a caller that knows *which*
  /// face this was can finish the job.
  Future<Person?> _addPerson() async {
    final l10n = AppLocalizations.of(context)!;
    final allPeople = await widget.personStore.listAll();
    final taggedIds = _people.map((p) => p.id).toSet();
    final candidates = allPeople
        .where((p) => !taggedIds.contains(p.id))
        .toList();
    if (!mounted) return null;
    final picked = await showPersonPickerSheet(
      context: context,
      candidates: candidates,
      personStore: widget.personStore,
      title: l10n.detailPeopleTagPickerTitle,
    );
    if (picked == null) return null;
    await widget.personStore.addAssets(picked.id, [
      widget.record.localId,
    ], fillAvatar: widget.record.isVisibleInLibrary);
    await _loadPeople();
    return picked;
  }

  /// Untagged, and their face here unnamed with it: a face left named
  /// would go on teaching recognition who they aren't.
  Future<void> _removePerson(Person person) async {
    await _unname(person.id, byHand: true);
    await _reloadFaces();
  }

  Future<void> _openPerson(Person person) async {
    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PersonPageScreen(
          person: person,
          personStore: widget.personStore,
          assetRecordStore: widget.assetRecordStore,
        ),
      ),
    );
    await _loadPeople();
  }

  Future<void> _load() async {
    // Pixel size comes off the library entry at scan time; decoding a
    // full-size original just to print "5857 × 3905" is only the fallback
    // for a manually-added file the scan never saw.
    final stored = widget.record;
    if (stored.width != null && stored.height != null) {
      setState(() {
        _width = stored.width;
        _height = stored.height;
      });
    }
    final path = widget.resolvedPath;
    if (path == null) return;
    final file = File(path);
    int? bytes, width, height;
    try {
      bytes = (await file.stat()).size;
    } catch (_) {}
    if (!widget.record.isVideo && _width == null) {
      try {
        final size = await encodedImageSize(await file.readAsBytes());
        width = size?.width.toInt();
        height = size?.height.toInt();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _width = width ?? _width;
      _height = height ?? _height;
    });
  }

  String _statusLabel(AppLocalizations l10n, UploadStatus status) =>
      switch (status) {
        UploadStatus.pending => l10n.libraryStatusPending,
        UploadStatus.uploading => l10n.libraryStatusUploading,
        UploadStatus.uploaded => l10n.libraryStatusUploaded,
        UploadStatus.failed => l10n.libraryStatusFailed,
      };

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB'];
    var value = bytes / 1024;
    var i = 0;
    while (value >= 1024 && i < units.length - 1) {
      value /= 1024;
      i++;
    }
    return '${value.toStringAsFixed(1)} ${units[i]}';
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _headerIcon(
    IconData icon,
    String label,
    VoidCallback onTap,
    Key key, {
    Color color = CupertinoColors.white,
  }) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        key: key,
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: const BoxDecoration(
            color: Color(0xFF2C2C2E),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 19, color: color),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final record = widget.record;
    final path = widget.resolvedPath;
    final format = path != null && p.extension(path).isNotEmpty
        ? p.extension(path).substring(1).toUpperCase()
        : null;
    final duration = widget.videoController?.value.duration;

    return Container(
      color: _screenBackground,
      // Room under the panel for the keyboard, so a focused field can be
      // scrolled clear of it rather than the whole page being shoved up.
      padding: EdgeInsets.fromLTRB(
        20,
        8,
        20,
        40 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 5,
              margin: const EdgeInsets.only(bottom: 20),
              decoration: BoxDecoration(
                color: CupertinoColors.systemGrey,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
          IgnorePointer(
            ignoring: widget.standIn,
            child: Row(
              children: [
                Expanded(
                  child: InlineDateRow(
                    at: record.createdAt,
                    onChanged: _saveDate,
                    loadGuesses: _dateGuesses,
                  ),
                ),
                _headerIcon(
                  CupertinoIcons.pencil,
                  l10n.detailEditButton,
                  widget.onEdit,
                  const ValueKey('detailEditButton'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // A cloud-only photo's one real action, and the first thing in
          // the panel because it is the answer to the note on the picture
          // above it. It used to float over the photo itself, which put a
          // blue pill across the bottom third of every cloud-only
          // photo — over the picture it was offering to improve.
          if (widget.cloudOnly)
            CupertinoListSection.insetGrouped(
              margin: const EdgeInsets.only(bottom: 16),
              backgroundColor: _screenBackground,
              decoration: const BoxDecoration(
                color: Color(0xFF2C2C2E),
                borderRadius: BorderRadius.all(Radius.circular(10)),
              ),
              children: [
                CupertinoListTile(
                  onTap: widget.restoring ? null : widget.onRestoreOriginal,
                  leading: const Icon(
                    CupertinoIcons.cloud_download,
                    color: CupertinoColors.activeBlue,
                  ),
                  title: Text(
                    widget.restoring
                        ? l10n.detailRestoringOriginal
                        : l10n.detailRestoreOriginal,
                    style: TextStyle(
                      color: widget.restoring
                          ? CupertinoColors.systemGrey
                          : CupertinoColors.activeBlue,
                    ),
                  ),
                  subtitle: Text(l10n.detailCloudOnlyNote),
                  trailing: widget.restoring
                      ? const CupertinoActivityIndicator()
                      : const CupertinoListTileChevron(),
                ),
              ],
            ),
          CupertinoListSection.insetGrouped(
            margin: EdgeInsets.zero,
            backgroundColor: _screenBackground,
            decoration: const BoxDecoration(
              color: Color(0xFF2C2C2E),
              borderRadius: BorderRadius.all(Radius.circular(10)),
            ),
            children: [
              CupertinoListTile(
                title: Text(l10n.detailInfoLocation),
                additionalInfo: Text(
                  record.location ?? l10n.detailInfoNoLocation,
                ),
                // Only where the photo actually carries coordinates. A
                // place *name* can be typed in by hand and means nothing
                // to a map; a pin that opens the wrong street is worse
                // than no pin.
                trailing: record.latitude == null || record.longitude == null
                    ? null
                    : CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(44, 44),
                        onPressed: _openOnMap,
                        child: const Icon(
                          CupertinoIcons.map_pin_ellipse,
                          size: 20,
                          color: CupertinoColors.activeBlue,
                        ),
                      ),
                onTap: widget.standIn ? null : _editLocation,
              ),
              if (path != null)
                CupertinoListTile(
                  key: const ValueKey('detailFileName'),
                  title: Text(l10n.detailInfoFileName),
                  additionalInfo: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(p.basename(path), textAlign: TextAlign.end),
                  ),
                ),
              if (_width != null && _height != null)
                CupertinoListTile(
                  title: Text(l10n.detailInfoDimensions),
                  additionalInfo: Text('$_width × $_height'),
                ),
              if (duration != null)
                CupertinoListTile(
                  title: Text(l10n.detailInfoDuration),
                  additionalInfo: Text(_formatDuration(duration)),
                ),
              if (_bytes != null)
                CupertinoListTile(
                  title: Text(l10n.detailInfoFileSize),
                  additionalInfo: Text(_formatBytes(_bytes!)),
                ),
              if (format != null)
                CupertinoListTile(
                  title: Text(l10n.detailInfoFormat),
                  additionalInfo: Text(format),
                ),
              CupertinoListTile(
                title: Text(l10n.detailInfoStatus),
                additionalInfo: Text(
                  [
                    _statusLabel(
                      l10n,
                      record.stateOf(DerivativeKind.original).status,
                    ),
                    // The tile's line counts the motion half; so does this.
                    if (record.isLivePhoto &&
                        record.stateOf(DerivativeKind.livePhoto).status !=
                            UploadStatus.uploaded)
                      '${l10n.detailLivePhotoBadge}: ${_statusLabel(l10n, record.stateOf(DerivativeKind.livePhoto).status)}',
                  ].join(' · '),
                ),
              ),
              if (_bucketKey(record) case final key?)
                CupertinoListTile(
                  key: const ValueKey('detail-info-bucket'),
                  title: Text(l10n.detailInfoBucketLocation),
                  additionalInfo: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 190),
                    child: Text(
                      key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () =>
                      showObjectInBucketBrowser(context, objectKey: key),
                ),
            ],
          ),
          if (!widget.standIn) ...[
            const SizedBox(height: 16),
            for (final c in _conflicts) _conflictCard(l10n, c),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: const BoxDecoration(
                color: Color(0xFF2C2C2E),
                borderRadius: BorderRadius.all(Radius.circular(10)),
              ),
              child: CupertinoTextField.borderless(
                controller: _description,
                maxLines: null,
                // A tap anywhere else on the page puts the keyboard away.
                // Without this the field keeps focus until something else
                // takes it, and on a page that is mostly photo there is
                // usually nothing else to take it.
                onTapOutside: (_) =>
                    FocusManager.instance.primaryFocus?.unfocus(),
                placeholder: l10n.detailDescriptionPlaceholder,
                placeholderStyle: const TextStyle(
                  color: CupertinoColors.systemGrey,
                ),
                style: const TextStyle(color: CupertinoColors.white),
                padding: EdgeInsets.zero,
                onChanged: _saveDescription,
              ),
            ),
            // A link in the caption (where a photo shared from Safari keeps
            // its page) opens in the browser; the field itself only edits.
            ValueListenableBuilder(
              valueListenable: _description,
              builder: (_, value, _) => LinkList(value.text),
            ),
            const SizedBox(height: 20),
            const SizedBox(height: 24),
            _SectionHeader(title: l10n.detailTagsHeader, onAdd: _addTag),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final tag in record.tags)
                  _Chip(label: tag, onRemove: () => _removeTag(tag)),
              ],
            ),
            const SizedBox(height: 24),
            _SectionHeader(title: l10n.detailPeopleHeader, onAdd: _addPerson),
            if (_faces.isNotEmpty || _named.isNotEmpty) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 8),
                child: Text(
                  l10n.detailFacesHint,
                  style: const TextStyle(
                    fontSize: 11,
                    color: CupertinoColors.systemGrey,
                  ),
                ),
              ),
              SizedBox(
                // 60 for the crop, the rest for a named face's name.
                height: 80,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _faces.length + _named.length,
                  separatorBuilder: (context, i) => const SizedBox(width: 10),
                  itemBuilder: (context, i) => i >= _faces.length
                      ? _namedFaceTile(i - _faces.length)
                      : GestureDetector(
                          onTap: () => _nameFace(i),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ClipOval(
                                child: Image.memory(
                                  _faces[i],
                                  width: 60,
                                  height: 60,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
              ),
            ],

            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                // A face named above already shows them; tap it to open or fix.
                for (final person in _people)
                  if (!_named.any((f) => f.personId == person.id))
                    _PersonChip(
                      person: person,
                      assetRecordStore: widget.assetRecordStore,
                      onTap: () => _openPerson(person),
                      onRemove: () => _removePerson(person),
                    ),
              ],
            ),
            // Below the people, apart from their remove buttons: a tap meant
            // for one shouldn't land on the other.
            const SizedBox(height: 14),
            // Only where the caller brought an album store: opened from a
            // person's page there's nothing to file into.
            // Albums are the owner's library's: not for someone else's photo.
            if (widget.albumStore != null && widget.record.isMine) ...[
              const SizedBox(height: 24),
              _SectionHeader(title: l10n.collectionsAlbums, onAdd: _addToAlbum),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final album in _albums)
                    _Chip(
                      label: album.name,
                      onRemove: () => _removeFromAlbum(album),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.onAdd});

  final String title;

  /// Absent for a section with nothing to add by hand.
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: CupertinoColors.white,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        if (onAdd != null)
          CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: onAdd,
            child: const Icon(
              CupertinoIcons.add_circled,
              color: CupertinoColors.systemGrey,
            ),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onRemove});

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: CupertinoColors.darkBackgroundGray,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(color: CupertinoColors.white, fontSize: 13),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: onRemove,
            child: const Icon(
              CupertinoIcons.xmark_circle_fill,
              size: 16,
              color: CupertinoColors.systemGrey,
            ),
          ),
        ],
      ),
    );
  }
}

class _PersonChip extends StatelessWidget {
  const _PersonChip({
    required this.person,
    required this.assetRecordStore,
    required this.onTap,
    required this.onRemove,
  });

  final Person person;
  final AssetRecordStore assetRecordStore;

  /// Opens this person's page — the little x (a separate, smaller tap
  /// target layered on top) still just untags them.
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              PersonAvatar(
                assetRecordStore: assetRecordStore,
                localId: person.avatarLocalId,
                face: person.avatarFace,
                size: 56,
              ),
              Positioned(
                right: -4,
                top: -4,
                child: GestureDetector(
                  onTap: onRemove,
                  child: const Icon(
                    CupertinoIcons.xmark_circle_fill,
                    size: 18,
                    color: CupertinoColors.systemGrey,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: 64,
            child: Text(
              person.name,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: CupertinoColors.white,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
