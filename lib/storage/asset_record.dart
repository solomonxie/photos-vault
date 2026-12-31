/// Where an asset's bytes come from. `photoManager` assets are resolved
/// on-demand via `localId` through the `photo_manager` plugin (T2.1);
/// `manualFile` assets (manual add, T2.5, or the share extension, T2.6)
/// carry their own `sourcePath` since there's no photo-library id for them.
enum AssetSourceType { photoManager, manualFile }

/// One of the derivatives generated per asset — each uploads independently.
enum DerivativeKind {
  thumbnail,
  medium,
  original,

  /// The moving half of a Live Photo: the paired `.mov`, which is where
  /// the motion *and the audio* live. Uploaded beside [original] under the
  /// same `originals/` prefix — the two are one photo, and filing them
  /// apart would make restoring it an archaeology exercise.
  ///
  /// A Live Photo backed up without this is a still, silently. It is not a
  /// nice-to-have derivative like a thumbnail.
  livePhoto,

  /// Photos' current render of a photo edited there (its full-size
  /// resource), kept beside the unedited [original] so both survive. Under
  /// `edited/` with the original's base name: one photo, never a second
  /// one or a stray. Owed only while [AssetRecord.hasEdit].
  edited,
}

/// Per-derivative upload lifecycle. `uploaded` and `failed` are terminal
/// until the scheduler (T3.4) retries.
enum UploadStatus { pending, uploading, uploaded, failed }

/// Upload state for one derivative of an asset.
class DerivativeState {
  const DerivativeState({
    this.status = UploadStatus.pending,
    this.destinationKey,
    this.backedUpHash,
    this.fromResource = false,
  });

  final UploadStatus status;
  final String? destinationKey;

  /// Content hash (`photos/file_hash.dart`) of the local file as of the
  /// last successful upload of this derivative — `BackupCoordinator`
  /// re-hashes the current file and compares against this to detect a
  /// local edit since backup, flipping the derivative back to `pending`.
  final String? backedUpHash;

  /// [backedUpHash] is of PhotoKit's stored bytes (`originFile`, the base
  /// resource), not of a full-size JPEG render (`entity.file`, every
  /// camera-roll still before PW3b). A change check compares like with
  /// like. Persisted for [DerivativeKind.original] only.
  final bool fromResource;

  DerivativeState copyWith({
    UploadStatus? status,
    String? destinationKey,
    String? backedUpHash,
    bool? fromResource,
  }) => DerivativeState(
    status: status ?? this.status,
    destinationKey: destinationKey ?? this.destinationKey,
    backedUpHash: backedUpHash ?? this.backedUpHash,
    fromResource: fromResource ?? this.fromResource,
  );
}

/// A tracked camera-roll asset and its backup progress. `localId` is the
/// `photo_manager` asset id (stable per-device identifier, not global).
class AssetRecord {
  const AssetRecord({
    required this.localId,
    required this.contentHash,
    required this.platform,
    required this.createdAt,
    required this.updatedAt,
    this.sourceType = AssetSourceType.photoManager,
    this.sourcePath,
    this.thumbnailPath,
    this.localDeleted = false,
    this.isVideo = false,
    this.isGif = false,
    this.isLivePhoto = false,
    this.isScreenshot = false,
    this.hasEdit = false,
    this.derivatives = const {},
    this.isFavorite = false,
    this.isHidden = false,
    this.isLocked = false,
    this.isArchived = false,
    this.peopleOnly = false,
    this.ownerId,
    this.localOptimized = false,
    this.deletedAt,
    this.binnedByLibrary = false,
    this.description = '',
    this.tags = const [],
    this.location,
    this.passcodeHash,
    this.latitude,
    this.longitude,
    this.width,
    this.height,
    this.libraryId,
    this.dateSetAt,
    DateTime? addedAt,
  }) : addedAt = addedAt ?? createdAt;

  final String localId;
  final String contentHash;
  final String platform;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// When this app first recorded the photo — not when it was taken. An
  /// old photo imported today is "Recently Added" today.
  final DateTime addedAt;

  /// When the user set [createdAt] in this app (or another device did,
  /// through sync). Set, Photos' date never replaces it.
  final DateTime? dateSetAt;
  final AssetSourceType sourceType;

  /// Absolute file path, set only for [AssetSourceType.manualFile].
  final String? sourcePath;

  /// Absolute path to this app's own cached thumbnail (`ThumbnailCache`),
  /// once one has been generated. Kept for every photo — including ones
  /// small enough that no separate `thumbnails/` upload was worth it — so
  /// the grid still has something to draw after [localDeleted].
  final String? thumbnailPath;

  /// The full-resolution local copy has been deleted to reclaim device
  /// space, but the asset is still backed up and still belongs in the
  /// library — grids draw [thumbnailPath], and the detail screen offers to
  /// re-download the original from the bucket. Unrelated to [deletedAt],
  /// which is Photos-style "Recently Deleted".
  final bool localDeleted;

