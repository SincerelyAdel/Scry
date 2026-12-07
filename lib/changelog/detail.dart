import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models.dart';
import 'sources.dart';

Future<void> openLink(BuildContext context, Uri uri) async {
  final messenger = ScaffoldMessenger.of(context);
  var opened = false;
  // Pages are untrusted, so only ever hand web links to Android.
  if (uri.scheme == 'https' || uri.scheme == 'http') {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened) {
    messenger.showSnackBar(
      const SnackBar(content: Text('This link could not be opened')),
    );
  }
}

class EntryDetail extends StatelessWidget {
  const EntryDetail(this.entry, {super.key});
  final Entry entry;

  @override
  Widget build(BuildContext context) {
    final source = sourceById[entry.sourceId]!;
    final text = Theme.of(context).textTheme;
    return SelectionArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    source.provider,
                    source.name,
                    entry.date.label,
                    if (entry.preview) 'Preview',
                  ].join(' · '),
                  style: text.labelLarge,
                ),
                const SizedBox(height: 8),
                Text(entry.title, style: text.headlineSmall),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open official page'),
                  onPressed: () => openLink(context, Uri.parse(entry.url)),
                ),
                const SizedBox(height: 16),
                if (source.format == Format.mistral)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: Text(
                      'Mistral lists only titles and categories here. The full '
                      'text is on the official page.',
                    ),
                  ),
                MarkdownBody(
                  data: entry.body,
                  styleSheet: _style(context),
                  // Nothing is fetched from other sites while reading.
                  imageBuilder: (uri, title, alt) => Text(
                    alt == null || alt.isEmpty ? '[Image]' : '[Image: $alt]',
                    style: text.bodySmall,
                  ),
                  onTapLink: (_, href, _) {
                    final link = href == null ? null : Uri.tryParse(href);
                    if (link == null) return;
                    openLink(context, Uri.parse(entry.url).resolveUri(link));
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Every colour is set here: the Markdown package reads Flutter's older
  /// Material theme, not this app's, so its defaults ignore dark mode.
  MarkdownStyleSheet _style(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final body = text.bodyLarge!.copyWith(height: 1.5);
    final box = BoxDecoration(
      color: colors.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
    );
    return MarkdownStyleSheet(
      p: body,
      a: TextStyle(color: colors.primary, decoration: TextDecoration.underline),
      code: body.copyWith(
        fontFamily: 'monospace',
        fontSize: body.fontSize! * 0.9,
        backgroundColor: colors.surfaceContainerHighest,
      ),
      h1: text.titleLarge,
      h2: text.titleLarge,
      h3: text.titleMedium,
      h4: text.titleMedium,
      h5: text.titleSmall,
      h6: text.titleSmall,
      em: const TextStyle(fontStyle: FontStyle.italic),
      strong: const TextStyle(fontWeight: FontWeight.bold),
      del: const TextStyle(decoration: TextDecoration.lineThrough),
      blockquote: body,
      blockquotePadding: const EdgeInsets.all(12),
      blockquoteDecoration: box,
      codeblockPadding: const EdgeInsets.all(12),
      codeblockDecoration: box,
      listBullet: body,
      checkbox: body.copyWith(color: colors.primary),
      tableHead: body.copyWith(fontWeight: FontWeight.bold),
      tableBody: body,
      tableBorder: TableBorder.all(color: colors.outlineVariant),
      tableColumnWidth: const IntrinsicColumnWidth(),
      tableCellsPadding: const EdgeInsets.all(8),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
    );
  }
}
