enum Format { markdown, html, feed, cards }

/// How the text under one date is divided into entries.
enum Split { none, headings, bold }

class Source {
  const Source({
    required this.id,
    required this.provider,
    required this.name,
    required this.url,
    required this.format,
    String? page,
    this.root,
    this.split = Split.none,
    this.yearless = false,
    this.dedupe = false,
  }) : page = page ?? url;

  final String id;
  final String provider;
  final String name;

  /// What the app downloads.
  final String url;

  /// What a person should open in a browser; also the base for relative links.
  final String page;
  final Format format;

  /// CSS selector for the changelog itself on an HTML page. If it matches
  /// several elements, they are read in order.
  final String? root;
  final Split split;

  /// The page has month headings without a year ("November").
  final bool yearless;

  /// The page repeats the same entry (for example once per region).
  final bool dedupe;
}

const sources = [
  Source(
    id: 'claude-api',
    provider: 'Claude',
    name: 'API',
    url: 'https://platform.claude.com/docs/en/release-notes/overview.md',
    page: 'https://platform.claude.com/docs/en/release-notes/overview',
    format: Format.markdown,
  ),
  Source(
    // The Apps release notes moved here in December 2026; the page covers
    // every Claude product and lists the newest 20 entries.
    id: 'claude-changelog',
    provider: 'Claude',
    name: 'Changelog',
    url: 'https://claude.com/changelog',
    format: Format.cards,
  ),
  Source(
    id: 'claude-code',
    provider: 'Claude',
    name: 'Claude Code',
    url: 'https://github.com/anthropics/claude-code/releases.atom',
    page: 'https://github.com/anthropics/claude-code/releases',
    format: Format.feed,
  ),
  Source(
    id: 'gemini-api',
    provider: 'Gemini',
    name: 'API',
    url: 'https://aistudio.google.com/docs/changelog.md',
    page: 'https://aistudio.google.com/docs/changelog',
    format: Format.markdown,
  ),
  Source(
    id: 'gemini-app',
    provider: 'Gemini',
    name: 'App',
    // The unqualified URL is translated according to the reader's location.
    url: 'https://gemini.google/us/release-notes/?hl=en',
    format: Format.html,
    root: '[class*="_releaseNotes_"]',
    split: Split.headings,
  ),
  Source(
    id: 'gemini-agent-platform',
    provider: 'Gemini',
    name: 'Agent Platform',
    url: 'https://docs.cloud.google.com/feeds/gemini-enterprise-agent-platform-release-notes.xml',
    page: 'https://docs.cloud.google.com/gemini-enterprise-agent-platform/release-notes',
    format: Format.feed,
  ),
  Source(
    id: 'gemini-cli',
    provider: 'Gemini',
    name: 'CLI',
    url: 'https://github.com/google-gemini/gemini-cli/releases.atom',
    page: 'https://github.com/google-gemini/gemini-cli/releases',
    format: Format.feed,
  ),
  Source(
    id: 'openai-api',
    provider: 'OpenAI',
    name: 'API',
    url: 'https://developers.openai.com/api/docs/changelog.md',
    page: 'https://developers.openai.com/api/docs/changelog',
    format: Format.markdown,
  ),
  Source(
    id: 'openai-chatgpt',
    provider: 'OpenAI',
    name: 'ChatGPT',
    url: 'https://help.openai.com/en/articles/6825453-chatgpt-release-notes',
    format: Format.html,
    root: '.article-content',
    split: Split.headings,
  ),
  Source(
    id: 'openai-models',
    provider: 'OpenAI',
    name: 'Models',
    url: 'https://help.openai.com/en/articles/9624314-model-release-notes',
    format: Format.html,
    root: '.article-content',
    split: Split.headings,
  ),
  Source(
    id: 'openai-codex',
    provider: 'OpenAI',
    name: 'ChatGPT & Codex',
    url: 'https://learn.chatgpt.com/docs/changelog/rss.xml',
    page: 'https://learn.chatgpt.com/docs/changelog',
    format: Format.feed,
  ),
  Source(
    id: 'xai',
    provider: 'xAI Grok',
    name: 'API',
    url: 'https://docs.x.ai/developers/release-notes.md',
    page: 'https://docs.x.ai/developers/release-notes',
    format: Format.markdown,
    split: Split.headings,
    yearless: true,
  ),
  Source(
    id: 'mistral',
    provider: 'Mistral',
    name: 'Release notes',
    url: 'https://docs.mistral.ai/resources/release-notes',
    format: Format.cards,
  ),
  Source(
    id: 'deepseek',
    provider: 'DeepSeek',
    name: 'API',
    url: 'https://api-docs.deepseek.com/updates.md',
    page: 'https://api-docs.deepseek.com/updates/',
    format: Format.markdown,
    split: Split.headings,
  ),
  Source(
    id: 'qwen',
    provider: 'Qwen',
    name: 'Model Studio',
    url: 'https://www.alibabacloud.com/help/en/model-studio/newly-released-models',
    format: Format.html,
    // Each update on its own, without the region and year headings around them.
    root: '#sec-tabs .rkb-update',
    split: Split.headings,
    dedupe: true,
  ),
  Source(
    id: 'perplexity',
    provider: 'Perplexity',
    name: 'API',
    url: 'https://docs.perplexity.ai/docs/resources/changelog.md',
    page: 'https://docs.perplexity.ai/docs/resources/changelog',
    format: Format.markdown,
  ),
  Source(
    id: 'cohere',
    provider: 'Cohere',
    name: 'Release notes',
    url: 'https://docs.cohere.com/changelog.rss',
    page: 'https://docs.cohere.com/changelog',
    format: Format.feed,
  ),
  Source(
    id: 'zai',
    provider: 'Z.ai GLM',
    name: 'Models',
    url: 'https://docs.z.ai/release-notes/new-released.md',
    page: 'https://docs.z.ai/release-notes/new-released',
    format: Format.markdown,
  ),
  Source(
    id: 'minimax',
    provider: 'MiniMax',
    name: 'Models',
    url: 'https://platform.minimax.io/docs/release-notes/models.md',
    page: 'https://platform.minimax.io/docs/release-notes/models',
    format: Format.markdown,
  ),
  Source(
    id: 'copilot',
    provider: 'GitHub Copilot',
    name: 'Changelog',
    url: 'https://github.blog/changelog/label/copilot/feed/',
    page: 'https://github.blog/changelog/label/copilot/',
    format: Format.feed,
  ),
];

final sourceById = {for (final s in sources) s.id: s};