  /// Set once at creation (from the file extension for `manualFile`, from
  /// `AssetEntity.type` for `photoManager`) — `photoManager` assets have no
  /// `sourcePath` to derive it from on demand.
  final bool isVideo;

  /// An animated GIF. Set once at creation from the file name, the same
  /// way [isVideo] is — a still this app *can* decode, so it never goes
  /// near the video player, but moving pictures all the same.
  final bool isGif;

  /// Anywhere the question is "is this a moving picture?" — the Videos
  /// album, the grid's corner badge, the media-type counts. Deliberately
  /// not folded into [isVideo]: that one answers "does this need the video
  /// player?", and a GIF handed to `video_player` is a black rectangle.
  bool get countsAsVideo => isVideo || isGif;

  /// iOS Live Photo — a still with a paired few-second video, resolved on
  /// demand through `photo_manager` (there's no second file of our own).
  /// Always false on Android and for manually-added files.
  final bool isLivePhoto;

  /// A screenshot or screen recording, as PhotoKit marks it.
  final bool isScreenshot;

  /// Edited in Photos: its current look is a render beside the original,
  /// backed up as [DerivativeKind.edited]. Set by the upload that found the
  /// edit; stays once that render is in a bucket, so a later revert
  /// overwrites it rather than leaving restore with a stale edit.
  final bool hasEdit;

  /// Everything this photo *is* is in the bucket — which for a Live Photo
  /// means both halves. Anywhere the question is "is it safe to drop the
  /// local copy?", this is the answer, not the original's status alone:
  /// removing a Live Photo whose `.mov` never went up loses the motion and
  /// the sound for good.
  bool get isFullyBackedUp {
    if (stateOf(DerivativeKind.original).status != UploadStatus.uploaded) {
      return false;
    }
    if (hasEdit &&
        passcodeHash == null &&
        stateOf(DerivativeKind.edited).status != UploadStatus.uploaded) {
      return false;
    }
    if (!isLivePhoto) return true;
    return stateOf(DerivativeKind.livePhoto).status == UploadStatus.uploaded;
  }

  /// The hash of the photo as it looks, as of its last backup: the edit's
  /// when it has one (null until that is up), else the original's.
  String? get currentHash => hasEdit
      ? stateOf(DerivativeKind.edited).backedUpHash
      : stateOf(DerivativeKind.original).backedUpHash;

  final Map<DerivativeKind, DerivativeState> derivatives;

  final bool isFavorite;
  final bool isHidden;

  /// Kept as it is, on purpose. A locked photo cannot be deleted, cannot be
  /// optimised out of its full quality, and cannot be opened in the editor
  /// — the three things in this app that change or remove what is on the
  /// device. Everything that only *describes* it (tags, people, albums,
  /// favourite, hiding) still works: the lock is about the pixels.
  final bool isLocked;

  /// Filed away: out of the library grid, still in its albums, people and
  /// the Archive album.
  final bool isArchived;

  /// Legacy, before [ownerId]: archived and kept for its people only.
  /// Read only to convert it ([ownerId] set, or back to the owner's).
  final bool peopleOnly;

  /// Whose photo it is: a person's id, or null for the owner's own. One
  /// owner however many faces are in it — who is *in* a photo is the
  /// person tags, a separate thing. Only the owner's photos are in the
  /// main library, its albums and Photos; anyone else's show on their
  /// page only.
  final String? ownerId;

  /// The owner's own photo.
  bool get isMine => ownerId == null && !(isArchived && peopleOnly);

  /// In the library's own lists: the grid, Archive, Recents, Places,
  /// albums.
  bool get inLibraryViews => isVisibleInLibrary && isMine;

  /// The copy on this device is a shrunken or re-encoded one — Optimize
  /// Storage rewrote it in place and the bucket kept the original. Matters
  /// to the lock, which has to put the original back before it can promise
  /// the photo is being kept as it is.
  final bool localOptimized;

  /// Set when soft-deleted (Photos' "Recently Deleted") — `remove()` in the
  /// store is the separate, permanent delete.
  final DateTime? deletedAt;

  /// Binned by the scan, not by the user: the photo left Photos. The scan
  /// takes it back out of the bin if the photo turns up again.
  final bool binnedByLibrary;

  final String description;
  final List<String> tags;

  /// A free-text place name — this app doesn't read EXIF GPS tags, so
  /// there's no reverse-geocoding; the user types it themselves.
  final String? location;

  /// SHA-256 of a 4-digit private-album passcode, or `null` if this asset
  /// isn't in one. There's no separate "private album" entity anywhere —
  /// the group of assets sharing one hash *is* the album; it stops
  /// existing the moment none do. See `private_album_gate.dart`.
  final String? passcodeHash;

