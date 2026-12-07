import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'models.dart';
import 'parsers.dart';
import 'sources.dart';

/// Downloads, checks and stores every changelog.
///
/// The rule behind all of it: a source's saved entries are only replaced by a
/// result that was downloaded, parsed and checked successfully. Any failure
/// leaves them alone and is recorded in [SourceState.error] for the user.
class ChangelogRepository extends ChangeNotifier {
  ChangelogRepository(
    this.directory, {
    http.Client? client,
    this.all = sources,
    this.retryDelay = const Duration(seconds: 2),
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final Directory directory;
  final List<Source> all;
  final Duration retryDelay;
  final Duration timeout;
  final http.Client _client;

  static const _attempts = 3;
  static const _maxBytes = 20 * 1024 * 1024;
  static const _parallel = 4;

  final Map<String, SourceState> _states = {};
  final Set<String> _refreshing = {};
  final Map<String, Future<void>> _writes = {};
  Future<void>? _refreshAll;
  DateTime? lastAttempt;

  /// Set when entries could not be saved to the device.
  String? storageError;

  SourceState state(String id) => _states[id] ?? const SourceState();
  bool isRefreshing(String id) => _refreshing.contains(id);
  bool get refreshing => _refreshAll != null || _refreshing.isNotEmpty;
  int get failures => all.where((s) => state(s.id).error != null).length;

  List<Entry> get entries =>
      sortNewestFirst([for (final s in all) ...state(s.id).entries]);

  File _file(String id) => File('${directory.path}/$id.json');

  Future<void> load() async {
    await directory.create(recursive: true);
    for (final source in all) {
      final file = _file(source.id);
      if (!await file.exists()) continue;
      try {
        final text = await file.readAsString();
        _states[source.id] = await _decodeInBackground(text);
      } catch (_) {
        // Unreadable: start this source again, which downloads a fresh copy.
        _states[source.id] = const SourceState(
          error: 'The saved copy was damaged and needs to be downloaded again',
        );
      }
    }
    notifyListeners();
  }

  /// Refreshes every source; one failing never stops the others.
  Future<void> refreshAll() => _refreshAll ??= () async {
    lastAttempt = DateTime.now();
    final queue = [...all];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        await refresh(queue.removeAt(0));
      }
    }

    try {
      await Future.wait([for (var i = 0; i < _parallel; i++) worker()]);
    } finally {
      _refreshAll = null;
      notifyListeners();
    }
  }();

  Future<void> refresh(Source source) async {
    if (!_refreshing.add(source.id)) return;
    notifyListeners();
    try {
      await _update(source);
    } catch (e) {
      _states[source.id] = state(source.id).copyWith(error: _describe(e));
    }
    _refreshing.remove(source.id);
    notifyListeners();
    await _save(source.id);
  }

  /// Discards the saved copy and downloads the source again. This is the way
  /// out if a publisher really did remove much of its changelog.
  Future<void> reset(Source source) async {
    if (isRefreshing(source.id)) return;
    _states[source.id] = const SourceState();
    await refresh(source);
  }

  Future<void> _update(Source source) async {
    final before = state(source.id);
    final conditional =
        before.entries.isNotEmpty && before.parserVersion == parserVersion;
    final response = await _download(source, {
      'User-Agent': 'Scry/1.0 (Android changelog reader)',
      'Accept-Language': 'en',
      if (conditional && before.etag != null) 'If-None-Match': before.etag!,
      if (conditional && before.lastModified != null)
        'If-Modified-Since': before.lastModified!,
    });

    if (response.statusCode == 304 && conditional) {
      _states[source.id] = state(source.id)
          .copyWith(lastSuccess: DateTime.now(), error: null);
      return;
    }

    final parsed = await _parseInBackground(source, response.bodyBytes);

    // Read again: the user may have opened entries during the download.
    final now = state(source.id);
    // Page entry IDs depend on the parser, so a new parser starts afresh. Feed
    // IDs come from the publisher, so their history is always kept.
    final comparable =
        now.entries.isNotEmpty &&
        (now.parserVersion == parserVersion || source.format == Format.feed);
    _states[source.id] = SourceState(
      entries: comparable ? merge(source, now.entries, parsed) : parsed,
      lastSuccess: DateTime.now(),
      etag: response.headers['etag'],
      lastModified: response.headers['last-modified'],
      parserVersion: parserVersion,
    );
  }

  Future<http.Response> _download(
    Source source,
    Map<String, String> headers,
  ) async {
    for (var attempt = 1; ; attempt++) {
      var wait = retryDelay * attempt;
      try {
        final response = await _get(Uri.parse(source.url), headers);
        final code = response.statusCode;
        if (code == 200 || code == 304) return response;
        final temporary = code == 408 || code == 429 || code >= 500;
        if (!temporary || attempt == _attempts) throw _HttpFailure(code);
        final seconds = int.tryParse(response.headers['retry-after'] ?? '');
        if (seconds != null) {
          // Do not retry sooner than asked; leave long waits to a later refresh.
          if (seconds > 20) throw _HttpFailure(code);
          if (seconds > wait.inSeconds) wait = Duration(seconds: seconds);
        }
      } on _HttpFailure {
        rethrow;
      } on _TooLarge {
        rethrow;
      } catch (_) {
        if (attempt == _attempts) rethrow;
      }
      await Future<void>.delayed(wait);
    }
  }

