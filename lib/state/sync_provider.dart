import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/app_database.dart';
import '../models/novel.dart';
import '../services/syncthing_sync.dart';

/// Runs Syncthing sync while the app is open and keeps its settings and
/// last result for the settings page.
///
/// Syncs when the app opens and comes back to the front, every couple of
/// minutes while it's in use, and writes this device's file when it goes
/// to the background, so the other devices see the latest.
class SyncProvider extends ChangeNotifier {
  SyncProvider(this._prefs, this._db, this._config, {this.addNovel});

  final SharedPreferences _prefs;
  final AppDatabase _db;
  final Future<Novel> Function(String url)? addNovel;
  SyncthingConfig _config;

  /// Imports an EPUB that another device shared; set once the library is
  /// up.
  Future<Novel> Function(Uint8List bytes)? importBook;

  /// Called after a sync changed something here, with feeds added from
  /// another device (to fetch).
  void Function(List<int> newFeedIds)? onChanged;

  static const interval = Duration(minutes: 2);

  Timer? _timer;
  Future<void>? _running;
  DateTime? _lastSync;
  String? _error;
  List<DeviceSeen> _devices = const [];
  bool _accessGranted = true;

  static Future<SyncProvider> create(
    SharedPreferences prefs,
    AppDatabase db, {
    Future<Novel> Function(String url)? addNovel,
  }) async {
    var config = await SyncthingConfig.load(prefs);
    if (prefs.getString(SyncthingConfig.kDeviceName) == null) {
      final model = await StorageAccess.deviceModel();
      if (model != null && model.trim().isNotEmpty) {
        await prefs.setString(SyncthingConfig.kDeviceName, model.trim());
        config = await SyncthingConfig.load(prefs);
      }
    }
    return SyncProvider(prefs, db, config, addNovel: addNovel);
  }

  bool get enabled => _config.enabled;
  String get folder => _config.folder;
  String get deviceName => _config.deviceName;
  bool get syncing => _running != null;
  DateTime? get lastSync => _lastSync;
  String? get error => _error;
  List<DeviceSeen> get devices => _devices;

  /// False when Android hasn't given Scry access to shared storage.
  bool get accessGranted => _accessGranted;

  Future<void> setEnabled(bool on) async {
    await _prefs.setBool(SyncthingConfig.kEnabled, on);
    await _reload();
    if (on) {
      await checkAccess();
      if (!_accessGranted) await StorageAccess.request();
      start();
      unawaited(syncNow());
    } else {
      stop();
    }
  }

  Future<void> setFolder(String folder) async {
    final trimmed = folder.trim();
    if (trimmed.isEmpty) return;
    await _prefs.setString(SyncthingConfig.kFolder, trimmed);
    await _reload();
    if (enabled) unawaited(syncNow());
  }

  Future<void> setDeviceName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    await _prefs.setString(SyncthingConfig.kDeviceName, trimmed);
    await _reload();
    if (enabled) unawaited(syncNow());
  }

  Future<void> _reload() async {
    _config = await SyncthingConfig.load(_prefs);
    notifyListeners();
  }

  Future<void> checkAccess() async {
    final granted = await StorageAccess.granted();
    if (granted != _accessGranted) {
      _accessGranted = granted;
      notifyListeners();
    }
  }

  /// Starts the periodic sync (when enabled).
  void start() {
    _timer?.cancel();
    if (!enabled) return;
    _timer = Timer.periodic(interval, (_) => syncNow());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// The app came to the front.
  void resumed() {
    if (!enabled) return;
    start();
    unawaited(checkAccess().then((_) => syncNow()));
  }

  /// The app went to the background: share what changed here.
  void paused() {
    stop();
    if (!enabled) return;
    unawaited(_guard(() => SyncthingSync(_db, _config).export()));
  }

  /// Merges the other devices' files and writes this one's. Concurrent
  /// calls share the run in progress.
  Future<void> syncNow() {
    if (!enabled) return Future.value();
    return _running ??= _sync().whenComplete(() {
      _running = null;
      notifyListeners();
    });
  }

  Future<void> _sync() async {
    notifyListeners();
    await _guard(() async {
      final report = await SyncthingSync(
        _db,
        _config,
        addNovel: addNovel,
        importBook: importBook,
      ).run();
      _lastSync = DateTime.now();
      _devices = report.devices;
      _error = report.skipped.isEmpty
          ? null
          : 'Update Scry to read ${report.skipped.join(', ')}';
      if (report.changed) onChanged?.call(report.newFeedIds);
    });
  }

  /// Puts an imported EPUB in the shared folder for the other devices.
  Future<void> shareBook(
    Uint8List bytes, {
    required String title,
    String? author,
  }) async {
    if (!enabled) return;
    await _guard(
      () => SyncthingSync.shareBook(
        _config.folder,
        bytes,
        title: title,
        author: author,
      ),
    );
  }

  Future<void> _guard(Future<void> Function() body) async {
    try {
      await body();
    } on SyncthingException catch (e) {
      _error = e.message;
    } catch (e) {
      _error = 'Sync failed: $e';
      debugPrint('Syncthing sync failed: $e');
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
