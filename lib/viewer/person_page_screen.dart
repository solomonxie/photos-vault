import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/rendering.dart';

import '../l10n/app_localizations.dart';
import '../photos/library_metadata.dart';
import '../photos/person.dart';
import '../photos/ai_analysis_store.dart';
import '../photos/face_identity.dart';
import '../photos/person_placement.dart';
import '../photos/person_store.dart';
import '../photos/asset_removal.dart';
import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';
import '../vault/people_album_keys.dart';
import 'asset_grid_view.dart';
import 'back_swipe_edge.dart';
import 'asset_picker_screen.dart';
import 'delete_confirmation.dart';
import 'detail_screen.dart';
import 'duplicate_photos.dart';
import 'person_avatar.dart';
import 'person_picker_sheet.dart';
import 'person_profile_screen.dart';
import 'private_album_gate.dart';
import 'profile_summary.dart' show profileFacts;
import 'private_album_screen.dart' show PrivateAlbumScreen;
import 'select_all.dart';
import 'select_sweep.dart';
import 'zoom_page_route.dart';

/// One person's page: avatar, name (the whole name line opens the full
/// editable profile), and their tagged photos. See DESIGN.md's "People
/// profiles" section and IMPLEMENTATION_PLAN.md T7.3.
class PersonPageScreen extends StatefulWidget {
  /// The name-and-chevron line, which opens the profile.
  static const nameLineKey = Key('personNameLine');

  const PersonPageScreen({
    super.key,
    required this.person,
    required this.personStore,
    required this.assetRecordStore,
    this.aiAnalysisStore,
    this.faceIdentity,
  });

  final Person person;
  final PersonStore personStore;
  final AssetRecordStore assetRecordStore;

  /// Where a confirmed face is looked up when picking a profile photo.
  /// Absent, one is opened on demand — see [faceOfPersonIn].
  final AiAnalysisStore? aiAnalysisStore;

  /// The library's own, so Find More shares its database and matcher;
  /// absent, one is made for the page.
  final FaceIdentityService? faceIdentity;

  @override
  State<PersonPageScreen> createState() => _PersonPageScreenState();
}

class _PersonPageScreenState extends State<PersonPageScreen> {
  late Person _person = widget.person;
  List<AssetRecord> _records = const [];

  /// Age, current job, city — under the name, from the open set only.
  List<String> _facts = const [];

  late final _placement = PersonPlacement(
    records: widget.assetRecordStore,
    people: widget.personStore,
  );

  /// This page is the owner's: their photos are the main library.
  bool _isOwner = false;

  @override
  void initState() {
    super.initState();
    _reload();
    _placement.isOwner(_person.id).then((yes) {
      if (mounted && yes) setState(() => _isOwner = true);
    });
  }

  @override
  void dispose() {
    _picked.dispose();
    super.dispose();
  }

  /// Select mode is on; [_picked] is what the bar acts on.
  bool _selecting = false;
  final _picked = ValueNotifier<Set<String>>(const {});
  final _sweep = SelectSweep<String>();

  /// Hold selects, as in Photos; dragging on from there sweeps a range.
  void _startSelecting(AssetRecord record) {
    setState(() => _selecting = true);
    _picked.value = {..._picked.value, record.localId};
    _sweep.begin(record.localId, base: _picked.value);
  }

  void _endSelecting() => setState(() {
    _selecting = false;
    _picked.value = const {};
  });

  void _toggleSelected(AssetRecord record) {
    final next = {..._picked.value};
    if (!next.remove(record.localId)) next.add(record.localId);
    _picked.value = next;
  }

  void _onSelectDragUpdate(Offset globalPosition) {
    final record = _recordUnder(globalPosition);
    if (record == null) return;
    final next = _sweep.over(
      record.localId,
      _picked.value,
      () => [for (final r in _records) r.localId],
    );
    if (next != null) _picked.value = next;
  }

