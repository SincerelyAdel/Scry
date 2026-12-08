import 'package:flutter/material.dart';

import 'detail.dart';
import 'models.dart';
import 'repository.dart';
import 'sources.dart';

String _time(DateTime t) {
  final l = t.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  return '${EntryDate(l.year, l.month, l.day).label}, '
      '${two(l.hour)}:${two(l.minute)}';
}

/// Shows, for each source, whether it can be trusted to be up to date.
class StatusPage extends StatelessWidget {
  const StatusPage(this.repository, {super.key});
  final ChangelogRepository repository;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Source status')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: repository,
        builder: (context, _) => ListView(
          children: [
            for (final source in repository.all) _tile(context, source),
          ],
        ),
      ),
    ),
  );

  Widget _tile(BuildContext context, Source source) {
    final colors = Theme.of(context).colorScheme;
    final state = repository.state(source.id);
    final error = state.error;
    final last = state.lastSuccess;
    return ListTile(
      leading: repository.isRefreshing(source.id)
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : error != null
          ? Icon(Icons.error_outline, color: colors.error)
          : last == null
          ? const Icon(Icons.schedule)
          : Icon(Icons.check_circle_outline, color: colors.primary),
      title: Text('${source.provider} · ${source.name}'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error != null) Text(error, style: TextStyle(color: colors.error)),
          Text(
            last == null
                ? 'Never updated successfully'
                : 'Last successful update: ${_time(last)}',
          ),
          if (state.entries.isNotEmpty)
            Text(
              '${state.entries.length} entries, newest '
              '${state.entries.first.date.label}',
            ),
        ],
      ),
      trailing: PopupMenuButton<VoidCallback>(
        onSelected: (action) => action(),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: () => repository.refresh(source),
            child: const Text('Refresh'),
          ),
          PopupMenuItem(
            value: () => openLink(context, Uri.parse(source.page)),
            child: const Text('Open official page'),
          ),
          PopupMenuItem(
            value: () => _confirmReset(context, source),
            child: const Text('Delete saved copy and download again'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmReset(BuildContext context, Source source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete the saved copy?'),
        content: Text(
          'Saved ${source.provider} · ${source.name} entries will be deleted '
          'and downloaded again. Entries that are no longer published, or '
          'cannot be downloaded, will be lost.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete and download'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) await repository.reset(source);
  }
}
