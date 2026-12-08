import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scry/data/app_database.dart';
import 'package:scry/data/feed_repository.dart';
import 'package:scry/data/novel_repository.dart';
import 'package:scry/models/passage.dart';
import 'package:scry/services/epub.dart';
import 'package:scry/models/topic.dart';
import 'package:scry/services/syncthing_sync.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';
import 'support/fixtures.dart';
import 'support/ranobes_fixtures.dart';

/// One phone or tablet: its own database, sharing [folder] with the others.
class _Device {
  _Device(this.db, this.fetcher, String folder, String id)
    : feeds = FeedRepository(db, fetcher),
      novels = NovelRepository(db, fetcher),
      config = SyncthingConfig(
        enabled: true,
        folder: folder,
        deviceId: id,
        deviceName: 'Device $id',
      );

  final AppDatabase db;
  final FakeFetcher fetcher;
  final FeedRepository feeds;
  final NovelRepository novels;
  final SyncthingConfig config;

  /// EPUB bytes this device was asked to import from the books folder.
  final List<List<int>> imported = [];

  Future<SyncReport> sync() => SyncthingSync(
    db,
    config,
    addNovel: novels.addNovel,
    importBook: (bytes) async {
      imported.add(bytes);
      return novels.importBook(_epub, coverDir: Directory.systemTemp.path);
    },
  ).run();
}

const _feedUrl = 'https://example.com/feed';

final _epub = EpubBook(
  title: 'The Lantern Below the Sea',
  author: 'M. Ostrava',
  chapters: [
    for (var i = 1; i <= 4; i++)
      EpubChapter(title: 'Chapter $i', paragraphs: ['Text of chapter $i.']),
  ],
);

String _chapter(String title, {String? prev, String? next}) => chapterPage(
  title: title,
  paragraphs: ['$title begins here.', 'And goes on.', 'And ends.'],
  prev: prev,
  next: next,
);

FakeFetcher _fetcher() {
  final fetcher = FakeFetcher({
    _feedUrl: rss2Feed,
    novelUrl: novelPage,
    chapterListUrl: chapterListPage(count: 3),
    chapter1Url: _chapter('Chapter 1', next: chapter2Url),
    chapter2Url: _chapter('Chapter 2', prev: chapter1Url, next: chapter3Url),
    chapter3Url: _chapter('Chapter 3', prev: chapter2Url),
  });
  fetcher.redirects['https://ranobes.net/chapters/1205249/first'] = chapter1Url;
  return fetcher;
}

/// Lets the clock move on, so the next change is the newer one.
Future<void> _tick() => Future.delayed(const Duration(milliseconds: 5));