  /// The tile under the finger: each carries its record in a `MetaData`
  /// (see `AssetTile`).
  AssetRecord? _recordUnder(Offset globalPosition) {
    final view = View.maybeOf(context);
    if (view == null) return null;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, globalPosition, view.viewId);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is AssetRecord) {
        return target.metaData as AssetRecord;
      }
    }
    return null;
  }

  List<AssetRecord> get _selectedRecords {
    final ids = _picked.value;
    return [
      for (final r in _records)
        if (ids.contains(r.localId)) r,
    ];
  }

  /// Into this person's own hidden folder, not a general one: the code
  /// typed is turned into theirs ([personAlbumCode]).
  Future<void> _hideSelected() async {
    final records = _selectedRecords;
    if (records.isEmpty) return;
    final hidden = await hideIntoPrivateAlbum(
      context,
      assetRecordStore: widget.assetRecordStore,
      records: records,
      codeFor: (digits) => personAlbumCode(_person.id, digits),
      onSettled: () {
        if (mounted) _reload();
      },
    );
    if (!mounted) return;
    if (hidden) _endSelecting();
    await _reload();
  }

  Future<void> _duplicateSelected() async {
    final copies = await copyRecords(
      _selectedRecords,
      store: widget.assetRecordStore,
      personStore: widget.personStore,
    );
    if (!mounted) return;
    if (copies.created.isNotEmpty) _endSelecting();
    await _reload();
    if (mounted) showSkippedCopies(context, copies.skipped);
  }

  /// The originals stay; only the copies go into the person's hidden folder.
  Future<void> _hideDuplicateSelected() async {
    final copies = await copyRecords(
      _selectedRecords,
      store: widget.assetRecordStore,
      personStore: widget.personStore,
    );
    if (!mounted) return;
    if (copies.created.isNotEmpty) {
      final hidden = await hideIntoPrivateAlbum(
        context,
        assetRecordStore: widget.assetRecordStore,
        records: copies.created,
        codeFor: (digits) => personAlbumCode(_person.id, digits),
        onSettled: () {
          if (mounted) _reload();
        },
      );
      if (!hidden) {
        await widget.assetRecordStore.removeMany([
          for (final c in copies.created) c.localId,
        ]);
      }
      if (hidden && mounted) _endSelecting();
      await _reload();
    }
    if (mounted) showSkippedCopies(context, copies.skipped);
  }

  /// To someone else: off this person, onto them, faces and all.
  Future<void> _moveSelected() async {
    final l10n = AppLocalizations.of(context)!;
    final ids = _picked.value.toList();
    if (ids.isEmpty) return;
    final others = [
      for (final p in await widget.personStore.listAll())
        if (p.id != _person.id) p,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (!mounted) return;
    final to = await showPersonPickerSheet(
      context: context,
      candidates: others,
      personStore: widget.personStore,
      title: l10n.personMoveTo,
      autofocus: false,
    );
    if (to == null || to.id == _person.id) return;
    await widget.personStore.addAssets(to.id, ids);
    await widget.personStore.removeAssets(_person.id, ids);
    // Photos that were theirs go with them: the new person's now.
    await _placement.giveTo(to.id, [
      for (final r in _selectedRecords)
        if (r.ownerId == _person.id) r.localId,
    ]);
    try {
      await _identity.analysisStore.movePersonOn(_person.id, to.id, ids);
    } catch (_) {}
    _endSelecting();
    await _reload();
  }

  Future<void> _removeSelected() async {
    final ids = _picked.value.toList();
    if (ids.isEmpty) return;
    await widget.personStore.removeAssets(_person.id, ids);
    await _identity.unrememberPhotos(_person.id, ids);
    _endSelecting();
    await _reload();
  }

  /// Into the main library: out of Archive, and no longer only theirs —
  /// back in Photos too, which mirrors the main library.
  Future<void> _toLibrarySelected() async {
    final records = _selectedRecords;
    await _placement.toLibrary([
      for (final r in records)
        if (!r.isMine) r.localId,
    ]);
    await widget.assetRecordStore.setArchived([
      for (final r in records)
        if (r.isArchived && r.isMine) r.localId,
    ], false);
    _endSelecting();
    await _reload();
  }

  /// The other way: into this person's own library — off the main one and
  /// out of Photos.
  Future<void> _toTheirLibrarySelected() async {
    final ids = [
      for (final r in _selectedRecords)
        if (r.ownerId != _person.id) r.localId,
    ];
    await _placement.keepFor(_person.id, ids);
    _endSelecting();
    await _reload();
  }

  /// Any picked one still in the main library: the bar offers moving it to
  /// their library.
  /// Never on the owner's page, whose own library the main one is.
  bool get _pickedInLibrary =>
      !_isOwner && _selectedRecords.any((r) => r.ownerId != _person.id);

  /// For good, not to Recently Deleted: from this phone, Photos and every
  /// bucket, after one confirmation.
  Future<void> _deleteSelected() async {
    final records = _selectedRecords;
    if (records.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    final yes = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (sheet) => CupertinoActionSheet(
        title: Text(l10n.libraryDeletePermanentlyTitle),
        message: Text(l10n.personDeletePermanentlyBody(records.length)),
        actions: [
          CupertinoActionSheetAction(
            key: const ValueKey('personDeleteConfirm'),
            isDestructiveAction: true,
            onPressed: () => Navigator.of(sheet).pop(true),
            child: Text(l10n.selectionDeleteAction(records.length)),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheet).pop(false),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    if (yes != true || !mounted) return;
    final gone = await _removal.deleteManyPermanently(records);
    if (!mounted) return;
    _picked.value = {
      for (final id in _picked.value)
        if (!gone.contains(id)) id,
    };
    if (_picked.value.isEmpty) _endSelecting();
    await _reload();
  }

  Future<void> _favoriteSelected() async {
    final records = _selectedRecords;
    final value = !records.every((r) => r.isFavorite);
    for (final r in records) {
      if (r.isFavorite != value) {
        await setFavoriteEverywhere(widget.assetRecordStore, r, value);
      }
    }
    _endSelecting();
    await _reload();
  }

  Future<void> _reload() async {
    // Who they own and who they're in: two different things, one page.
    final tagged = await widget.personStore.localIdsIn(_person.id);
    // From the library's cache: no rows, no file checks.
    final all = await widget.assetRecordStore.listAll();
    final ids = {
      ...tagged,
      for (final r in all)
        if (r.ownerId == _person.id) r.localId,
    };
    final members = await widget.assetRecordStore.listOf(ids);
    if (!mounted) return;
    setState(
      () => _records = [
        for (final r in members)
          if (r.isVisibleInLibrary) r,
      ],
    );
    await _loadFacts();
  }

  Future<void> _loadFacts() async {
    final store = widget.personStore;
    final detail = await store.detailFor(_person.id);
    final jobs = await store.historyFor(_person.id, HistoryCategory.job);
    final places = await store.locationsFor(_person.id);
    if (!mounted) return;
    setState(
      () => _facts = profileFacts(
        AppLocalizations.of(context)!,
        detail: detail,
        jobs: jobs,
        locations: places,
      ),
    );
  }

  Future<void> _openProfile() async {
    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (profile) => PersonProfileScreen(
          person: _person,
          personStore: widget.personStore,
          assetRecordStore: widget.assetRecordStore,
          onOpenPhotos: () => Navigator.of(profile).pop(),
        ),
      ),
    );
    if (!mounted) return;
    // The profile screen persists edits as they're made rather than
    // returning a value — re-fetch, and if it deleted the person, pop this
    // page too (nothing left here to show).
    final refreshed = await widget.personStore.getById(_person.id);
    if (refreshed == null) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    setState(() => _person = refreshed);
    await _reload();
  }

  Future<void> _addPhotos() async {
    final l10n = AppLocalizations.of(context)!;
    final picked = await Navigator.of(context).push<List<AssetRecord>>(
      CupertinoPageRoute(
        builder: (_) => AssetPickerScreen(
          title: l10n.personPageAddPhotos,
          assetRecordStore: widget.assetRecordStore,
          mineOnly: true,
          excludeIds: _records.map((r) => r.localId).toSet(),
        ),
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final ids = [for (final r in picked) r.localId];
    final onlyHere = _isOwner ? false : await _askOnlyHere(l10n, ids.length);
    if (onlyHere == null) return;
    if (onlyHere) {
      await _placement.keepFor(_person.id, ids);
    } else {
      await widget.personStore.addAssets(_person.id, ids);
    }
    // Linking a photo is also where somebody with no picture gets one, and
    // the store does that itself — read back rather than second-guess it.
    final refreshed = await widget.personStore.getById(_person.id);
    if (refreshed != null) _person = refreshed;
    await _reload();
  }

  /// Moved onto this page only (true), or linked and left in the library
  /// too (false); null, cancelled.
  Future<bool?> _askOnlyHere(AppLocalizations l10n, int count) =>
      showCupertinoModalPopup<bool>(
        context: context,
        builder: (sheet) => CupertinoActionSheet(
          title: Text(l10n.personAddHowTitle(count)),
          message: Text(l10n.personAddHowBody(_person.name)),
          actions: [
            CupertinoActionSheetAction(
              key: const ValueKey('personAddToTheirLibrary'),
              onPressed: () => Navigator.of(sheet).pop(true),
              child: Text(l10n.personMoveToTheirLibrary(_person.name)),
            ),
            CupertinoActionSheetAction(
              key: const ValueKey('personAddReference'),
              onPressed: () => Navigator.of(sheet).pop(false),
              child: Text(l10n.personAddReference),
            ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(sheet).pop(),
            child: Text(l10n.actionCancel),
          ),
        ),
      );

  /// Their picture, cropped to nothing in particular: a photo picked whole
  /// carries no face box, so any one left over from a face tapped in a
  /// different photo has to go with it.
  /// Their face in that photo, not the whole photo. It used to write
  /// `avatarFace: null` outright, so picking a picture of two people on a
  /// beach made the beach their portrait.
  Future<void> _setProfilePhoto(AssetRecord record) async {
    final face = await faceOfPersonIn(
      record.localId,
      _person.id,
      analysisStore: widget.aiAnalysisStore,
    );
    await widget.personStore.update(
      _person.copyWith(avatarLocalId: record.localId, avatarFace: () => face),
    );
    // Read back rather than trusting the copy in hand: if the write
    // didn't land, the header should show that instead of the value we
    // hoped for.
    final saved = await widget.personStore.getById(_person.id);
    if (!mounted || saved == null) return;
    setState(() => _person = saved);
  }

  late final FaceIdentityService _identity =
      widget.faceIdentity ??
      FaceIdentityService(
        analysisStore: widget.aiAnalysisStore ?? AiAnalysisStore(),
      );

  /// Deleting is the same decision on every screen: keep the cloud copy
  /// and free the space, or bin it. See `../photos/asset_removal.dart`.
  late final AssetRemoval _removal = AssetRemoval(
    store: widget.assetRecordStore,
  );

  Future<bool> _delete(AssetRecord record) async {
    final outcome = await deleteAsset(
      context,
      record: record,
      removal: _removal,
    );
    await _reload();
    return outcome.leftTheList;
  }

  Future<void> _toggleFavorite(AssetRecord record) async {
    await setFavoriteEverywhere(
      widget.assetRecordStore,
      record,
      !record.isFavorite,
    );
    await _reload();
  }

  Future<void> _open(AssetRecord record) async {
    await Navigator.of(context).push(
      ZoomPageRoute(
        builder: (_) => DetailScreen(
          records: _records,
          initialIndex: _records.indexOf(record),
          onDelete: _delete,
          onToggleFavorite: _toggleFavorite,
          assetRecordStore: widget.assetRecordStore,
          personStore: widget.personStore,
        ),
      ),
    );
    // A date edited in there moves the photo.
    await _reload();
  }

  /// This person's own hidden folder — see [personAlbumCode]. Photos go in
  /// by hand only, never by face recognition, and they show nowhere else.
  Future<void> _openHidden() => openPersonHidden(
    context,
    assetRecordStore: widget.assetRecordStore,
    personStore: widget.personStore,
    personId: _person.id,
    title: AppLocalizations.of(context)!.personPageHiddenTitle(_person.name),
    alsoOnUnlock: (digits, keys) => keepPeopleAlbums(
      records: widget.assetRecordStore,
      people: widget.personStore,
      keys: keys,
      digits: digits,
    ).then((_) => PrivateAlbumScreen.hiddenBackup?.run()),
  );

  Widget _addPhotosButton(AppLocalizations l10n) => CupertinoButton(
    key: const ValueKey('personPageAddPhotos'),
    onPressed: _addPhotos,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(CupertinoIcons.plus_circle),
        const SizedBox(width: 6),
        Text(l10n.personPageAddPhotos),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: Text(_person.name),
        leading: _selecting
            ? ValueListenableBuilder(
                valueListenable: _picked,
                builder: (context, picked, _) => SelectAllButton(
                  total: _records.length,
                  selectedCount: picked.length,
                  onSelectNext: () =>
                      _picked.value = {for (final r in _records) r.localId},
                  onDeselectAll: () => _picked.value = const {},
                ),
              )
            : null,
        trailing: _selecting
            ? SelectionDoneButton(
                key: const ValueKey('personSelectionDone'),
                onPressed: _endSelecting,
              )
            // A keypad, not a padlock — see the profile page.
            : CupertinoButton(
                key: const ValueKey('personPageHidden'),
                padding: EdgeInsets.zero,
                onPressed: _openHidden,
                child: const Icon(CupertinoIcons.number),
              ),
      ),
      child: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(child: _body(l10n)),
            if (_selecting)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ValueListenableBuilder(
                  valueListenable: _picked,
                  builder: (context, picked, _) => _PersonSelectionBar(
                    count: picked.length,
                    onHide: _hideSelected,
                    onHideDuplicate: _hideDuplicateSelected,
                    onDuplicate: _duplicateSelected,
                    onRemove: _removeSelected,
                    onFavorite: _favoriteSelected,
                    onToLibrary: _pickedInLibrary
                        ? _toTheirLibrarySelected
                        : _toLibrarySelected,
                    onlyHere: _pickedInLibrary,
                    name: _person.name,
                    onMove: _moveSelected,
                    onDelete: _deleteSelected,
                    onProfilePhoto: picked.length == 1
                        ? () async {
                            await _setProfilePhoto(
                              _records.firstWhere(
                                (r) => r.localId == picked.single,
                              ),
                            );
                            _endSelecting();
                          }
                        : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    return Column(
      children: [
        // The whole header opens the profile: a tap anywhere on it, or a
        // swipe up, with the avatar flying across.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _openProfile,
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < -300) _openProfile();
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              children: [
                Hero(
                  tag: personAvatarHeroTag(_person.id),
                  child: PersonAvatar.forPerson(
                    assetRecordStore: widget.assetRecordStore,
                    person: _person,
                    firstTaggedLocalId: _records.firstOrNull?.localId,
                    size: 88,
                  ),
                ),
                const SizedBox(height: 8),
                // The whole line, not the glyphs on it: a bare
                // `GestureDetector` around a min-width Row is only
                // hit-testable where something is painted.
                GestureDetector(
                  key: PersonPageScreen.nameLineKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: _openProfile,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            _person.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          CupertinoIcons.chevron_forward,
                          size: 18,
                          color: CupertinoColors.systemGrey,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_facts.isNotEmpty)
                  Text(
                    _facts.join(' · '),
                    key: const ValueKey('personPageFacts'),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      color: CupertinoColors.systemGrey,
                    ),
                  ),
                const SizedBox(height: 8),
                Container(
                  key: const ValueKey('personPageProfilePill'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: CupertinoColors.activeBlue.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        CupertinoIcons.person_crop_circle,
                        size: 15,
                        color: CupertinoColors.activeBlue,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        l10n.personPageOpenProfile,
                        style: const TextStyle(
                          fontSize: 13,
                          color: CupertinoColors.activeBlue,
                        ),
                      ),
                      const Icon(
                        CupertinoIcons.chevron_up,
                        size: 12,
                        color: CupertinoColors.activeBlue,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: _records.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        l10n.personPagePhotosEmpty,
                        style: const TextStyle(
                          color: CupertinoColors.systemGrey,
                        ),
                      ),
                      _addPhotosButton(l10n),
                    ],
                  ),
                )
              : BackSwipeEdge<AssetRecord>(
                  onTap: _selecting ? _toggleSelected : _open,
                  onLongPress: _startSelecting,
                  onLongPressMove: _onSelectDragUpdate,
                  onLongPressEnd: _sweep.end,
                  child: AssetGridView(
                    records: _records,
                    onTap: _selecting ? _toggleSelected : _open,
                    onLongPress: _startSelecting,
                    onSelectDragUpdate: _onSelectDragUpdate,
                    onSelectDragEnd: _sweep.end,
                    selection: _selecting ? _picked : null,
                    trailingSlivers: [
                      // Clear of the selection bar.
                      if (_selecting)
                        const SliverToBoxAdapter(child: SizedBox(height: 120))
                      else
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Center(child: _addPhotosButton(l10n)),
                          ),
                        ),
                    ],
                    // Never called: [onLongPress] replaces the menu.
                    actionsFor: (_) => const [],
                  ),
                ),
        ),
      ],
    );
  }
}

