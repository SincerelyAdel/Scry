import 'package:flutter/material.dart';

import 'detail.dart';
import 'models.dart';
import 'repository.dart';
import 'sources.dart';
import 'status.dart';

class ChangelogScreen extends StatefulWidget {
  const ChangelogScreen(this.repository, {super.key});
  final ChangelogRepository repository;

  @override
  State<ChangelogScreen> createState() => _ChangelogScreenState();
}

class _ChangelogScreenState extends State<ChangelogScreen>
    with WidgetsBindingObserver {
  static const _staleAfter = Duration(minutes: 30);
  static const _wide = 840.0;

  final _search = TextEditingController();
  String? _provider;
  bool _newOnly = false;
  String? _selectedId;

  ChangelogRepository get _repo => widget.repository;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshIfStale());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshIfStale();
  }

  void _refreshIfStale() {
    final last = _repo.lastAttempt;
    if (last == null || DateTime.now().difference(last) > _staleAfter) {
      _repo.refreshAll();
    }
  }

  void _open(Entry entry, bool wide) {
    setState(() => _selectedId = entry.id);
    _repo.markRead(entry);
    if (!wide) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(sourceById[entry.sourceId]!.provider)),
            body: EntryDetail(entry),
          ),
        ),
      );
    }
  }

  List<Entry> _filter(List<Entry> all) {
    final words = _search.text.toLowerCase().split(RegExp(r'\s+'));
    return [
      for (final e in all)
        if ((_provider == null ||
                sourceById[e.sourceId]!.provider == _provider) &&
            // Keep the open entry listed, though opening it marked it read.
            (!_newOnly || e.isNew || e.id == _selectedId) &&
            _matches(e, words))
          e,
    ];
  }

  bool _matches(Entry e, List<String> words) {
    if (words.every((w) => w.isEmpty)) return true;
    final source = sourceById[e.sourceId]!;
    final text = '${source.provider} ${source.name} ${e.title} ${e.body}'
        .toLowerCase();
    return words.every(text.contains);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _repo,
    builder: (context, _) {
      final all = _repo.entries;
      final shown = _filter(all);
      final newCount = all.where((e) => e.isNew).length;
      final selected = all.where((e) => e.id == _selectedId).firstOrNull;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Changelog'),
          actions: [
            if (newCount > 0)
              IconButton(
                tooltip: 'Mark all as read',
                icon: const Icon(Icons.done_all),
                onPressed: _repo.markAllRead,
              ),
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh),
              onPressed: _repo.refreshing ? null : _repo.refreshAll,
            ),
            IconButton(
              tooltip: 'Source status',
              icon: Badge(
                isLabelVisible: _repo.failures > 0,
                label: Text('${_repo.failures}'),
                child: const Icon(Icons.monitor_heart_outlined),
              ),
              onPressed: _showStatus,
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(4),
            child: _repo.refreshing
                ? const LinearProgressIndicator()
                : const SizedBox(height: 4),
          ),
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= _wide;
              final list = Column(
                children: [
                  _filters(newCount),
                  if (_repo.failures > 0 || _repo.storageError != null)
                    _warning(),
                  Expanded(child: _list(all, shown, wide)),
                ],
              );
              if (!wide) return list;
              return Row(
                children: [
                  SizedBox(width: 440, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: selected == null
                        ? const Center(child: Text('Select an entry to read'))
                        : EntryDetail(selected, key: ValueKey(selected.id)),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );

  void _showStatus() =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => StatusPage(_repo)));

  Widget _filters(int newCount) {
    final providers = {for (final s in sources) s.provider};
    Widget chip(String label, bool selected, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(onTap),
      ),
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Search all changelogs',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(_search.clear),
                    ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              chip('New ($newCount)', _newOnly, () => _newOnly = !_newOnly),
              chip('All', _provider == null, () => _provider = null),
              for (final p in providers)
                chip(p, _provider == p, () => _provider = p),
            ],
          ),
        ),
      ],
    );
  }

  Widget _warning() {
    final colors = Theme.of(context).colorScheme;
    final n = _repo.failures;
    final text =
        _repo.storageError ??
        '$n ${n == 1 ? 'source' : 'sources'} could not be updated. '
            'Any saved entries are still shown.';
    return Material(
      color: colors.errorContainer,
      child: ListTile(
        dense: true,
        textColor: colors.onErrorContainer,
        iconColor: colors.onErrorContainer,
        leading: const Icon(Icons.warning_amber),
        title: Text(text),
        trailing: const Icon(Icons.chevron_right),
        onTap: _showStatus,
      ),
    );
  }

  Widget _list(List<Entry> all, List<Entry> shown, bool wide) {
    final String? message;
    if (shown.isNotEmpty) {
      message = null;
    } else if (all.isNotEmpty) {
      message = 'No entries match these filters';
    } else if (_repo.refreshing) {
      message = 'Downloading changelogs…';
    } else {
      message = 'Nothing has been downloaded yet. Pull down to try again.';
    }
    return RefreshIndicator(
      onRefresh: _repo.refreshAll,
      child: message != null
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                Padding(
                  padding: const EdgeInsets.all(48),
                  child: Text(message, textAlign: TextAlign.center),
                ),
              ],
            )
          : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: shown.length,
              itemBuilder: (context, i) {
                final entry = shown[i];
                final startsDate =
                    i == 0 || shown[i - 1].date.key != entry.date.key;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (startsDate)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                        child: Text(
                          entry.date.day == null
                              ? '${entry.date.label} (day not published)'
                              : entry.date.label,
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                      ),
                    _tile(entry, wide),
                  ],
                );
              },
            ),
    );
  }

  Widget _tile(Entry entry, bool wide) {
    final source = sourceById[entry.sourceId]!;
    return ListTile(
      selected: wide && entry.id == _selectedId,
      selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
      title: Text(
        entry.title,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: entry.isNew
            ? const TextStyle(fontWeight: FontWeight.bold)
            : null,
      ),
      subtitle: Text(
        '${source.provider} · ${source.name}${entry.preview ? ' · Preview' : ''}',
      ),
      trailing: entry.isNew ? const Badge(label: Text('New')) : null,
      onTap: () => _open(entry, wide),
    );
  }
}
