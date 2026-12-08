// Checks every source against its real website:
//   flutter test live/live_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scry/changelog/repository.dart';
import 'package:scry/changelog/sources.dart';

void main() {
  test('every source can be downloaded and read', () async {
    final dir = Directory.systemTemp.createTempSync('modellog');
    addTearDown(() => dir.deleteSync(recursive: true));
    final repository = ChangelogRepository(dir);
    for (final pass in ['first load', 'refresh']) {
      await repository.refreshAll();
      // ignore: avoid_print
      print('--- $pass');
      for (final s in sources) {
        final state = repository.state(s.id);
        // ignore: avoid_print
        print(
          '${state.error == null ? 'ok  ' : 'FAIL'} ${s.id.padRight(22)} '
          '${state.error ?? '${state.entries.length} entries, newest '
                  '${state.entries.first.date.key}, '
                  '${state.entries.where((e) => e.isNew).length} new'}',
        );
      }
      expect([
        for (final s in sources)
          if (repository.state(s.id).error != null) s.id,
      ], isEmpty);
    }
    final restarted = ChangelogRepository(dir);
    await restarted.load();
    expect(restarted.entries.length, repository.entries.length);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
