import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/storage/settings_repository.dart';

part 'cache_provider.g.dart';

@riverpod
Future<int> cacheSize(Ref ref) {
  return ref.watch(settingsRepositoryProvider).computeImageVideoCacheBytes();
}

/// Clears every cache the size row counts, then re-reads the size so the
/// row immediately shows the result instead of a stale number.
///
/// The repository clear empties the on-disk image cache manager and the
/// temp directory (cached video segments); Flutter's in-memory image cache
/// is cleared here too, otherwise posters already decoded stay resident
/// and the "cleared" cache visibly is not.
Future<void> clearAppCache(WidgetRef ref) async {
  await ref.read(settingsRepositoryProvider).clearImageVideoCache();
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
  ref.invalidate(cacheSizeProvider);
}
