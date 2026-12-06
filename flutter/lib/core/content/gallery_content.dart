import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:characters/characters.dart';
import 'package:collection/collection.dart';

import '../chat/cloud_translation.dart' show CloudTranslationSwitch;
import '../support/l10n.dart';
import '../support/preferences.dart';
import '../support/swift_json.dart';
import 'content_errors.dart';
import 'content_url.dart';
import 'document_catalog_source.dart';
import 'gallery_id_parser.dart';
import 'keyed_catalog_source.dart';
import 'manga_urls.dart';
import 'paged_catalog_source.dart';
import 'site_account.dart';

class GalleryPage {
  const GalleryPage({
    required this.hash,
    required this.name,
    required this.width,
    required this.height,
    required this.hasAVIF,
    this.imageURL,
    this.thumbnailURL,
    this.index,
    this.sourceSite,
  });

  final String hash;
  final String name;
  final int width;
  final int height;
  final bool hasAVIF;
  final Uri? imageURL;
  final Uri? thumbnailURL;
  final int? index;
  final String? sourceSite;

  /// The optional descriptors are absent from works downloaded before they existed.
  factory GalleryPage.fromJson(JsonObject json) => GalleryPage(
    hash: json.string('hash'),
    name: json.string('name'),
    width: json.integer('width'),
    height: json.integer('height'),
    hasAVIF: json.boolean('hasAVIF'),
    imageURL: json.stringOrNull('imageURL').map(Uri.parse),
    thumbnailURL: json.stringOrNull('thumbnailURL').map(Uri.parse),
    index: json.integerOrNull('index'),
    sourceSite: json.stringOrNull('sourceSite'),
  );

  JsonObject toJson() => <String, Object?>{'hash': hash, 'name': name, 'width': width, 'height': height, 'hasAVIF': hasAVIF}
    ..putIfPresent('imageURL', imageURL?.toString())
    ..putIfPresent('thumbnailURL', thumbnailURL?.toString())
    ..putIfPresent('index', index)
    ..putIfPresent('sourceSite', sourceSite);

  @override
  bool operator ==(Object other) =>
      other is GalleryPage &&
      other.hash == hash &&
      other.name == name &&
      other.width == width &&
      other.height == height &&
      other.hasAVIF == hasAVIF &&
      other.imageURL == imageURL &&
      other.thumbnailURL == thumbnailURL &&
      other.index == index &&
      other.sourceSite == sourceSite;
  @override
  int get hashCode => Object.hash(hash, name, index, sourceSite);
}

extension<T extends Object> on T? {
  R? map<R>(R Function(T value) transform) => this == null ? null : transform(this as T);
}

/// One language of a work. Each language is a gallery with its own number.
class GalleryVersion {
  const GalleryVersion({required this.id, required this.language, this.localName});
  final int id;
  final String language;
  final String? localName;

  String get displayName => (localName?.isNotEmpty ?? false) ? localName! : capitalized(language);

  factory GalleryVersion.fromJson(JsonObject json) =>
      GalleryVersion(id: json.integer('id'), language: json.string('language'), localName: json.stringOrNull('localName'));
  JsonObject toJson() => <String, Object?>{'id': id, 'language': language}..putIfPresent('localName', localName);

  @override
  bool operator ==(Object other) => other is GalleryVersion && other.id == id && other.language == language && other.localName == localName;
  @override
  int get hashCode => Object.hash(id, language, localName);
}

/// `String.capitalized`: each word starts upper case, the rest lower case.
String capitalized(String value) =>
    value.toLowerCase().replaceAllMapped(RegExp(r'(^|[^\p{L}\p{N}])(\p{L})', unicode: true), (match) => '${match[1]}${match[2]!.toUpperCase()}');

class NativeGallery {
  const NativeGallery({
    required this.id,
    required this.title,
    required this.artists,
    required this.language,
    required this.type,
    required this.tags,
    required this.pages,
    this.versions,
    this.relatedIDs,
    this.pageCount,
    this.uploader,
  });

  final int id;
  final String title;
  final List<String> artists;
  final String language;
  final String type;
  final List<String> tags;
  final List<GalleryPage> pages;

  /// Optional so works downloaded before these were read still decode.
  final List<GalleryVersion>? versions;
  final List<int>? relatedIDs;

  /// How many pages the work has, when a list knows it apart from `pages`: lists carry only a
  /// cover. Zero means a list row that did not say.
  final int? pageCount;

  /// The account that put the work up, on websites that say so.
  final String? uploader;

  /// A website's uploader name, decoded, or null when it gives none.
  static String? uploaderFrom(Object? value) {
    if (value is! String) return null;
    final name = decodeEntities(value).trim();
    return name.isEmpty ? null : name;
  }

  /// The page count worth showing on a card, if known.
  int? get displayedPageCount {
    final count = pageCount;
    if (count != null) return count > 0 ? count : null;
    return pages.isEmpty ? null : pages.length;
  }

  /// The other languages of this work, with the given language first.
  List<GalleryVersion> otherVersions(String preferring) {
    final others = (versions ?? []).where((version) => version.id != id).toList();
    return [...others.where((version) => version.language == preferring), ...others.where((version) => version.language != preferring)];
  }

  /// The version to offer someone who wants this language, unless this already is it.
  /// The work's language name ("korean") for a translation target code ("ko").
  static String workLanguage(String code) {
    final base = code.split(RegExp('[-_]')).first.toLowerCase();
    return switch (base) {
      'ko' => 'korean',
      'ja' => 'japanese',
      'en' => 'english',
      'zh' => 'chinese',
      'es' => 'spanish',
      'fr' => 'french',
      'de' => 'german',
      'ru' => 'russian',
      'pt' => 'portuguese',
      'it' => 'italian',
      'vi' => 'vietnamese',
      'th' => 'thai',
      'id' => 'indonesian',
      _ => base,
    };
  }

