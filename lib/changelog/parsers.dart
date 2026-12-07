import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import 'models.dart';
import 'sources.dart';

/// Increase whenever parsing changes, so that saved ETags are ignored and
/// unchanged pages are still parsed again.
const parserVersion = 2;

/// The page loaded but is not the changelog we know how to read.
class ParseFailure implements Exception {
  const ParseFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Parses [text], newest first. Throws [ParseFailure] rather than returning
/// nothing: none of these changelogs is ever legitimately empty.
List<Entry> parseSource(Source source, String text) {
  final List<_Raw> raw;
  try {
    raw = switch (source.format) {
      Format.markdown => _parseMarkdown(source, text),
      Format.html => _parseHtml(source, text),
      Format.feed => _parseFeed(source, text),
      Format.cards => _parseCards(source, text),
    };
  } on XmlException {
    throw const ParseFailure('The feed is not valid XML');
  }
  if (raw.isEmpty) {
    throw const ParseFailure('The page loaded, but no entries were found');
  }

  final seen = <String, int>{};
  final entries = <Entry>[];
  for (final r in raw) {
    final key = r.guid ?? '${r.date.key}|${r.title}';
    final n = seen.update(key, (v) => v + 1, ifAbsent: () => 0);
    if (n > 0 && (source.dedupe || r.guid != null)) continue;
    entries.add(
      Entry(
        id: '${source.id}|$key${n == 0 ? '' : '|$n'}',
        sourceId: source.id,
        title: r.title,
        date: r.date,
        body: r.body,
        url: r.url ?? source.page,
        preview: r.preview,
      ),
    );
  }
  return sortNewestFirst(entries);
}

/// Stable, so entries with equal dates keep the order their source gave them.
List<Entry> sortNewestFirst(List<Entry> entries) {
  final indexed = entries.indexed.toList()
    ..sort((a, b) {
      final byDate = b.$2.date.compareTo(a.$2.date);
      return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
    });
  return [for (final (_, e) in indexed) e];
}

class _Raw {
  _Raw(
    this.title,
    this.date,
    this.body, {
    this.url,
    this.guid,
    this.preview = false,
  });
  final String title;
  final EntryDate date;
  final String body;
  final String? url;
  final String? guid;
  final bool preview;
}

// ---------------------------------------------------------------------------
// Dates

const _months = [
  'jan', 'feb', 'mar', 'apr', 'may', 'jun', //
  'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
];
const _monthPattern =
    r'(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|'
    r'aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?';
final _numeric = RegExp(r'^(20\d\d)[-.](\d{1,2})[-.](\d{1,2})$');
final _full = RegExp(
  '^$_monthPattern '
  r'(\d{1,2})(?:st|nd|rd|th)?,? (20\d\d)$',
  caseSensitive: false,
);
final _monthYear = RegExp(
  '^$_monthPattern,? (20\\d\\d)\$',
  caseSensitive: false,
);
final _monthDay = RegExp('^$_monthPattern (\\d{1,2})\$', caseSensitive: false);
final _monthOnly = RegExp('^$_monthPattern\$', caseSensitive: false);

int _month(String name) =>
    _months.indexOf(name.substring(0, 3).toLowerCase()) + 1;

EntryDate? _checked(int year, int month, int day) {
  final d = DateTime.utc(year, month, day);
  return d.month == month && d.day == day ? EntryDate(year, month, day) : null;
}

/// Parses [text] only if the whole of it is a date. [contextYear] supplies the
/// year for headings like "Nov 24" beneath "November, 2026".
EntryDate? parseDate(String text, {int? contextYear}) {
  final t = text
      .replaceAll(RegExp(r'\{%.*?%\}'), '')
      .replaceAll(RegExp(r'[\u200b\u200e\u200f]'), '')
      .replaceFirst(RegExp(r'^\s*date:', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  var m = _numeric.firstMatch(t);
  if (m != null) {
    return _checked(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }
  m = _full.firstMatch(t);
  if (m != null) {
    return _checked(int.parse(m[3]!), _month(m[1]!), int.parse(m[2]!));
  }
  m = _monthYear.firstMatch(t);
  if (m != null) return EntryDate(int.parse(m[2]!), _month(m[1]!));
  m = _monthDay.firstMatch(t);
  if (m != null && contextYear != null) {
    return _checked(contextYear, _month(m[1]!), int.parse(m[2]!));
  }
  return null;
}

// ---------------------------------------------------------------------------
// Markdown

final _heading = RegExp(r'^(#{1,6})\s+(.+?)\s*#*$');
final _boldLine = RegExp(r'^\*\*((?:(?!\*\*).)+)\*\*$');
final _fence = RegExp(r'^\s*(```|~~~)');

List<_Raw> _parseMarkdown(Source source, String text) {
  final lines = const LineSplitter().convert(text);
  final yearlessDates = source.yearless ? _inferYears(lines) : const {};

  final result = <_Raw>[];
  EntryDate? date;
  var section = <String>[];
  void flush() {
    if (date != null) result.addAll(_splitSection(source, date, section));
    section = [];
  }

  String? fence;
  for (final (i, line) in lines.indexed) {
    final marker = _fence.firstMatch(line)?[1];
    if (marker != null) {
      if (fence == null) {
        fence = marker;
      } else if (fence == marker) {
        fence = null;
      }
    }
    if (fence == null && marker == null) {
      final candidate =
          _heading.firstMatch(line)?[2] ??
          _boldLine.firstMatch(line.trim())?[1];
      final found = candidate == null
          ? null
          : yearlessDates[i] ?? parseDate(candidate, contextYear: date?.year);
      if (found != null) {
        flush();
        date = found;
        continue;
      }
    }
    if (date != null) section.add(line);
  }
  flush();
  return result;
}

/// Works out the year of "## November" headings from the page itself, never
/// from the device clock. The page is newest-first, so reading upwards from a
/// heading that does state its year, the year goes up whenever months wrap.
Map<int, EntryDate> _inferYears(List<String> lines) {
  final result = <int, EntryDate>{};
  EntryDate? below;
  for (var i = lines.length - 1; i >= 0; i--) {
    final heading = _heading.firstMatch(lines[i]);
    if (heading == null || heading[1] != '##') continue;
    final explicit = parseDate(heading[2]!);
    final m = _monthOnly.firstMatch(heading[2]!);
    if (explicit != null) {
      below = explicit;
    } else if (m != null) {
      if (below == null) {
        throw const ParseFailure('Could not work out the year of the entries');
      }
      final month = _month(m[1]!);
      below = EntryDate(
        month < below.month ? below.year + 1 : below.year,
        month,
      );
    } else {
      continue;
    }
    result[i] = below;
  }
  return result;
}

List<_Raw> _splitSection(Source source, EntryDate date, List<String> lines) {
  // Find the lines that start an entry, ignoring anything in a code block.
  final starts = <int, String>{};
  if (source.split != Split.none) {
    final headings = <(int, int, String)>[];
    var fenced = false;
    for (final (i, line) in lines.indexed) {
      if (_fence.hasMatch(line)) {
        fenced = !fenced;
      } else if (!fenced && source.split == Split.headings) {
        final m = _heading.firstMatch(line);
        if (m != null) headings.add((i, m[1]!.length, m[2]!));
      } else if (!fenced) {
        final m = _boldLine.firstMatch(line.trim());
        if (m != null) starts[i] = m[1]!;
      }
    }
    if (headings.isNotEmpty) {
      final top = headings.map((h) => h.$2).reduce((a, b) => a < b ? a : b);
      for (final (i, level, title) in headings) {
        if (level == top) starts[i] = title;
      }
    }
  }

  final result = <_Raw>[];
  void add(String? title, Iterable<String> part) {
    final body = _cleanMarkdown(part.join('\n'));
    if (body.isEmpty && title == null) return;
    final plain = title == null ? '' : plainText(title);
    result.add(_Raw(plain.isEmpty ? _deriveTitle(body) : plain, date, body));
  }

  final order = starts.keys.toList();
  add(null, lines.take(order.isEmpty ? lines.length : order.first));
  // Headings directly after one another share the text below the last one.
  final titles = <String>[];
  for (final (n, start) in order.indexed) {
    final end = n + 1 < order.length ? order[n + 1] : lines.length;
    final part = lines.sublist(start + 1, end);
    titles.add(starts[start]!);
    if (n + 1 < order.length && part.every((l) => l.trim().isEmpty)) continue;
    add(titles.join(', '), part);
    titles.clear();
  }
  return result;
}

/// Boilerplate that some sites append after the final entry or each feed item.
final _siteFooter = RegExp(
  r'\n\s*(This documentation is built and hosted on \[Mintlify\]|'
  r'The post \[[^\n]*appeared first on )[^\n]*\s*$',
);

/// Removes page-builder syntax that Markdown would show literally.
String _cleanMarkdown(String text) {
  var fenced = false;
  final out = <String>[];
  for (var line in const LineSplitter().convert(text)) {
    if (_fence.hasMatch(line)) {
      fenced = !fenced;
    } else if (!fenced) {
      if (RegExp(r'^\s*</?[A-Z][A-Za-z]*(\s[^>]*)?/?>\s*$').hasMatch(line)) {
        continue;
      }
      line = line
          .replaceAll(RegExp(r'\{%.*?%\}'), '')
          .replaceAll('[card] ', '');
    }
    out.add(line);
  }
  return out
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .replaceFirst(_siteFooter, '')
      .replaceFirst(RegExp(r'(\n\s*(\*\*\*|---))+\s*$'), '')
      .trim();
}

String plainText(String markdown) => markdown
    .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
    .replaceAll(RegExp(r'\*\*|__|`'), '')
    .replaceAllMapped(RegExp(r'\\([^\w\s])'), (m) => m[1]!)
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

final _metaLine = RegExp(r'^(Feature|Update|Fix|Announcement)( ·.*)?$');

/// Names an entry that has no title after the start of its text.
String _deriveTitle(String body) {
  // Join wrapped lines, so a title is not cut off where its source wrapped.
  final unquoted = body.replaceAll(RegExp(r'^\s*>[ \t]?', multiLine: true), '');
  final blocks = unquoted.split(RegExp(r'\n\s*\n|\n(?=\s*[*+-]\s)'));
  for (final block in blocks) {
    final text = plainText(
      block.replaceFirst(RegExp(r'^\s*([*+-]\s+|#{1,6}\s+|\d+\.\s+)'), ''),
    );
    if (text.isEmpty || _metaLine.hasMatch(text)) continue;
    if (_boldLine.hasMatch(block.trim())) {
      // "Model updates:" labels a list; anything else is a real title.
      if (text.endsWith(':')) continue;
      return text;
    }
    final sentence =
        RegExp(r'^.{12,}?[.!?:](?=\s|$)').firstMatch(text)?[0] ?? text;
    final title = sentence.replaceFirst(RegExp(r'[.:]$'), '');
    if (title.length <= 120) return title;
    final cut = title.lastIndexOf(' ', 117);
    return '${title.substring(0, cut > 0 ? cut : 117)}…';
  }
  return 'Update';
}

// ---------------------------------------------------------------------------
// HTML

List<_Raw> _parseHtml(Source source, String text) {
  final roots = html.parse(text).querySelectorAll(source.root!);
  if (roots.isEmpty) {
    throw const ParseFailure(
      'The page loaded, but its changelog section was not found',
    );
  }
  return _parseMarkdown(source, roots.map(htmlToMarkdown).join('\n\n'));
}

/// A listing page that shows each entry as a card: a link to the entry's own
/// page (under the listing's path), a date, a title, and perhaps a summary
/// and tags. Used for claude.com/changelog and Mistral's release notes.
List<_Raw> _parseCards(Source source, String text) {
  final base = Uri.parse(source.page);
  final prefix = '${base.path}/';
  final result = <_Raw>[];
  final seen = <String>{};
  for (final link in html.parse(text).querySelectorAll('a[href]')) {
    final url = base.resolve(link.attributes['href']!);
    if (!url.path.startsWith(prefix) || url.hasQuery) continue;
    // The card is the closest element around the link that shows a date.
    dom.Element? card = link;
    EntryDate? date;
    for (var up = 0; up < 4 && card != null; up++) {
      date = _cardDate(card);
      if (date != null) break;
      card = card.parent;
    }
    if (card == null || date == null) continue;
    final title = _cardTitle(card, link);
    if (title == null || !seen.add('$url')) continue;
    final summary = card.querySelector('.text-rich-text, [class*="summary"]');
    final tags =
        <String>{
          for (final tag in card.querySelectorAll('span, a'))
            if (tag.children.isEmpty) tag.text.trim(),
        }..removeWhere(
          (t) =>
              t.isEmpty ||
              t.length > 40 ||
              t == title ||
              t == 'Learn more' ||
              parseDate(t) != null,
        );
    final body = [
      if (summary != null) htmlToMarkdown(summary).trim(),
      if (tags.isNotEmpty) tags.join(' · '),
    ].where((b) => b.isNotEmpty).join('\n\n');
    result.add(_Raw(title, date, body, url: '$url', guid: '$url'));
  }
  return result;
}

EntryDate? _cardDate(dom.Element card) {
  final time = card.querySelector('time[datetime]');
  final stamp = time?.attributes['datetime'];
  if (stamp != null && stamp.length >= 10) {
    final date = parseDate(stamp.substring(0, 10));
    if (date != null) return date;
  }
  for (final e in card.querySelectorAll('time, p, span')) {
    final t = e.text.trim();
    if (t.isNotEmpty && t.length <= 30) {
      final date = parseDate(t);
      if (date != null) return date;
    }
  }
  return null;
}

String? _cardTitle(dom.Element card, dom.Element link) {
  final candidates = [
    ...card.querySelectorAll('h1, h2, h3, h4'),
    ...card.querySelectorAll('p.text-body-large'),
    link,
  ];
  for (final e in candidates) {
    final t = e.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isNotEmpty && t != 'Learn more' && parseDate(t) == null) return t;
  }
  return null;
}

const _skipped = {
  'script', 'style', 'svg', 'button', 'nav', 'noscript', 'template', //
  'img', 'picture', 'video', 'audio', 'iframe', 'head',
};
const _blocks = {
  'p', 'div', 'section', 'article', 'main', 'ul', 'ol', 'table', 'pre', //
  'blockquote', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr', 'figure', 'details',
  'summary', 'header', 'footer', 'aside', 'dl', 'dt', 'dd', 'body', 'html',
};

/// Converts the subset of HTML used by changelogs to Markdown. Scripts and
/// media are dropped; unknown elements keep their text.
String htmlToMarkdown(dom.Node root) =>
    _blockChildren(root).replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();

String _blockChildren(dom.Node node) {
  final out = StringBuffer();
  final inline = StringBuffer();
  void flush() {
    final text = _tidy(inline.toString());
    if (text.isNotEmpty) out.write('\n\n$text\n\n');
    inline.clear();
  }

  for (final child in node.nodes) {
    if (child is dom.Element && _isBlock(child)) {
      flush();
      out.write('\n\n${_block(child)}\n\n');
    } else {
      inline.write(_inline(child));
    }
  }
  flush();
  return out.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

bool _isBlock(dom.Element e) =>
    _blocks.contains(e.localName) ||
    (!_skipped.contains(e.localName) && e.children.any(_isBlock));

String _tidy(String s) => s
    .replaceAll(RegExp(r'[ \t\r\f\u00a0]+'), ' ')
    .replaceAll(RegExp(r' *\n *'), '\n')
    .trim();

String _block(dom.Element e) {
  final name = e.localName!;
  if (_skipped.contains(name)) return '';
  if (RegExp(r'^h[1-6]$').hasMatch(name)) {
    final text = plainText(e.text.replaceAll('\u200b', ''));
    return text.isEmpty ? '' : '${'#' * int.parse(name[1])} $text';
  }
  switch (name) {
    case 'hr':
      return '---';
    case 'pre':
      // A longer fence than any in the code would be needed to nest one.
      return '~~~\n${e.text.trimRight()}\n~~~';
    case 'blockquote':
      return _blockChildren(e).split('\n').map((l) => '> $l').join('\n');
    case 'ul' || 'ol':
      final items = <String>[];
      for (final li in e.children.where((c) => c.localName == 'li')) {
        final body = _blockChildren(li);
        if (body.isEmpty) continue;
        final marker = name == 'ol' ? '${items.length + 1}. ' : '- ';
        final indent = ' ' * marker.length;
        final lines = body.split('\n');
        items.add(
          [
            '$marker${lines.first}',
            for (final l in lines.skip(1)) l.isEmpty ? '' : '$indent$l',
          ].join('\n'),
        );
      }
      return items.join('\n');
    case 'table':
      final rows = [
        for (final tr in e.querySelectorAll('tr'))
          [
            for (final cell in tr.children)
              _blockChildren(cell)
                  .replaceAll(RegExp(r'\s*\n\s*'), ' ')
                  .replaceAll('|', r'\|'),
          ],
      ].where((r) => r.isNotEmpty).toList();
      if (rows.isEmpty) return '';
      final width = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
      String row(List<String> cells) =>
          '| ${[...cells, for (var i = cells.length; i < width; i++) ''].join(' | ')} |';
      return [
        row(rows.first),
        '|${' --- |' * width}',
        ...rows.skip(1).map(row),
      ].join('\n');
    default:
      return _blockChildren(e);
  }
}

String _inline(dom.Node node) {
  if (node is dom.Text) {
    return node.data
        .replaceAll('\u200b', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAllMapped(RegExp(r'[\\*_`\[\]<>]'), (m) => '\\${m[0]}');
  }
  if (node is! dom.Element || _skipped.contains(node.localName)) return '';
  if (node.localName == 'br') return '\n';
  if (node.localName == 'code') {
    final code = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (code.isEmpty) return '';
    return code.contains('`') ? '`` $code ``' : '`$code`';
  }
  final text = node.nodes.map(_inline).join();
  if (text.trim().isEmpty) return text.isEmpty ? '' : ' ';
  // Markers must touch the text, so move surrounding spaces outside them.
  String wrap(String open, String close) {
    final lead = text.startsWith(' ') ? ' ' : '';
    final tail = text.endsWith(' ') ? ' ' : '';
    return '$lead$open${text.trim()}$close$tail';
  }

  switch (node.localName) {
    case 'b' || 'strong':
      return wrap('**', '**');
    case 'em' || 'i':
      return wrap('*', '*');
    case 'a':
      final href = node.attributes['href'];
      if (href == null || node.classes.contains('hash-link')) return text;
      return wrap(
        '[',
        '](${href.replaceAll(' ', '%20').replaceAll('(', '%28').replaceAll(')', '%29')})',
      );
    default:
      return text;
  }
}

// ---------------------------------------------------------------------------
// RSS and Atom

final _previewVersion = RegExp(
  r'\d[-.]?(alpha|beta|preview|nightly|rc)\b',
  caseSensitive: false,
);

List<_Raw> _parseFeed(Source source, String text) {
  final doc = XmlDocument.parse(text);
  final result = <_Raw>[];
  for (final item in doc.descendantElements.where(
    (e) => e.name.local == 'item' || e.name.local == 'entry',
  )) {
    String? child(String name) {
      for (final e in item.childElements) {
        if (e.name.qualified == name) return e.innerText.trim();
      }
      return null;
    }

    final stamp = child('pubDate') ?? child('published') ?? child('updated');
    final date = stamp == null ? null : _feedDate(stamp);
    if (date == null) continue;

    String? link;
    for (final e in item.childElements.where((e) => e.name.local == 'link')) {
      final rel = e.getAttribute('rel');
      if (rel == null || rel == 'alternate') {
        link ??= e.getAttribute('href') ?? e.innerText.trim();
      }
    }
    final content =
        child('content:encoded') ??
        child('content') ??
        child('description') ??
        child('summary') ??
        '';
    // Some items in OpenAI's feed hold Markdown instead of HTML.
    final isHtml = RegExp(r'<(p|ul|ol|div|pre|h[1-6]|table|blockquote)\b')
        .hasMatch(content);
    final body = _cleanMarkdown(
      isHtml ? htmlToMarkdown(html.parseFragment(content)) : content,
    );
    var title = plainText(html.parseFragment(child('title') ?? '').text ?? '');
    final preview = _previewVersion.hasMatch(title);
    // Google's feed uses the date itself as the title of each entry.
    if (title.isEmpty || parseDate(title) != null) {
      title = _deriveTitle(
        body.replaceAll(RegExp(r'^#{1,6} .*$', multiLine: true), ''),
      );
    }
    result.add(
      _Raw(
        title,
        date,
        body,
        url: link,
        guid: child('guid') ?? child('id') ?? link,
        preview: preview,
      ),
    );
  }
  return result;
}

/// Uses the calendar date the publisher wrote. Converting time zones could
/// move an entry to a different day from the one on the official page.
EntryDate? _feedDate(String stamp) {
  if (RegExp(r'^\d{4}-\d\d-\d\d').hasMatch(stamp)) {
    return parseDate(stamp.substring(0, 10));
  }
  final m = RegExp(r'(\d{1,2}) ([A-Za-z]{3})[a-z]* (\d{4})').firstMatch(stamp);
  return m == null ? null : parseDate('${m[2]} ${m[1]}, ${m[3]}');
}
