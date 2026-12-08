import 'package:flutter_test/flutter_test.dart';
import 'package:scry/data/app_database.dart';
import 'package:scry/data/feed_repository.dart';
import 'package:scry/models/article_sort.dart';

import 'support/fakes.dart';

void main() {
  test('search words split on spaces and keep quoted phrases', () {
    expect(searchWords(null), isEmpty);
    expect(searchWords('   '), isEmpty);
    expect(searchWords(' risc  v '), ['risc', 'v']);
    expect(searchWords('"formal verification" uvm'), [
      'formal verification',
      'uvm',
    ]);
    expect(searchWords('"" a'), ['a']);
  });

  group('keyword search', () {
    late AppDatabase db;
    late FeedRepository repo;

    const url = 'https://chips.example.com/feed.xml';
    const feed = '''<?xml version="1.0"?>
<rss version="2.0"><channel><title>Chip Notes</title>
  <item><title>RISC-V vector extensions</title><link>https://c.com/1</link>
    <author>ana@c.com (Ana)</author>
    <description>A tour of the new vector unit.</description></item>
  <item><title>Weekly links</title><link>https://c.com/2</link>
    <description>Formal verification beats random tests, 100% of the time.</description></item>
  <item><title>Coffee break</title><link>https://c.com/3</link>
    <description>Nothing about chips today.</description></item>
</channel></rss>''';

    setUp(() async {
      db = await openTestDatabase();
      repo = FeedRepository(db, FakeFetcher({url: feed}));
      await repo.addFeed(url);
    });

    tearDown(() => db.close());

    Future<List<String>> find(String query) async => (await repo.listArticles(
      search: query,
      sort: ArticleSort.byFeed,
    )).map((a) => a.title).toList()..sort();

    test('matches title and body, ignoring case', () async {
      expect(await find('risc-v'), ['RISC-V vector extensions']);
      expect(await find('VERIFICATION'), ['Weekly links']);
      expect(await find('vector'), ['RISC-V vector extensions']);
    });

    test('needs every word', () async {
      expect(await find('formal tests'), ['Weekly links']);
      expect(await find('formal vector'), isEmpty);
      expect(await find('"random tests"'), ['Weekly links']);
      expect(await find('"tests random"'), isEmpty);
    });

    test('matches the feed title', () async {
      expect(await find('chip notes'), hasLength(3));
    });

    test('treats % and _ literally', () async {
      expect(await find('100%'), ['Weekly links']);
      expect(await find('%'), ['Weekly links']);
      expect(await find('_'), isEmpty);
    });

    test('an empty search lists everything', () async {
      expect(await find('  '), hasLength(3));
    });
  });
}
