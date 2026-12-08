import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'changelog_screen.dart';
import 'repository.dart';

/// The Changelog side of the app: official changelogs of popular AI models,
/// downloaded straight from each provider. The saved copies are opened the
/// first time this side is shown and kept for the rest of the session.
class ChangelogTab extends StatelessWidget {
  const ChangelogTab({super.key});

  static Future<ChangelogRepository>? _shared;

  static Future<ChangelogRepository> _open() async {
    final base = await getApplicationSupportDirectory();
    final repository = ChangelogRepository(
      Directory(p.join(base.path, 'changelogs')),
    );
    await repository.load();
    return repository;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ChangelogRepository>(
    future: _shared ??= _open(),
    builder: (context, snapshot) {
      final repository = snapshot.data;
      if (repository != null) return ChangelogScreen(repository);
      return Scaffold(
        appBar: AppBar(title: const Text('Changelog')),
        body: Center(
          child: snapshot.hasError
              ? Text('Could not open saved changelogs: ${snapshot.error}')
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}