  /// An edition of this work in the translation target's language, where the website lists one. Such a work is read in
  /// that edition, not translated (cloud-translation.md).
  GalleryVersion? editionForTranslationTarget(String code) {
    final name = workLanguage(code);
    if (language.toLowerCase() == name) return null;
    for (final version in versions ?? const <GalleryVersion>[]) {
      if (version.language.toLowerCase() == name) return version;
    }
    return null;
  }

  GalleryVersion? suggestedVersion(String language) {
    if (this.language.toLowerCase() == language.toLowerCase()) return null;
    return otherVersions(language).where((version) => version.language.toLowerCase() == language.toLowerCase()).firstOrNull;
  }

  /// Default exclusions only reach searches, so works reached another way check them here.
  bool isExcluded(String terms) {
    String normal(String text) => text.toLowerCase().replaceAll('_', ' ');
    final labels = [...tags, ...artists.map((artist) => 'artist:$artist'), 'language:$language', 'type:$type'].map(normal).toSet();
    final names = labels.map((label) => swiftSplit(label, (character) => character == ':', maxSplits: 1).lastOrNull).nonNulls.toSet();
    return swiftSplit(terms, (character) => isWhitespace(character) || character == ',').any((token) {
      final term = normal(token.replaceFirst(RegExp('^-+'), ''));
      if (term.isEmpty) return false;
      return term.contains(':') ? labels.contains(term) : names.contains(term) || normal(title).contains(term);
    });
  }

  static NativeGallery parse(List<int> data, int id) {
    if (id <= 0 || data.length > 4000000) throw ContentError.invalidResponse;
    String text;
    try {
      text = utf8.decode(data);
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    text = text.trim();
    final match = RegExp(r'^var\s+galleryinfo\s*=\s*').firstMatch(text);
    if (match == null) throw ContentError.unsupportedFormat;
    text = text.substring(match.end);
    if (text.endsWith(';')) text = text.substring(0, text.length - 1);
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (json is! Map<String, Object?>) throw ContentError.invalidResponse;
    // A blocked work's own page shows its not-found page, but its reader and files still work, so it opens here.
    final files = json['files'];
    if (files is! List || files.isEmpty || files.length > 10000 || files.any((file) => file is! Map)) throw ContentError.invalidResponse;
    final pages = <GalleryPage>[];
    for (final (index, file) in files.cast<Map>().indexed) {
      final hash = file['hash'], name = file['name'];
      if (hash is! String || !validPageHash(hash) || name is! String || name.isEmpty) throw ContentError.unsupportedFormat;
      pages.add(
        GalleryPage(
          hash: hash,
          name: name,
          width: _number(file['width'])?.toInt() ?? 0,
          height: _number(file['height'])?.toInt() ?? 0,
          hasAVIF: (_number(file['hasavif']) ?? 0) != 0,
          index: index,
          sourceSite: MangaUrls.home,
        ),
      );
    }
    final japanese = (json['japanese_title'] is String ? json['japanese_title'] as String : null)?.trim();
    final title = (japanese?.isNotEmpty ?? false) ? japanese! : (json['title'] is String ? json['title'] as String : L10n.text('Work %@', ['$id']));
    return NativeGallery(
      id: id,
      title: decodeEntities(title),
      artists: [
        for (final item in _objects(json['artists']))
          if (item['artist'] case final String artist) artist,
      ],
      language: json['language'] is String ? json['language'] as String : '',
      type: json['type'] is String ? json['type'] as String : '',
      tags: [...parseCredits(json), ...parseTags(json['tags'])],
      pages: pages,
      versions: parseVersions(json['languages']),
      relatedIDs: parseRelatedIDs(json['related']),
    );
  }

  /// A JSON number as `NSNumber` reads it, where `true` is one.
  static num? _number(Object? value) => value is num
      ? value
      : value is bool
      ? (value ? 1 : 0)
      : null;

  static List<Map<String, Object?>> _objects(Object? value) =>
      value is List && value.every((item) => item is Map) ? value.cast<Map>().map((item) => item.cast<String, Object?>()).toList() : [];

  static List<GalleryVersion> parseVersions(Object? value) {
    final seen = <int>{};
    return [
      for (final item in _objects(value))
        if (_galleryID(item['galleryid']) case final id?)
          if (item['name'] case final String language when language.isNotEmpty && seen.add(id))
            GalleryVersion(id: id, language: language, localName: item['language_localname'] is String ? item['language_localname'] as String : null),
    ];
  }

  static List<int> parseRelatedIDs(Object? value) {
    final seen = <int>{};
    return (value is List ? value : const []).map(_galleryID).nonNulls.where(seen.add).take(12).toList();
  }

  static int? _galleryID(Object? value) {
    final id = value is num ? value.toInt() : (value is String ? parseInt64(value) : null);
    return id != null && id > 0 ? id : null;
  }

  static bool validPageHash(String hash) => RegExp(r'^[0-9a-f]{64}$').hasMatch(hash);

  static List<String> parseTags(Object? value) => [
    for (final item in _objects(value))
      if (item['tag'] case final String tag)
        for (final namespace in ['female', 'male'].where((name) => _flag(item[name])).toList().orIfEmpty(['tag'])) '$namespace:$tag',
  ];

  /// Groups, series and characters come in their own lists, so they read as namespaced tags.
  static List<String> parseCredits(Map<String, Object?> json) => [
    for (final (list, key, namespace) in [('groups', 'group', 'group'), ('parodys', 'parody', 'series'), ('characters', 'character', 'character')])
      for (final item in _objects(json[list]))
        if (item[key] case final String value when value.isNotEmpty) '$namespace:$value',
  ];

  static bool _flag(Object? value) {
    final number = _number(value);
    if (number != null) return number != 0;
    return ['1', 'true'].contains((value is String ? value : '').toLowerCase());
  }

  static const _namedEntities = {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '};
  static final _entityRegex = RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-z]+);');