class _PersonSelectionBar extends StatelessWidget {
  const _PersonSelectionBar({
    required this.count,
    required this.onHide,
    required this.onHideDuplicate,
    required this.onDuplicate,
    required this.onRemove,
    required this.onFavorite,
    required this.onToLibrary,
    required this.onMove,
    required this.onDelete,
    required this.name,
    this.onlyHere = false,
    this.onProfilePhoto,
  });

  /// One photo picked: make it their picture.
  final VoidCallback? onProfilePhoto;

  final String name;

  /// [onToLibrary] takes them off the library instead.
  final bool onlyHere;

  final VoidCallback onDelete;

  final int count;
  final VoidCallback onHide;
  final VoidCallback onHideDuplicate;
  final VoidCallback onDuplicate;
  final VoidCallback onRemove;
  final VoidCallback onFavorite;
  final VoidCallback onToLibrary;
  final VoidCallback onMove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget action(
      IconData icon,
      String label,
      VoidCallback onPressed,
      Key key,
    ) => Expanded(
      child: CupertinoButton(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 8),
        onPressed: count == 0 ? null : onPressed,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: CupertinoDynamicColor.resolve(
          CupertinoColors.systemBackground,
          context,
        ),
        border: Border(
          top: BorderSide(
            color: CupertinoDynamicColor.resolve(
              CupertinoColors.separator,
              context,
            ),
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    count == 0
                        ? l10n.personPageSelectHint
                        : l10n.selectionTitle(count),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          Row(
            children: [
              action(
                CupertinoIcons.heart,
                l10n.libraryFavorite,
                onFavorite,
                const ValueKey('personFavoriteSelected'),
              ),
              action(
                CupertinoIcons.person_badge_minus,
                l10n.personPageRemoveFromPerson,
                onRemove,
                const ValueKey('personRemoveSelected'),
              ),
              action(
                CupertinoIcons.ellipsis_circle,
                l10n.selectionMore,
                () => _showMore(context, l10n),
                const ValueKey('personMoreSelected'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The rarer moves, in one sheet: the bar keeps three thumb-sized targets.
  void _showMore(BuildContext context, AppLocalizations l10n) {
    Widget item(
      String label,
      VoidCallback onPressed,
      Key key, {
      bool destructive = false,
    }) => CupertinoActionSheetAction(
      key: key,
      isDestructiveAction: destructive,
      onPressed: () {
        Navigator.of(context).pop();
        onPressed();
      },
      child: Text(label),
    );
    showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        title: Text(l10n.selectionTitle(count)),
        actions: [
          item(
            l10n.personPageHideUnder,
            onHide,
            const ValueKey('personHideSelected'),
          ),
          item(
            l10n.libraryHideDuplicate,
            onHideDuplicate,
            const ValueKey('personHideDuplicateSelected'),
          ),
          item(
            l10n.detailEditDuplicateOption,
            onDuplicate,
            const ValueKey('personDuplicateSelected'),
          ),
          if (onProfilePhoto case final useAsProfile?)
            item(
              l10n.personPageUseAsProfilePhoto,
              useAsProfile,
              const ValueKey('personProfilePhotoSelected'),
            ),
          if (onlyHere)
            item(
              l10n.personMoveToTheirLibrary(name),
              onToLibrary,
              const ValueKey('personToTheirLibrarySelected'),
            )
          else
            item(
              l10n.personToLibrary,
              onToLibrary,
              const ValueKey('personToLibrarySelected'),
            ),
          item(l10n.personMoveTo, onMove, const ValueKey('personMoveSelected')),
          item(
            l10n.selectionDelete,
            onDelete,
            const ValueKey('personDeleteSelected'),
            destructive: true,
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
  }
}
