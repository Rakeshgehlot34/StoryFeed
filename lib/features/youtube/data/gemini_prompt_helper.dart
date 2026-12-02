import 'dart:convert';
import 'dart:io';

import '../../processing/domain/video_processor.dart';
import '../../screenshot/domain/models/screenshot_config.dart';
import '../domain/models/youtube_publish_models.dart';
import '../domain/youtube_metadata_normalizer.dart';
import '../domain/youtube_metadata_sanitizer.dart';
import 'youtube_clip_file_helper.dart';

/// Builds YouTube SEO prompts and extracts representative keyframes cleanly.
class GeminiPromptHelper {
  const GeminiPromptHelper._();

  static String buildPrompt({
    required YouTubePublishItem item,
    required ScheduleCadenceConfig cadence,
    required bool isShort,
    required String effectiveLang,
    required String previousTitle,
  }) {
    final formatDesc = isShort
        ? 'vertical/square YouTube Short (include #Shorts cleanly)'
        : 'standard YouTube video (optimize long-form CTR; do NOT force #Shorts)';
    final dimsNote = (item.width > 0 && item.height > 0)
        ? 'Resolution: ${item.width}x${item.height}. '
        : '';
    final blocked = cadence.excludeMovieNames
        ? YouTubeMetadataSanitizer.collectBlockedTerms(
            sourceNames: [item.clipName],
            explicitBlockedTerms: item.blockedTerms,
          )
        : const <String>[];
    final safePrevTitle = cadence.excludeMovieNames
        ? YouTubeMetadataSanitizer.scrubText(previousTitle, blocked)
        : previousTitle;
    final safeTopic = cadence.excludeMovieNames
        ? YouTubeMetadataSanitizer.scrubText(cadence.seriesTitle, blocked)
        : cadence.seriesTitle;
    final continuityNote = safePrevTitle.isEmpty
        ? ''
        : 'Previous episode title (keep continuity without repeating verbatim): "$safePrevTitle". ';
    final topicLine = cadence.excludeMovieNames
        ? (safeTopic.isNotEmpty
            ? 'Safe Theme/Mood Hint: "$safeTopic". Part ${item.partIndex} of ${item.totalParts}.\n'
            : 'Story Part ${item.partIndex} of ${item.totalParts} (describe only what happens in keyframes).\n')
        : 'Series/Project: "${cadence.seriesTitle}". Part ${item.partIndex} of ${item.totalParts}.\n';
    final antiCopyrightRule = cadence.excludeMovieNames
        ? 'STRICT ANTI-COPYRIGHT / NO-MOVIE-NAME RULE:\n'
            '- NEVER mention ANY movie name, film title, TV/web-series name, OTT show, anime/cartoon, book/novel/audiobook/manga title, author, studio/publisher, sequel/season number, character name, actor/celebrity real name, song title, or source filename anywhere in `title`, `description`, `tags`, hashtags, or `pinnedComment`.\n'
            '- Even if you recognize the film, web series, novel, characters, actors, posters, watermark, or subtitles from the frames, DO NOT name or hint at its copyrighted title or franchise.\n'
            '- Use ONLY spoiler-free visual action/emotion curiosity hooks and generic genre/mood/topic keywords (e.g. "plot twist", "dramatic scene", "suspense", "viral shorts").\n'
            '- List any recognized film/web-series/novel/character/actor names in `detectedMediaNames` (else []) so our safety filter can double-verify they are excluded.\n\n'
        : '';
    final catGuide = YouTubeMetadataNormalizer.categories.entries
        .map((e) => '${e.key}=${e.value}')
        .join(', ');

    return 'You are an expert YouTube Studio growth, CTR, and SEO strategist.\n'
        'Analyze the keyframes and generate complete upload metadata for a $formatDesc.\n'
        '$topicLine'
        'Niche: ${cadence.niche}. Preferred Language Code: $effectiveLang. '
        'Duration: ${item.durationSeconds.toStringAsFixed(1)}s. $dimsNote$continuityNote\n\n'
        '$antiCopyrightRule'
        'Return strict JSON with ALL fields populated based on observed visuals & context:\n'
        '- title (<= 95 chars): High-CTR curiosity/scene hook.\n'
        '- description (<= 1500 chars): Engaging hook + scene/part summary + CTA + safe niche hashtags.\n'
        '- tags (10-15 generic high-volume search keywords, <= 450 chars combined).\n'
        '- categoryId: Exact ID string from [$catGuide].\n'
        '- defaultLanguage: BCP-47 code (e.g. "en", "hi", "ta", "es").\n'
        '- defaultAudioLanguage: Spoken audio BCP-47 code.\n'
        '- pinnedComment: Question or hook to pin as first comment.\n'
        '- containsSyntheticMedia: true ONLY if visuals show synthetic AI/CGI media.\n'
        '- detectedMediaNames: array of recognized movie/series/actor names found visually (empty [] if none).\n';
  }

  static Future<List<Map<String, Object?>>> extractSampleKeyframes({
    required VideoProcessor videoProcessor,
    required String clipPath,
    required double durationSeconds,
  }) async {
    if (clipPath.isEmpty || durationSeconds <= 0.5) return const [];
    if (!clipPath.startsWith('content://') && !await File(clipPath).exists()) {
      return const [];
    }

    final frames = <Map<String, Object?>>[];
    Directory? tmpDir;
    try {
      tmpDir = await Directory.systemTemp.createTemp('yt_ai_');
      const fractions = [0.15, 0.50, 0.85];
      await YouTubeClipFileHelper.withLocalClipFile(clipPath,
          (localPath) async {
        for (var i = 0; i < fractions.length; i++) {
          final ts = (durationSeconds * fractions[i])
              .clamp(0.2, (durationSeconds - 0.3).clamp(0.2, durationSeconds));
          final outFile = '${tmpDir!.path}/f_$i.jpg';
          final captured = await videoProcessor.captureSingleFrame(
            inputPath: localPath,
            timestampSeconds: ts,
            format: ScreenshotImageFormat.jpeg,
            jpegQuality: 70,
            outputFilePath: outFile,
          );
          final imgFile = File(captured);
          if (await imgFile.exists()) {
            final bytes = await imgFile.readAsBytes();
            if (bytes.length > 256) {
              frames.add({
                'inlineData': {
                  'mimeType': 'image/jpeg',
                  'data': base64Encode(bytes),
                },
              });
            }
          }
        }
      });
    } catch (_) {
    } finally {
      if (tmpDir != null) {
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      }
    }
    return frames;
  }
}