  static String decodeEntities(String input) {
    if (!input.contains('&')) return input;
    return input.replaceAllMapped(_entityRegex, (match) {
      final token = match[1]!;
      var replacement = _namedEntities[token];
      if (token.startsWith('#')) {
        final hex = token.startsWith('#x');
        final code = int.tryParse(token.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
        if (code != null && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF)) replacement = String.fromCharCode(code);
      }
      return replacement ?? match[0]!;
    });
  }

  factory NativeGallery.fromJson(JsonObject json) => NativeGallery(
    id: json.integer('id'),
    title: json.string('title'),
    artists: json.strings('artists'),
    language: json.string('language'),
    type: json.string('type'),
    tags: json.strings('tags'),
    pages: json.list('pages', (value) => GalleryPage.fromJson(jsonObject(value))),
    versions: json.listOrNull('versions', (value) => GalleryVersion.fromJson(jsonObject(value))),
    relatedIDs: json.listOrNull('relatedIDs', jsonInteger),
    pageCount: json.integerOrNull('pageCount'),
    uploader: json.stringOrNull('uploader'),
  );

  JsonObject toJson() =>
      <String, Object?>{
          'id': id,
          'title': title,
          'artists': artists,
          'language': language,
          'type': type,
          'tags': tags,
          'pages': [for (final page in pages) page.toJson()],
        }
        ..putIfPresent('versions', versions?.map((version) => version.toJson()).toList())
        ..putIfPresent('relatedIDs', relatedIDs)
        ..putIfPresent('pageCount', pageCount)
        ..putIfPresent('uploader', uploader);

  NativeGallery copyWith({List<GalleryPage>? pages, int? pageCount, String? uploader}) => NativeGallery(
    id: id,
    title: title,
    artists: artists,
    language: language,
    type: type,
    tags: tags,
    pages: pages ?? this.pages,
    versions: versions,
    relatedIDs: relatedIDs,
    pageCount: pageCount ?? this.pageCount,
    uploader: uploader ?? this.uploader,
  );
}

extension on List<String> {
  List<String> orIfEmpty(List<String> fallback) => isEmpty ? fallback : this;
}

enum GallerySort {
  latest,
  today,
  week,
  month,
  year,

  /// Keyed catalogs rank all time too, in their toplists.
  allTime,

  /// What a signed-in account follows by its watched tags, newest first.
  watched,

  /// Keyed catalogs: the newest works readers rated four stars or more (the site's own minimum-rating
  /// search). Their rankings mix every language, so in one language this is the order nearest to popular.
  rated,

  /// Each website's own best popular list, full and pageable, worked out per website and language
  /// (`popularOrder`). Explore opens on it while Claude AI Translation is on. An older version reads
  /// the stored "popular" as an unknown value and opens on its default.
  popular;

  String get rawValue => name;
  static GallerySort? fromRawValue(String value) => values.where((sort) => sort.name == value).firstOrNull;

  /// The orders the connected website lists in `language` (Explore's sort menu).
  static List<GallerySort> availableIn(String language) {
    if (!MangaUrls.hasResolvedBackend) return availableFor(MangaBackend.indexed, language: language, features: const {}, signedIn: false);
    return availableFor(MangaUrls.backend, language: language, features: MangaUrls.keyedFeatures, signedIn: SiteAccount.isSignedIn);
  }

  /// The orders in every language.
  static List<GallerySort> get available => availableIn('all');

  /// What each kind of website ranks itself (iOS `GallerySort.available(for:)`, cloud-translation.md):
  /// - indexed catalogs keep a list file per ranking and language;
  /// - document catalogs rank by views among the works posted since a date, or of all time;
  /// - paged catalogs list newest first only;
  /// - keyed catalogs rank only across every language: today is the past day's toplist (the popular
  ///   page while the site links no toplists), plus the toplists it links to. In one language those
  ///   hold a work or two a page, so there the minimum-rating search stands in for them.
  static List<GallerySort> availableFor(MangaBackend backend,
      {required String language, required Set<KeyedFeature> features, required bool signedIn}) {
    // Popular comes first on every website.
    switch (backend) {
      case MangaBackend.paged:
        return const [GallerySort.popular, GallerySort.latest];
      case MangaBackend.indexed:
        return const [GallerySort.popular, GallerySort.latest, GallerySort.today, GallerySort.week, GallerySort.month, GallerySort.year];
      case MangaBackend.document:
        return const [
          GallerySort.popular,
          GallerySort.latest,
          GallerySort.today,
          GallerySort.week,
          GallerySort.month,
          GallerySort.year,
          GallerySort.allTime,
        ];
      case MangaBackend.keyed:
        return [
          GallerySort.popular,
          GallerySort.latest,
          if (language == 'all') ...[
            GallerySort.today,
            GallerySort.rated,
            if (features.contains(KeyedFeature.toplist)) ...[GallerySort.month, GallerySort.year, GallerySort.allTime],
          ] else
            GallerySort.rated,
          if (features.contains(KeyedFeature.watched) && signedIn) GallerySort.watched,
        ];
    }
  }

  /// A ranking by how much works are read or liked, rather than by when they came.
  bool get ranksPopularity => this != GallerySort.latest && this != GallerySort.watched;

  /// This order where the website has it; else, for a ranking, the website's nearest one (popular today, then the
  /// highly rated works), else the latest works. The sort menu shows what this gives, so it never names another order.
  GallerySort resolvedIn(List<GallerySort> available) {
    final candidates = [this, if (ranksPopularity) ...[GallerySort.today, GallerySort.rated], GallerySort.latest];
    return candidates.firstWhere(available.contains, orElse: () => GallerySort.latest);
  }

