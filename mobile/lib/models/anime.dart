enum WatchStatus {
  planned('Geplant'),
  watching('Schaue ich'),
  completed('Abgeschlossen'),
  paused('Pausiert'),
  dropped('Abgebrochen');

  const WatchStatus(this.label);
  final String label;
  static WatchStatus parse(String? value) => WatchStatus.values.firstWhere(
    (s) => s.name == value,
    orElse: () => WatchStatus.planned,
  );
}

class Anime {
  const Anime({
    required this.id,
    required this.title,
    this.image,
    this.score,
    this.episodes,
    this.synopsis,
    this.genres = const [],
    this.broadcast,
    this.type,
    this.source,
    this.rating,
    this.studios = const [],
    this.originalTitle,
    this.titleJapanese,
    this.members,
    this.favorites,
    this.rank,
  });
  final int id;
  final String title;
  final String? image, synopsis, broadcast;
  final double? score;
  final int? episodes;
  final List<String> genres;

  /// Catalog facts, only present on the full detail record (/anime/{id}/full).
  final String? type, source, rating;
  final List<String> studios;
  final String? originalTitle, titleJapanese;
  final int? members, favorites, rank;

  factory Anime.fromJikan(Map<String, dynamic> json) {
    final images = json['images'] as Map<String, dynamic>?;
    final jpg = images?['jpg'] as Map<String, dynamic>?;
    final broadcast = json['broadcast'] as Map<String, dynamic>?;
    return Anime(
      id: (json['mal_id'] as num).toInt(),
      title:
          (json['title_english'] as String?) ??
          (json['title'] as String?) ??
          'Ohne Titel',
      image: jpg?['large_image_url'] as String? ?? jpg?['image_url'] as String?,
      score: (json['score'] as num?)?.toDouble(),
      episodes: (json['episodes'] as num?)?.toInt(),
      synopsis: json['synopsis'] as String?,
      genres: (json['genres'] as List<dynamic>? ?? [])
          .map((g) => (g as Map)['name'] as String)
          .toList(),
      broadcast: broadcast?['string'] as String?,
      type: json['type'] as String?,
      source: json['source'] as String?,
      rating: json['rating'] as String?,
      studios: _names(json['studios']),
      originalTitle: _optionalTitle(json['title'], json['title_english']),
      titleJapanese: json['title_japanese'] as String?,
      members: (json['members'] as num?)?.toInt(),
      favorites: (json['favorites'] as num?)?.toInt(),
      rank: (json['rank'] as num?)?.toInt(),
    );
  }
  static List<String> _names(Object? value) => (value as List? ?? [])
      .map((s) => (s as Map)['name'])
      .whereType<String>()
      .toList();
  static String? _optionalTitle(Object? native, Object? english) {
    final title = native as String?;
    if (title == null || title.trim().isEmpty || english == null) return null;
    return title == english ? null : title;
  }

  factory Anime.fromJson(Map<String, dynamic> json) => Anime(
    id: (json['id'] as num).toInt(),
    title: json['title'] as String,
    image: json['image'] as String?,
    score: (json['score'] as num?)?.toDouble(),
    episodes: (json['episodes'] as num?)?.toInt(),
    synopsis: json['synopsis'] as String?,
    broadcast: json['broadcast'] as String?,
    genres: List<String>.from(json['genres'] as List? ?? []),
    type: json['type'] as String?,
    source: json['source'] as String?,
    rating: json['rating'] as String?,
    studios: List<String>.from(json['studios'] as List? ?? []),
    originalTitle: json['original_title'] as String?,
    titleJapanese: json['title_japanese'] as String?,
    members: (json['members'] as num?)?.toInt(),
    favorites: (json['favorites'] as num?)?.toInt(),
    rank: (json['rank'] as num?)?.toInt(),
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'image': image,
    'score': score,
    'episodes': episodes,
    'synopsis': synopsis,
    'genres': genres,
    'broadcast': broadcast,
    if (type != null) 'type': type,
    if (source != null) 'source': source,
    if (rating != null) 'rating': rating,
    if (studios.isNotEmpty) 'studios': studios,
    if (originalTitle != null) 'original_title': originalTitle,
    if (titleJapanese != null) 'title_japanese': titleJapanese,
    if (members != null) 'members': members,
    if (favorites != null) 'favorites': favorites,
    if (rank != null) 'rank': rank,
  };
}

