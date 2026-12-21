import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

import '../../core/aniyomi/aniyomi_extension_service.dart';
import '../../core/aniyomi/aniyomi_repo.dart';
import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/lnreader/lnreader_extension_service.dart';
import '../../core/lnreader/lnreader_manager.dart';
import '../../core/lnreader/novel_lang_prefs.dart';
import '../../core/mangayomi/mangayomi_manager.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/mihon/mihon_repo.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/provider/provider_repo_registry.dart';
import 'aniyomi_repo_tab.dart' show kAniyomiReposBoxName;
import 'bulk_install_dialog.dart';
import 'lnreader_sources_screen.dart' show kLnReaderReposBoxName;
import 'mihon_repo_tab.dart' show kMihonReposBoxName;

bool _nsfwAllowed() =>
    !sl.isRegistered<PlaybackPrefs>() || sl<PlaybackPrefs>().nsfwSources;

bool _aniyomiNsfwAllowed() =>
    _nsfwAllowed() &&
    (!sl.isRegistered<PlaybackPrefs>() || sl<PlaybackPrefs>().showNsfwAniyomi);

bool _isTv() => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

List<BulkInstallItem> _dedupe(List<BulkInstallItem> items) {
  final seen = <String>{};
  return [
    for (final item in items)
      if (seen.add(item.id)) item,
  ];
}

Future<List<String>> _ownedRepoUrls(String boxName, String namespace) async {
  if (!Hive.isBoxOpen(boxName)) {
    await openBoxSafely<String>(boxName);
  }
  final box = Hive.box<String>(boxName);
  return sl.isRegistered<ProfileSources>()
      ? sl<ProfileSources>().ownedOf(namespace, box.values)
      : box.values.toList();
}

/// Collects uninstalled Zangetsu JS sources from added [repo] (or all added
/// repos), respecting the NSFW filter.
Future<List<BulkInstallItem>> zangetsuBulkItems({ProviderRepo? repo}) async {
  if (!sl.isRegistered<ProviderReposRegistry>() ||
      !sl.isRegistered<ProviderRegistry>()) {
    return const [];
  }
  final repos = sl<ProviderReposRegistry>();
  final registry = sl<ProviderRegistry>();
  final installedKeys = {
    for (final e in registry.getAll())
      ProviderRegistry.providerKey(e.originRepoUrl, e.name),
  };
  final allowNsfw = _nsfwAllowed();
  final targets = repo != null ? [repo] : repos.getAll();
  final items = <BulkInstallItem>[];
  for (final r in targets) {
    for (final s in r.sources) {
      if (s.nsfw && !allowNsfw) continue;
      final key = ProviderRegistry.providerKey(r.url, s.id);
      if (installedKeys.contains(key)) continue;
      items.add(
        BulkInstallItem(
          id: 'z:$key',
          name: s.name,
          install: () => registry.install(
            sourceId: s.id,
            fileUrl: repos.resolveFileUrl(r, s),
            logoUrl: ProviderReposRegistry.resolveLogoUrl(r, s) ?? '',
            repoUrl: r.url,
            displayName: s.name,
            version: s.version,
            force: true,
          ),
        ),
      );
    }
  }
  return _dedupe(items);
}

/// Collects uninstalled CloudStream plugins from added [group] (or all added
/// repos), Android-only.
Future<List<BulkInstallItem>> cloudStreamBulkItems({CsRepoGroup? group}) async {
  if (!Platform.isAndroid || !sl.isRegistered<CloudStreamManager>()) {
    return const [];
  }
  final manager = sl<CloudStreamManager>();
  final groups = group != null
      ? [if (group.url.isNotEmpty) group]
      : [
          for (final g in manager.repoGroups)
            if (g.url.isNotEmpty) g,
        ];
  final items = <BulkInstallItem>[];
  for (final g in groups) {
    var catalog = g.catalog;
    if (catalog.isEmpty) {
      try {
        await manager.ensureCatalog(g.url);
        catalog =
            manager.repoGroups
                .where((it) => it.url == g.url)
                .firstOrNull
                ?.catalog ??
            const [];
      } catch (_) {
        continue;
      }
    }
    for (final plugin in catalog) {
      if (manager.isPluginInstalled(plugin.internalName, repoUrl: g.url)) {
        continue;
      }
      items.add(
        BulkInstallItem(
          id: 'cs:${g.url}|${plugin.internalName}',
          name: plugin.name,
          install: () => manager.installPlugin(plugin, repoUrl: g.url),
        ),
      );
    }
  }
  return _dedupe(items);
}