  /// What Popular reads on a kind of website, in a language (iOS `GallerySort.popularOrder`, cloud-translation.md):
  /// - indexed catalogs: their popular-today list files;
  /// - keyed catalogs: in every language the past day's toplist (`today`); in one language, or the
  ///   recommended pair, the highly rated search, since their rankings mix every language;
  /// - document catalogs: `popular` itself, which the catalog reads as today's views ranking, then the
  ///   week's, month's, year's and all time's, each without the works already shown, so a language
  ///   with few works posted today still fills a whole list;
  /// - paged catalogs: the latest works, their only order.
  static GallerySort popularOrder(MangaBackend backend, {required String language}) => switch (backend) {
    MangaBackend.indexed => GallerySort.today,
    MangaBackend.keyed => language == 'all' ? GallerySort.today : GallerySort.rated,
    MangaBackend.document => GallerySort.popular,
    MangaBackend.paged => GallerySort.latest,
  };

  /// The order a website is asked for: an order it lacks becomes its nearest one, and Popular what it means there.
  static GallerySort orderFor(GallerySort sort, MangaBackend backend, {required String language}) {
    final resolved = sort.resolvedIn(availableFor(backend, language: language, features: MangaUrls.keyedFeatures, signedIn: SiteAccount.isSignedIn));
    return resolved == GallerySort.popular ? popularOrder(backend, language: language) : resolved;
  }

  GallerySort resolvedFor(String language) => resolvedIn(availableIn(language));

  /// A keyed catalog's toplist of the past day, which pages on where its popular page stops.
  static const yesterdayToplist = 15;

  /// The toplist a keyed catalog keeps for this ranking.
  int? get toplist => switch (this) {
    month => 13,
    year => 12,
    allTime => 11,
    _ => null,
  };

  String get title => switch (this) {
    latest => L10n.text('Latest'),
    today => L10n.text('Popular Today'),
    week => L10n.text('Popular This Week'),
    month => L10n.text('Popular This Month'),
    year => L10n.text('Popular This Year'),
    allTime => L10n.text('Popular of All Time'),
    watched => L10n.text('Watched Tags'),
    rated => L10n.text('Highly Rated, Newest'),
    popular => L10n.text('Popular'),
  };
}

class GalleryQuery {
  /// Explore's default language: the reader's own language and Japanese together (`GalleryQuery.recommended`). Japanese
  /// works are the ones AI translation reads, so readers landing on the same list share each other's translations.
  static const recommended = 'recommended';

  /// The languages [recommended] stands for, the reader's first.
  static List<String> get recommendedLanguages => L10n.contentLanguage == 'japanese' ? const ['japanese'] : [L10n.contentLanguage, 'japanese'];

  /// One list page of [recommended]: an equal share of a page from each language at the same page number, taken in turn.
  static Future<GalleryBatch> recommendedPage(
    GalleryQuery query, {
    required int offset,
    required int count,
    required Future<GalleryBatch> Function(GalleryQuery query, int offset, int count) list,
    bool together = false,
  }) async {
    final languages = recommendedLanguages;
    if (languages.length == 1) return list(query.copyWith(language: languages.single), offset, count);
    final share = (count + languages.length - 1) ~/ languages.length;
    final laneOffset = offset % count == 0 ? offset ~/ count * share : offset ~/ languages.length;
    // [together] reads the languages side by side: the page takes as long as its slowest language, not all of them.
    final batches = together
        ? await Future.wait([for (final language in languages) list(query.copyWith(language: language), laneOffset, share)])
        : [for (final language in languages) await list(query.copyWith(language: language), laneOffset, share)];
    final seen = <int>{};
    final ids = <int>[];
    final longest = batches.map((batch) => batch.ids.length).fold(0, (a, b) => a > b ? a : b);
    for (var index = 0; index < longest; index++) {
      for (final batch in batches) {
        if (index < batch.ids.length && seen.add(batch.ids[index])) ids.add(batch.ids[index]);
      }
    }
    return GalleryBatch(ids: ids, hasMore: batches.any((batch) => batch.hasMore));
  }

  const GalleryQuery({
    this.language = 'korean',
    this.artist,
    this.text = '',
    this.sort = GallerySort.latest,
    this.allowsLanguageExceptions = false,
    this.typed,
  });

  static const maximumSearchTerms = 64;
  final String language;
  final String? artist;
  final String text;
  final GallerySort sort;
  final bool allowsLanguageExceptions;

  /// What the person typed, once default and excluded tags join the text; null while the text is all theirs.
  final String? typed;

  GalleryQuery copyWith({String? language, String? artist, bool clearArtist = false, String? text, GallerySort? sort, bool? allowsLanguageExceptions}) =>
      GalleryQuery(
        language: language ?? this.language,
        artist: clearArtist ? null : artist ?? this.artist,
        text: text ?? this.text,
        sort: sort ?? this.sort,
        allowsLanguageExceptions: allowsLanguageExceptions ?? this.allowsLanguageExceptions,
        typed: typed,
      );

  GalleryQuery applyingDefaults({required String tags, required String excluded}) {
    final explicit = splitWhitespace(text);
    final includes = splitWhitespace(tags);
    final excludes = splitWhitespace(excluded).map((term) => '-${term.replaceFirst(RegExp('^-+'), '')}');
    final seen = <String>{};
    return GalleryQuery(
      language: language,
      artist: artist,
      text: [...explicit, ...includes, ...excludes].where(seen.add).join(' '),
      sort: sort,
      allowsLanguageExceptions: allowsLanguageExceptions,
      typed: typed ?? text,
    );
  }

  /// Narrows to one category unless the search already names one or the site lacks it.
  GalleryQuery filteredTo(String category) {
    final terms = splitWhitespace(text);
    if (!GalleryCategory.available.contains(category) || terms.any((term) => term.startsWith('type:'))) return this;
    return copyWith(text: [...terms, 'type:$category'].join(' '));
  }

  @override
  bool operator ==(Object other) =>
      other is GalleryQuery &&
      other.language == language &&
      other.artist == artist &&
      other.text == text &&
      other.sort == sort &&
      other.allowsLanguageExceptions == allowsLanguageExceptions &&
      other.typed == typed;
  @override
  int get hashCode => Object.hash(language, artist, text, sort, allowsLanguageExceptions, typed);
  @override
  String toString() => 'GalleryQuery($language, $artist, "$text", ${sort.name}, $allowsLanguageExceptions)';
}

