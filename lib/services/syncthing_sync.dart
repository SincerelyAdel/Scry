import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/app_database.dart';
import '../models/feed.dart';
import '../models/novel.dart';
import '../models/passage.dart';
import '../models/topic.dart';

/// Syncing between devices through a folder that Syncthing keeps in step.
///
/// Each device writes only its own file, `scry-<device id>.json`, holding
/// everything it knows: feeds and their tags, which articles are read,
/// starred or deleted, the novels in the library with the reader's place,
/// saved passages, and what was removed. It reads every other device's file
/// and keeps, for each of those, whichever change is newest. Since no two
/// devices write the same file, Syncthing never has a conflict to resolve,
/// and a device that was away catches up from whatever files are there.
///
/// Imported EPUB books travel as files in the folder's `books` folder:
/// importing one puts a copy there, and another device without the book
/// imports it from there.
///
/// Article text, images and saved chapters from the site aren't shared:
/// each device fetches those itself.
class SyncthingSync {
  SyncthingSync(this._db, this.config, {this.addNovel, this.importBook});

  final AppDatabase _db;
  final SyncthingConfig config;

  /// Adds a ranobes.net novel by its page, for a novel added on another
  /// device. Needs the network; when it fails the novel is tried again on
  /// the next sync.
  final Future<Novel> Function(String url)? addNovel;

  /// Imports an EPUB file's bytes, for a book imported on another device.
  /// Left out in the background worker, so books are imported when the app
  /// next syncs.
  final Future<Novel> Function(Uint8List bytes)? importBook;

  static const booksFolder = 'books';

  /// The file a book with [novelKey] is kept as in the books folder.
  static String bookFileName(String novelKey) {
    var name = novelKey
        .replaceFirst('epub:', '')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (name.length > 120) name = name.substring(0, 120);
    return '${name.isEmpty ? 'book' : name}.epub';
  }

