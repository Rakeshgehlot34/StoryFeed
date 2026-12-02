import 'models/youtube_publish_models.dart';
import 'youtube_metadata_normalizer.dart';

/// Builds official YouTube Data API v3 `videos.insert` query parameters and
/// resource JSON payloads covering Shorts & standard video Studio properties.
class YouTubePublishPayloadBuilder {
  YouTubePublishPayloadBuilder._();

  /// Constructs `(queryParams, resourceBody, effectivePublishAt)` for upload init.
  static ({
    Map<String, String> queryParams,
    Map<String, Object?> resourceBody,
    String effectivePublishAt,
  }) buildVideoInsertPayload({
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    String playlistUrl = '',
  }) {
    final isShort = item.resolveIsShort(cadence);
    final normalized = YouTubeMetadataNormalizer.normalize(
      rawTitle: item.title,
      rawDescription: item.description,
      rawTags: item.tags,
      categoryId: item.categoryId,
      seriesTitle: cadence.seriesTitle,
      partIndex: item.partIndex,
      totalParts: item.totalParts,
      playlistUrl: playlistUrl,
      isShort: isShort,
      defaultLanguage: item.effectiveLanguage(cadence),
      defaultAudioLanguage: item.effectiveAudioLanguage(cadence),
      pinnedComment: item.pinnedComment,
      containsSyntheticMedia: item.effectiveSyntheticMedia(cadence),
      excludeMovieNames: cadence.excludeMovieNames,
      sourceNames: [item.clipName],
      blockedTerms: item.blockedTerms,
      niche: cadence.niche,
    );

    final effMode = item.effectivePublishMode(cadence);
    final isScheduled = effMode.isScheduled && item.publishAtUtc.isNotEmpty;
    final effPublishAt = isScheduled ? item.publishAtUtc : '';
    final recDateRaw = item.effectiveRecordingDate(cadence).trim();
    final hasPaidPromo = item.effectivePaidPromotion(cadence);

    final parts = <String>['snippet', 'status'];
    if (recDateRaw.isNotEmpty) parts.add('recordingDetails');
    if (hasPaidPromo) parts.add('paidProductPlacementDetails');

    final snippet = <String, Object?>{
      'title': normalized.title,
      'description': normalized.description,
      'tags': normalized.tags,
      'categoryId': normalized.categoryId,
      if (normalized.defaultLanguage.isNotEmpty)
        'defaultLanguage': normalized.defaultLanguage,
      if (normalized.defaultAudioLanguage.isNotEmpty)
        'defaultAudioLanguage': normalized.defaultAudioLanguage,
    };

    final status = <String, Object?>{
      'privacyStatus': isScheduled ? 'private' : effMode.apiPrivacyStatus,
      if (isScheduled) 'publishAt': effPublishAt,
      'selfDeclaredMadeForKids': item.effectiveMadeForKids(cadence),
      'containsSyntheticMedia': normalized.containsSyntheticMedia,
      'license': item.effectiveLicense(cadence).name,
      'embeddable': item.effectiveEmbeddable(cadence),
      'publicStatsViewable': item.effectivePublicStats(cadence),
    };

    final resource = <String, Object?>{'snippet': snippet, 'status': status};
    if (recDateRaw.isNotEmpty) {
      resource['recordingDetails'] = {
        'recordingDate':
            recDateRaw.length == 10 ? '${recDateRaw}T00:00:00Z' : recDateRaw,
      };
    }
    if (hasPaidPromo) {
      resource['paidProductPlacementDetails'] = {
        'hasPaidProductPlacement': true,
      };
    }

    final queryParams = <String, String>{
      'uploadType': 'resumable',
      'part': parts.join(','),
      'notifySubscribers': item.effectiveNotifySubs(cadence) ? 'true' : 'false',
    };

    return (
      queryParams: queryParams,
      resourceBody: resource,
      effectivePublishAt: effPublishAt,
    );
  }
}