class WatchEntry {
  const WatchEntry({
    required this.anime,
    this.status = WatchStatus.planned,
    this.watched = 0,
    this.ticks = const [],
  });
  final Anime anime;
  final WatchStatus status;
  final int watched;

  /// Individually ticked episode numbers, ascending. Empty means the plain
  /// counter applies, so older entries and the +- buttons keep working.
  final List<int> ticks;

  /// Episode numbers that count as watched, ascending.
  List<int> get done {
    if (ticks.isNotEmpty) return ticks;
    return [for (var i = 1; i <= watched; i++) i];
  }

  WatchEntry _withDone(List<int> next) {
    final sorted = [...next]..sort();
    final total = anime.episodes;
    final count = sorted.length;
    var nextStatus = status;
    if (total != null && total > 0 && count == total) {
      nextStatus = WatchStatus.completed;
    } else if (count > 0 &&
        (status == WatchStatus.planned || status == WatchStatus.completed)) {
      nextStatus = WatchStatus.watching;
    } else if (count == 0 && status == WatchStatus.completed) {
      nextStatus = WatchStatus.planned;
    }
    return WatchEntry(
      anime: anime,
      status: nextStatus,
      watched: count,
      ticks: sorted,
    );
  }

  WatchEntry progress(int delta) {
    final total = anime.episodes;
    final limit = total != null && total > 0 ? total : 1000000;
    final next = [...done];
    final seen = next.toSet();
    var scan = 1;
    for (var i = 0; i < delta.abs(); i++) {
      if (delta > 0) {
        // The next unwatched episode: fills gaps left by single ticks too.
        while (scan <= limit && seen.contains(scan)) {
          scan++;
        }
        if (scan > limit) break;
        seen.add(scan);
        next.add(scan);
      } else {
        if (next.isEmpty) break;
        seen.remove(next.removeLast());
      }
    }
    return _withDone(next);
  }

  WatchEntry toggleEpisode(int episode) {
    final total = anime.episodes;
    if (episode < 1 || (total != null && total > 0 && episode > total)) {
      return this;
    }
    final next = [...done];
    if (!next.remove(episode)) next.add(episode);
    return _withDone(next);
  }

  WatchEntry withStatus(WatchStatus value) => WatchEntry(
    anime: anime,
    status: value,
    watched: value == WatchStatus.completed && (anime.episodes ?? 0) > 0
        ? anime.episodes!
        : watched,
    ticks: value == WatchStatus.completed && (anime.episodes ?? 0) > 0
        ? [for (var i = 1; i <= anime.episodes!; i++) i]
        : ticks,
  );
  Map<String, dynamic> toJson() => {
    // The ticked episodes ride inside the anime snapshot because the existing
    // sync_watchlist RPC only stores anime/status/watched; no migration needed.
    'anime': {...anime.toJson(), if (ticks.isNotEmpty) '_episodes': ticks},
    'status': status.name,
    'watched': watched,
  };
  factory WatchEntry.fromJson(Map<String, dynamic> json) {
    final animeJson = Map<String, dynamic>.from(json['anime'] as Map);
    final raw = animeJson.remove('_episodes');
    final ticks = raw is List
        ? [
            for (final value in raw)
              if (value is num) value.toInt(),
          ]
        : const <int>[];
    return WatchEntry(
      anime: Anime.fromJson(animeJson),
      status: WatchStatus.parse(json['status'] as String?),
      watched: ticks.isNotEmpty
          ? ticks.length
          : (json['watched'] as num?)?.toInt() ?? 0,
      ticks: ticks,
    );
  }
}

/// One numbered episode of a title, as listed by the catalog's episode feed.
class Episode {
  const Episode({
    required this.number,
    required this.title,
    this.titleJapanese,
  });
  final int number;
  final String title;
  final String? titleJapanese;

  factory Episode.fromJikan(Map<String, dynamic> json) {
    final japanese = (json['title_japanese'] as String?)?.trim();
    return Episode(
      // The episode feed reuses `mal_id` for the episode number.
      number: (json['mal_id'] as num?)?.toInt() ?? 0,
      title: (json['title'] as String?)?.trim() ?? '',
      titleJapanese: japanese == null || japanese.isEmpty ? null : japanese,
    );
  }
}

class AnimePage {
  const AnimePage(this.items, this.hasNext);
  final List<Anime> items;
  final bool hasNext;
}

String currentSeason(DateTime date) => switch (date.month) {
  <= 3 => 'winter',
  <= 6 => 'spring',
  <= 9 => 'summer',
  _ => 'fall',
};