/// Collects uninstalled Aniyomi extensions from added [repoUrl] (or all added
/// Aniyomi repos), respecting Android platform limit, language filter, and
/// NSFW filters.
Future<List<BulkInstallItem>> aniyomiBulkItems({
  String? repoUrl,
  List<AniyomiRepoEntry>? preloadedEntries,
  Future<List<AniyomiRepoEntry>> Function(String url)? fetchIndexFn,
  Future<void> Function(AniyomiRepoEntry entry)? installFn,
  bool Function(String pkg)? installedPkgsFn,
}) async {
  if (!Platform.isAndroid && fetchIndexFn == null) return const [];
  final mgr = sl.isRegistered<AniyomiManager>() ? sl<AniyomiManager>() : null;
  final langPrefs = sl.isRegistered<AnimeLangPrefs>()
      ? sl<AnimeLangPrefs>()
      : null;
  final enabledLangs = langPrefs == null
      ? null
      : (langPrefs.enabled ?? defaultSourceLangs());
  final allowNsfw = _aniyomiNsfwAllowed();

  if (installedPkgsFn == null &&
      !Hive.isBoxOpen(AniyomiExtensionService.installedBoxName)) {
    await openBoxSafely<dynamic>(AniyomiExtensionService.installedBoxName);
  }
  bool isInstalled(String pkg) {
    if (installedPkgsFn != null) return installedPkgsFn(pkg);
    if (!Hive.isBoxOpen(AniyomiExtensionService.installedBoxName)) return false;
    final box = Hive.box<dynamic>(AniyomiExtensionService.installedBoxName);
    return box.containsKey(pkg) && (mgr == null || mgr.owns(pkg));
  }

  final urls = repoUrl != null
      ? [repoUrl]
      : await _ownedRepoUrls(kAniyomiReposBoxName, ProfileSources.nsAniRepo);
  final fetch = fetchIndexFn ?? AniyomiRepo.fetchIndex;
  final items = <BulkInstallItem>[];
  for (final url in urls) {
    final List<AniyomiRepoEntry> entries;
    if (repoUrl == url && preloadedEntries != null) {
      entries = preloadedEntries;
    } else {
      try {
        entries = await fetch(url);
      } catch (_) {
        if (repoUrl != null) rethrow;
        continue;
      }
    }
    for (final entry in entries) {
      if (entry.nsfw && !allowNsfw) continue;
      if (enabledLangs != null &&
          !sourceLangVisible(entry.lang, enabledLangs)) {
        continue;
      }
      if (isInstalled(entry.pkg)) continue;
      items.add(
        BulkInstallItem(
          id: 'ani:${entry.pkg}',
          name: entry.name,
          install: () async {
            if (installFn != null) {
              await installFn(entry);
              return;
            }
            final providers = await AniyomiExtensionService().installFromRepo(
              entry,
              manager: mgr,
            );
            if (providers.isEmpty) {
              throw Exception('No source loaded');
            }
          },
        ),
      );
    }
  }
  return _dedupe(items);
}

