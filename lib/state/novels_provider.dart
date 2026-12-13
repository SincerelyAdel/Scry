import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../data/novel_repository.dart';
import '../models/novel.dart';
import '../models/passage.dart';
import '../services/chapter_alerts.dart';
import '../services/chapter_matcher.dart';
import '../services/epub.dart';
import '../services/feed_fetcher.dart';
import '../services/ranobes.dart';

/// The novel library: what's in it, and checking for new chapters.
class NovelsProvider extends ChangeNotifier {
  NovelsProvider(this._repo, {this.coverDir});

  final NovelRepository _repo;

  /// Where imported books' covers are saved.
  final Future<String> Function()? coverDir;

  List<Novel> _novels = const [];
  bool _loaded = false;
  bool _checking = false;
  DateTime? _lastCheck;
  HumanCheckRequired? _humanCheck;

  List<Novel> get novels => _novels;

  List<Passage> _passages = const [];

  /// Passages saved while reading, newest first.
  List<Passage> get passages => _passages;
  bool get loaded => _loaded;

  /// True while new chapters are being looked for.
  bool get checking => _checking;

  NovelRepository get repository => _repo;

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Work that finishes after the app has closed (a reader saving its
  /// place as it goes) has no one left to tell.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// Set when ranobes.net showed its human check during the last check
  /// for new chapters; the library offers to pass it.
  HumanCheckRequired? get humanCheck => _humanCheck;

  /// Why the last check failed for its first failing novel, if it did.
  String? get checkError => _checkError;
  String? _checkError;

  /// Called once the check is passed in the in-app browser.
  void humanCheckPassed() {
    _humanCheck = null;
    _lastCheck = null;
    notifyListeners();
  }

  Future<void> load() async {
    final first = !_loaded;
    _novels = _ordered(await _repo.listNovels());
    _passages = await _repo.listPassages();
    _loaded = true;
    notifyListeners();
    if (first) {
      // Downloading moved to QuickNovel; tidy up after earlier versions.
      for (final id in await _repo.clearDownloads()) {
        await ChapterAlerts.dismissDownload(id);
      }
    }
  }

  // ---------------------------------------------------------------- import

  /// Adds the chapters of the EPUB in [bytes] to [novel] (see
  /// NovelRepository.attachBook).
  Future<ChapterMatch> attachBook(Novel novel, Uint8List bytes) async {
    final book = await Isolate.run(() => Epub.parse(bytes));
    final match = await _repo.attachBook(novel, book);
    await load();
    return match;
  }

  Future<void> detachBook(Novel novel) async {
    await _repo.detachBook(novel);
    await load();
  }

  /// Reads the EPUB book in [bytes], without adding it.
  Future<EpubBook> readBook(Uint8List bytes) =>
      Isolate.run(() => Epub.parse(bytes));

  /// Adds the EPUB book in [bytes] to the library.
  Future<Novel> importBook(Uint8List bytes) async =>
      addBook(await readBook(bytes));

  /// Adds [book], already read, to the library.
  Future<Novel> addBook(EpubBook book) async {
    final dir = coverDir == null
        ? Directory.systemTemp.path
        : await coverDir!();
    final novel = await _repo.importBook(book, coverDir: dir);
    await load();
    return novel;
  }

  // -------------------------------------------------------------- readings

  /// An imported book already in the library that [book] is a copy of.
  Novel? copyOf(EpubBook book) => _novels
      .where((n) => n.isImported && _sameBook(n, book.title, book.author))
      .firstOrNull;

  /// Other imported copies of [novel], by title and author.
  List<Novel> copiesOf(Novel novel) => [
    for (final n in _novels)
      if (n.id != novel.id &&
          n.isImported &&
          novel.isImported &&
          _sameBook(n, novel.title, novel.author))
        n,
  ];

  static String _key(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  static bool _sameBook(Novel n, String title, String? author) {
    if (_key(n.title) != _key(title)) return false;
    final a = n.author, b = author;
    return a == null || b == null || _key(a) == _key(b);
  }

  /// Starts the next reading of [novel], from chapter 1.
  Future<Novel> readAgain(Novel novel) async {
    final updated = await _repo.readAgain(novel);
    _replace(updated);
    notifyListeners();
    return updated;
  }

  /// Makes [a] and [b], two copies of one book, into one with every
  /// reading of both. Returns the book that's left.
  Future<Novel> mergeCopies(Novel a, Novel b) async {
    final merged = await _repo.mergeCopies(a, b);
    await load();
    return merged;
  }

  /// Looks for new chapters of every novel. Skipped when the last check
  /// was within [ifOlderThan]. Returns how many novels couldn't be checked.
  Future<int> checkAll({Duration ifOlderThan = Duration.zero}) async {
    final last = _lastCheck;
    if (_checking ||
        (last != null && DateTime.now().difference(last) < ifOlderThan)) {
      return 0;
    }
    _checking = true;
    notifyListeners();
    var failed = 0;
    _humanCheck = null;
    _checkError = null;
    // One at a time: the site rate-limits, and a burst is what brings up
    // its human check.
    final queue = [
      for (final n in _novels)
        if (!n.isImported) n,
    ];
    for (var i = 0; i < queue.length; i++) {
      final novel = queue[i];
      try {
        final updated = await _repo.checkForChapters(novel);
        _replace(updated);
        notifyListeners();
      } on HumanCheckRequired catch (e) {
        // Everything after this would fail the same way.
        _humanCheck = e;
        failed += queue.length - i;
        break;
      } on Exception catch (e) {
        failed++;
        _checkError ??= '$e';
        // Release builds keep print(); it's the only trace in logcat.
        // ignore: avoid_print
        print('Scry: checking ${novel.title} failed: $e');
      }
    }
    // Reordered once at the end, so cards don't jump around mid-check.
    _novels = _ordered(_novels);
    _lastCheck = DateTime.now();
    _checking = false;
    notifyListeners();
    return failed;
  }

  Future<List<NovelHit>> search(String query) => _repo.search(query);

  Future<Novel> add(String url) async {
    final novel = await _repo.addNovel(url);
    await load();
    return novel;
  }

  Future<void> remove(Novel novel) async {
    await ChapterAlerts.dismissDownload(novel.id!);
    await _repo.removeNovel(novel);
    await load();
  }

  bool contains(String url) {
    final id = Ranobes.bookId(url);
    return id != null && _novels.any((n) => n.bookId == id);
  }

  /// Saves a passage; it goes to the top of the list.
  Future<Passage> savePassage(Passage passage) async {
    final saved = await _repo.savePassage(passage);
    _passages = [saved, ..._passages];
    notifyListeners();
    return saved;
  }

  Future<void> removePassage(Passage passage) async {
    await _repo.deletePassage(passage.id!);
    _passages = [
      for (final p in _passages)
        if (p.id != passage.id) p,
    ];
    notifyListeners();
  }

  /// Names the character [passage] belongs to; blank clears it.
  Future<void> setCharacter(Passage passage, String name) async {
    final trimmed = name.trim();
    await _repo.setPassageCharacter(
      passage.id!,
      trimmed.isEmpty ? null : trimmed,
    );
    _passages = [
      for (final p in _passages)
        p.id == passage.id ? p.copyWith(character: trimmed) : p,
    ];
    notifyListeners();
  }

  /// Puts back a passage removed by mistake.
  Future<void> restorePassage(Passage passage) async {
    final saved = await _repo.savePassage(passage);
    _passages = [..._passages, saved]
      ..sort((a, b) => b.savedAt.compareTo(a.savedAt));
    notifyListeners();
  }

  Novel? byId(int? id) => _novels.where((n) => n.id == id).firstOrNull;

  /// Remembers where the reader is in [novel].
  Future<Novel> saveProgress(
    Novel novel, {
    required ChapterText chapter,
    required int number,
    required double progress,
  }) async {
    final updated = await _repo.saveProgress(
      novel,
      chapter: chapter,
      number: number,
      progress: progress,
    );
    _replace(updated);
    // Most recently read first.
    _novels = _ordered([
      updated,
      for (final n in _novels)
        if (n.id != updated.id) n,
    ]);
    notifyListeners();
    return updated;
  }

  /// Novels with new chapters first; otherwise the order is kept (most
  /// recently read first).
  static List<Novel> _ordered(List<Novel> novels) => [
    for (final n in novels)
      if (n.newChapters > 0) n,
    for (final n in novels)
      if (n.newChapters == 0) n,
  ];

  void _replace(Novel novel) {
    _novels = [for (final n in _novels) n.id == novel.id ? novel : n];
  }
}