  /// Puts a copy of an imported EPUB in [folder]'s books folder, unless
  /// one is there already.
  static Future<void> shareBook(
    String folder,
    Uint8List bytes, {
    required String title,
    String? author,
  }) async {
    final key = AppDatabase.novelSyncKey(
      Novel(
        url: '',
        bookId: -1,
        title: title,
        author: author,
        addedDate: DateTime.now(),
        source: NovelSource.epub,
      ),
    );
    final dir = Directory(p.join(folder, booksFolder));
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, bookFileName(key)));
    if (await file.exists()) return;
    final temp = File(p.join(dir.path, '.syncthing.${bookFileName(key)}.tmp'));
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  }

  File _bookFile(String novelKey) =>
      File(p.join(config.folder, booksFolder, bookFileName(novelKey)));

  static const format = 1;
  static const _prefix = 'scry-';

  String get _ownName => '$_prefix${config.deviceId}.json';

  /// Reads the other devices' files, merges them in, then writes this
  /// device's file. Throws [SyncthingException] when the folder can't be
  /// used.
  Future<SyncReport> run() async {
    final dir = Directory(config.folder);
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
    } on FileSystemException catch (e) {
      throw SyncthingException(_explain(e, config.folder));
    }
    final report = SyncReport();
    for (final file in await _otherFiles(dir)) {
      final Map<String, Object?> json;
      try {
        json = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      } on FormatException {
        // Syncthing may be partway through writing it; next time.
        continue;
      } on FileSystemException {
        continue;
      }
      if ((json['format'] as int? ?? 0) > format) {
        report.skipped.add(json['deviceName'] as String? ?? file.path);
        continue;
      }
      report.devices.add(
        DeviceSeen(
          json['deviceName'] as String? ?? p.basename(file.path),
          await file.lastModified(),
        ),
      );
      await merge(json, report);
    }
    await _dropRemovedBooks();
    await _writeOwn(dir);
    return report;
  }

  /// Writes this device's file without reading the others (when the app
  /// goes to the background).
  Future<void> export() async {
    final dir = Directory(config.folder);
    if (!await dir.exists()) await dir.create(recursive: true);
    await _writeOwn(dir);
  }

  /// A book removed from the library is removed from the books folder,
  /// so Syncthing removes it everywhere.
  Future<void> _dropRemovedBooks() async {
    for (final t in await _db.tombstones()) {
      if (t.kind != SyncKind.novel || !t.key.startsWith('epub:')) continue;
      final file = _bookFile(t.key);
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // Next time.
      }
    }
  }

  Future<List<File>> _otherFiles(Directory dir) async {
    final files = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      // Also reads Syncthing's conflict copies (`….sync-conflict-….json`):
      // merging is safe to repeat, so nothing in them is lost.
      if (!name.startsWith(_prefix) || !name.endsWith('.json')) continue;
      if (name == _ownName) continue;
      files.add(entity);
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<void> _writeOwn(Directory dir) async {
    final text = const JsonEncoder.withIndent(' ').convert(await snapshot());
    final file = File(p.join(dir.path, _ownName));
    // Unchanged files aren't written, so Syncthing has nothing to send.
    if (await file.exists() && await file.readAsString() == text) return;
    // Written under a name Syncthing skips as one of its own temporary
    // files, then renamed, so other devices never get half a file.
    final temp = File(p.join(dir.path, '.syncthing.$_ownName.tmp'));
    await temp.writeAsString(text, flush: true);
    await temp.rename(file.path);
  }

  // ------------------------------------------------------------- snapshot

  /// Everything this device shares, as written to its file.
  Future<Map<String, Object?>> snapshot() async {
    final novels = await _db.listNovels();
    final novelKeys = {
      for (final n in novels) n.id: AppDatabase.novelSyncKey(n),
    };
    return {
      'format': format,
      'deviceId': config.deviceId,
      'deviceName': config.deviceName,
      'feeds': [
        for (final row in await _db.feedSyncRows())
          {
            'url': row['url'],
            'title': row['title'],
            'tags': row['topic'],
            'at': row['stateAt'] ?? 0,
          },
      ],
      'articles': [
        for (final row in [
          ...await _db.articleSyncRows(),
          ...await _db.pendingSyncRows(),
        ])
          {
            'feed': row['feedUrl'],
            'guid': row['guid'],
            'read': row['isRead'] == 1,
            'starred': row['starred'] == 1,
            'deleted': row['isDeleted'] == 1,
            'at': row['stateAt'] ?? row['at'],
          },
      ],
      'novels': [
        for (final n in novels)
          {
            // A chapter read from an EPUB added to a site novel has a link
            // only this device knows; the site's link goes along.
            if (!n.isImported &&
                n.chapterUrl != null &&
                !n.chapterUrl!.startsWith('http'))
              'chapterSiteUrl': await _db.siteUrlOf(n.id!, n.chapterUrl!),
            'key': novelKeys[n.id],
            'url': n.isImported ? null : n.url,
            'title': n.title,
            'author': n.author,
            'addedAt': n.addedDate.millisecondsSinceEpoch,
            'readAt': n.readAt?.millisecondsSinceEpoch ?? 0,
            'reading': n.reading,
            'lastEnd': n.lastEnd,
            if (n.started) ...{
              'chapterUrl': n.chapterUrl,
              'chapterTitle': n.chapterTitle,
              'chapterNumber': n.chapterNumber,
              'progress': n.chapterProgress,
            },
          },
      ],
      'passages': [
        for (final row in await _db.passageSyncRows())
          if (novelKeys[row['novelId']] case final novelKey?)
            {
              'key': AppDatabase.passageSyncKey(
                novelKey,
                row['chapterNumber'] as int,
                row['chapterUrl'] as String,
                row['fromParagraph'] as int,
                row['toParagraph'] as int,
                reading: (row['reading'] as int?) ?? 1,
              ),
              'novel': novelKey,
              'novelAuthor': row['nAuthor'],
              'reading': (row['reading'] as int?) ?? 1,
              'novelTitle': row['novelTitle'],
              'chapterUrl': row['chapterUrl'],
              'chapterNumber': row['chapterNumber'],
              'chapterTitle': row['chapterTitle'],
              'from': row['fromParagraph'],
              'to': row['toParagraph'],
              'text': row['body'],
              'character': row['character'],
              'savedAt': row['savedAt'],
              'at': row['updatedAt'] ?? row['savedAt'],
            },
      ],
      'removed': [
        for (final t in await _db.tombstones())
          {'kind': t.kind.name, 'key': t.key, 'at': t.at},
      ],
    };
  }

  // ---------------------------------------------------------------- merge

  /// Brings another device's file into this device's database, keeping
  /// the newest change to each thing.
  Future<void> merge(Map<String, Object?> json, SyncReport report) async {
    await _mergeRemovals(_list(json['removed']), report);
    await _mergeFeeds(_list(json['feeds']), report);
    await _mergeNovels(_list(json['novels']), report);
    await _mergeArticles(_list(json['articles']), report);
    await _mergePassages(_list(json['passages']), report);
  }

  static List<Map<String, Object?>> _list(Object? value) => value is List
      ? value.whereType<Map<String, Object?>>().toList()
      : const [];

  Future<void> _mergeRemovals(
    List<Map<String, Object?>> removed,
    SyncReport report,
  ) async {
    if (removed.isEmpty) return;
    final feeds = await _db.feedSyncRows();
    final novels = await _db.listNovels();
    final passages = await _localPassages();
    for (final item in removed) {
      final kind = SyncKind.values.asNameMap()[item['kind']];
      final key = item['key'] as String?;
      final at = item['at'] as int?;
      if (kind == null || key == null || at == null) continue;
      switch (kind) {
        case SyncKind.feed:
          for (final f in feeds) {
            if (f['url'] == key && ((f['stateAt'] as int?) ?? 0) < at) {
              await _db.deleteFeed(f['id'] as int, at: at);
              report.changed = true;
            }
          }
        case SyncKind.novel:
          for (final n in novels) {
            if (AppDatabase.novelSyncKey(n) == key &&
                n.addedDate.millisecondsSinceEpoch < at) {
              await _db.deleteNovel(n.id!, at: at);
              report.changed = true;
            }
          }
        case SyncKind.passage:
          final local = passages[key];
          if (local != null && local.at < at) {
            await _db.deletePassage(local.id, at: at);
            report.changed = true;
          }
      }
      await _db.recordTombstone(kind, key, at);
    }
  }

  Future<void> _mergeFeeds(
    List<Map<String, Object?>> feeds,
    SyncReport report,
  ) async {
    final local = {
      for (final row in await _db.feedSyncRows()) row['url'] as String: row,
    };
    for (final item in feeds) {
      final url = item['url'] as String?;
      final at = (item['at'] as int?) ?? 0;
      if (url == null) continue;
      final removedAt = await _db.tombstoneAt(SyncKind.feed, url);
      if (removedAt != null && removedAt >= at) continue;
      final tags = topicsFromString(item['tags'] as String?);
      final mine = local[url];
      if (mine == null) {
        final id = await _db.insertFeed(
          Feed(
            url: url,
            title: (item['title'] as String?) ?? url,
            topics: tags,
          ),
          stateAt: at,
        );
        report.newFeedIds.add(id);
        report.changed = true;
      } else if (((mine['stateAt'] as int?) ?? 0) < at) {
        if (mine['topic'] != item['tags']) {
          await _db.setFeedTopics(mine['id'] as int, tags, at: at);
          report.changed = true;
        } else {
          await _db.setFeedStateAt(mine['id'] as int, at);
        }
      }
    }
  }

  /// Title words, for matching copies of one book whose details differ a
  /// little (punctuation, or an author only one copy has).
  static String _plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  /// This device's copy of an imported book from another device, matched
  /// by title, and by author when both copies have one.
  static Novel? _sameBook(Iterable<Novel> novels, Map<String, Object?> item) {
    final title = item['title'] as String?;
    if (title == null) return null;
    final author = item['author'] as String?;
    for (final n in novels) {
      if (!n.isImported || _plain(n.title) != _plain(title)) continue;
      final a = n.author;
      if (a == null || author == null || _plain(a) == _plain(author)) {
        return n;
      }
    }
    return null;
  }

  Future<void> _mergeNovels(
    List<Map<String, Object?>> novels,
    SyncReport report,
  ) async {
    final all = await _db.listNovels();
    final local = {for (final n in all) AppDatabase.novelSyncKey(n): n};
    for (final item in novels) {
      final key = item['key'] as String?;
      if (key == null) continue;
      var mine =
          local[key] ?? (key.startsWith('epub:') ? _sameBook(all, item) : null);
      if (mine == null) {
        final url = item['url'] as String?;
        final addedAt = (item['addedAt'] as int?) ?? 0;
        final removedAt = await _db.tombstoneAt(SyncKind.novel, key);
        if (removedAt != null && removedAt >= addedAt) continue;
        try {
          if (url != null) {
            if (addNovel == null) continue;
            mine = await addNovel!(url);
          } else {
            // An imported book: from the books folder, once Syncthing has
            // brought the file.
            final file = _bookFile(key);
            if (importBook == null || !await file.exists()) continue;
            mine = await importBook!(await file.readAsBytes());
          }
          local[key] = mine;
          report.changed = true;
        } catch (e) {
          debugPrint('Syncthing: could not add $key: $e');
          continue;
        }
      }
      final readAt = (item['readAt'] as int?) ?? 0;
      final number = (item['chapterNumber'] as int?) ?? 0;
      final remoteUrl = item['chapterUrl'] as String?;
      if (readAt <= (mine.readAt?.millisecondsSinceEpoch ?? 0)) continue;
      // No chapter: a new reading that hasn't started yet.
      final chapterUrl = remoteUrl == null
          ? null
          : await _localChapterUrl(
              mine,
              remoteUrl,
              number,
              siteUrl: item['chapterSiteUrl'] as String?,
            );
      if (remoteUrl != null && chapterUrl == null) {
        debugPrint('Syncthing: no chapter here for $remoteUrl ($key)');
      }
      if (remoteUrl != null && chapterUrl == null) continue;
      await _db.setNovelProgress(
        mine.id!,
        chapterUrl: chapterUrl,
        chapterTitle: chapterUrl == null
            ? null
            : item['chapterTitle'] as String?,
        chapterNumber: chapterUrl == null ? 0 : number,
        chapterProgress: chapterUrl == null
            ? 0
            : ((item['progress'] as num?) ?? 0).toDouble().clamp(0.0, 1.0),
        readAt: readAt,
        reading: (item['reading'] as int?) ?? mine.reading,
        lastEnd: (item['lastEnd'] as int?) ?? mine.lastEnd,
      );
      report.changed = true;
    }
  }

  /// The link on this device for chapter [number] of [novel], given its
  /// link on another device. Imported chapters' links are made up on each
  /// device, so they're found by number.
  Future<String?> _localChapterUrl(
    Novel novel,
    String url,
    int number, {
    String? siteUrl,
  }) async {
    if (novel.isImported) {
      return number > 0 ? '${novel.url}/$number' : null;
    }
    if (number > 0) {
      final indexed = await _db.indexedChapter(novel.id!, number);
      if (indexed != null) return indexed.url;
    }
    // A site link, or the site's link for a chapter the other device reads
    // from an added EPUB. If this device has its own copy of that chapter,
    // that opens.
    for (final link in [url, ?siteUrl]) {
      if (!link.startsWith('http')) continue;
      final indexed = await _db.indexedChapterAt(novel.id!, link);
      return indexed?.url ?? link;
    }
    return null;
  }

  Future<void> _mergeArticles(
    List<Map<String, Object?>> articles,
    SyncReport report,
  ) async {
    for (final item in articles) {
      final feed = item['feed'] as String?;
      final guid = item['guid'] as String?;
      final at = item['at'] as int?;
      if (feed == null || guid == null || at == null) continue;
      final changed = await _db.mergeArticleState(
        feedUrl: feed,
        guid: guid,
        isRead: item['read'] == true,
        starred: item['starred'] == true,
        isDeleted: item['deleted'] == true,
        at: at,
      );
      if (changed) report.changed = true;
    }
  }

  Future<void> _mergePassages(
    List<Map<String, Object?>> passages,
    SyncReport report,
  ) async {
    if (passages.isEmpty) return;
    final local = await _localPassages();
    final all = await _db.listNovels();
    final novels = {for (final n in all) AppDatabase.novelSyncKey(n): n};
    for (final item in passages) {
      final remoteKey = item['key'] as String?;
      final remoteNovel = item['novel'] as String?;
      final at = item['at'] as int?;
      if (remoteKey == null || remoteNovel == null || at == null) continue;
      final novel =
          novels[remoteNovel] ??
          (remoteNovel.startsWith('epub:')
              ? _sameBook(all, {
                  'title': item['novelTitle'],
                  'author': item['novelAuthor'],
                })
              : null);
      // Keyed by this device's name for the book, when it differs.
      final key = novel != null && remoteKey.startsWith('$remoteNovel|')
          ? AppDatabase.novelSyncKey(novel) +
                remoteKey.substring(remoteNovel.length)
          : remoteKey;
      final mine = local[key];
      if (mine != null) {
        if (mine.at < at && mine.character != item['character']) {
          await _db.setPassageCharacter(
            mine.id,
            item['character'] as String?,
            at: at,
          );
          report.changed = true;
        }
        continue;
      }
      final removedAt = await _db.tombstoneAt(SyncKind.passage, key);
      if (removedAt != null && removedAt >= at) continue;
      if (novel == null) continue;
      final number = (item['chapterNumber'] as int?) ?? 0;
      final chapterUrl = await _localChapterUrl(
        novel,
        item['chapterUrl'] as String? ?? '',
        number,
      );
      if (chapterUrl == null) continue;
      final id = await _db.insertPassage(
        Passage(
          novelId: novel.id!,
          novelTitle: item['novelTitle'] as String? ?? novel.title,
          chapterUrl: chapterUrl,
          chapterNumber: number,
          chapterTitle: item['chapterTitle'] as String? ?? '',
          from: (item['from'] as int?) ?? 0,
          to: (item['to'] as int?) ?? 0,
          text: item['text'] as String? ?? '',
          savedAt: DateTime.fromMillisecondsSinceEpoch(
            (item['savedAt'] as int?) ?? at,
          ),
          character: item['character'] as String?,
          reading: (item['reading'] as int?) ?? 1,
        ),
        updatedAt: at,
      );
      local[key] = (id: id, at: at, character: item['character'] as String?);
      report.changed = true;
    }
  }

  Future<Map<String, ({int id, int at, String? character})>>
  _localPassages() async {
    final novels = {
      for (final n in await _db.listNovels()) n.id: AppDatabase.novelSyncKey(n),
    };
    return {
      for (final row in await _db.passageSyncRows())
        if (novels[row['novelId']] case final novelKey?)
          AppDatabase.passageSyncKey(
            novelKey,
            row['chapterNumber'] as int,
            row['chapterUrl'] as String,
            row['fromParagraph'] as int,
            row['toParagraph'] as int,
            reading: (row['reading'] as int?) ?? 1,
          ): (
            id: row['passageId'] as int,
            at: (row['updatedAt'] ?? row['savedAt']) as int,
            character: row['character'] as String?,
          ),
    };
  }

  static String _explain(FileSystemException e, String folder) {
    final code = e.osError?.errorCode;
    // EACCES / EPERM.
    if (code == 13 || code == 1) {
      return "Scry isn't allowed to use $folder. Allow file access in "
          'Settings.';
    }
    return "Can't use $folder: ${e.osError?.message ?? e.message}";
  }
}

