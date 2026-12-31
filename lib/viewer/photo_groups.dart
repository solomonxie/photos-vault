import 'dart:math' as math;

import '../storage/asset_record.dart';

/// A run of photos shot around the same time and place, drawn as one pile
/// in the grid. A range of the grid's own sorted list, never a copy.
class PhotoGroup {
  const PhotoGroup(this.first, this.count);

  final int first;
  final int count;

  int get end => first + count;
}

const minPhotosInGroup = 3;
const _maxGapMs = 60 * 60 * 1000;

/// Time is all there is to go on when either photo has no place.
const _maxGapNoPlaceMs = 5 * 60 * 1000;
const _maxMeters = 150.0;

/// Runs in [records] (sorted by time) where each photo follows the last
/// closely, within one [dayOf], screenshots apart from camera shots. One pass over the library: called only
/// when the grid lays itself out again.
List<PhotoGroup> findPhotoGroups(
  List<AssetRecord> records,
  int Function(AssetRecord) dayOf,
) {
  final groups = <PhotoGroup>[];
  if (records.isEmpty) return groups;
  var start = 0;
  // The last photo in the run that knows where it was: one without a place
  // in between must not let the run jump across town.
  AssetRecord? placed = records.first.hasCoordinates ? records.first : null;
  void close(int end) {
    if (end - start >= minPhotosInGroup) {
      groups.add(PhotoGroup(start, end - start));
    }
  }

  for (var i = 1; i < records.length; i++) {
    final previous = records[i - 1];
    final next = records[i];
    if (previous.isScreenshot != next.isScreenshot ||
        !_follows(previous, next, placed) ||
        dayOf(previous) != dayOf(next)) {
      close(i);
      start = i;
      placed = null;
    }
    if (next.hasCoordinates) placed = next;
  }
  close(records.length);
  return groups;
}

bool _follows(AssetRecord previous, AssetRecord next, AssetRecord? placed) {
  final gap =
      next.createdAt.millisecondsSinceEpoch -
      previous.createdAt.millisecondsSinceEpoch;
  if (gap > _maxGapMs) return false;
  if (placed != null && next.hasCoordinates && !_near(placed, next)) {
    return false;
  }
  return gap <= _maxGapNoPlaceMs ||
      (previous.hasCoordinates && next.hasCoordinates);
}

/// Flat-earth distance: exact enough across a few hundred metres.
bool _near(AssetRecord a, AssetRecord b) {
  const metersPerDegree = 111320.0;
  final dy = (a.latitude! - b.latitude!) * metersPerDegree;
  if (dy.abs() > _maxMeters) return false;
  var degrees = (a.longitude! - b.longitude!).abs();
  if (degrees > 180) degrees = 360 - degrees;
  final dx = degrees * metersPerDegree * math.cos(a.latitude! * math.pi / 180);
  return dx * dx + dy * dy <= _maxMeters * _maxMeters;
}

/// The place the group is named after, if any of its photos has one.
String? groupPlace(Iterable<AssetRecord> records) {
  for (final record in records) {
    final place = record.location?.trim();
    if (place != null && place.isNotEmpty) return place;
  }
  return null;
}

/// "Long Beach" of "Long Beach, Tofino".
String shortPlace(String place) => place.split(RegExp('[,，]')).first.trim();