extension GalleryQueryAdapting on GalleryQuery {
  /// The search in the connected kind of website's own words (see [SiteTerms]).
  GalleryQuery adaptedTo(MangaBackend backend) => copyWith(text: SiteTerms.adapt(text, backend, typed: splitWhitespace(typed ?? text).toSet()));
}

/// Each kind of comics website names tag fields and categories in its own words, while default and
/// excluded tags are kept for every website. A term is put in the connected kind's words, and one
/// it has no field or category for is left out, so a tag kept from one website never stops another
/// from loading. What the person typed is only put in the website's words: a field it lacks stays,
/// so the search says what to fix instead of quietly showing more. The app writes tags as series
/// and plain tags; the catalog kinds turn those into their parody and other on the way out.
abstract final class SiteTerms {
  static const _shared = {'artist', 'group', 'series', 'character', 'tag', 'type', 'female', 'male', 'language'};

  /// Fields only the catalog kinds (keyed and document) sort by.
  static const _catalogOnly = {'cosplayer', 'mixed', 'reclass', 'temp', 'location'};
  static const _common = {'doujinshi', 'manga', 'artistcg', 'gamecg', 'imageset'};

  static Set<String> categories(MangaBackend backend) => switch (backend) {
    MangaBackend.indexed => {..._common, 'anime'},
    MangaBackend.keyed => {..._common, 'western', 'non-h', 'cosplay', 'photo', 'misc'},
    MangaBackend.document || MangaBackend.paged => {..._common, 'western', 'non-h', 'cosplay', 'photo', 'misc', 'private'},
  };

  /// The field a term names, in the app's words for that kind of website; null when it has no such field.
  static String? field(String field, MangaBackend backend) {
    final name = field.toLowerCase();
    if (name == 'parody') return 'series';
    if (name == 'other') return 'tag';
    if (_shared.contains(name)) return name;
    if (!_catalogOnly.contains(name)) return null;
    // The indexed kind keeps what the catalogs call mixed among its plain tags.
    if (backend == MangaBackend.indexed) return name == 'mixed' ? 'tag' : null;
    return name;
  }

  static String adapt(String text, MangaBackend backend, {Set<String> typed = const {}}) {
    final seen = <String>{};
    return [for (final token in splitWhitespace(text)) ?_term(token, backend, isTyped: typed.contains(token))].where(seen.add).join(' ');
  }

  static String? _term(String token, MangaBackend backend, {required bool isTyped}) {
    final excluded = token.startsWith('-');
    final body = excluded ? token.substring(1) : token;
    final colon = body.indexOf(':');
    if (colon < 0) return token;
    final value = body.substring(colon + 1);
    // An empty value is the search's own mistake to report.
    if (value.isEmpty) return token;
    final name = field(body.substring(0, colon), backend);
    if (name == null) return isTyped ? token : null;
    if (name == 'type' && !isTyped && !categories(backend).contains(GalleryCategory.key(value))) return null;
    return '${excluded ? '-' : ''}$name:$value';
  }
}

/// Work categories as the comics protocols name them.
abstract final class GalleryCategory {
  static const _common = ['doujinshi', 'manga', 'artistcg', 'gamecg', 'imageset'];

  /// What the connected site can filter by. Until its protocol is known, only categories every protocol has.
  static List<String> get available {
    if (!MangaUrls.hasResolvedBackend) return _common;
    return switch (MangaUrls.backend) {
      MangaBackend.indexed => [..._common, 'anime'],
      MangaBackend.paged => [..._common, 'western', 'non-h', 'cosplay', 'photo', 'misc', 'private'],
      MangaBackend.keyed || MangaBackend.document => [..._common, 'western', 'non-h', 'cosplay', 'photo', 'misc'],
    };
  }

  /// One spelling per category, whichever way a site or an imported catalog wrote it.
  static String key(String type) => type.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}-]', unicode: true), '');

  static String title(String type) => switch (key(type)) {
    'doujinshi' => L10n.text('Doujinshi'),
    'manga' => L10n.text('Manga'),
    'artistcg' => L10n.text('Artist CG'),
    'gamecg' => L10n.text('Game CG'),
    'imageset' => L10n.text('Image Set'),
    'anime' => L10n.text('Anime'),
    'western' => L10n.text('Western'),
    'non-h' => L10n.text('Non-H'),
    'cosplay' => L10n.text('Cosplay'),
    'photo' => L10n.text('Photo'),
    'misc' => L10n.text('Misc'),
    'private' => L10n.text('Private'),
    _ => capitalized(type),
  };
}

/// Turns a work's related numbers into what is worth showing beside it.
abstract final class RelatedWorks {
  static Future<List<int>> load(NativeGallery gallery, ContentProviding source, {required Set<int> hidden, required String excluded}) async {
    final related = gallery.relatedIDs ?? [];
    final loaded = await Future.wait(
      related.map((id) async {
        try {
          return await source.gallery(id);
        } on Object {
          return null;
        }
      }),
    );
    return select(loaded.nonNulls.toList(), gallery, hidden: hidden, excluded: excluded);
  }

  /// Keeps the site's order, drops other languages of works already shown,
  /// and prefers the language of the work being read.
  static List<int> select(List<NativeGallery> works, NativeGallery gallery, {required Set<int> hidden, required String excluded}) {
    final seen = {gallery.id, ...(gallery.versions ?? []).map((version) => version.id)};
    final result = <int>[];
    for (final work in works) {
      final family = {work.id, ...(work.versions ?? []).map((version) => version.id)};
      if (seen.intersection(family).isNotEmpty || work.isExcluded(excluded)) continue;
      seen.addAll(family);
      final shown = work.suggestedVersion(gallery.language)?.id ?? work.id;
      if (!hidden.contains(work.id) && !hidden.contains(shown)) result.add(shown);
    }
    return result;
  }
}