/// What a sync did.
class SyncReport {
  /// Other devices whose files were read.
  final List<DeviceSeen> devices = [];

  /// Files from a newer Scry, left alone.
  final List<String> skipped = [];

  /// Feeds added from another device; they need fetching.
  final List<int> newFeedIds = [];

  /// Whether anything here changed, so lists should reload.
  bool changed = false;
}

/// Another device's file: its name and when it was last written.
class DeviceSeen {
  const DeviceSeen(this.name, this.modified);

  final String name;
  final DateTime modified;
}

class SyncthingException implements Exception {
  const SyncthingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Where and as whom to sync, kept in shared preferences so the background
/// worker can read it too.
class SyncthingConfig {
  const SyncthingConfig({
    required this.enabled,
    required this.folder,
    required this.deviceId,
    required this.deviceName,
  });

  final bool enabled;
  final String folder;
  final String deviceId;
  final String deviceName;

  static const kEnabled = 'syncthingEnabled';
  static const kFolder = 'syncthingFolder';
  static const kDeviceId = 'syncthingDeviceId';
  static const kDeviceName = 'syncthingDeviceName';

  /// A folder on the phone's shared storage that Syncthing can see.
  static const defaultFolder = '/storage/emulated/0/Documents/Scry';

  static const defaultDeviceName = 'Android device';