/// Collects uninstalled Mihon manga extensions from added [repoUrl] (or all
/// added Mihon repos), respecting Android phone platform limits, language
/// filter, and NSFW filter.
Future<List<BulkInstallItem>> mihonBulkItems({
  String? repoUrl,
  List<AniyomiRepoEntry>? preloadedEntries,
  Future<List<AniyomiRepoEntry>> Function(String url)? fetchIndexFn,
  Future<void> Function(AniyomiRepoEntry entry)? installFn,
  bool Function(String pkg)? installedPkgsFn,
}) async {
  if ((!Platform.isAndroid || _isTv()) && fetchIndexFn == null) {
    return const [];
  }
  final mgr = sl.isRegistered<MihonManager>() ? sl<MihonManager>() : null;
  final langPrefs = sl.isRegistered<MangaLangPrefs>()
      ? sl<MangaLangPrefs>()
      : null;
  final enabledLangs = langPrefs == null
      ? null
      : (langPrefs.enabled ?? defaultSourceLangs());
  final allowNsfw = _nsfwAllowed();

  if (installedPkgsFn == null &&
      !Hive.isBoxOpen(MihonExtensionService.installedBoxName)) {
    await openBoxSafely<dynamic>(MihonExtensionService.installedBoxName);
  }
  bool isInstalled(String pkg) {
    if (installedPkgsFn != null) return installedPkgsFn(pkg);
    if (!Hive.isBoxOpen(MihonExtensionService.installedBoxName)) return false;
    final box = Hive.box<dynamic>(MihonExtensionService.installedBoxName);
    return box.containsKey(pkg) && (mgr == null || mgr.owns(pkg));
  }

  final urls = repoUrl != null
      ? [repoUrl]
      : await _ownedRepoUrls(kMihonReposBoxName, ProfileSources.nsMihonRepo);
  final fetch = fetchIndexFn ?? MihonRepo.fetchIndex;
  final items = <BulkInstallItem>[];
  for (final url in urls) {
    final List<AniyomiRepoEntry> entries;
    if (repoUrl == url && preloadedEntries != null) {
      entries = preloadedEntries;
    } else {
      try {
        entries = await fetch(url);
      } catch (_) {
        if (repoUrl != null) rethrow;
        continue;
      }
    }
    for (final entry in entries) {
      if (entry.nsfw && !allowNsfw) continue;
      if (enabledLangs != null &&
          !sourceLangVisible(entry.lang, enabledLangs)) {
        continue;
      }
      if (isInstalled(entry.pkg)) continue;
      items.add(
        BulkInstallItem(
          id: 'mihon:${entry.pkg}',
          name: entry.name,
          install: () async {
            if (installFn != null) {
              await installFn(entry);
              return;
            }
            final providers = await MihonExtensionService().installFromRepo(
              entry,
              manager: mgr,
            );
            if (providers.isEmpty) {
              throw Exception('No source loaded');
            }
          },
        ),
      );
    }
  }
  return _dedupe(items);
}

Set<String> _defaultNovelLangs(List<LnReaderPluginMeta> entries) {
  const deviceNative = {
    'en': 'English',
    'ru': 'Русский',
    'es': 'Español',
    'fr': 'Français',
    'tr': 'Türkçe',
    'pt': 'Português',
    'id': 'Bahasa Indonesia',
    'vi': 'Tiếng Việt',
    'ja': '日本語',
    'th': 'ไทย',
    'uk': 'Українська',
    'pl': 'Polski',
    'zh': '中文, 汉语, 漢語',
    'ko': '조선말, 한국어',
  };
  final available = entries.map((m) => m.lang).toSet();
  final device = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
  final def = <String>{};
  if (available.contains('English')) def.add('English');
  final native = deviceNative[device];
  if (native != null && available.contains(native)) def.add(native);
  return def.isEmpty ? available : def;
}

/// Collects uninstalled LNReader novel plugins from added [repoUrl] (or all
/// added LNReader repos), respecting phone platform limits and [NovelLangPrefs].
Future<List<BulkInstallItem>> lnreaderBulkItems({
  String? repoUrl,
  List<LnReaderPluginMeta>? preloadedEntries,
}) async {
  if (_isTv() ||
      !sl.isRegistered<LnReaderManager>() ||
      !sl.isRegistered<LnReaderExtensionService>()) {
    return const [];
  }
  final mgr = sl<LnReaderManager>();
  final service = sl<LnReaderExtensionService>();
  final installedIds = mgr.installedMetas().map((m) => m.id).toSet();

  final urls = repoUrl != null
      ? [repoUrl]
      : await _ownedRepoUrls(kLnReaderReposBoxName, ProfileSources.nsLnrRepo);
  final catalogs = <List<LnReaderPluginMeta>>[];
  for (final url in urls) {
    if (repoUrl == url && preloadedEntries != null) {
      catalogs.add(preloadedEntries);
    } else {
      try {
        catalogs.add(await service.fetchIndex(url));
      } catch (_) {
        if (repoUrl != null) rethrow;
      }
    }
  }
  final allEntries = [for (final c in catalogs) ...c];
  final enabledLangs = sl.isRegistered<NovelLangPrefs>()
      ? (sl<NovelLangPrefs>().enabled ?? _defaultNovelLangs(allEntries))
      : allEntries.map((m) => m.lang).toSet();

  final items = <BulkInstallItem>[];
  for (final meta in allEntries) {
    if (!enabledLangs.contains(meta.lang)) continue;
    if (installedIds.contains(meta.id)) continue;
    items.add(
      BulkInstallItem(
        id: 'lnr:${meta.id}',
        name: meta.name,
        install: () => mgr.install(meta),
      ),
    );
  }
  return _dedupe(items);
}