/// Artists open in every language until a person picks one, and that choice stays.
/// `PreferredWorkLanguage`: the language whose version of a work is offered, in work
/// information and the viewer.
abstract final class PreferredWorkLanguage {
  static const key = 'content.preferredLanguage';

  /// A work language: the chosen one, or the system's when it is one works come in, else English.
  static String get resolved {
    final chosen = ContentPreferences.defaults.string(key) ?? 'system';
    if (chosen != 'system') return chosen;
    return systemLanguage(ui.PlatformDispatcher.instance.locale.toLanguageTag());
  }

  static String systemLanguage(String identifier) => switch (identifier.split(RegExp('[-_]')).first.toLowerCase()) {
    'ko' => 'korean',
    'ja' => 'japanese',
    _ => 'english',
  };
}

abstract final class ArtistBrowsing {
  static const preferenceKey = 'manga.artistLanguage';
  static String get language => ContentPreferences.defaults.string(preferenceKey) ?? 'all';
  static set language(String value) => ContentPreferences.defaults.set(preferenceKey, value);

  static bool matches(String query) {
    final terms = splitWhitespace(query);
    return terms.length == 1 && terms[0].toLowerCase().startsWith('artist:');
  }
}

/// How Explore's main feed opens (iOS `ExploreOpening`, cloud-translation.md). While Claude AI Translation is on,
/// everyone opens on Recommended and Popular (each website's best popular list), so translations made for one reader
/// serve the next; with it off, the feed opens on the language and sort the reader last chose there (Popular until they
/// choose). The launch warmup asks for the same. A stored sort this version does not know opens on Popular.
abstract final class ExploreOpening {
  static const languageKey = 'explore.mainLanguage';
  static const sortKey = 'explore.mainSort';

  static ({String language, GallerySort sort}) current({Preferences? defaults, bool? cloudTranslation}) {
    if (cloudTranslation ?? CloudTranslationSwitch.isOn) return (language: GalleryQuery.recommended, sort: GallerySort.popular);
    final store = defaults ?? ContentPreferences.defaults;
    return (
      language: store.string(languageKey) ?? GalleryQuery.recommended,
      sort: GallerySort.fromRawValue(store.string(sortKey) ?? '') ?? GallerySort.popular,
    );
  }

  /// The reader's last choices in the main feed, kept whether or not they open it yet.
  static set language(String value) => ContentPreferences.defaults.set(languageKey, value);
  static set sort(GallerySort value) => ContentPreferences.defaults.set(sortKey, value.rawValue);
}

/// Opening a single tag, as from a work's tags, starts in the language chosen for tags, the way
/// artists start in theirs. Every language until a person picks one, and that choice stays.
abstract final class TagBrowsing {
  static const preferenceKey = 'manga.tagLanguage';
  static String get language => ContentPreferences.defaults.string(preferenceKey) ?? 'all';
  static set language(String value) => ContentPreferences.defaults.set(preferenceKey, value);

  /// One namespaced term that names a tag, not an artist, a language or a free word.
  static bool matches(String query) {
    final terms = splitWhitespace(query);
    if (terms.length != 1) return false;
    final colon = terms[0].indexOf(':');
    if (colon <= 0 || colon == terms[0].length - 1) return false;
    return !const ['artist', 'language'].contains(terms[0].substring(0, colon).toLowerCase());
  }
}

class GalleryBatch {
  const GalleryBatch({required this.ids, required this.hasMore, this.total});
  final List<int> ids;
  final bool hasMore;

  /// How many works the whole list holds, when the website says.
  final int? total;

  @override
  String toString() => 'GalleryBatch($ids, hasMore: $hasMore)';
}

/// Whether Explore can go straight to a page of a list, decided by how the website itself pages it.
/// A jump costs at most the one request the website's own "page N" link makes, and never reads the
/// pages before it; a website that pages by a cursor offers nothing beyond scrolling on.
class PageJump {
  /// The website numbers this list's pages. [lastPage] is set when it says how many there are or
  /// how far it lets anyone go.
  const PageJump.numbered({this.lastPage}) : isAvailable = true;

  /// Paged by a cursor, merged from several lists, or one page only.
  const PageJump.unavailable() : isAvailable = false, lastPage = null;

  final bool isAvailable;
  final int? lastPage;

  /// The page to go to for one asked for: within the list's pages, or null when it has none to jump to.
  int? page(int requested) {
    if (!isAvailable) return null;
    final page = math.max(1, requested);
    final last = lastPage;
    return last == null ? page : math.min(page, last);
  }

  /// The same list with what is known of its length: the lower of the two limits.
  PageJump limited({required int? total, required int pageSize}) {
    if (!isAvailable || total == null) return this;
    final last = lastPageOf(total: total, pageSize: pageSize);
    final current = lastPage;
    return PageJump.numbered(lastPage: current == null ? last : math.min(current, last));
  }

  /// Where page [page] starts in a list of [pageSize] a page.
  static int offset({required int page, required int pageSize}) => math.max(0, page - 1) * math.max(1, pageSize);

  /// The page the item at [offset] is on.
  static int pageAt({required int offset, required int pageSize}) => math.max(0, offset) ~/ math.max(1, pageSize) + 1;

  static int lastPageOf({required int total, required int pageSize}) {
    final size = math.max(1, pageSize);
    return math.max(1, (total + size - 1) ~/ size);
  }

