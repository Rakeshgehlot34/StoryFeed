import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'tables/app_settings_table.dart';
import 'tables/job_events_table.dart';
import 'tables/jobs_table.dart';
import 'tables/parts_table.dart';
import 'tables/projects_table.dart';
import 'tables/sources_table.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    Sources,
    Projects,
    Parts,
    Jobs,
    JobEvents,
    AppSettings,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_sources_fingerprint ON sources(fingerprint);',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_projects_source_id ON projects(source_id);',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_projects_updated_at ON projects(updated_at DESC);',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_parts_project_index ON parts(project_id, part_index);',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_parts_stage_status ON parts(stage, status);',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_jobs_project_state ON jobs(project_id, state);',
          );
          await customStatement(
            'CREATE INDEX IF NOT EXISTS idx_job_events_job_created ON job_events(job_id, created_at);',
          );
          await _ensureYouTubeSeoCacheTable();
        },
        onUpgrade: (m, from, to) async {
          await _ensureYouTubeSeoCacheTable();
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON;');
          await _ensureYouTubeSeoCacheTable();
        },
      );

  Future<void> _ensureYouTubeSeoCacheTable() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS youtube_seo_cache ('
      'cache_key TEXT PRIMARY KEY, '
      'clip_name TEXT NOT NULL, '
      'source_key TEXT NOT NULL, '
      'channel_id TEXT NOT NULL, '
      'payload_json TEXT NOT NULL, '
      'has_ai_seo INTEGER NOT NULL DEFAULT 0, '
      'updated_at INTEGER NOT NULL'
      ');',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_yt_seo_clip_name '
      'ON youtube_seo_cache(clip_name, updated_at DESC);',
    );
  }

  static QueryExecutor _openConnection() {
    return driftDatabase(name: 'shorts_splitter_v1');
  }
}

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() => db.close());
  return db;
});