  /// Where the camera says the photo was taken, copied off the library
  /// entry when the scan first sees it. Kept as numbers, not just the
  /// place name they resolve to: the name is a lookup away and can change
  /// (a different language, a better geocoder), the coordinates can't.
  final double? latitude;
  final double? longitude;

  /// Pixel size, likewise read off the library entry rather than by
  /// decoding the photo — the info panel used to decode a full-size
  /// original just to print "5857 × 3905".
  final int? width;
  final int? height;

  bool get hasCoordinates => latitude != null && longitude != null;

  /// The OS photo library's own id for this photo, while the library has
  /// it. Separate from [localId] because the two are separate things: this
  /// app's name for a photo has to outlive the library's, which changes
  /// when a hidden photo is taken out of Photos and handed back later —
  /// PhotoKit gives back a *new* asset, and everything this app knows about
  /// the photo (its tags, who's in it, which albums it's in) is keyed on
  /// [localId].
  ///
  /// `null` for a photo the library doesn't have: one imported by hand, or
  /// one in a hidden album.
  final String? libraryId;

  bool get isDeleted => deletedAt != null;

  /// May be shown or counted outside the private gate: not binned, not
  /// hidden, in no private album. The one test every open screen uses.
  bool get isVisibleInLibrary =>
      !isDeleted && !isHidden && passcodeHash == null;

  /// Nothing of this photo could be given back: no file of its own and no
  /// original in a bucket. Only ever true once the OS library has let go of
  /// it too — until then the library still has the pixels, and this says
  /// nothing.
  ///
  /// A cached thumbnail, or one in the bucket, doesn't count: it is a
  /// preview, and Recover can't make a photo out of it.
  ///
  /// An original with a key counts even when not `uploaded`: that is one
  /// that reached some buckets and not all, or is being sent again — either
  /// way a bucket holds a copy.
  bool get hasNothingLeft {
    final original = stateOf(DerivativeKind.original);
    return sourcePath == null &&
        original.status != UploadStatus.uploaded &&
        original.destinationKey == null;
  }

  DerivativeState stateOf(DerivativeKind kind) =>
      derivatives[kind] ?? const DerivativeState();

  AssetRecord _copyWith({
    Map<DerivativeKind, DerivativeState>? derivatives,
    bool? isFavorite,
    bool? isLivePhoto,
    bool? hasEdit,
    bool? isHidden,
    bool? isLocked,
    bool? isArchived,
    bool? peopleOnly,
    String? Function()? ownerId,
    bool? localOptimized,
    DateTime? Function()? deletedAt,
    bool? binnedByLibrary,
    String? sourcePath,
    String? Function()? thumbnailPath,
    bool? localDeleted,
    DateTime? updatedAt,
    DateTime? createdAt,
    DateTime? dateSetAt,
    String? description,
    List<String>? tags,
    String? Function()? location,
    String? Function()? passcodeHash,
    double? latitude,
    double? longitude,
    int? width,
    int? height,
    bool? isScreenshot,
    String? Function()? libraryId,
  }) => AssetRecord(
    localId: localId,
    contentHash: contentHash,
    platform: platform,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? DateTime.now(),
    addedAt: addedAt,
    dateSetAt: dateSetAt ?? this.dateSetAt,
    sourceType: sourceType,
    sourcePath: sourcePath ?? this.sourcePath,
    thumbnailPath: thumbnailPath != null ? thumbnailPath() : this.thumbnailPath,
    localDeleted: localDeleted ?? this.localDeleted,
    isVideo: isVideo,
    isGif: isGif,
    isLivePhoto: isLivePhoto ?? this.isLivePhoto,
    isScreenshot: isScreenshot ?? this.isScreenshot,
    hasEdit: hasEdit ?? this.hasEdit,
    derivatives: derivatives ?? this.derivatives,
    isFavorite: isFavorite ?? this.isFavorite,
    isHidden: isHidden ?? this.isHidden,
    isLocked: isLocked ?? this.isLocked,
    isArchived: isArchived ?? this.isArchived,
    peopleOnly: peopleOnly ?? this.peopleOnly,
    ownerId: ownerId != null ? ownerId() : this.ownerId,
    localOptimized: localOptimized ?? this.localOptimized,
    deletedAt: deletedAt != null ? deletedAt() : this.deletedAt,
    binnedByLibrary: binnedByLibrary ?? this.binnedByLibrary,
    description: description ?? this.description,
    tags: tags ?? this.tags,
    location: location != null ? location() : this.location,
    passcodeHash: passcodeHash != null ? passcodeHash() : this.passcodeHash,
    latitude: latitude ?? this.latitude,
    longitude: longitude ?? this.longitude,
    width: width ?? this.width,
    height: height ?? this.height,
    libraryId: libraryId != null ? libraryId() : this.libraryId,
  );

