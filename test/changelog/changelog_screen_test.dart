import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:scry/changelog/changelog_screen.dart';
import 'package:scry/changelog/repository.dart';
import 'package:scry/changelog/sources.dart';

void main() {
  for (final (name, size) in [
    ('phone', const Size(400, 800)),
    ('tablet', const Size(1400, 876)),
  ]) {
    testWidgets('$name: read, search and see a failed source', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final dir = Directory.systemTemp.createTempSync('modellog');
      addTearDown(() => dir.deleteSync(recursive: true));
      final repository = ChangelogRepository(
        dir,
        all: [sourceById['claude-api']!, sourceById['deepseek']!],
        client: MockClient(
          (r) async => r.url.host == 'platform.claude.com'
              ? http.Response(
                  '### November 2, 2026\n\nAlpha released\n\n'
                  '| A | B |\n|---|---|\n| 1 | `two` |\n\n'
                  '![chart](https://example.com/x.png)\n\n'
                  '### November 1, 2026\n\nBeta released\n',
                  200,
                )
              : http.Response('', 404),
        ),
        retryDelay: Duration.zero,
      );
      await tester.runAsync(repository.refreshAll);
      await tester.pumpWidget(MaterialApp(home: ChangelogScreen(repository)));
      await tester.pumpAndSettle();

      expect(find.text('Nov 2, 2026'), findsOneWidget);
      expect(find.textContaining('1 source could not be updated'), findsOne);

      await tester.enterText(find.byType(TextField), 'beta');
      await tester.pumpAndSettle();
      expect(find.text('Alpha released'), findsNothing);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Alpha released'));
      await tester.pumpAndSettle();
      expect(find.text('Open official page'), findsOneWidget);
      expect(find.text('[Image: chart]'), findsOneWidget);
      if (name == 'phone') {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byTooltip('Source status'));
      await tester.pumpAndSettle();
      expect(find.text('The page has moved or been removed'), findsOneWidget);
      expect(find.text('2 entries, newest Nov 2, 2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