/// Collects uninstalled Mangayomi sources from [repository] (or all added
/// Mangayomi repos), respecting TV video-only limit, [allowedTypes], language
/// filter, and NSFW filter.
Future<List<BulkInstallItem>> mangayomiBulkItems({
  Uri? repository,
  Set<MangayomiContentType>? allowedTypes,
}) async {
  if (!sl.isRegistered<MangayomiManager>()) return const [];
  final mgr = sl<MangayomiManager>();
  final tv = _isTv();
  final types = tv
      ? const {MangayomiContentType.video}
      : allowedTypes;
  final langPrefs = sl.isRegistered<MangayomiLangPrefs>()
      ? sl<MangayomiLangPrefs>()
      : null;
  final allowNsfw = _nsfwAllowed();

  final repos = repository != null ? [repository] : mgr.repositories;
  for (final repo in repos) {
    if (mgr.catalogueFor(repo).isEmpty) {
      try {
        await mgr.refreshRepository(repo);
      } catch (_) {
        if (repository != null) rethrow;
      }
    }
  }

  final offered = presentLangCodes([
    for (final item in mgr.installed) item.source,
    for (final r in mgr.repositories) ...mgr.catalogueFor(r),
  ], (s) => s.language);
  final enabledLangs = langPrefs == null
      ? null
      : (langPrefs.enabled ?? defaultSourceLangs());

  final items = <BulkInstallItem>[];
  for (final repo in repos) {
    for (final source in mgr.catalogueFor(repo)) {
      if (types != null && !types.contains(source.contentType)) continue;
      if (source.isNsfw && !allowNsfw) continue;
      if (enabledLangs != null &&
          !sourceLangVisible(
            source.language,
            enabledLangs,
            offered: offered,
          )) {
        continue;
      }
      if (mgr.get(source.key) != null) continue;
      items.add(
        BulkInstallItem(
          id: 'mg:${source.key}',
          name: source.name,
          install: () => mgr.install(source),
        ),
      );
    }
  }
  return _dedupe(items);
}

/// Aggregates every uninstalled Streaming extension across all user-added repos
/// in the Streaming section (Zangetsu JS, CloudStream, Aniyomi, Mangayomi video).
Future<List<BulkInstallItem>> streamingSectionBulkItems() async {
  final parts = await Future.wait([
    zangetsuBulkItems(),
    cloudStreamBulkItems(),
    aniyomiBulkItems(),
    mangayomiBulkItems(allowedTypes: const {MangayomiContentType.video}),
  ]);
  return _dedupe([for (final list in parts) ...list]);
}

/// Aggregates every uninstalled Manga & Novel extension across all user-added
/// repos in the Manga & Novel section (Mihon, LNReader, Mangayomi manga/novel).
Future<List<BulkInstallItem>> mangaNovelSectionBulkItems() async {
  if (_isTv()) return const [];
  final parts = await Future.wait([
    mihonBulkItems(),
    lnreaderBulkItems(),
    mangayomiBulkItems(
      allowedTypes: const {
        MangayomiContentType.manga,
        MangayomiContentType.novel,
      },
    ),
  ]);
  return _dedupe([for (final list in parts) ...list]);
}
