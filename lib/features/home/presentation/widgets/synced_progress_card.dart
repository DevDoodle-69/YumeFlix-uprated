import 'package:flutter/material.dart';
import 'package:yumeflix/features/tracking/domain/sync_progress_item.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/shared/widgets/cards_wrapper.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';
import 'package:yumeflix/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:yumeflix/core/utils/image_fallbacks.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yumeflix/features/tracking/data/sync_manager.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/core/services/notification_service.dart';

class SyncedProgressCard extends ConsumerWidget {
  final SyncProgressItem item;
  final double width;
  final bool isLarge;
  final VoidCallback onTap;

  const SyncedProgressCard({
    super.key,
    required this.item,
    required this.width,
    required this.isLarge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CardsWrapper(
      onTap: onTap,
      onLongPress: () {
        showModalBottomSheet<void>(
          context: context,
          builder: (context) => Container(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.delete_outline,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: Text(
                    AppLocalizations.of(context)!.removeFromHistory,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  onTap: () async {
                    final manager = ref.read(syncManagerProvider);
                    final success = await manager.removePlaybackProgress(item);
                    if (success && context.mounted) {
                      ref.invalidate(syncedProgressProvider);
                      ref
                          .read(notificationServiceProvider)
                          .showSuccess(
                            AppLocalizations.of(context)!
                                .removedFromHistory(item.title),
                            title: 'Watch Progress',
                            icon: Icons.history_rounded,
                          );
                    }
                    if (context.mounted) Navigator.pop(context);
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.close),
                  title: Text(AppLocalizations.of(context)!.cancel),
                  onTap: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
        );
      },
      borderRadius: YumeDesign.cardRadius,
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: YumeDesign.cardRadius,
          border: Border.all(
            color: Theme.of(context).dividerColor.withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: ClipRRect(
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(YumeDesign.radiusCard),
                ),
                    child: CachedNetworkImage(
                      imageUrl:
                          AppImageFallbacks.tmdbPoster(
                            item.posterUrl,
                            label: item.title,
                          ) ??
                          '',
                      fit: BoxFit.cover,
                      placeholder: (context, url) =>
                          Container(color: Theme.of(context).dividerColor),
                      errorWidget: (_, _, _) =>
                          ThumbnailErrorPlaceholder(label: item.title),
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(12.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurface,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            GlassChip.accent(
                              'SYNCED',
                              icon: Icons.cloud_sync,
                              accent: Theme.of(context).colorScheme.primary,
                            ),
                            GlassChip(label: item.type.name.toUpperCase()),
                          ],
                        ),
                        const Spacer(),
                        if (item.type == MultimediaContentType.series &&
                            item.season != null &&
                            item.episode != null &&
                            (item.season! > 0 || item.episode! > 0))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4.0),
                            child: Text(
                              "S${item.season} E${item.episode}",
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: (item.progressPercentage / 100.0).clamp(
                              0.0,
                              1.0,
                            ),
                            minHeight: 4,
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${item.progressPercentage.toStringAsFixed(0)}% watched',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.outline,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
        ),
    );
  }
}