  Future<http.Response> _get(Uri url, Map<String, String> headers) async {
    final abort = Completer<void>();
    final timer = Timer(timeout, abort.complete);
    try {
      final request = http.AbortableRequest(
        'GET',
        url,
        abortTrigger: abort.future,
      )..headers.addAll(headers);
      final response = await _client.send(request);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        bytes.add(chunk);
        if (bytes.length > _maxBytes) throw const _TooLarge();
      }
      return http.Response.bytes(
        bytes.takeBytes(),
        response.statusCode,
        headers: response.headers,
      );
    } on http.RequestAbortedException {
      throw TimeoutException('Timed out', timeout);
    } finally {
      timer.cancel();
    }
  }

  Future<void> markRead(Entry entry) =>
      _markRead(entry.sourceId, (e) => e.id == entry.id);

  Future<void> markAllRead() =>
      Future.wait([for (final s in all) _markRead(s.id, (_) => true)]);

  Future<void> _markRead(String id, bool Function(Entry) matches) async {
    final current = state(id);
    if (!current.entries.any((e) => e.isNew && matches(e))) return;
    _states[id] = current.copyWith(
      error: current.error,
      entries: [
        for (final e in current.entries) matches(e) ? e.withNew(false) : e,
      ],
    );
    notifyListeners();
    await _save(id);
  }

  /// Saves are queued per source and each replaces the file in one step, so
  /// closing the app part-way cannot leave a half-written file.
  Future<void> _save(String id) {
    final next = (_writes[id] ?? Future.value()).then((_) async {
      try {
        final snapshot = state(id);
        final text = await _encodeInBackground(snapshot);
        final temp = File('${_file(id).path}.tmp');
        await temp.writeAsString(text, flush: true);
        await temp.rename(_file(id).path);
        if (storageError != null) {
          storageError = null;
          notifyListeners();
        }
      } catch (_) {
        storageError = 'Changelogs could not be saved to this device';
        notifyListeners();
      }
    });
    return _writes[id] = next;
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}

// These are top-level so that the closures sent to the background isolate
// cannot capture the repository, whose HTTP client cannot be sent.

Future<List<Entry>> _parseInBackground(Source source, Uint8List bytes) =>
    Isolate.run(
      // Always UTF-8: package:http assumes Latin-1 when a feed's headers do
      // not name a charset, which garbles punctuation.
      () => parseSource(source, utf8.decode(bytes, allowMalformed: true)),
    );

Future<SourceState> _decodeInBackground(String text) => Isolate.run(
  () => SourceState.fromJson(jsonDecode(text) as Map<String, dynamic>),
);

Future<String> _encodeInBackground(SourceState state) =>
    Isolate.run(() => jsonEncode(state.toJson()));

/// Combines a fresh result with the saved one, or throws [ParseFailure] if the
/// result looks like a broken or outdated page.
List<Entry> merge(Source source, List<Entry> saved, List<Entry> fresh) {
  final savedById = {for (final e in saved) e.id: e};
  final freshIds = {for (final e in fresh) e.id};

  final List<Entry> older;
  if (source.format == Format.feed) {
    // Feeds list only recent items, so keep those that have dropped off.
    older = [
      for (final e in saved)
        if (!freshIds.contains(e.id)) e,
    ];
  } else {
    if (fresh.first.date.compareTo(saved.first.date) < 0) {
      throw const ParseFailure(
        'The page is older than the saved copy, so the saved copy was kept',
      );
    }
    // Pages are complete back to their oldest entry, so within that period
    // the page wins (entries get edited and removed). Anything older has been
    // archived by the publisher and is kept.
    final oldest = fresh.last.date;
    older = [
      for (final e in saved)
        if (e.date.compareTo(oldest) < 0) e,
    ];
    if ((fresh.length + older.length) * 2 < saved.length ||
        fresh.length * 4 < saved.length) {
      throw const ParseFailure(
        'Most entries are missing from the page, so the saved copy was kept',
      );
    }
  }
  return sortNewestFirst([
    for (final e in fresh) e.withNew(savedById[e.id]?.isNew ?? true),
    ...older,
  ]);
}

class _HttpFailure implements Exception {
  const _HttpFailure(this.code);
  final int code;
}

class _TooLarge implements Exception {
  const _TooLarge();
}

String _describe(Object e) => switch (e) {
  ParseFailure() => e.message,
  _HttpFailure(code: 403) => 'The site refused the request (403)',
  _HttpFailure(code: 404 || 410) => 'The page has moved or been removed',
  _HttpFailure(code: 429) => 'The site is limiting requests (429)',
  _HttpFailure(:final code) when code >= 500 =>
    'The site has a problem ($code)',
  _HttpFailure(:final code) => 'Unexpected response ($code)',
  _TooLarge() => 'The page is too large to read',
  TimeoutException() => 'The site took too long to respond',
  HandshakeException() ||
  TlsException() => 'A secure connection could not be made',
  SocketException() ||
  http.ClientException() => 'Could not connect. Check your internet connection',
  _ => 'Unexpected error: ${e.runtimeType}',
};
