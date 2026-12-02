import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorts_splitter/features/output/domain/models/exported_clip.dart';
import 'package:shorts_splitter/features/youtube/data/gemini_metadata_service.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_batch_coordinator.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_clip_source_loader.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_credentials_store.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_oauth_service.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_published_ledger.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_queue_persistence.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_thumbnail_service.dart';
import 'package:shorts_splitter/features/youtube/data/youtube_upload_service.dart';
import 'package:shorts_splitter/features/youtube/domain/models/youtube_publish_models.dart';
import 'package:shorts_splitter/features/youtube/domain/youtube_metadata_hooks.dart';
import 'package:shorts_splitter/features/youtube/domain/youtube_metadata_normalizer.dart';
import 'package:shorts_splitter/features/youtube/domain/youtube_publish_payload_builder.dart';
import 'package:shorts_splitter/features/youtube/domain/youtube_schedule_calculator.dart';
import 'package:shorts_splitter/features/youtube/presentation/screens/youtube_publish_screen.dart';
import 'package:shorts_splitter/features/youtube/presentation/widgets/youtube_queue_item_card.dart';
import '../../fakes/fake_video_processor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  group('YouTubeScheduleCalculator & MetadataNormalizer Tests', () {
    test('Interval scheduling produces sequential future UTC timestamps', () {
      final nowUtc = DateTime.utc(2026, 11, 30, 10, 0);
      final config = ScheduleCadenceConfig(
        publishMode: YouTubePublishMode.interval,
        startLocal: DateTime.utc(2026, 11, 30, 12, 0),
        intervalHours: 4.0,
      );

      final slots = YouTubeScheduleCalculator.computeTimestamps(
        count: 3,
        config: config,
        nowUtcOverride: nowUtc,
      );

      expect(
        slots,
        equals([
          '2026-11-30T12:00:00Z',
          '2026-11-30T16:00:00Z',
          '2026-11-30T20:00:00Z',
        ]),
      );
    });

    test('Past start times clamp safely forward >= now + 5m', () {
      final nowUtc = DateTime.utc(2026, 11, 30, 10, 0);
      final config = ScheduleCadenceConfig(
        publishMode: YouTubePublishMode.interval,
        startLocal: DateTime.utc(2026, 11, 29, 8, 0),
        intervalHours: 2.0,
      );

      final slots = YouTubeScheduleCalculator.computeTimestamps(
        count: 2,
        config: config,
        nowUtcOverride: nowUtc,
      );

      expect(slots.first, equals('2026-11-30T10:05:00Z'));
      expect(slots.last, equals('2026-11-30T12:05:00Z'));
    });

    test('Daily slots wrap cleanly across days in chronological order', () {
      final nowUtc = DateTime.utc(2026, 11, 30, 15, 0);
      final config = ScheduleCadenceConfig(
        publishMode: YouTubePublishMode.dailySlots,
        startLocal: DateTime.utc(2026, 11, 30, 16, 0),
        dailySlots: const ['12:00', '18:00', '21:00'],
      );

      final slots = YouTubeScheduleCalculator.computeTimestamps(
        count: 4,
        config: config,
        nowUtcOverride: nowUtc,
      );

      expect(
        slots,
        equals([
          '2026-11-30T18:00:00Z',
          '2026-11-30T21:00:00Z',
          '2026-12-01T12:00:00Z',
          '2026-12-01T18:00:00Z',
        ]),
      );
    });

    test(
      'Local windows enforce maxPerDay, skipWeekdays, skipDates, and guard all-7-days',
      () {
        final nowUtc = DateTime.utc(2026, 12, 7, 6, 0); // Mon 2026-12-07
        final config = ScheduleCadenceConfig(
          publishMode: YouTubePublishMode.dailySlots,
          startLocal: DateTime.utc(2026, 12, 7, 7, 0),
          dailySlots: const ['08:30', '13:00', '18:00', '21:30'],
          maxPerDay: 2,
          skipWeekdays: const [2], // Skip Tuesday 2026-12-08
          skipDates: const ['2026-12-09'], // Skip Wednesday 2026-12-09
        );

        final slots = YouTubeScheduleCalculator.computeTimestamps(
          count: 5,
          config: config,
          nowUtcOverride: nowUtc,
        );
        expect(
          slots,
          equals([
            '2026-12-07T08:30:00Z',
            '2026-12-07T13:00:00Z',
            '2026-12-10T08:30:00Z',
            '2026-12-10T13:00:00Z',
            '2026-12-11T08:30:00Z',
          ]),
        );

        expect(
          () => YouTubeScheduleCalculator.computeTimestamps(
            count: 2,
            config: config.copyWith(skipWeekdays: const [1, 2, 3, 4, 5, 6, 7]),
            nowUtcOverride: nowUtc,
          ),
          throwsArgumentError,
        );

        final intSlots = YouTubeScheduleCalculator.computeTimestamps(
          count: 3,
          config: ScheduleCadenceConfig(
            publishMode: YouTubePublishMode.interval,
            startLocal: DateTime.utc(2026, 12, 7, 10, 0),
            intervalHours: 4.0,
            maxPerDay: 2,
            skipWeekdays: const [2],
          ),
          nowUtcOverride: nowUtc,
        );
        expect(
          intSlots,
          equals([
            '2026-12-07T10:00:00Z',
            '2026-12-07T14:00:00Z',
            '2026-12-09T10:00:00Z',
          ]),
        );

        expect(
          YouTubeScheduleCalculator.classifyPeriodLabel(
            DateTime(2026, 12, 7, 8, 30),
          ),
          equals('Morning'),
        );
        expect(
          YouTubeScheduleCalculator.classifyPeriodLabel(
            DateTime(2026, 12, 7, 13, 0),
          ),
          equals('Afternoon'),
        );
        expect(
          YouTubeScheduleCalculator.classifyPeriodLabel(
            DateTime(2026, 12, 7, 18, 0),
          ),
          equals('Evening'),
        );
        expect(
          YouTubeScheduleCalculator.classifyPeriodLabel(
            DateTime(2026, 12, 7, 21, 30),
          ),
          equals('Before Night'),
        );
      },
    );

    test('YouTubeMetadataNormalizer enforces #Shorts and character limits', () {
      final longTitle = 'A' * 120;
      final lotsOfTags = List.generate(40, (i) => 'action_movie_keyword_$i');

      final res = YouTubeMetadataNormalizer.normalize(
        rawTitle: longTitle,
        rawDescription: 'Scene recap highlight!',
        rawTags: lotsOfTags,
        categoryId: '24',
        seriesTitle: 'Jailer_2',
        partIndex: 2,
        totalParts: 10,
        playlistUrl: 'https://www.youtube.com/playlist?list=PL123',
      );

      expect(res.title.length <= 100, isTrue);
      expect(res.title.endsWith('#Shorts'), isTrue);
      expect(res.description, contains('PL123'));
      expect(res.description, contains('#Shorts'));
      expect(res.tags.join(',').length <= 500, isTrue);
    });
  });

  group('Gemini, PKCE OAuth, and Resumable YouTube Upload Mock Server Tests',
      () {
    test(
      'GeminiMetadataService calls Gemini API and falls back cleanly when unconfigured',
      () async {
        final mockGemini =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockGemini.listen((req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'text': jsonEncode({
                          'title': 'He Escaped At The Last Second',
                          'description': 'Part 1 thriller scene recap.',
                          'tags': ['thriller', 'action', 'movieclips'],
                          'categoryId': '1',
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

        try {
          final svc = GeminiMetadataService(
            videoProcessor: FakeVideoProcessor(),
            geminiBaseUrl: 'http://127.0.0.1:${mockGemini.port}',
          );
          const item = YouTubePublishItem(
            partIndex: 1,
            totalParts: 4,
            clipPath: '',
            clipName: 'clip_001.mp4',
            durationSeconds: 60.0,
            title: 'Init',
            description: 'Init',
          );
          final cadence = ScheduleCadenceConfig(
            startLocal: DateTime.utc(2026, 12, 1, 12, 0),
            seriesTitle: 'Action Cut',
          );

          final aiRes = await svc.generateForClip(
            geminiApiKey: 'test_gemini_key',
            item: item,
            cadence: cadence,
          );
          expect(aiRes.source, equals('gemini'));
          expect(aiRes.title, equals('He Escaped At The Last Second #Shorts'));
          expect(aiRes.categoryId, equals('1'));

          final fallbackRes = await svc.generateForClip(
            geminiApiKey: '',
            item: item,
            cadence: cadence,
          );
          expect(fallbackRes.source, equals('offline_fallback'));
          expect(fallbackRes.title, contains('#Shorts'));
        } finally {
          await mockGemini.close(force: true);
        }
      },
    );

    test(
      'Multi-provider OpenAI-compatible AI & separate YouTubeAiSettings persist cleanly',
      () async {
        final mockOpenAi =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockOpenAi.listen((req) async {
          expect(req.uri.path, equals('/v1/chat/completions'));
          expect(
            req.headers.value(HttpHeaders.authorizationHeader),
            equals('Bearer separate_ai_key_99'),
          );
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'title': 'Cross-Provider Virality #Shorts',
                      'description': 'Decoupled AI provider output.',
                      'tags': ['shorts', 'openai', 'custom'],
                      'categoryId': '28',
                      'defaultLanguage': 'en',
                      'defaultAudioLanguage': 'en',
                      'pinnedComment': 'Which part was best?',
                      'containsSyntheticMedia': false,
                    }),
                  },
                },
              ],
            }),
          );
          await req.response.close();
        });

        try {
          const store = YouTubeCredentialsStore();
          const aiCfg = YouTubeAiSettings(
            provider: YouTubeAiProvider.openai,
            apiKey: 'separate_ai_key_99',
            model: 'gpt-4o-mini',
            accountLabel: 'ai-work@example.com',
          );
          await store.saveClientId('yt_channel_client_id');
          await store.saveAiSettings(aiCfg);
          final snap = await store.loadSnapshot();
          expect(snap.clientId, equals('yt_channel_client_id'));
          expect(snap.aiSettings.provider, equals(YouTubeAiProvider.openai));
          expect(snap.aiSettings.apiKey, equals('separate_ai_key_99'));
          expect(snap.aiSettings.accountLabel, equals('ai-work@example.com'));

          final svc =
              GeminiMetadataService(videoProcessor: FakeVideoProcessor());
          final localCfg = aiCfg.copyWith(
            baseUrl: 'http://127.0.0.1:${mockOpenAi.port}/v1',
          );
          final conn = await svc.testConnection(localCfg);
          expect(conn.ok, isTrue);

          final res = await svc.generateForClip(
            geminiApiKey: '',
            aiSettings: localCfg,
            item: const YouTubePublishItem(
              partIndex: 1,
              totalParts: 2,
              clipPath: '',
              clipName: 'clip_001.mp4',
              durationSeconds: 30.0,
              title: 'Draft',
              description: 'Draft',
            ),
            cadence: ScheduleCadenceConfig(
              startLocal: DateTime.utc(2026, 12, 7, 8, 30),
              seriesTitle: 'Tech Clips',
            ),
          );
          expect(res.source, equals('openai'));
          expect(res.title, equals('Cross-Provider Virality #Shorts'));
          expect(res.categoryId, equals('28'));

          final offConn = await svc.testConnection(
            const YouTubeAiSettings(provider: YouTubeAiProvider.offline),
          );
          expect(offConn.ok, isTrue);
        } finally {
          await mockOpenAi.close(force: true);
        }
      },
    );

    test(
      'YouTubeOAuthService executes PKCE loopback handshake & stores channel tokens',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('yt_oauth_test_');
        final mockGoogle =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockGoogle.listen((req) async {
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/token') {
            req.response.write(
              jsonEncode({
                'access_token': 'acc_tok_123',
                'refresh_token': 'ref_tok_456',
                'expires_in': 3600,
              }),
            );
          } else if (req.uri.path == '/channels') {
            req.response.write(
              jsonEncode({
                'items': [
                  {
                    'id': 'UC_TEST_99',
                    'snippet': {'title': 'StoryFeed Creator Lab'},
                  },
                ],
              }),
            );
          }
          await req.response.close();
        });

        try {
          final store = YouTubeCredentialsStore(overrideDirectory: tmpDir);
          final oauth = YouTubeOAuthService(
            store: store,
            authEndpoint: 'http://127.0.0.1:${mockGoogle.port}/auth',
            tokenEndpoint: 'http://127.0.0.1:${mockGoogle.port}/token',
            apiBaseUrl: 'http://127.0.0.1:${mockGoogle.port}',
            openUrlOverride: (authUrl) async {
              final uri = Uri.parse(authUrl);
              final redirect = Uri.parse(uri.queryParameters['redirect_uri']!);
              final state = uri.queryParameters['state']!;
              final client = HttpClient();
              final cbReq = await client.getUrl(
                redirect.replace(
                  queryParameters: {'code': 'auth_code_xyz', 'state': state},
                ),
              );
              final cbRes = await cbReq.close();
              await cbRes.drain<void>();
              client.close(force: true);
            },
          );

          final rec = await oauth.connectChannel(clientId: 'client_id_abc');
          expect(rec.accessToken, equals('acc_tok_123'));
          expect(rec.refreshToken, equals('ref_tok_456'));
          expect(rec.channelId, equals('UC_TEST_99'));
          expect(rec.channelTitle, equals('StoryFeed Creator Lab'));
        } finally {
          await mockGoogle.close(force: true);
          await tmpDir.delete(recursive: true);
        }
      },
    );

    test(
      'YouTubeUploadService streams resumable chunks with private + publishAt scheduling and playlist insert',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('yt_up_test_');
        final fakeMp4 = File('${tmpDir.path}/clip_001.mp4');
        await fakeMp4.writeAsBytes(List<int>.filled(70000, 42));

        final receivedMeta = <Map<String, Object?>>[];
        final mockYt = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var chunksSeen = 0;

        mockYt.listen((req) async {
          final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
          if (req.method == 'POST' && req.uri.path == '/upload/videos') {
            receivedMeta.add(
              Map<String, Object?>.from(
                jsonDecode(utf8.decode(body)) as Map,
              ),
            );
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${mockYt.port}/resumable_session_1',
            );
          } else if (req.method == 'PUT' &&
              req.uri.path == '/resumable_session_1') {
            chunksSeen++;
            if (chunksSeen == 1) {
              req.response.statusCode = 308;
              req.response.headers.set('range', 'bytes=0-${body.length - 1}');
            } else {
              req.response.statusCode = HttpStatus.ok;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({'id': 'YT_VIDEO_888'}));
            }
          } else if (req.uri.path == '/playlists') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'id': 'PL_SERIES_77'}));
          } else if (req.uri.path == '/playlistItems') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'id': 'PLI_1'}));
          }
          await req.response.close();
        });

        try {
          final uploader = YouTubeUploadService(
            apiBaseUrl: 'http://127.0.0.1:${mockYt.port}',
            uploadUrl: 'http://127.0.0.1:${mockYt.port}/upload/videos',
            chunkSizeBytes: 40000,
          );
          final cadence = ScheduleCadenceConfig(
            publishMode: YouTubePublishMode.interval,
            startLocal: DateTime.utc(2026, 12, 1, 14, 0),
            seriesTitle: 'Demo_Series',
          );
          const item = YouTubePublishItem(
            partIndex: 1,
            totalParts: 2,
            clipPath: '',
            clipName: 'clip_001.mp4',
            durationSeconds: 30.0,
            title: 'Part 1 Test Hook #Shorts',
            description: 'Hook desc',
            tags: ['demo', 'shorts'],
            publishAtUtc: '2026-12-01T14:00:00Z',
          );

          final pl = await uploader.createPlaylist(
            accessToken: 'tok',
            title: 'Demo Series',
            description: 'All parts',
          );
          expect(pl.playlistId, equals('PL_SERIES_77'));

          final result = await uploader.uploadClipResumable(
            accessToken: 'tok',
            item: YouTubePublishItem(
              partIndex: item.partIndex,
              totalParts: item.totalParts,
              clipPath: fakeMp4.path,
              clipName: item.clipName,
              durationSeconds: item.durationSeconds,
              title: item.title,
              description: item.description,
              tags: item.tags,
              publishAtUtc: item.publishAtUtc,
            ),
            cadence: cadence,
            playlistUrl: pl.playlistUrl,
          );
          expect(result.videoId, equals('YT_VIDEO_888'));
          expect(chunksSeen, equals(2));

          final statusMap =
              Map<String, Object?>.from(receivedMeta.first['status'] as Map);
          expect(statusMap['privacyStatus'], equals('private'));
          expect(statusMap['publishAt'], equals('2026-12-01T14:00:00Z'));

          await uploader.addVideoToPlaylist(
            accessToken: 'tok',
            playlistId: pl.playlistId,
            videoId: result.videoId,
          );
        } finally {
          await mockYt.close(force: true);
          await tmpDir.delete(recursive: true);
        }
      },
    );
  });

  group('YouTubePublishScreen Widget Tests', () {
    testWidgets('Renders queue, setup, schedule controls, and edit dialog', (
      tester,
    ) async {
      final clips = [
        ExportedClip(
          path: '/movies/clip_001.mp4',
          fileName: 'clip_001.mp4',
          partIndex: 1,
          totalParts: 2,
          duration: const Duration(seconds: 60),
          sizeInBytes: 1024,
          createdAt: DateTime(2026, 11, 30),
        ),
        ExportedClip(
          path: '/movies/clip_002.mp4',
          fileName: 'clip_002.mp4',
          partIndex: 2,
          totalParts: 2,
          duration: const Duration(seconds: 60),
          sizeInBytes: 1024,
          createdAt: DateTime(2026, 11, 30),
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: YouTubePublishScreen(
              initialClips: clips,
              seriesBaseName: 'Jailer_2',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('YouTube & AI Publish'), findsOneWidget);
      expect(find.text('YouTube Channel Account'), findsOneWidget);
      expect(find.text('AI Metadata Engine'), findsOneWidget);

      final mainScroll = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Local Windows'),
        200,
        scrollable: mainScroll,
      );
      expect(find.text('Local Windows'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Before Night'),
        200,
        scrollable: mainScroll,
      );
      expect(find.text('Morning'), findsOneWidget);
      expect(find.text('Before Night'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Max Videos / Day: 4'),
        200,
        scrollable: mainScroll,
      );
      expect(find.text('Max Videos / Day: 4'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('YouTube Studio Options (Category, AI, License)'),
        200,
        scrollable: mainScroll,
      );
      expect(
        find.text('YouTube Studio Options (Category, AI, License)'),
        findsOneWidget,
      );

      final queueHeaderFinder = find.text(
        'Publish Queue (2 clips • 0 scheduled)',
      );
      await tester.drag(mainScroll, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.ensureVisible(queueHeaderFinder);
      expect(queueHeaderFinder, findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              RegExp(
                r'\((Morning|Afternoon|Evening|Before Night)\)',
              ).hasMatch(w.data ?? ''),
        ),
        findsWidgets,
      );

      final editBtn = find.byIcon(Icons.edit_outlined).first;
      await tester.ensureVisible(editBtn);
      await tester.pumpAndSettle();
      await tester.tap(editBtn);
      await tester.pumpAndSettle();
      expect(find.text('Part 1 Metadata'), findsOneWidget);
      expect(find.text('Regen AI'), findsOneWidget);
      expect(find.text('Pick Image'), findsOneWidget);
      expect(
        find.text('Advanced Studio Options & Disclosures'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    test(
      'Standard video format omits #Shorts and immediate modes skip schedule timestamps',
      () {
        expect(
          YouTubeMetadataNormalizer.resolveIsShort(
            YouTubeVideoFormat.auto,
            durationSeconds: 45,
            width: 1920,
            height: 1080,
          ),
          isFalse,
        );
        final res = YouTubeMetadataNormalizer.normalize(
          rawTitle: 'Deep Architecture Tutorial',
          rawDescription: 'Full end to end guide.',
          rawTags: const ['flutter', 'tutorial'],
          categoryId: '28',
          seriesTitle: 'FlutterCourse',
          partIndex: 1,
          totalParts: 1,
          isShort: false,
          defaultLanguage: 'en',
          defaultAudioLanguage: 'hi',
          pinnedComment: 'Download source code from GitHub!',
          containsSyntheticMedia: true,
        );
        expect(res.isShort, isFalse);
        expect(res.title.contains('#Shorts'), isFalse);
        expect(res.description.contains('#Shorts'), isFalse);
        expect(res.defaultAudioLanguage, equals('hi'));
        expect(res.containsSyntheticMedia, isTrue);

        for (final mode in [
          YouTubePublishMode.publicNow,
          YouTubePublishMode.unlistedNow,
          YouTubePublishMode.privateDraft,
        ]) {
          final slots = YouTubeScheduleCalculator.computeTimestamps(
            count: 2,
            config: ScheduleCadenceConfig(
              publishMode: mode,
              startLocal: DateTime.utc(2026, 12, 1, 10, 0),
            ),
          );
          expect(slots, equals(const ['', '']));
        }
      },
    );

    test(
      'YouTubePublishPayloadBuilder maps all official Studio API fields accurately',
      () {
        final cadence = ScheduleCadenceConfig(
          publishMode: YouTubePublishMode.publicNow,
          startLocal: DateTime.utc(2026, 12, 1, 12, 0),
          seriesTitle: 'TechTalk',
          videoFormat: YouTubeVideoFormat.standardVideo,
          defaultCategoryId: '28',
          language: 'en',
          defaultAudioLanguage: 'ta',
          licenseType: YouTubeLicenseType.creativeCommon,
          containsSyntheticMedia: true,
          hasPaidPromotion: true,
          embeddable: false,
          publicStatsViewable: false,
          notifySubscribers: false,
          recordingDate: '2026-11-29',
        );
        const item = YouTubePublishItem(
          partIndex: 1,
          totalParts: 1,
          clipPath: '/tmp/v.mp4',
          clipName: 'v.mp4',
          durationSeconds: 240,
          width: 1920,
          height: 1080,
          title: 'Clean Architecture Deep Dive',
          description: 'Walkthrough of all layers',
          tags: ['dart', 'architecture'],
          categoryId: '28',
        );

        final built = YouTubePublishPayloadBuilder.buildVideoInsertPayload(
          item: item,
          cadence: cadence,
        );
        expect(
          built.queryParams['part'],
          equals('snippet,status,recordingDetails,paidProductPlacementDetails'),
        );
        expect(built.queryParams['notifySubscribers'], equals('false'));
        final snippet =
            built.resourceBody['snippet'] as Map<String, Object?>? ?? const {};
        final status =
            built.resourceBody['status'] as Map<String, Object?>? ?? const {};
        final recDetails =
            built.resourceBody['recordingDetails'] as Map<String, Object?>? ??
                const {};
        final promo = built.resourceBody['paidProductPlacementDetails']
                as Map<String, Object?>? ??
            const {};
        expect(snippet['defaultAudioLanguage'], equals('ta'));
        expect(status['privacyStatus'], equals('public'));
        expect(status.containsKey('publishAt'), isFalse);
        expect(status['containsSyntheticMedia'], isTrue);
        expect(status['license'], equals('creativeCommon'));
        expect(status['embeddable'], isFalse);
        expect(status['publicStatsViewable'], isFalse);
        expect(recDetails['recordingDate'], equals('2026-11-29T00:00:00Z'));
        expect(promo['hasPaidProductPlacement'], isTrue);
      },
    );

    test(
      'YouTubeThumbnailService uploads JPEG bytes to thumbnails.set endpoint',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('yt_thumb_test_');
        final thumbFile = File('${tmpDir.path}/cover.jpg');
        await thumbFile
            .writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

        String? seenQuery;
        String? seenAuth;
        String? seenContentType;
        int seenBytes = 0;

        final mockYt = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockYt.listen((req) async {
          seenQuery = req.uri.query;
          seenAuth = req.headers.value('authorization');
          seenContentType = req.headers.value('content-type');
          final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
          seenBytes = body.length;
          req.response
            ..statusCode = 200
            ..write('{"items":[]}');
          await req.response.close();
        });

        try {
          final svc = YouTubeThumbnailService(
            thumbnailUploadUrl:
                'http://127.0.0.1:${mockYt.port}/upload/youtube/v3/thumbnails/set',
          );
          final ok = await svc.uploadCustomThumbnail(
            accessToken: 'tok_abc',
            videoId: 'vid_xyz',
            thumbnailPath: thumbFile.path,
          );
          expect(ok, isTrue);
          expect(seenQuery, contains('videoId=vid_xyz'));
          expect(seenQuery, contains('uploadType=media'));
          expect(seenAuth, equals('Bearer tok_abc'));
          expect(seenContentType, equals('image/jpeg'));
          expect(seenBytes, equals(8));
        } finally {
          await mockYt.close(force: true);
          await tmpDir.delete(recursive: true);
        }
      },
    );

    testWidgets(
      'Renders without overflow on 320dp compact phone at 1.6x font and uses 2-pane tablet layout at 900dp',
      (tester) async {
        final clips = [
          ExportedClip(
            path: '/movies/clip_001.mp4',
            fileName: 'clip_001.mp4',
            partIndex: 1,
            totalParts: 1,
            duration: const Duration(seconds: 60),
            sizeInBytes: 1024,
            createdAt: DateTime(2026, 11, 30),
          ),
        ];

        // 1. Compact narrow phone (320x640) with 1.6x font scaling.
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.6),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
              home: YouTubePublishScreen(
                initialClips: clips,
                seriesBaseName: 'NarrowPhoneTest',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Expand Studio Options on narrow width to confirm zero Dropdown/Switch overflows.
        final mainScroll = find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        );
        final studioHeader = find.text(
          'YouTube Studio Options (Category, AI, License)',
        );
        await tester.scrollUntilVisible(
          studioHeader,
          200,
          scrollable: mainScroll.first,
        );
        await tester.ensureVisible(studioHeader);
        await tester.pumpAndSettle();
        await tester.tap(studioHeader);
        await tester.pumpAndSettle();

        // Open Edit Dialog & expand Advanced Studio Options on 320dp width.
        final editBtnFinder = find.byIcon(Icons.edit_outlined);
        await tester.scrollUntilVisible(
          editBtnFinder,
          200,
          scrollable: mainScroll.first,
        );
        await tester.ensureVisible(editBtnFinder.first);
        await tester.pumpAndSettle();
        await tester.tap(editBtnFinder.first);
        await tester.pumpAndSettle();

        final dialogScroll = find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(SingleChildScrollView),
        );
        final advTile = find.text('Advanced Studio Options & Disclosures');
        await tester.drag(dialogScroll.first, const Offset(0, -350));
        await tester.pumpAndSettle();
        await tester.ensureVisible(advTile);
        await tester.pumpAndSettle();
        await tester.tap(advTile);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Toggle a weekday chip on compact 320dp screen (scroll up back to Schedule Card).
        final monChip = find.text('Mon');
        await tester.scrollUntilVisible(
          monChip,
          -200,
          scrollable: mainScroll.first,
        );
        await tester.ensureVisible(monChip);
        await tester.pumpAndSettle();
        await tester.tap(monChip);
        await tester.pumpAndSettle();

        // 2. Wide tablet (900x800) shows both setup panel and queue side-by-side simultaneously.
        tester.view.physicalSize = const Size(900, 800);
        await tester.pumpAndSettle();
        expect(find.text('YouTube Channel Account'), findsOneWidget);
        expect(find.text('AI Metadata Engine'), findsOneWidget);
        expect(
          find.text('Publish Queue (1 clips • 0 scheduled)'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Shows setup, multi-key Gemini controls, and folder/video picker even when queue is empty',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: YouTubePublishScreen(initialClips: []),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('YouTube Channel Account'), findsOneWidget);
        expect(find.text('AI Metadata Engine'), findsOneWidget);
        final mainScroll = find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        );
        final chooseFolder = find.text('Choose Folder');
        await tester.scrollUntilVisible(
          chooseFolder,
          200,
          scrollable: mainScroll.first,
        );
        expect(chooseFolder, findsOneWidget);
        expect(find.text('Pick Videos'), findsOneWidget);
        expect(find.text('Device Folders'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'GeminiMetadataService auto-switches keys on quota/expiry and falls back offline until reset',
      () async {
        final calls = <String>[];
        var k2Status = 200;
        final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => srv.close(force: true));

        srv.listen((req) async {
          await req.drain<void>();
          final key = req.uri.queryParameters['key'] ?? '';
          calls.add(key);
          if (key == 'k1_quota') {
            req.response.statusCode = 429;
            req.response.write(
              jsonEncode({
                'error': {
                  'code': 429,
                  'message': 'RESOURCE_EXHAUSTED quota',
                },
              }),
            );
          } else if (key == 'k2_second' && k2Status == 200) {
            req.response.statusCode = 200;
            req.response.write(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {
                          'text': jsonEncode({
                            'title': 'AI Hook #Shorts',
                            'description': 'Story recap',
                            'tags': ['shorts', 'recap'],
                            'categoryId': '24',
                            'defaultLanguage': 'en',
                            'defaultAudioLanguage': 'en',
                            'pinnedComment': 'Part 2 next!',
                            'containsSyntheticMedia': false,
                          }),
                        },
                      ],
                    },
                  },
                ],
              }),
            );
          } else {
            req.response.statusCode = 403;
            req.response.write(
              jsonEncode({
                'error': {
                  'code': 403,
                  'message': 'API_KEY_INVALID expired',
                },
              }),
            );
          }
          await req.response.close();
        });

        final svc = GeminiMetadataService(
          videoProcessor: FakeVideoProcessor(),
          geminiBaseUrl: 'http://127.0.0.1:${srv.port}',
        );
        const item = YouTubePublishItem(
          clipPath: '/tmp/clip_001.mp4',
          clipName: 'clip_001.mp4',
          partIndex: 1,
          totalParts: 2,
          durationSeconds: 179.0,
          width: 1080,
          height: 1920,
          title: 'Initial Title',
          description: 'Initial Description',
        );
        final cadence = ScheduleCadenceConfig(
          seriesTitle: 'Jailer 2',
          startLocal: DateTime(2026, 12, 2, 10, 0),
        );

        var states = <String, GeminiKeyState>{};
        final settings = YouTubeAiSettings(
          provider: YouTubeAiProvider.gemini,
          apiKey: 'k1_quota',
          apiKeys: const ['k1_quota', 'k2_second'],
          baseUrl: 'http://127.0.0.1:${srv.port}',
        );

        final res1 = await svc.generateForClip(
          geminiApiKey: 'k1_quota',
          aiSettings: settings,
          item: item,
          cadence: cadence,
          onKeyStatesUpdated: (next) => states = next,
        );
        expect(res1.source, equals('gemini'));
        expect(res1.title, contains('AI Hook'));
        expect(calls, equals(['k1_quota', 'k2_second']));
        expect(states['k1_quota']?.status, equals(GeminiKeyStatus.exhausted));

        // Now second key also expires -> fails over cleanly to offline fallback
        k2Status = 403;
        calls.clear();
        final res2 = await svc.generateForClip(
          geminiApiKey: 'k1_quota',
          aiSettings: settings.copyWith(geminiKeyStates: states),
          item: item,
          cadence: cadence,
          onKeyStatesUpdated: (next) => states = next,
        );
        expect(res2.source, equals('offline_fallback'));
        expect(calls, equals(['k2_second'])); // k1_quota was skipped
        expect(states['k2_second']?.status, equals(GeminiKeyStatus.expired));

        // Third call while all keys blocked -> skips all HTTP requests
        calls.clear();
        final res3 = await svc.generateForClip(
          geminiApiKey: 'k1_quota',
          aiSettings: settings.copyWith(geminiKeyStates: states),
          item: item,
          cadence: cadence,
        );
        expect(res3.source, equals('offline_fallback'));
        expect(calls, isEmpty);

        // Store reset recovers keys
        SharedPreferences.setMockInitialValues({});
        const store = YouTubeCredentialsStore();
        await store.saveAiSettings(settings.copyWith(geminiKeyStates: states));
        var snap = await store.loadSnapshot();
        expect(snap.aiSettings.availableKeys, isEmpty);
        await store.resetGeminiKeyStates();
        snap = await store.loadSnapshot();
        expect(snap.aiSettings.availableKeys.length, equals(2));
      },
    );

    testWidgets(
      'YouTubeQueueItemCard displays exact millisecond length, >180s notice, and single-video title cleanly',
      (tester) async {
        expect(
          YouTubePublishItem.formatDurationWithMs(179.083),
          equals('02:59.083 (179.083s)'),
        );
        expect(
          YouTubePublishItem.formatDurationWithMs(3661.5),
          equals('01:01:01.500 (3661.500s)'),
        );
        expect(
          YouTubePublishItem.formatDurationWithMs(0),
          equals('Probing length...'),
        );

        final cadence = ScheduleCadenceConfig(
          seriesTitle: 'FullVideo',
          startLocal: DateTime(2026, 12, 2, 10, 0),
        );
        const overCapItem = YouTubePublishItem(
          partIndex: 1,
          totalParts: 1,
          clipPath: '/tmp/full_video.mp4',
          clipName: 'full_video.mp4',
          durationSeconds: 180.083,
          width: 1080,
          height: 1920,
          title: 'Standalone Full Upload',
          description: 'Uploaded directly without splitting',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: YouTubeQueueItemCard(
                item: overCapItem,
                cadence: cadence,
                onToggle: (_) {},
                onEdit: () {},
              ),
            ),
          ),
        );

        expect(find.text('Standalone Full Upload'), findsOneWidget);
        expect(
          find.text('Length: 03:00.083 (180.083s) • >180s uploads as Video'),
          findsOneWidget,
        );
      },
    );

    test(
      'YouTubePublishedLedger persists uploaded status across different folders and preserves fresh ms duration',
      () async {
        SharedPreferences.setMockInitialValues({});
        const persistence = YouTubeQueuePersistence();
        const ledger = YouTubePublishedLedger();
        final cadence = ScheduleCadenceConfig(
          seriesTitle: 'WebSeries',
          startLocal: DateTime(2026, 12, 2, 10, 0),
        );

        const publishedClip = YouTubePublishItem(
          partIndex: 1,
          totalParts: 2,
          clipPath: '/old/WebSeries_part_001.mp4',
          clipName: 'WebSeries_part_001.mp4',
          durationSeconds: 179.045,
          selected: false,
          status: YouTubeItemStatus.published,
          title: 'Part 1',
          description: 'Desc',
          videoId: 'yt_vid_001',
          studioUrl: 'https://studio.youtube.com/video/yt_vid_001/edit',
          publishAtUtc: '2026-12-03T08:30:00Z',
        );
        await ledger.recordPublished(publishedClip, channelId: 'ch_123');

        // Overwrite single-queue checkpoint with another unrelated project
        await persistence.saveCheckpoint(
          seriesTitle: 'OtherProject',
          playlistId: '',
          playlistUrl: '',
          items: const [],
          channelId: 'ch_123',
        );

        // Reload original folder with fresh millisecond clips
        final reloaded = await persistence.prepareInitialQueue(
          clips: [
            ExportedClip(
              path: 'content://saf/WebSeries_part_001.mp4',
              fileName: 'WebSeries_part_001.mp4',
              partIndex: 1,
              totalParts: 2,
              duration: const Duration(milliseconds: 179045),
              sizeInBytes: 5000000,
              createdAt: DateTime(2026, 12, 1),
            ),
            ExportedClip(
              path: 'content://saf/WebSeries_part_002.mp4',
              fileName: 'WebSeries_part_002.mp4',
              partIndex: 2,
              totalParts: 2,
              duration: const Duration(milliseconds: 142310),
              sizeInBytes: 4200000,
              createdAt: DateTime(2026, 12, 1),
            ),
          ],
          cadence: cadence,
          playlistUrl: '',
          channelId: 'ch_123',
        );

        expect(reloaded.items[0].status, equals(YouTubeItemStatus.published));
        expect(reloaded.items[0].selected, isFalse);
        expect(reloaded.items[0].videoId, equals('yt_vid_001'));
        expect(reloaded.items[0].durationSeconds, closeTo(179.045, 0.0001));
        expect(
          reloaded.items[0].clipPath,
          equals('content://saf/WebSeries_part_001.mp4'),
        );

        expect(reloaded.items[1].status, equals(YouTubeItemStatus.pending));
        expect(reloaded.items[1].selected, isTrue);
        expect(reloaded.items[1].durationSeconds, closeTo(142.310, 0.0001));
      },
    );

    test(
      'YouTubeClipSourceLoader.loadFromFolderOrUri loads all videos recursively without dropping duplicate indices',
      () async {
        final tmp = await Directory.systemTemp.createTemp('yt_folder_test_');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final sub = Directory('${tmp.path}/Nested');
        await sub.create(recursive: true);
        final files = [
          File('${tmp.path}/SeriesA_part_001.mp4'),
          File('${tmp.path}/SeriesA_part_002.mp4'),
          File('${sub.path}/SeriesB_part_001.mp4'),
          File('${sub.path}/Standalone.mkv'),
        ];
        for (final f in files) {
          await f.writeAsBytes(List<int>.filled(4096, 1));
        }

        const loader = YouTubeClipSourceLoader();
        final loaded = await loader.loadFromFolderOrUri(tmp.path);
        expect(loaded.clips.length, equals(4));
        expect(
          loaded.clips.map((c) => c.fileName).toSet(),
          equals({
            'SeriesA_part_001.mp4',
            'SeriesB_part_001.mp4',
            'SeriesA_part_002.mp4',
            'Standalone.mkv',
          }),
        );
      },
    );

    test(
      'YouTubeBatchCoordinator invokes pre-upload Shorts safe-trim on 180s Shorts and deletes temp file',
      () async {
        final tmp = await Directory.systemTemp.createTemp('yt_safeshort_test_');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final origFile = File('${tmp.path}/orig_180s.mp4');
        await origFile.writeAsBytes(List<int>.filled(4096, 1));
        final safeTempFile = File('${tmp.path}/safe_179s.mp4');
        var uploadedLen = 0;

        final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => srv.close(force: true));
        srv.listen((req) async {
          final bodyBytes = await req.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          if (req.method == 'POST') {
            req.response.statusCode = 200;
            req.response.headers.set(
              'location',
              'http://127.0.0.1:${srv.port}/upload/session_1',
            );
          } else if (req.method == 'PUT') {
            uploadedLen += bodyBytes.length;
            req.response.statusCode = 200;
            req.response.write(jsonEncode({'id': 'vid_short_179'}));
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        SharedPreferences.setMockInitialValues({});
        final store = YouTubeCredentialsStore(overrideDirectory: tmp);
        await store.saveTokens(
          YouTubeTokenRecord(
            clientId: 'cid',
            accessToken: 'tok_valid',
            refreshToken: 'rtok',
            expiresAtEpochSec:
                DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
          ),
        );

        String? preparedForPath;
        final fakeProc = FakeVideoProcessor()
          ..onPrepareShortsSafeClip = (srcPath) async {
            preparedForPath = srcPath;
            await safeTempFile.writeAsBytes(List<int>.filled(2048, 7));
            return safeTempFile.path;
          };

        final base = 'http://127.0.0.1:${srv.port}';
        final coordinator = YouTubeBatchCoordinator(
          geminiService: GeminiMetadataService(videoProcessor: fakeProc),
          oauthService: YouTubeOAuthService(store: store),
          uploadService: YouTubeUploadService(
            apiBaseUrl: base,
            uploadUrl: '$base/upload/youtube/v3/videos',
          ),
        );

        final res = await coordinator.publishBatch(
          items: [
            YouTubePublishItem(
              partIndex: 1,
              totalParts: 1,
              clipPath: origFile.path,
              clipName: 'orig_180s.mp4',
              durationSeconds: 180.0,
              width: 1080,
              height: 1920,
              title: 'Three Min Short #Shorts',
              description: 'Desc',
            ),
          ],
          cadence: ScheduleCadenceConfig(
            seriesTitle: 'Demo',
            publishMode: YouTubePublishMode.publicNow,
            autoCreatePlaylist: false,
            startLocal: DateTime(2026, 12, 2, 10, 0),
          ),
          playlistId: '',
          playlistUrl: '',
          startFromPos: 0,
          onPlaylistReady: (_, __) async {},
          onItemUpdated: (_, __) async {},
          onUploadProgress: (_, __) {},
        );

        expect(res.completedAll, isTrue);
        expect(preparedForPath, equals(origFile.path));
        expect(uploadedLen, equals(2048));
        expect(await safeTempFile.exists(), isFalse);
      },
    );

    test(
      'Anti-copyright guard excludes movie, actor & filename names from AI, fallbacks, queues, playlists, and uploads',
      () async {
        // 1) Sanitizer + Normalizer scrub source & AI-detected film/actor names cleanly
        final norm = YouTubeMetadataNormalizer.normalize(
          rawTitle:
              'Part 1: Jailer 2 (2026) - Part 1: The Revenge Begins! #Shorts',
          rawDescription:
              'Watch Jailer 2 (2026) full movie scene starring Rajinikanth! #Jailer22026 #Shorts',
          rawTags: const [
            'jailer 2',
            'jailer 2 2026',
            'rajinikanth',
            'full movie',
            'plot twist',
            'action',
          ],
          categoryId: '24',
          seriesTitle: 'Jailer_2__2026',
          partIndex: 1,
          totalParts: 5,
          sourceNames: const ['Jailer_2__2026_part_001_1796111671.mp4'],
          blockedTerms: const ['Rajinikanth'],
        );
        expect(norm.title.toLowerCase(), isNot(contains('jailer')));
        expect(norm.title, equals('Part 1: The Revenge Begins! #Shorts'));
        expect(norm.description.toLowerCase(), isNot(contains('jailer')));
        expect(norm.description.toLowerCase(), isNot(contains('rajinikanth')));
        expect(norm.description.toLowerCase(), isNot(contains('full movie')));
        expect(norm.tags.join(',').toLowerCase(), isNot(contains('jailer')));
        expect(
          norm.tags.join(',').toLowerCase(),
          isNot(contains('rajinikanth')),
        );
        expect(norm.tags, containsAll(['plot twist', 'action', 'shorts']));

        // 2) Title containing ONLY movie name falls back to curiosity hook without movie name
        final onlyMovieTitle = YouTubeMetadataNormalizer.normalize(
          rawTitle: 'Pushpa 2 The Rule (2024) #Shorts',
          rawDescription: 'Pushpa 2 The Rule #Pushpa2',
          rawTags: const ['pushpa 2', 'allu arjun'],
          categoryId: '24',
          seriesTitle: 'Pushpa_2_The_Rule_2024',
          partIndex: 2,
          totalParts: 4,
          sourceNames: const ['Pushpa_2_The_Rule_2024_part_002.mp4'],
          blockedTerms: const ['Allu Arjun'],
        );
        expect(onlyMovieTitle.title.toLowerCase(), isNot(contains('pushpa')));
        expect(onlyMovieTitle.title, contains('Wait For That Twist'));
        expect(
          onlyMovieTitle.description.toLowerCase(),
          isNot(contains('pushpa')),
        );
        expect(
          onlyMovieTitle.tags.join(',').toLowerCase(),
          isNot(contains('pushpa')),
        );

        // 3) Offline fallback & playlist builder never embed blocked movie titles by default
        final offline = YouTubeMetadataNormalizer.buildOfflineFallback(
          seriesTitle: 'Jailer_2__2026',
          partIndex: 1,
          totalParts: 6,
          niche: 'Action',
          language: 'en',
          sourceNames: const ['Jailer_2__2026'],
        );
        expect(offline.title.toLowerCase(), isNot(contains('jailer')));
        expect(offline.description.toLowerCase(), isNot(contains('jailer')));
        expect(offline.tags.join(',').toLowerCase(), isNot(contains('jailer')));
        expect(
          YouTubeMetadataHooks.deriveSafePlaylistTitle(
            seriesTitle: 'Jailer 2 (2026)',
            niche: 'Action',
          ).toLowerCase(),
          isNot(contains('jailer')),
        );

        // 4) Queue persistence keeps sourceTitle locally while shielding seriesTitle & items
        SharedPreferences.setMockInitialValues({});
        const persistence = YouTubeQueuePersistence();
        final prep = await persistence.prepareInitialQueue(
          clips: [
            ExportedClip(
              path: '/tmp/Jailer_2__2026_part_001.mp4',
              fileName: 'Jailer_2__2026_part_001.mp4',
              partIndex: 1,
              totalParts: 2,
              duration: const Duration(seconds: 60),
              sizeInBytes: 500000,
              createdAt: DateTime(2026, 12, 1),
            ),
          ],
          cadence: ScheduleCadenceConfig(
            startLocal: DateTime(2026, 12, 2, 10, 0),
          ),
          playlistUrl: '',
          seriesBaseName: 'Jailer_2__2026',
        );
        expect(prep.sourceTitle, equals('Jailer_2__2026'));
        expect(prep.seriesTitle, isEmpty);
        expect(prep.items.first.title.toLowerCase(), isNot(contains('jailer')));
        expect(
          prep.items.first.tags.join(',').toLowerCase(),
          isNot(contains('jailer')),
        );

        // 5) Gemini service enforces NO-MOVIE-NAME rule in prompt & scrubs detectedMediaNames
        String capturedPrompt = '';
        final mockGemini =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockGemini.listen((req) async {
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
          final contents = body['contents'] as List;
          final parts = (contents.first as Map)['parts'] as List;
          capturedPrompt = (parts.last as Map)['text'] as String;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'text': jsonEncode({
                          'title': 'Jailer 2 (2026) — He Never Blinked!',
                          'description':
                              'Rajinikanth enters the room in Jailer 2. #Jailer2',
                          'tags': [
                            'jailer 2',
                            'rajinikanth',
                            'suspense',
                            'trending',
                          ],
                          'categoryId': '24',
                          'defaultLanguage': 'en',
                          'defaultAudioLanguage': 'ta',
                          'pinnedComment': 'Crazy scene in Jailer 2?',
                          'containsSyntheticMedia': false,
                          'detectedMediaNames': ['Jailer 2', 'Rajinikanth'],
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
        try {
          final svc = GeminiMetadataService(
            videoProcessor: FakeVideoProcessor(),
            geminiBaseUrl: 'http://127.0.0.1:${mockGemini.port}',
          );
          final aiRes = await svc.generateForClip(
            geminiApiKey: 'test_key',
            item: prep.items.first,
            cadence: ScheduleCadenceConfig(
              startLocal: DateTime(2026, 12, 2, 10, 0),
              seriesTitle: '',
            ),
          );
          expect(capturedPrompt, contains('NO-MOVIE-NAME'));
          expect(capturedPrompt.toLowerCase(), isNot(contains('jailer')));
          expect(aiRes.title, equals('He Never Blinked! #Shorts'));
          expect(aiRes.description.toLowerCase(), isNot(contains('jailer')));
          expect(
            aiRes.description.toLowerCase(),
            isNot(contains('rajinikanth')),
          );
          expect(aiRes.pinnedComment.toLowerCase(), isNot(contains('jailer')));
          expect(aiRes.tags.join(',').toLowerCase(), isNot(contains('jailer')));
          expect(
            aiRes.tags.join(',').toLowerCase(),
            isNot(contains('rajinikanth')),
          );
          expect(aiRes.tags, containsAll(['suspense', 'trending', 'shorts']));

          // 6) Final upload payload builder also scrubs any leaked movie name
          final leakedItem = prep.items.first.copyWith(
            title: 'Jailer 2 Final Climax #Shorts',
            description: 'From Jailer 2 (2026) starring Rajinikanth',
            tags: const ['jailer 2', 'rajinikanth', 'plot twist'],
            blockedTerms: aiRes.detectedMediaNames,
          );
          final payload = YouTubePublishPayloadBuilder.buildVideoInsertPayload(
            item: leakedItem,
            cadence: ScheduleCadenceConfig(
              startLocal: DateTime(2026, 12, 2, 10, 0),
            ),
          );
          final snip = payload.resourceBody['snippet'] as Map<String, Object?>;
          expect(
            (snip['title'] as String).toLowerCase(),
            isNot(contains('jailer')),
          );
          expect(
            (snip['description'] as String).toLowerCase(),
            isNot(contains('rajinikanth')),
          );
          expect(
            (snip['tags'] as List).join(',').toLowerCase(),
            isNot(contains('jailer')),
          );
        } finally {
          await mockGemini.close(force: true);
        }
      },
    );

    testWidgets(
      'YouTubePublishScreen shows copyright-safe Block Movie & Show Names switch enabled by default',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: YouTubePublishScreen(
                initialClips: [
                  ExportedClip(
                    path: '/tmp/Jailer_2__2026_part_001.mp4',
                    fileName: 'Jailer_2__2026_part_001.mp4',
                    partIndex: 1,
                    totalParts: 1,
                    duration: const Duration(seconds: 60),
                    sizeInBytes: 1024,
                    createdAt: DateTime(2026, 12, 1),
                  ),
                ],
                seriesBaseName: 'Jailer_2__2026',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final mainScroll = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Block Movie & Show Names'),
          200,
          scrollable: mainScroll,
        );
        expect(find.text('Block Movie & Show Names'), findsOneWidget);
        expect(find.text('Safe Story Topic (No Movie Names)'), findsOneWidget);
        expect(find.text('Jailer_2__2026'), findsNothing);
      },
    );
  });
}
