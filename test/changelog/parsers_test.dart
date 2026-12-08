import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scry/changelog/models.dart';
import 'package:scry/changelog/parsers.dart';
import 'package:scry/changelog/sources.dart';

void main() {
  test('source IDs are unique', () {
    expect(sourceById.length, sources.length);
  });

  for (final source in sources) {
    test('${source.id}: an unrelated page is an error, not an empty list', () {
      const page =
          '<html><body><main><h1>Quickstart</h1><p>Get an API key</p>'
          '</main></body></html>';
      expect(() => parseSource(source, page), throwsA(isA<ParseFailure>()));
      expect(() => parseSource(source, ''), throwsA(isA<ParseFailure>()));
    });
  }

  test('dates are read strictly', () {
    String? key(String s, [int? year]) => parseDate(s, contextYear: year)?.key;
    expect(key('November 23, 2026'), '2026-11-23');
    expect(key('Feb 9 2023'), '2023-02-09');
    expect(key('Nov. 10, 2026'), '2026-11-10');
    expect(key('Sept. 3, 2025'), '2025-09-03');
    expect(key('2026.11.19'), '2026-11-19');
    expect(key('Date: 2026-11-13\u200b'), '2026-11-13');
    expect(key('November 19, 2026  {% id="11-19-2026" %}'), '2026-11-19');
    expect(key('November, 2026'), '2026-11');
    expect(key('Nov 24', 2026), '2026-11-24');
    expect(key('Nov 24'), isNull);
    expect(key('February 30, 2026'), isNull);
    expect(key('May improve results'), isNull);
    expect(key('Released on November 23, 2026'), isNull);
  });

  test('years missing from headings come from the page', () {
    final entries = parseSource(
      sourceById['xai']!,
      '## January\n### A\na\n## December\n### B\nb\n## February\n### C\nc\n'
      '## December 2024\n### D\nd',
    );
    expect(entries.map((e) => '${e.title} ${e.date.key}'), [
      'A 2026-01',
      'B 2025-12',
      'C 2025-02',
      'D 2024-12',
    ]);
    expect(
      () => parseSource(sourceById['xai']!, '## January\n### A\na'),
      throwsA(isA<ParseFailure>()),
    );
  });

  test('dates inside code blocks do not start an entry', () {
    final entries = parseSource(
      sourceById['claude-api']!,
      '### November 2, 2026\nText\n```\n### November 1, 2026\n```\nMore',
    );
    expect(entries, hasLength(1));
    expect(entries.single.body, endsWith('More'));
  });

  test('feed dates keep the day the publisher wrote', () {
    final entries = parseSource(
      sourceById['cohere']!,
      '<rss><channel><item><title>A</title><guid>1</guid>'
      '<pubDate>Wed, 04 Nov 2026 23:30:00 -0800</pubDate>'
      '<description>x</description></item></channel></rss>',
    );
    expect(entries.single.date.key, '2026-11-04');
  });

  test('HTML becomes readable Markdown', () {
    final entry = parseSource(
      sourceById['openai-models']!,
      '<div class="article-content"><h1>May 1, 2026</h1><h2>T</h2>'
      '<p>Use <b>bold </b>and <a href="/x">a link</a> for 2*3*4.</p>'
      '<ul><li>One<ul><li>Two</li></ul></li></ul>'
      '<script>bad()</script></div>',
    ).single;
    expect(entry.body, contains(r'Use **bold** and [a link](/x) for 2\*3\*4.'));
    expect(entry.body, contains('- One\n\n  - Two'));
    expect(entry.body, isNot(contains('bad()')));
  });

  test('entries survive being saved and loaded', () {
    const entry = Entry(
      id: 'i',
      sourceId: 's',
      title: 't',
      date: EntryDate(2026, 11),
      body: 'b',
      url: 'https://example.com',
      isNew: true,
    );
    final copy = Entry.fromJson(
      jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>,
    );
    expect(copy.toJson(), entry.toJson());
    expect(copy.date.day, isNull);
  });

  test('claude.com/changelog (saved 2026-12-07)', () {
    final page = utf8.decode(
      gzip.decode(
        File('test/changelog/fixtures/claude-changelog.html.gz')
            .readAsBytesSync(),
      ),
    );
    final entries = parseSource(sourceById['claude-changelog']!, page);
    expect(entries, hasLength(20));
    final first = entries.first;
    expect(first.date.key, '2026-12-04');
    expect(first.title, 'Inference hooks can now check uploaded files');
    expect(
      first.url,
      'https://claude.com/changelog/inference-hooks-check-uploaded-files',
    );
    expect(first.body, startsWith('File checks, now in beta'));
    expect(first.body, contains('Beta · Security and compliance · Claude'));
    expect(first.body, isNot(contains('+2')));
  });

  test("Mistral's release notes cards", () {
    const card = '''
<div class="border p-5"><a class="absolute" href="/resources/release-notes/vibe-slides-public-preview"></a>
<div class="w-full flex"><p class="text-eyebrow"><svg></svg>December 3, 2026</p>
<div class="flex gap-1"><span class="uppercase">Vibe Work</span></div></div>
<p class="text-body-large">Vibe Slides: generate, refine and deliver PowerPoint decks in Vibe Work</p>
<div><p class="text-button-small">Learn more</p><svg></svg></div></div>''';
    final page =
        '<main><div><button><p class="text-h4">December 2026</p></button>'
        '<div class="flex flex-col">$card'
        '${card.replaceAll('vibe-slides-public-preview', '2026-10-30-search').replaceAll('December 3', 'October 30').replaceAll('Vibe Slides: generate, refine and deliver PowerPoint decks in Vibe Work', 'Managed search index')}'
        '</div></div></main>';
    final entries = parseSource(sourceById['mistral']!, page);
    expect(entries.map((e) => e.title), [
      'Vibe Slides: generate, refine and deliver PowerPoint decks in Vibe Work',
      'Managed search index',
    ]);
    expect(entries.first.date.key, '2026-12-03');
    expect(entries.first.body, 'Vibe Work');
    expect(
      entries.first.url,
      'https://docs.mistral.ai/resources/release-notes/vibe-slides-public-preview',
    );
    expect(entries.last.date.key, '2026-10-30');
  });
}