  AssetRecord withDerivative(DerivativeKind kind, DerivativeState state) =>
      _copyWith(derivatives: {...derivatives, kind: state});

  AssetRecord withFavorite(bool value) => _copyWith(isFavorite: value);

  AssetRecord withHidden(bool value) => _copyWith(isHidden: value);

  AssetRecord withLivePhoto(bool value) => _copyWith(isLivePhoto: value);

  AssetRecord withHasEdit(bool value) => _copyWith(hasEdit: value);

  AssetRecord withLocked(bool value) => _copyWith(isLocked: value);

  AssetRecord withPeopleOnly(bool value) => _copyWith(peopleOnly: value);

  /// Given to [owner] (null: the owner's own). Archive is the owner's
  /// alone, so either way it starts out of it.
  AssetRecord withOwner(String? owner) =>
      _copyWith(ownerId: () => owner, isArchived: false, peopleOnly: false);

  AssetRecord withArchived(bool value) =>
      _copyWith(isArchived: value, peopleOnly: value ? peopleOnly : false);

  AssetRecord withLocalOptimized(bool value) =>
      _copyWith(localOptimized: value);

  AssetRecord withDeletedAt(DateTime? value, {bool byLibrary = false}) =>
      _copyWith(
        deletedAt: () => value,
        binnedByLibrary: value != null && byLibrary,
      );

  AssetRecord withCreatedAt(DateTime value) => _copyWith(createdAt: value);

  AssetRecord withDateSet(DateTime value, DateTime at) =>
      _copyWith(createdAt: value, dateSetAt: at);

  AssetRecord withDescription(String value) => _copyWith(description: value);

  AssetRecord withTags(List<String> value) => _copyWith(tags: value);

  AssetRecord withLocation(String? value) => _copyWith(location: () => value);

  AssetRecord withPasscodeHash(String? value) =>
      _copyWith(passcodeHash: () => value);

  /// Used by [AssetRecordStore.upsert] to heal a stale `sourcePath`.
  AssetRecord withSourcePath(String value, DateTime updatedAt) =>
      _copyWith(sourcePath: value, updatedAt: updatedAt);

  /// Null clears it — a hidden record keeps no picture of itself here.
  AssetRecord withThumbnailPath(String? value) =>
      _copyWith(thumbnailPath: () => value);

  AssetRecord withLocalDeleted(bool value) => _copyWith(localDeleted: value);

  /// Which photo-library asset this record is currently the record *of* —
  /// null once the library no longer has it.
  AssetRecord withLibraryId(String? value) => _copyWith(libraryId: () => value);

  /// What the photo library knows about the photo itself, as opposed to
  /// what this app has done with it. Only ever fills blanks — a null here
  /// means "the library didn't say", not "forget what you had".
  AssetRecord withLibraryMetadata({
    double? latitude,
    double? longitude,
    int? width,
    int? height,
  }) => _copyWith(
    latitude: latitude,
    longitude: longitude,
    width: width,
    height: height,
  );
}

/// A cached reverse-geocode result. Distinct from a bare `String?` so
/// "never looked up" and "looked up, nothing there" can't be confused —
/// see `AssetRecordStore.cachedPlaceName`.
class PlaceNameEntry {
  const PlaceNameEntry(this.name);

  final String? name;
}

/// One open hide or un-hide in the journal: which step it got to, and what
/// it must still do (`payload`, JSON). See `../vault/hidden_transition.dart`.
class TransitionRow {
  const TransitionRow({
    required this.localId,
    required this.kind,
    required this.step,
    this.payload = '',
  });

  final String localId;
  final String kind;
  final int step;
  final String payload;
}

/// One Photos delete filed by Optimize, waiting on its iOS prompt. See
/// `StorageOptimizer.finishSwaps`.
class PendingSwap {
  const PendingSwap({
    required this.localId,
    required this.oldAsset,
    this.newAsset,
    this.keeperId,
    this.flag,
    this.keepNew = false,
    this.width,
    this.height,
    this.oldBytes = 0,
    this.newBytes = 0,
    this.provedAt,
  });

  /// The record whose Photos asset goes.
  final String localId;

  /// The asset deleted: the record's own as it was when filed.
  final String oldAsset;

  /// The smaller copy the record moves onto; null for a plain removal.
  final String? newAsset;

  /// A removal's record whose copy stays.
  final String? keeperId;

  /// The fix-queue flag to report by; null for the storage flag.
  final String? flag;

  /// A copy found already in Photos: never deleted on a decline.
  final bool keepNew;
  final int? width;
  final int? height;
  final int oldBytes;
  final int newBytes;
  final DateTime? provedAt;

  bool get replaces => newAsset != null;
}
