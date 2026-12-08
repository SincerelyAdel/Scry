import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:scry/screens/home_shell.dart';
import 'package:scry/state/settings_provider.dart';

void main() {
  testWidgets('Back on the Changelog goes to Feeds', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsProvider(await SharedPreferences.getInstance());
    await settings.setMode(AppMode.changelog);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          home: Builder(
            builder: (context) =>
                context.select<SettingsProvider, AppMode>((s) => s.mode) ==
                    AppMode.changelog
                ? const HomeShell()
                : const Text('feeds'),
          ),
        ),
      ),
    );
    final popped = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(popped, isTrue, reason: 'the app must not close');
    expect(settings.mode, AppMode.feeds);
  });
}
