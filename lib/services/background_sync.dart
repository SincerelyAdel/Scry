import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../data/app_database.dart';
import '../data/feed_repository.dart';
import '../data/novel_repository.dart';
import '../state/settings_provider.dart';
import 'chapter_alerts.dart';
import 'feed_fetcher.dart';
import 'ranobes_session.dart';
import 'syncthing_sync.dart';

const _uniqueName = 'scry-periodic-refresh';
const _taskName = 'refreshFeeds';
const _chaptersUniqueName = 'scry-chapter-check';
const _chaptersTaskName = 'checkChapters';
const _downloadsUniqueName = 'scry-downloads';
const _downloadsTaskName = 'downloadNovels';

/// Entry point for the background isolate Workmanager spins up. Must be a
/// top-level function annotated so tree shaking keeps it.
@pragma('vm:entry-point')
void backgroundSyncDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    AppDatabase? db;
    try {
      // Its own connection: closing a shared one would close the app's.
      db = await AppDatabase.open(singleInstance: false);
      // Downloads left queued by an earlier version; QuickNovel does
      // them now.
      if (task == _downloadsTaskName) return true;
      if (task == _chaptersTaskName) {
        await RanobesSession.load();
        final novels = NovelRepository(db, DioFeedFetcher());
        for (final novel in await novels.chaptersToAnnounce()) {
          await ChapterAlerts.announce(novel);
        }
      } else {
        final results = await FeedRepository(db, DioFeedFetcher()).refreshAll();
        await BackgroundSync._record(
          failed: results.where((r) => r.error != null).length,
          total: results.length,
        );
        await _syncthing(db);
      }
      return true;
    } catch (e) {
      debugPrint('Background task $task failed: $e');
      if (task == _taskName) await BackgroundSync._record(error: '$e');
      // false asks Android to retry with backoff.
      return false;
    } finally {
      await db?.close();
    }
  });
}

/// Merges other devices' changes and shares this one's after a background
/// refresh, when Syncthing sync is on.
Future<void> _syncthing(AppDatabase db) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final config = await SyncthingConfig.load(prefs);
  if (!config.enabled) return;
  try {
    await SyncthingSync(
      db,
      config,
      addNovel: NovelRepository(db, DioFeedFetcher()).addNovel,
    ).run();
  } catch (e) {
    // The app shows sync errors when it next syncs.
    debugPrint('Background Syncthing sync failed: $e');
  }
}

/// Periodic feed refresh via Workmanager.
///
/// Only wired up for Android. iOS needs BGTaskScheduler entitlements and
/// AppDelegate registration (see README), and even then the OS decides when
/// to run, so the app just refreshes on launch and on pull-to-refresh there.
class BackgroundSync {
  static bool get supported => !kIsWeb && Platform.isAndroid;

  static const _kLastRun = 'backgroundRefreshAt';
  static const _kLastResult = 'backgroundRefreshResult';
  static const _power = MethodChannel('scry/power');

  /// Remembers how the last background refresh went, for Settings.
  static Future<void> _record({
    int failed = 0,
    int total = 0,
    String? error,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLastRun, DateTime.now().millisecondsSinceEpoch);
    await prefs.setString(
      _kLastResult,
      error != null
          ? 'failed: $error'
          : failed == 0
          ? '$total feeds refreshed'
          : '${total - failed} of $total feeds refreshed',
    );
  }

  /// When the last background refresh ran and how it went, or null if it
  /// never has.
  static Future<(DateTime, String)?> lastRun() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final at = prefs.getInt(_kLastRun);
    if (at == null) return null;
    return (
      DateTime.fromMillisecondsSinceEpoch(at),
      prefs.getString(_kLastResult) ?? '',
    );
  }

  /// False when Android's battery optimization applies to Scry. Android
  /// then puts off background work for apps that aren't opened often,
  /// sometimes for a day or more, which is what makes the refresh
  /// irregular.
  static Future<bool> unrestricted() async {
    if (!supported) return true;
    try {
      return await _power.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ??
          true;
    } on MissingPluginException {
      return true;
    }
  }

  /// Asks Android to leave Scry's background work alone.
  static Future<void> requestUnrestricted() async {
    if (!supported) return;
    try {
      await _power.invokeMethod<void>('requestIgnoreBatteryOptimizations');
    } on MissingPluginException {
      // Tests.
    }
  }

  static Future<void> initialize() async {
    if (!supported) return;
    await Workmanager().initialize(backgroundSyncDispatcher);
    // Downloading moved to QuickNovel; stop runs an earlier version queued.
    await Workmanager().cancelByUniqueName(_downloadsUniqueName);
  }

  /// Schedules (or cancels, for [SyncInterval.off]) the periodic refresh.
  static Future<void> apply(SyncInterval interval) async {
    if (!supported) return;
    final frequency = interval.duration;
    if (frequency == null) {
      await Workmanager().cancelByUniqueName(_uniqueName);
      return;
    }
    await Workmanager().registerPeriodicTask(
      _uniqueName,
      _taskName,
      frequency: frequency,
      // Let Android batch the run anywhere in the last half hour.
      flexInterval: const Duration(minutes: 30),
      constraints: Constraints(
        networkType: NetworkType.connected,
        requiresBatteryNotLow: true,
      ),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  }

  /// Schedules (or cancels) the hourly check for new chapters.
  static Future<void> applyChapterAlerts(bool on) async {
    if (!supported) return;
    if (!on) {
      await Workmanager().cancelByUniqueName(_chaptersUniqueName);
      return;
    }
    await Workmanager().registerPeriodicTask(
      _chaptersUniqueName,
      _chaptersTaskName,
      frequency: const Duration(hours: 1),
      flexInterval: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  }
}