void main() {
  late Directory folder;
  late Directory databases;
  late _Device phone;
  late _Device tablet;

  // Each device its own database file (in-memory ones would be shared).
  Future<AppDatabase> open(String name) {
    sqfliteFfiInit();
    return AppDatabase.open(
      factory: databaseFactoryFfiNoIsolate,
      path: '${databases.path}/$name.db',
    );
  }

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('scry_sync');
    databases = await Directory.systemTemp.createTemp('scry_dbs');
    phone = _Device(await open('phone'), _fetcher(), folder.path, 'phone');
    tablet = _Device(await open('tablet'), _fetcher(), folder.path, 'tablet');
  });

  tearDown(() async {
    await phone.db.close();
    await tablet.db.close();
    await folder.delete(recursive: true);
    await databases.delete(recursive: true);
  });

  test('each device writes only its own file', () async {
    await phone.feeds.addFeed(_feedUrl);
    await phone.sync();
    await tablet.sync();
    final names = folder.listSync().map((f) => f.uri.pathSegments.last).toSet();
    expect(names, {'scry-phone.json', 'scry-tablet.json'});
    final json = jsonDecode(
      File('${folder.path}/scry-phone.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(json['deviceName'], 'Device phone');
    expect((json['feeds'] as List).single['url'], _feedUrl);
  });

  test('an unchanged file is not written again', () async {
    await phone.feeds.addFeed(_feedUrl);
    await phone.sync();
    final file = File('${folder.path}/scry-phone.json');
    final before = file.lastModifiedSync();
    await Future.delayed(const Duration(milliseconds: 1100));
    await phone.sync();
    expect(file.lastModifiedSync(), before);
  });

  test('feeds, tags and read and starred articles carry over', () async {
    final feed = await phone.feeds.addFeed(_feedUrl);
    await phone.feeds.setFeedTopics(feed.id!, {Topic.ml});
    final articles = await phone.feeds.listArticles();
    final second = articles.firstWhere((a) => a.title == 'Second post');
    final first = articles.firstWhere((a) => a.title == 'First post');
    await phone.feeds.setRead(second.id!, true);
    await phone.feeds.setStarred(first.id!, true);
    await phone.sync();

    final report = await tablet.sync();
    expect(report.devices.single.name, 'Device phone');
    expect(report.newFeedIds, hasLength(1));
    // The feed arrives first; its articles once the tablet fetches it.
    final added = (await tablet.feeds.listFeeds()).single;
    expect(added.url, _feedUrl);
    expect(added.topics, {Topic.ml});
    await tablet.feeds.refreshFeed(added);

    final onTablet = await tablet.feeds.listArticles();
    expect(onTablet.firstWhere((a) => a.title == 'Second post').isRead, true);
    expect(onTablet.firstWhere((a) => a.title == 'First post').isStarred, true);
    expect(onTablet.firstWhere((a) => a.title == 'First post').isRead, false);
  });

  test('the newest change wins', () async {
    await phone.feeds.addFeed(_feedUrl);
    await tablet.feeds.addFeed(_feedUrl);
    final onPhone = (await phone.feeds.listArticles()).first;
    final onTablet = (await tablet.feeds.listArticles()).first;

    await phone.feeds.setRead(onPhone.id!, true);
    await _tick();
    await tablet.feeds.setRead(onTablet.id!, false);
    await _tick();
    await tablet.feeds.setStarred(onTablet.id!, true);

    await phone.sync();
    await tablet.sync();
    await phone.sync();

    for (final device in [phone, tablet]) {
      final article = await device.feeds.getArticle(
        (await device.feeds.listArticles()).first.id!,
      );
      expect(article!.isRead, false);
      expect(article.isStarred, true);
    }
  });

  test('a feed removed on one device goes on the others too', () async {
    final feed = await phone.feeds.addFeed(_feedUrl);
    await phone.sync();
    await tablet.sync();
    expect(await tablet.feeds.listFeeds(), hasLength(1));

    await _tick();
    await phone.feeds.deleteFeed(feed.id!);
    await phone.sync();
    await tablet.sync();
    expect(await tablet.feeds.listFeeds(), isEmpty);

    // And the tablet's file doesn't bring it back.
    await phone.sync();
    expect(await phone.feeds.listFeeds(), isEmpty);
  });

  test('adding a removed feed again brings it back everywhere', () async {
    final feed = await phone.feeds.addFeed(_feedUrl);
    await phone.sync();
    await tablet.sync();
    await _tick();
    await phone.feeds.deleteFeed(feed.id!);
    await phone.sync();
    await tablet.sync();
    await _tick();
    await tablet.feeds.addFeed(_feedUrl);
    await tablet.sync();
    await phone.sync();
    expect(await phone.feeds.listFeeds(), hasLength(1));
  });

  test("novels, the reader's place and passages carry over", () async {
    final novel = await phone.novels.addNovel(novelUrl);
    final chapter = await phone.novels.chapter(novel, chapter2Url);
    await phone.novels.saveProgress(
      novel,
      chapter: chapter,
      number: 2,
      progress: 0.4,
    );
    await phone.novels.savePassage(
      Passage(
        novelId: novel.id!,
        novelTitle: novel.title,
        chapterUrl: chapter2Url,
        chapterNumber: 2,
        chapterTitle: 'Chapter 2',
        from: 0,
        to: 1,
        text: 'Chapter 2 begins here.\n\nAnd goes on.',
        savedAt: DateTime.now(),
        character: 'Sunny',
      ),
    );
    await phone.sync();
    await tablet.sync();

    final onTablet = (await tablet.novels.listNovels()).single;
    expect(onTablet.title, 'Shadow Slave');
    expect(onTablet.chapterUrl, chapter2Url);
    expect(onTablet.chapterNumber, 2);
    expect(onTablet.chapterProgress, closeTo(0.4, 0.001));
    final passage = (await tablet.novels.listPassages()).single;
    expect(passage.novelId, onTablet.id);
    expect(passage.character, 'Sunny');

    // Reading further on the tablet moves the phone along.
    await _tick();
    final third = await tablet.novels.chapter(onTablet, chapter3Url);
    await tablet.novels.saveProgress(
      onTablet,
      chapter: third,
      number: 3,
      progress: 0.1,
    );
    await tablet.novels.setPassageCharacter(passage.id!, 'Nephis');
    await tablet.sync();
    await phone.sync();
    final onPhone = (await phone.novels.listNovels()).single;
    expect(onPhone.chapterNumber, 3);
    expect(onPhone.chapterUrl, chapter3Url);
    expect((await phone.novels.listPassages()).single.character, 'Nephis');

    // Removing the passage on the phone removes it on the tablet.
    await _tick();
    await phone.novels.deletePassage(
      (await phone.novels.listPassages()).single.id!,
    );
    await phone.sync();
    await tablet.sync();
    expect(await tablet.novels.listPassages(), isEmpty);
  });

  test('a novel added offline is tried again on the next sync', () async {
    await phone.novels.addNovel(novelUrl);
    await phone.sync();
    final pages = Map.of(tablet.fetcher.responses);
    tablet.fetcher.responses.clear();
    await tablet.sync();
    expect(await tablet.novels.listNovels(), isEmpty);
    tablet.fetcher.responses.addAll(pages);
    await tablet.sync();
    expect(await tablet.novels.listNovels(), hasLength(1));
  });

  test('a file from a newer Scry is left alone', () async {
    File('${folder.path}/scry-future.json').writeAsStringSync(
      jsonEncode({
        'format': SyncthingSync.format + 1,
        'deviceName': 'Future phone',
        'feeds': [
          {'url': _feedUrl, 'title': 'X', 'at': 1},
        ],
      }),
    );
    final report = await phone.sync();
    expect(report.skipped, ['Future phone']);
    expect(await phone.feeds.listFeeds(), isEmpty);
  });

  test('a half-written file is skipped', () async {
    File('${folder.path}/scry-broken.json').writeAsStringSync('{"feeds": [');
    final report = await phone.sync();
    expect(report.devices, isEmpty);
  });

  test('a version 16 database without sync columns gets them', () async {
    // A build from the tome-rename branch also said version 16, but for
    // re-reads, so its database has none of the sync state.
    await tablet.feeds.addFeed(_feedUrl);
    final first = (await tablet.db.listArticles()).first;
    await tablet.db.close();
    final path = '${databases.path}/tablet.db';
    final raw = await databaseFactoryFfiNoIsolate.openDatabase(path);
    await raw.execute('ALTER TABLE feeds DROP COLUMN stateAt');
    await raw.execute('ALTER TABLE articles DROP COLUMN stateAt');
    await raw.execute('ALTER TABLE passages DROP COLUMN updatedAt');
    await raw.execute('DROP TABLE sync_tombstones');
    await raw.execute('DROP TABLE sync_pending');
    await raw.setVersion(16);
    await raw.close();

    tablet = _Device(await open('tablet'), _fetcher(), folder.path, 'tablet');
    await tablet.db.setRead(first.id!, true);
    await tablet.sync();
    expect(File('${folder.path}/scry-tablet.json').existsSync(), isTrue);
  });

  test('imported books travel through the books folder', () async {
    final bytes = utf8.encode('pretend epub');
    final book = await phone.novels.importBook(
      _epub,
      coverDir: Directory.systemTemp.path,
    );
    await SyncthingSync.shareBook(
      folder.path,
      Uint8List.fromList(bytes),
      title: _epub.title,
      author: _epub.author,
    );
    final chapter = await phone.novels.chapter(book, '${book.url}/3');
    await phone.novels.saveProgress(
      book,
      chapter: chapter,
      number: 3,
      progress: 0.5,
    );
    await phone.sync();
    await tablet.sync();

    expect(tablet.imported.single, bytes);
    final onTablet = (await tablet.novels.listNovels()).single;
    expect(onTablet.title, _epub.title);
    expect(onTablet.chapterNumber, 3);
    // Chapter links of imported books are made up on each device.
    expect(onTablet.chapterUrl, '${onTablet.url}/3');

    // Removing it removes the file, so Syncthing removes it everywhere.
    await _tick();
    await tablet.novels.removeNovel(onTablet);
    await tablet.sync();
    expect(
      File(
        '${folder.path}/books/${SyncthingSync.bookFileName(AppDatabase.novelSyncKey(book))}',
      ).existsSync(),
      false,
    );
    await phone.sync();
    expect(await phone.novels.listNovels(), isEmpty);
  });

  test('a re-read carries over, with its own passages', () async {
    final book = await phone.novels.importBook(
      _epub,
      coverDir: Directory.systemTemp.path,
    );
    await tablet.novels.importBook(_epub, coverDir: Directory.systemTemp.path);
    final last = await phone.novels.chapter(book, '${book.url}/4');
    var read = await phone.novels.saveProgress(
      book,
      chapter: last,
      number: 4,
      progress: 1,
    );
    await _tick();
    read = await phone.novels.readAgain(read);
    Passage passage(int reading) => Passage(
      novelId: book.id!,
      novelTitle: book.title,
      chapterUrl: '${book.url}/2',
      chapterNumber: 2,
      chapterTitle: 'Chapter 2',
      from: 0,
      to: 0,
      text: 'Text of chapter 2.',
      savedAt: DateTime.now(),
      reading: reading,
    );
    await phone.novels.savePassage(passage(1));
    await phone.novels.savePassage(passage(2));
    await phone.sync();
    await tablet.sync();

    final onTablet = (await tablet.novels.listNovels()).single;
    expect(onTablet.reading, 2);
    expect(onTablet.lastEnd, 4);
    expect(onTablet.started, false);
    final passages = await tablet.novels.listPassages();
    expect(passages.map((p) => p.reading).toSet(), {1, 2});
  });

  test(
    'opening the reader on a device left behind keeps the newer place',
    () async {
      final onPhone = await phone.novels.addNovel(novelUrl);
      final onTablet = await tablet.novels.addNovel(novelUrl);
      final two = await tablet.novels.chapter(onTablet, chapter2Url);
      final atTwo = await tablet.novels.saveProgress(
        onTablet,
        chapter: two,
        number: 2,
        progress: 0.3,
      );
      await _tick();
      final three = await phone.novels.chapter(onPhone, chapter3Url);
      await phone.novels.saveProgress(
        onPhone,
        chapter: three,
        number: 3,
        progress: 0.6,
      );
      await phone.sync();
      await _tick();
      // The tablet's reader opens where it was, before it has synced.
      final reopened = await tablet.novels.saveProgress(
        atTwo,
        chapter: two,
        number: 2,
        progress: 0.3,
      );
      expect(
        reopened.readAt!.millisecondsSinceEpoch,
        atTwo.readAt!.millisecondsSinceEpoch,
      );
      await tablet.sync();
      final now = (await tablet.novels.listNovels()).single;
      expect(now.chapterNumber, 3);
      expect(now.chapterProgress, closeTo(0.6, 0.001));
      await phone.sync();
      expect((await phone.novels.listNovels()).single.chapterNumber, 3);
    },
  );

  test(
    'copies of a book with slightly different details still match',
    () async {
      final book = await phone.novels.importBook(
        _epub,
        coverDir: Directory.systemTemp.path,
      );
      await tablet.novels.importBook(
        EpubBook(
          title: 'The Lantern Below the Sea!',
          author: null,
          chapters: _epub.chapters,
        ),
        coverDir: Directory.systemTemp.path,
      );
      final chapter = await phone.novels.chapter(book, '${book.url}/3');
      await phone.novels.saveProgress(
        book,
        chapter: chapter,
        number: 3,
        progress: 0.2,
      );
      await phone.novels.savePassage(
        Passage(
          novelId: book.id!,
          novelTitle: book.title,
          chapterUrl: '${book.url}/3',
          chapterNumber: 3,
          chapterTitle: 'Chapter 3',
          from: 0,
          to: 0,
          text: 'Text of chapter 3.',
          savedAt: DateTime.now(),
        ),
      );
      await phone.sync();
      await tablet.sync();
      await tablet.sync();
      final onTablet = (await tablet.novels.listNovels()).single;
      expect(onTablet.chapterNumber, 3);
      // Once, however often it syncs.
      expect(await tablet.novels.listPassages(), hasLength(1));
    },
  );
}
