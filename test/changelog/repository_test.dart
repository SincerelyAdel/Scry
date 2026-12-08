import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scry/changelog/parsers.dart';
import 'package:scry/changelog/repository.dart';
import 'package:scry/changelog/sources.dart';

final page = sourceById['claude-api']!;
final feed = sourceById['cohere']!;

String md(List<int> days) =>
    days.map((d) => '### November $d, 2026\n\nChange number $d\n').join('\n');

String rss(List<int> ids) =>
    '<rss><channel>${ids.map((i) => '<item><title>Item $i</title>'
        '<guid>$i</guid><pubDate>Wed, $i Nov 2026 00:00:00 GMT</pubDate>'
        '<description>Café — $i</description></item>').join()}</channel></rss>';

http.Response ok(String body, [Map<String, String> headers = const {}]) =>
    http.Response.bytes(utf8.encode(body), 200, headers: headers);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('modellog'));
  tearDown(() => dir.deleteSync(recursive: true));

  ChangelogRepository repo(
    FutureOr<http.Response> Function(http.Request) handler, [
    List<Source>? all,
  ]) => ChangelogRepository(
    dir,
    client: MockClient((r) async => handler(r)),
    all: all ?? [page],
    retryDelay: Duration.zero,
  );

  test(
    'a failure keeps the saved entries, including after a restart',
    () async {
      var response = ok(md([3, 2, 1]));
      final r = repo((_) => response);
      await r.refreshAll();
      final success = r.state(page.id).lastSuccess;
      expect(r.entries, hasLength(3));

      for (final bad in [
        http.Response('gone', 404),
        http.Response('oops', 500),
        ok('<html>Please log in</html>'),
        ok(''),
      ]) {
        response = bad;
        await r.refreshAll();
        expect(r.entries, hasLength(3));
        expect(r.state(page.id).error, isNotNull);
        expect(r.state(page.id).lastSuccess, success);
      }

      final restarted = repo((_) => response);
      await restarted.load();
      expect(restarted.entries, hasLength(3));
      expect(restarted.state(page.id).error, isNotNull);
    },
  );

  test('one source failing does not affect the others', () async {
    final r = repo(
      (q) => '${q.url}' == page.url
          ? throw const SocketException('offline')
          : ok(rss([4])),
      [page, feed],
    );
    await r.refreshAll();
    expect(r.state(page.id).error, contains('Could not connect'));
    expect(r.state(feed.id).error, isNull);
    expect(r.entries.single.title, 'Item 4');
    expect(r.failures, 1);
  });

  test('temporary errors are retried but a missing page is not', () async {
    var calls = 0;
    final r = repo((_) => ++calls < 3 ? http.Response('', 503) : ok(md([1])));
    await r.refreshAll();
    expect(calls, 3);
    expect(r.state(page.id).error, isNull);

    calls = 0;
    final missing = repo((_) {
      calls++;
      return http.Response('', 404);
    });
    await missing.refreshAll();
    expect(calls, 1);
  });

  test('a site that never answers times out', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((_) {});
    final r = ChangelogRepository(
      dir,
      all: [
        Source(
          id: 'slow',
          provider: 'P',
          name: 'N',
          url: 'http://127.0.0.1:${server.port}/',
          format: Format.markdown,
        ),
      ],
      retryDelay: Duration.zero,
      timeout: const Duration(milliseconds: 100),
    );
    await r.refreshAll().timeout(const Duration(seconds: 5));
    expect(r.state('slow').error, contains('too long'));
    await server.close(force: true);
  });

  test('an unchanged page counts as a success', () async {
    String? sent;
    final r = repo((q) {
      sent = q.headers['If-None-Match'];
      return sent == '"v1"'
          ? http.Response('', 304)
          : ok(md([1]), {'etag': '"v1"'});
    });
    await r.refreshAll();
    expect(sent, isNull);
    final first = r.state(page.id).lastSuccess!;
    await r.refreshAll();
    expect(sent, '"v1"');
    expect(r.entries, hasLength(1));
    expect(r.state(page.id).error, isNull);
    expect(r.state(page.id).lastSuccess!.isBefore(first), isFalse);
  });

  test('an ETag saved by an older parser is ignored', () async {
    String? sent;
    http.Response handler(http.Request q) {
      sent = q.headers['If-None-Match'];
      return ok(md([1]), {'etag': '"v1"'});
    }

    await repo(handler).refreshAll();
    final file = File('${dir.path}/${page.id}.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    json['parserVersion'] = parserVersion - 1;
    file.writeAsStringSync(jsonEncode(json));

    final r = repo(handler);
    await r.load();
    await r.refreshAll();
    expect(sent, isNull);
    expect(r.state(page.id).parserVersion, parserVersion);
  });

  test('only entries added after the first load are new', () async {
    var body = md([2, 1]);
    final r = repo((_) => ok(body));
    await r.refreshAll();
    expect(r.entries.where((e) => e.isNew), isEmpty);

    body = md([3, 2, 1]);
    await r.refreshAll();
    final added = r.entries.where((e) => e.isNew).single;
    expect(added.title, 'Change number 3');

    await r.refreshAll();
    expect(r.entries.first.isNew, isTrue, reason: 'still unread');
    await r.markRead(added);
    await r.refreshAll();
    expect(r.entries.where((e) => e.isNew), isEmpty);
  });

  test('feeds keep old items and are read as UTF-8', () async {
    var body = rss([11, 10]);
    final r = repo((_) => ok(body, {'content-type': 'text/xml'}), [feed]);
    await r.refreshAll();
    body = rss([12, 11]);
    await r.refreshAll();
    expect(r.entries.map((e) => e.title), ['Item 12', 'Item 11', 'Item 10']);
    expect(r.entries.first.body, 'Café — 12');
  });

  test('pages apply edits and keep archived entries', () async {
    var body = md([9, 8, 7, 2, 1]);
    final r = repo((_) => ok(body));
    await r.refreshAll();
    body = md([9, 7]);
    await r.refreshAll();
    expect(r.state(page.id).error, isNull);
    expect(r.entries.map((e) => e.date.day), [9, 7, 2, 1]);
  });

  test('outdated or mostly missing pages are refused until reset', () async {
    var body = md([for (var d = 20; d > 0; d--) d]);
    final r = repo((_) => ok(body));
    await r.refreshAll();

    body = md([19, 18, 17, 16, 15, 14, 13, 12, 11, 10]);
    await r.refreshAll();
    expect(r.state(page.id).error, contains('older than the saved copy'));
    expect(r.entries, hasLength(20));

    body = md([20, 1]);
    await r.refreshAll();
    expect(r.state(page.id).error, contains('Most entries are missing'));
    expect(r.entries, hasLength(20));

    await r.reset(page);
    expect(r.state(page.id).error, isNull);
    expect(r.entries, hasLength(2));
  });

  test('a damaged saved file is reported and downloaded again', () async {
    File('${dir.path}/${page.id}.json').writeAsStringSync('{"entries": [');
    final r = repo((_) => ok(md([1])));
    await r.load();
    expect(r.state(page.id).error, contains('damaged'));
    await r.refreshAll();
    expect(r.state(page.id).error, isNull);
    expect(r.entries, hasLength(1));
  });
}
