import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorts_splitter/core/database/app_database.dart';
import 'package:shorts_splitter/features/youtube/data/gemini_metadata_service.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_batch_coordinator.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_credentials_store.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_oauth_service.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_seo_cache_repository.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_upload_service.dart';
import 'package:shorts_splitter/features/youtube/domain/models/youtube_publish_models.dart';
import 'package:shorts_splitter/features/youtube/domain/youtube_metadata_normalizer.dart';
import 'package:shorts_splitter/features/youtube/domain/youtube_metadata_sanitizer.dart';
import 'package:shorts_splitter/features/youtube/presentation/controllers/youtube_publish_controller.dart';
import 'package:shorts_splitter/features/youtube/presentation/controllers/youtube_publish_state.dart';
import 'package:shorts_splitter/features/youtube/presentation/widgets/youtube_queue_panel.dart';

import '../../fakes/fake_video_processor.dart';
import '../../test_sqlite_helper.dart';

class _StubOAuthService extends YouTubeOAuthService {
  const _StubOAuthService({required super.store});

  @override
  Future<String> ensureValidAccessToken() async => 'stub_access_token';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestSqlite();

  setUpAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  group('YouTube SQLite SEO Cache, Pause/Resume & Extended Media Scrubbing',
      () {
    test(
      'YouTubeSeoCacheRepository persists un-uploaded AI SEO in SQLite across queue switches',
      () async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = YouTubeSeoCacheRepository(database: db);

        const cachedItem = YouTubePublishItem(
          partIndex: 1,
          totalParts: 3,
          clipPath: '/storage/clips/clip_part_001.mp4',
          clipName: 'clip_part_001.mp4',
          durationSeconds: 58.5,
          width: 1080,
          height: 1920,
          status: YouTubeItemStatus.aiReady,
          aiSource: 'gemini',
          title: 'Wait For That Final Twist! #Shorts',
          description:
              'Dramatic cliffhanger without leaking any show name.\n#Shorts',
          tags: ['shorts', 'suspense', 'twist'],
          categoryId: '24',
          defaultLanguage: 'en',
          pinnedComment: 'What happened next?',
        );

        await repo.upsertItems(
          [cachedItem],
          channelId: 'UC_CHAN_1',
          sourceKey: 'FolderA',
        );

        final loaded = await repo.loadForClipNames(
          ['clip_part_001.mp4', 'clip_part_002.mp4'],
          channelId: 'UC_CHAN_1',
        );
        expect(loaded.containsKey('clip_part_001.mp4'), isTrue);
        expect(loaded.containsKey('clip_part_002.mp4'), isFalse);
        final restored = loaded['clip_part_001.mp4']!;
        expect(restored.title, equals('Wait For That Final Twist! #Shorts'));
        expect(restored.aiSource, equals('gemini'));
        expect(restored.status, equals(YouTubeItemStatus.aiReady));
        expect(restored.pinnedComment, equals('What happened next?'));
      },
    );

    test(
      'YouTubeBatchCoordinator.generateBatch skips already-cached SEO unless forceRegenerate is true',
      () async {
        var apiCalls = 0;
        final aiSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => aiSrv.close(force: true));
        aiSrv.listen((req) async {
          apiCalls++;
          await req.drain<void>();
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'text': jsonEncode({
                          'title': 'Fresh Regenerated Hook #Shorts',
                          'description': 'Fresh description #Shorts',
                          'tags': ['shorts', 'fresh'],
                          'categoryId': '24',
                        }),
                      },
                    ],
                  },
                },
              ],
            }),
          );
          await req.response.close();
        });

        final tmpDir = await Directory.systemTemp.createTemp('yt_cache_batch_');
        addTearDown(() async {
          if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
        });
        final coordinator = YouTubeBatchCoordinator(
          geminiService: GeminiMetadataService(
            videoProcessor: FakeVideoProcessor(),
            geminiBaseUrl: 'http://127.0.0.1:${aiSrv.port}/v1beta',
          ),
          oauthService: _StubOAuthService(
            store: YouTubeCredentialsStore(overrideDirectory: tmpDir),
          ),
          uploadService: const YouTubeUploadService(),
        );

        const alreadyCached = YouTubePublishItem(
          partIndex: 1,
          totalParts: 1,
          clipPath: '/tmp/clip_001.mp4',
          clipName: 'clip_001.mp4',
          durationSeconds: 45,
          width: 1080,
          height: 1920,
          status: YouTubeItemStatus.aiReady,
          aiSource: 'gemini',
          title: 'Cached Title #Shorts',
          description: 'Cached Desc #Shorts',
          tags: ['shorts', 'cached'],
        );

        final updated = <YouTubePublishItem>[];
        await coordinator.generateBatch(
          items: [alreadyCached],
          geminiApiKey: 'test_key_1',
          cadence: ScheduleCadenceConfig(
            startLocal: DateTime.utc(2026, 12, 5, 9, 0),
          ),
          playlistUrl: '',
          aiSettings: const YouTubeAiSettings(
            provider: YouTubeAiProvider.gemini,
            apiKeys: ['test_key_1'],
          ),
          forceRegenerate: false,
          onItemUpdated: (_, next) async => updated.add(next),
        );
        expect(apiCalls, equals(0));
        expect(updated, isEmpty);

        await coordinator.generateBatch(
          items: [alreadyCached],
          geminiApiKey: 'test_key_1',
          cadence: ScheduleCadenceConfig(
            startLocal: DateTime.utc(2026, 12, 5, 9, 0),
          ),
          playlistUrl: '',
          aiSettings: const YouTubeAiSettings(
            provider: YouTubeAiProvider.gemini,
            apiKeys: ['test_key_1'],
          ),
          forceRegenerate: true,
          onItemUpdated: (_, next) async => updated.add(next),
        );
        expect(apiCalls, equals(1));
        expect(updated.single.title, contains('Fresh Regenerated Hook'));
      },
    );

    test(
      'YouTubeBatchCoordinator.publishBatch pauses mid-queue preserving playlist & resumes cleanly',
      () async {
        final tmp = await Directory.systemTemp.createTemp('yt_pause_batch_');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final clip1 = File('${tmp.path}/clip_1.mp4')
          ..writeAsBytesSync(List<int>.filled(2048, 3));
        final clip2 = File('${tmp.path}/clip_2.mp4')
          ..writeAsBytesSync(List<int>.filled(2048, 4));

        var playlistCreatedCount = 0;
        var playlistItemsAdded = 0;
        var pauseNow = false;
        var uploadNum = 0;

        final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => srv.close(force: true));
        srv.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/playlists') {
            playlistCreatedCount++;
            req.response.statusCode = 200;
            req.response.write(jsonEncode({'id': 'PL_SERIES_77'}));
          } else if (req.uri.path == '/playlistItems') {
            playlistItemsAdded++;
            req.response.statusCode = 200;
            req.response.write(jsonEncode({'id': 'pli_$playlistItemsAdded'}));
          } else if (req.uri.path == '/upload/videos' && req.method == 'POST') {
            uploadNum++;
            req.response.statusCode = 200;
            req.response.headers.set(
              'location',
              'http://127.0.0.1:${srv.port}/upload_session/$uploadNum',
            );
          } else if (req.uri.path.startsWith('/upload_session/') &&
              req.method == 'PUT') {
            req.response.statusCode = 200;
            req.response.write(jsonEncode({'id': 'vid_$uploadNum'}));
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        final coordinator = YouTubeBatchCoordinator(
          geminiService: GeminiMetadataService(
            videoProcessor: FakeVideoProcessor(),
          ),
          oauthService: _StubOAuthService(
            store: YouTubeCredentialsStore(overrideDirectory: tmp),
          ),
          uploadService: YouTubeUploadService(
            apiBaseUrl: 'http://127.0.0.1:${srv.port}',
            uploadUrl: 'http://127.0.0.1:${srv.port}/upload/videos',
          ),
        );

        final queue = [
          YouTubePublishItem(
            partIndex: 1,
            totalParts: 2,
            clipPath: clip1.path,
            clipName: 'clip_1.mp4',
            durationSeconds: 45,
            width: 1080,
            height: 1920,
            title: 'Part 1 Twist #Shorts',
            description: 'Part 1 desc #Shorts',
            tags: const ['shorts'],
          ),
          YouTubePublishItem(
            partIndex: 2,
            totalParts: 2,
            clipPath: clip2.path,
            clipName: 'clip_2.mp4',
            durationSeconds: 45,
            width: 1080,
            height: 1920,
            title: 'Part 2 Finale #Shorts',
            description: 'Part 2 desc #Shorts',
            tags: const ['shorts'],
          ),
        ];

        final cadence = ScheduleCadenceConfig(
          autoCreatePlaylist: true,
          excludeMovieNames: true,
          niche: 'Mystery',
          startLocal: DateTime.utc(2026, 12, 5, 10, 0),
        );

        String savedPid = '';
        String savedPurl = '';

        final resPaused = await coordinator.publishBatch(
          items: queue,
          cadence: cadence,
          playlistId: '',
          playlistUrl: '',
          startFromPos: 0,
          isPaused: () => pauseNow,
          onPlaylistReady: (pid, purl) async {
            savedPid = pid;
            savedPurl = purl;
          },
          onItemUpdated: (idx, next) async {
            queue[idx] = next;
            if (idx == 0 && next.status == YouTubeItemStatus.published) {
              // User presses Pause right after Part 1 finishes.
              pauseNow = true;
            }
          },
          onUploadProgress: (_, __) {},
        );

        expect(resPaused.paused, isTrue);
        expect(resPaused.pausedListIndex, equals(1));
        expect(resPaused.pausedPartIndex, equals(2));
        expect(savedPid, equals('PL_SERIES_77'));
        expect(queue[0].status, equals(YouTubeItemStatus.published));
        expect(queue[1].status, isNot(equals(YouTubeItemStatus.failed)));

        pauseNow = false;
        final resResumed = await coordinator.publishBatch(
          items: queue,
          cadence: cadence,
          playlistId: savedPid,
          playlistUrl: savedPurl,
          startFromPos: resPaused.pausedListIndex!,
          isPaused: () => pauseNow,
          onPlaylistReady: (_, __) async {},
          onItemUpdated: (idx, next) async => queue[idx] = next,
          onUploadProgress: (_, __) {},
        );

        expect(resResumed.paused, isFalse);
        expect(resResumed.failedPartIndex, isNull);
        expect(queue[1].status, equals(YouTubeItemStatus.published));
        expect(playlistCreatedCount, equals(1));
        expect(playlistItemsAdded, equals(2));

        // Calling publishBatch again on the already-published queue must NOT
        // upload either clip a second time even if selected were toggled back.
        final uploadsBeforeReRun = uploadNum;
        final reQueued = [
          for (final item in queue) item.copyWith(selected: true),
        ];
        final resNoDup = await coordinator.publishBatch(
          items: reQueued,
          cadence: cadence,
          playlistId: savedPid,
          playlistUrl: savedPurl,
          startFromPos: 0,
          onPlaylistReady: (_, __) async {},
          onItemUpdated: (_, __) async {},
          onUploadProgress: (_, __) {},
        );
        expect(resNoDup.completedAll, isTrue);
        expect(uploadNum, equals(uploadsBeforeReRun));
      },
    );

    test(
      'YouTubeMetadataSanitizer scrubs web series, novel, audiobook, and release tokens',
      () {
        const sourceNames = ['Mirzapur', 'Solo Leveling', 'Panchayat'];
        final blocked = YouTubeMetadataSanitizer.collectBlockedTerms(
          sourceNames: sourceNames,
        );
        final clean = YouTubeMetadataNormalizer.normalize(
          rawTitle:
              '<Spoiler> Mirzapur Web Series Explained | Solo Leveling Novel #Shorts',
          rawDescription:
              'Watch <Clip> Panchayat Full Episode & Solo Leveling Audiobook Summary! #Mirzapur #WebSeries #Novel',
          rawTags: const [
            'mirzapur',
            'webseries',
            'novel',
            'audiobook',
            'panchayat full episode',
            'thriller',
          ],
          categoryId: '24',
          seriesTitle: 'StoryClips',
          partIndex: 1,
          totalParts: 2,
          sourceNames: sourceNames,
          excludeMovieNames: true,
        );
        final cleanPinned = YouTubeMetadataSanitizer.scrubText(
          'Which Mirzapur web series scene hit hardest?',
          blocked,
        );

        expect(clean.title.toLowerCase(), isNot(contains('mirzapur')));
        expect(clean.title.toLowerCase(), isNot(contains('solo leveling')));
        expect(clean.title.toLowerCase(), isNot(contains('web series')));
        expect(clean.title.toLowerCase(), isNot(contains('novel')));
        expect(clean.title, isNot(contains('<')));
        expect(clean.title, isNot(contains('>')));
        expect(clean.description, isNot(contains('<')));
        expect(clean.description, isNot(contains('>')));
        expect(clean.description.toLowerCase(), isNot(contains('panchayat')));
        expect(clean.description.toLowerCase(), isNot(contains('audiobook')));
        expect(clean.tags, isNot(contains('webseries')));
        expect(clean.tags, isNot(contains('novel')));
        expect(clean.tags, isNot(contains('audiobook')));
        expect(clean.tags, contains('thriller'));
        expect(cleanPinned.toLowerCase(), isNot(contains('mirzapur')));
      },
    );

    testWidgets(
      'YouTubeQueuePanel shows Pause while uploading and Resume Upload Queue when paused',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        const sampleItem = YouTubePublishItem(
          partIndex: 1,
          totalParts: 2,
          clipPath: '/tmp/sample.mp4',
          clipName: 'sample.mp4',
          durationSeconds: 30,
          width: 1080,
          height: 1920,
          title: 'Sample #Shorts',
          description: 'Sample desc #Shorts',
        );
        final cadence = ScheduleCadenceConfig(
          startLocal: DateTime.utc(2026, 12, 5, 9, 0),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final ctrl = ref.read(
                        youtubePublishControllerProvider.notifier,
                      );
                      return YouTubeQueuePanel(
                        st: YouTubePublishState(
                          cadence: cadence,
                          items: const [sampleItem],
                          isPaused: true,
                          pausedListIndex: 0,
                        ),
                        ctrl: ctrl,
                        onEditItem: (_) {},
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Resume Upload Queue'), findsOneWidget);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final ctrl = ref.read(
                        youtubePublishControllerProvider.notifier,
                      );
                      return YouTubeQueuePanel(
                        st: YouTubePublishState(
                          cadence: cadence,
                          items: const [sampleItem],
                          isUploading: true,
                        ),
                        ctrl: ctrl,
                        onEditItem: (_) {},
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Pause'), findsOneWidget);
      },
    );
  });
}
