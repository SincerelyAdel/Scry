import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/syncthing_sync.dart';
import '../state/sync_provider.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'ui.dart';

/// Settings for syncing between devices with Syncthing.
class SyncthingCard extends StatelessWidget {
  const SyncthingCard({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncProvider>();
    final c = context.palette;
    final muted = TextStyle(color: c.muted, fontSize: 13, height: 1.4);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: sync.enabled,
            onChanged: sync.setEnabled,
            title: Text(
              'Sync with Syncthing',
              style: TextStyle(color: c.text, fontSize: 15),
            ),
            subtitle: Text(
              'Shares feeds, tags, read and starred articles, your place in '
              'each novel and saved passages with your other devices, '
              'through a folder Syncthing keeps in step. Share the folder '
              'below in Syncthing on each device.',
              style: muted,
            ),
          ),
          if (sync.enabled) ...[
            if (!sync.accessGranted && StorageAccess.supported)
              _Notice(
                text:
                    'Scry needs "All files access" to use a folder '
                    'Syncthing can see.',
                action: 'Allow',
                onTap: StorageAccess.request,
              ),
            _Row(
              label: 'Folder',
              value: sync.folder,
              onTap: () async {
                final value = await _ask(
                  context,
                  title: 'Syncthing folder',
                  initial: sync.folder,
                  hint: SyncthingConfig.defaultFolder,
                );
                if (value != null) await sync.setFolder(value);
              },
            ),
            _Row(
              label: 'This device',
              value: sync.deviceName,
              onTap: () async {
                final value = await _ask(
                  context,
                  title: "This device's name",
                  initial: sync.deviceName,
                );
                if (value != null) await sync.setDeviceName(value);
              },
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: Text(_status(sync), style: muted)),
                TextButton(
                  onPressed: sync.syncing ? null : sync.syncNow,
                  child: Text(sync.syncing ? 'Syncing…' : 'Sync now'),
                ),
              ],
            ),
            if (sync.error case final error?)
              Text(error, style: muted.copyWith(color: c.danger)),
          ],
        ],
      ),
    );
  }

  static String _status(SyncProvider sync) {
    final last = sync.lastSync;
    if (last == null) return 'Not synced yet.';
    final devices = sync.devices;
    final others = devices.isEmpty
        ? 'no other devices yet'
        : devices
              .map((d) => '${d.name} (${relativeDate(d.modified)})')
              .join(', ');
    return 'Synced ${relativeDate(last)}: $others.';
  }

  static Future<String?> _ask(
    BuildContext context, {
    required String title,
    required String initial,
    String? hint,
  }) {
    return showDialog<String>(
      context: context,
      builder: (context) =>
          _TextDialog(title: title, initial: initial, hint: hint),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value, required this.onTap});

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.palette;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Text(label, style: TextStyle(color: c.text, fontSize: 15)),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.end,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.accent, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.text,
    required this.action,
    required this.onTap,
  });

  final String text;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.palette;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: c.danger, fontSize: 13, height: 1.4),
            ),
          ),
          TextButton(onPressed: onTap, child: Text(action)),
        ],
      ),
    );
  }
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.initial, this.hint});

  final String title;
  final String initial;
  final String? hint;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(hintText: widget.hint),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