  /// Reads the stored settings, making up this device's id the first time.
  static Future<SyncthingConfig> load(SharedPreferences prefs) async {
    var id = prefs.getString(kDeviceId);
    if (id == null || id.isEmpty) {
      id = newDeviceId();
      await prefs.setString(kDeviceId, id);
    }
    return SyncthingConfig(
      enabled: prefs.getBool(kEnabled) ?? false,
      folder: prefs.getString(kFolder) ?? defaultFolder,
      deviceId: id,
      deviceName: prefs.getString(kDeviceName) ?? defaultDeviceName,
    );
  }

  /// Twelve random letters and digits.
  static String newDeviceId() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final random = Random.secure();
    return List.generate(12, (_) => chars[random.nextInt(chars.length)]).join();
  }
}

/// Access to shared storage, which Android 11 and later only gives to apps
/// allowed "all files access" (Syncthing itself asks for the same).
class StorageAccess {
  static const _channel = MethodChannel('scry/storage');

  static bool get supported => !kIsWeb && Platform.isAndroid;

  static Future<bool> granted() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('hasAccess') ?? false;
    } on MissingPluginException {
      return true;
    }
  }

  /// Opens the system page to allow it (or asks, on older Android).
  static Future<void> request() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('requestAccess');
    } on MissingPluginException {
      // Tests.
    }
  }

  /// The phone's model, as a default name for this device.
  static Future<String?> deviceModel() async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<String>('deviceName');
    } on MissingPluginException {
      return null;
    }
  }
}
