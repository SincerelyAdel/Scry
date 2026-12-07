/// A date exactly as precise as its source: [day] is null when the source only
/// publishes a month. A day is never invented.
class EntryDate implements Comparable<EntryDate> {
  const EntryDate(this.year, this.month, [this.day]);

  final int year;
  final int month;
  final int? day;

  static const monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String get label => day == null
      ? '${monthNames[month - 1]} $year'
      : '${monthNames[month - 1]} $day, $year';

  String get key =>
      '$year-${'$month'.padLeft(2, '0')}'
      '${day == null ? '' : '-${'$day'.padLeft(2, '0')}'}';

  static EntryDate fromKey(String key) {
    final p = key.split('-').map(int.parse).toList();
    return EntryDate(p[0], p[1], p.length > 2 ? p[2] : null);
  }

  /// Month-only dates sort after every dated entry in the same month.
  @override
  int compareTo(EntryDate other) => (year * 10000 + month * 100 + (day ?? 0))
      .compareTo(other.year * 10000 + other.month * 100 + (other.day ?? 0));
}

class Entry {
  const Entry({
    required this.id,
    required this.sourceId,
    required this.title,
    required this.date,
    required this.body,
    required this.url,
    this.preview = false,
    this.isNew = false,
  });

  final String id;
  final String sourceId;
  final String title;
  final EntryDate date;

  /// Markdown.
  final String body;
  final String url;

  /// A pre-release build rather than a stable release.
  final bool preview;

  /// Appeared after the first successful load and has not been opened.
  final bool isNew;

  Entry withNew(bool value) => Entry(
    id: id,
    sourceId: sourceId,
    title: title,
    date: date,
    body: body,
    url: url,
    preview: preview,
    isNew: value,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'sourceId': sourceId,
    'title': title,
    'date': date.key,
    'body': body,
    'url': url,
    'preview': preview,
    'isNew': isNew,
  };

  factory Entry.fromJson(Map<String, dynamic> j) => Entry(
    id: j['id'] as String,
    sourceId: j['sourceId'] as String,
    title: j['title'] as String,
    date: EntryDate.fromKey(j['date'] as String),
    body: j['body'] as String,
    url: j['url'] as String,
    preview: j['preview'] as bool,
    isNew: j['isNew'] as bool,
  );
}

/// Everything remembered about one source between launches.
class SourceState {
  const SourceState({
    this.entries = const [],
    this.lastSuccess,
    this.error,
    this.etag,
    this.lastModified,
    this.parserVersion = 0,
  });

  final List<Entry> entries;
  final DateTime? lastSuccess;

  /// Why the most recent attempt failed, or null if it succeeded.
  final String? error;
  final String? etag;
  final String? lastModified;
  final int parserVersion;

  SourceState copyWith({
    List<Entry>? entries,
    DateTime? lastSuccess,
    required String? error,
  }) => SourceState(
    entries: entries ?? this.entries,
    lastSuccess: lastSuccess ?? this.lastSuccess,
    error: error,
    etag: etag,
    lastModified: lastModified,
    parserVersion: parserVersion,
  );

  Map<String, dynamic> toJson() => {
    'entries': [for (final e in entries) e.toJson()],
    'lastSuccess': lastSuccess?.toIso8601String(),
    'error': error,
    'etag': etag,
    'lastModified': lastModified,
    'parserVersion': parserVersion,
  };

  factory SourceState.fromJson(Map<String, dynamic> j) => SourceState(
    entries: [
      for (final e in j['entries'] as List)
        Entry.fromJson(e as Map<String, dynamic>),
    ],
    lastSuccess: j['lastSuccess'] == null
        ? null
        : DateTime.parse(j['lastSuccess'] as String),
    error: j['error'] as String?,
    etag: j['etag'] as String?,
    lastModified: j['lastModified'] as String?,
    parserVersion: j['parserVersion'] as int,
  );
}