  /// Comics, by the kind of website (known from its structure, never its name):
  /// - indexed catalogs read a byte range of their list file, one request for any page, as their
  ///   pager does; a search is worked out once and its pages are slices of it. Their merge of a
  ///   language with visual collections in every language reads several lists from the start, so
  ///   it has no jump.
  /// - document catalogs take a starting offset in their list request, up to 5,000; the merge of
  ///   two lanes, as above, has none.
  /// - paged catalogs number their list pages and say how long a list is, so any page is one
  ///   request; rows they leave to the app to filter make pages uneven, so then there is no jump.
  /// - keyed catalogs page by a cursor (the last work shown), so a page number cannot be reached
  ///   without reading every page before it: no jump.
  static PageJump comics({required MangaBackend backend, required GalleryQuery query, required int pageSize}) {
    final merges = query.language != 'all' && query.allowsLanguageExceptions;
    switch (backend) {
      case MangaBackend.keyed:
        return const PageJump.unavailable();
      case MangaBackend.paged:
        bool filters;
        try {
          filters = PagedCatalogSource.request(query).filters;
        } on Object {
          filters = true;
        }
        return filters ? const PageJump.unavailable() : const PageJump.numbered();
      case MangaBackend.document:
        return merges
            ? const PageJump.unavailable()
            : PageJump.numbered(
                lastPage: pageAt(offset: DocumentCatalogSource.maximumOffset, pageSize: pageSize),
              );
      case MangaBackend.indexed:
        final mergesIndex = merges && query.sort == GallerySort.latest && query.artist == null && query.text.trim().isEmpty;
        return mergesIndex ? const PageJump.unavailable() : const PageJump.numbered();
    }
  }

  @override
  bool operator ==(Object other) => other is PageJump && other.isAvailable == isAvailable && other.lastPage == lastPage;

  @override
  int get hashCode => Object.hash(isAvailable, lastPage);

  @override
  String toString() => isAvailable ? 'PageJump.numbered(lastPage: $lastPage)' : 'PageJump.unavailable()';
}

/// What the explore, detail and reader screens read works from.
abstract class ContentProviding {
  Future<List<TagSuggestion>> suggestions(String token) async => [];
  Future<NativeGallery> gallery(int id);

  /// What a list card shows: title, tags, cover and page count. Sources whose works are costly to
  /// open answer it more cheaply than [gallery].
  Future<NativeGallery> preview(int id) => gallery(id);
  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count});
  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail});
  NativeGallery? cachedGallery(int id) => null;
  NativeGallery? cachedPreview(int id) => cachedGallery(id);

  /// Whether this list can go straight to a page; see [PageJump].
  Future<PageJump> pageJump(GalleryQuery query, {required int pageSize}) async => const PageJump.unavailable();
}

sealed class ContentRoute {
  const ContentRoute();

  /// Rebuild saved native links after the configured server's protocol is known.
  static Uri configuredURL(Uri url) {
    final String address;
    switch (initial(url.toString())) {
      case ReaderRoute(:final id, :final page):
        address = MangaUrls.readerUrl(id, page: page);
      case GalleryRoute(:final id):
        address = MangaUrls.galleryUrl(id);
      case ArtistRoute(:final name):
        address = MangaUrls.artistAllUrl(name);
      default:
        return url;
    }
    return ContentURL.parse(address) ?? url;
  }

  static ContentRoute? initial(String raw) {
    final url = Uri.tryParse(raw);
    if (url == null || url.scheme != 'https' || MangaUrls.configuredHost.isEmpty || url.host.toLowerCase() != MangaUrls.configuredHost) return null;
    if (url.path.startsWith('/g/')) {
      final link = KeyedCatalogSource.links(url.path).firstOrNull;
      if (link != null) {
        GalleryKeys.shared.remember(link.id, link.key);
        return GalleryRoute(link.id);
      }
    }
    if (url.path.startsWith('/mpv/')) {
      final link = KeyedCatalogSource.viewerLinks(url.path).firstOrNull;
      if (link != null) {
        GalleryKeys.shared.remember(link.id, link.key);
        return GalleryRoute(link.id);
      }
    }
    if (url.path.startsWith('/s/')) {
      final link = KeyedCatalogSource.pageLinks(url.path).firstOrNull;
      if (link != null) return ReaderRoute(link.$1, link.$2);
    }
    // The site's own search form writes spaces as plus signs.
    final keyed = ContentURL.percentEncodedQueryItems(url).where((item) => item.$1 == 'f_search').firstOrNull?.$2;
    if (keyed != null) {
      final search = ContentURL.removingPercentEncoding(keyed.replaceAll('+', '%20'));
      if (search != null) return _keyedSearch(search);
    }
    // A paged catalog's links search by path, with the words spaced as tags read.
    if (url.path.startsWith('/search/')) {
      var path = url.path.substring('/search/'.length);
      // Shared links may come encoded twice.
      for (var pass = 0; pass < 2; pass++) {
        path = ContentURL.removingPercentEncoding(path) ?? path;
      }
      final search = path.split('|').map((term) => term.replaceAll(' ', '_')).join(' ');
      if (search.trim().isNotEmpty) return QueryRoute(search);
    }
    final id = GalleryIDParser.parse(raw).firstOrNull;
    if (id != null) {
      if (url.path.startsWith('/reader/') || (url.path.startsWith('/r/') && url.hasFragment)) {
        final page = int.tryParse(url.hasFragment ? url.fragment : '1') ?? 1;
        return ReaderRoute(id, page < 1 ? 1 : page);
      }
      return GalleryRoute(id);
    }
    final search = ContentURL.queryValue(url, 'search');
    if (search != null && search.trim().isNotEmpty) return QueryRoute(search);
    final last = url.pathSegments.lastOrNull ?? '';
    if (url.path.startsWith('/artist/') && last.endsWith('-all.html')) return ArtistRoute(last.substring(0, last.length - '-all.html'.length));
    return null;
  }

  /// Reads a keyed catalog's own search back into the app's tag spelling.
  static ContentRoute? _keyedSearch(String search) {
    final text = search.trim();
    if (text.startsWith('gid:')) {
      final id = parseInt64(text.substring(4));
      if (id != null && id > 0) return GalleryRoute(id);
    }
    final words = _tokens(text)
        .map((token) {
          var word = token.endsWith(r'$') ? token.substring(0, token.length - 1) : token;
          final excluded = word.startsWith('-');
          if (excluded) word = word.substring(1);
          if (word.startsWith('parody:')) word = 'series:${word.substring(7)}';
          if (word.startsWith('other:')) word = 'tag:${word.substring(6)}';
          return (excluded ? '-' : '') + word.replaceAll(' ', '_');
        })
        .where((word) => word.isNotEmpty)
        .toList();
    return words.isEmpty ? null : QueryRoute(words.join(' '));
  }

  /// Splits on spaces outside quotes, dropping the quotes.
  static List<String> _tokens(String text) {
    final result = <String>[];
    var current = StringBuffer();
    var quoted = false;
    for (final character in text.characters) {
      if (character == '"') {
        quoted = !quoted;
        continue;
      }
      if (character == ' ' && !quoted) {
        if (current.isNotEmpty) result.add(current.toString());
        current = StringBuffer();
      } else {
        current.write(character);
      }
    }
    if (current.isNotEmpty) result.add(current.toString());
    return result;
  }
}

class DiscoveredGalleryRoute extends ContentRoute {
  const DiscoveredGalleryRoute(this.id, this.context);
  final int id;
  final Object context; // DiscoveryContext
  @override
  bool operator ==(Object other) => other is DiscoveredGalleryRoute && other.id == id && identical(other.context, context);
  @override
  int get hashCode => Object.hash('discoveredGallery', id);
}

class DiscoveredReaderRoute extends ContentRoute {
  const DiscoveredReaderRoute(this.id, this.page, this.context);
  final int id;
  final int page;
  final Object context; // DiscoveryContext
  @override
  bool operator ==(Object other) => other is DiscoveredReaderRoute && other.id == id && other.page == page && identical(other.context, context);
  @override
  int get hashCode => Object.hash('discoveredReader', id, page);
}

class GalleryRoute extends ContentRoute {
  const GalleryRoute(this.id);
  final int id;
  @override
  bool operator ==(Object other) => other is GalleryRoute && other.id == id;
  @override
  int get hashCode => Object.hash('gallery', id);
  @override
  String toString() => 'GalleryRoute($id)';
}

class ReaderRoute extends ContentRoute {
  const ReaderRoute(this.id, this.page);
  final int id;
  final int page;
  @override
  bool operator ==(Object other) => other is ReaderRoute && other.id == id && other.page == page;
  @override
  int get hashCode => Object.hash('reader', id, page);
  @override
  String toString() => 'ReaderRoute($id, $page)';
}

class ArtistRoute extends ContentRoute {
  const ArtistRoute(this.name);
  final String name;
  @override
  bool operator ==(Object other) => other is ArtistRoute && other.name == name;
  @override
  int get hashCode => Object.hash('artist', name);
  @override
  String toString() => 'ArtistRoute($name)';
}

class QueryRoute extends ContentRoute {
  const QueryRoute(this.text);
  final String text;
  @override
  bool operator ==(Object other) => other is QueryRoute && other.text == text;
  @override
  int get hashCode => Object.hash('query', text);
  @override
  String toString() => 'QueryRoute($text)';
}

class TagSuggestion {
  const TagSuggestion({required this.namespace, required this.name, this.count, this.words});
  final String namespace;
  final String name;
  final int? count;

  /// The words a translation add-on shows for the tag.
  final String? words;

  String get id => token;
  String get token => '$namespace:${name.replaceAll(' ', '_')}';

  static const namespaces = {'female', 'male', 'tag', 'artist', 'group', 'series', 'character', 'language', 'type'};

  static List<TagSuggestion> parse(List<int> data) {
    final Object? rows;
    try {
      rows = jsonDecode(utf8.decode(data));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (rows is! List || rows.length > 100 || rows.any((row) => row is! List)) throw ContentError.invalidResponse;
    final seen = <String>{};
    final result = <TagSuggestion>[];
    for (final row in rows.cast<List>()) {
      if (row.length != 3) continue;
      final name = row[0], count = row[1], namespace = row[2];
      if (name is! String || name.isEmpty || name.characters.length > 120 || name.contains(RegExp('[\n\r\u000B\u000C\u0085  ]'))) continue;
      if (count is! int || count < 0 || namespace is! String || !namespaces.contains(namespace)) continue;
      final item = TagSuggestion(namespace: namespace, name: name, count: count);
      if (seen.add(item.id)) result.add(item);
    }
    return result;
  }

  @override
  bool operator ==(Object other) =>
      other is TagSuggestion && other.namespace == namespace && other.name == name && other.count == count && other.words == words;
  @override
  int get hashCode => Object.hash(namespace, name, count, words);
  @override
  String toString() => 'TagSuggestion($namespace:$name, $count)';
}

class TagCompletionContext {
  TagCompletionContext._(this.prefix, this.excluded, this.token);

  final String prefix;
  final bool excluded;
  final String token;

  static TagCompletionContext? parse(String input) {
    if (input.isEmpty || isWhitespace(input.characters.last)) return null;
    final tail = splitWhitespace(input).lastOrNull;
    if (tail == null) return null;
    final prefix = input.substring(0, input.length - tail.length);
    final excluded = tail.startsWith('-');
    final token = (excluded ? tail.substring(1) : tail).toLowerCase();
    final pieces = token.split(':');
    final term = pieces.last;
    final termLength = term.characters.length;
    if (pieces.length > 2 || token.characters.length > 120) return null;
    if (pieces.length != 1 && !TagSuggestion.namespaces.contains(pieces[0])) return null;
    if (termLength < 2 || termLength > 64 || RegExp(r'^\p{N}+$', unicode: true).hasMatch(term) || term.contains('/') || term.contains('"')) return null;
    return TagCompletionContext._(prefix, excluded, token);
  }

  String inserting(TagSuggestion suggestion) => '$prefix${excluded ? '-' : ''}${suggestion.token} ';

  @override
  bool operator ==(Object other) => other is TagCompletionContext && other.prefix == prefix && other.excluded == excluded && other.token == token;
  @override
  int get hashCode => Object.hash(prefix, excluded, token);
}

/// Deep list equality for test helpers and caches.
const listEquality = ListEquality<Object?>();
