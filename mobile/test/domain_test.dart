import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:aniapp/models/anime.dart';
import 'package:aniapp/models/content.dart';

void main() {
  test('last episode completes series and decrement resumes watching', () {
    const anime = Anime(id: 1, title: 'Test', episodes: 12);
    const entry = WatchEntry(
      anime: anime,
      status: WatchStatus.watching,
      watched: 11,
    );
    expect(entry.progress(1).status, WatchStatus.completed);
    expect(entry.progress(10).watched, 12);
    expect(entry.progress(1).progress(-1).status, WatchStatus.watching);
  });
  test('unknown episode total never implies completion', () {
    const entry = WatchEntry(anime: Anime(id: 1, title: 'Test'));
    expect(entry.progress(1).status, WatchStatus.watching);
    expect(entry.progress(-1).watched, 0);
  });
  test('old cache retains sensible defaults', () {
    final entry = WatchEntry.fromJson({
      'anime': {'id': 1, 'title': 'Old entry'},
    });
    expect(entry.watched, 0);
    expect(entry.status, WatchStatus.planned);
  });
  test('ticked episodes count, complete and un-complete the series', () {
    const anime = Anime(id: 1, title: 'Test', episodes: 3);
    var entry = const WatchEntry(anime: anime).toggleEpisode(2);
    expect(entry.done, [2]);
    expect(entry.watched, 1);
    expect(entry.status, WatchStatus.watching);
    entry = entry.toggleEpisode(1).toggleEpisode(3);
    expect(entry.status, WatchStatus.completed);
    expect(entry.watched, 3);
    entry = entry.toggleEpisode(2);
    expect(entry.status, WatchStatus.watching);
    expect(entry.done, [1, 3]);
    expect(entry.progress(1).status, WatchStatus.completed);
  });
  test('ticks survive the stored json and older entries stay counters', () {
    const anime = Anime(id: 7, title: 'Test', episodes: 5);
    final entry = const WatchEntry(anime: anime).toggleEpisode(4);
    final stored =
        jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>;
    final restored = WatchEntry.fromJson(stored);
    expect(restored.ticks, [4]);
    expect(restored.watched, 1);
    expect(restored.anime.title, 'Test');
    final old = WatchEntry.fromJson({
      'anime': {'id': 7, 'title': 'Test', 'episodes': 5},
      'status': 'watching',
      'watched': 3,
    });
    expect(old.done, [1, 2, 3]);
    expect(old.watched, 3);
  });
  test('episodes can be ticked while the total is unknown', () {
    const anime = Anime(id: 9, title: 'Simulcast');
    final entry = const WatchEntry(anime: anime).toggleEpisode(3);
    expect(entry.done, [3]);
    expect(entry.watched, 1);
    expect(entry.status, WatchStatus.watching);
    expect(const WatchEntry(anime: anime).toggleEpisode(0).ticks, isEmpty);
  });
  test('the full catalog record keeps format, studios and community', () {
    final anime = Anime.fromJikan({
      'mal_id': 49891,
      'title': 'Tensei shitara Ken deshita',
      'title_english': 'Reincarnated as a Sword',
      'title_japanese': '転生したら剣でした',
      'type': 'TV',
      'source': 'Light novel',
      'rating': 'PG-13 - Teens 13 or older',
      'studios': [
        {'name': 'C2C'},
      ],
      'members': 361345,
      'favorites': 1973,
      'rank': 2338,
      'episodes': 12,
      'score': 7.48,
      'images': <String, dynamic>{
        'jpg': <String, dynamic>{
          'large_image_url': 'https://example.com/a.jpg',
        },
      },
      'genres': [
        {'name': 'Action'},
      ],
    });
    expect(anime.title, 'Reincarnated as a Sword');
    expect(anime.originalTitle, 'Tensei shitara Ken deshita');
    expect(anime.titleJapanese, '転生したら剣でした');
    expect(anime.type, 'TV');
    expect(anime.source, 'Light novel');
    expect(anime.studios, ['C2C']);
    expect(anime.rating, 'PG-13 - Teens 13 or older');
    expect(anime.members, 361345);
    expect(anime.favorites, 1973);
    expect(anime.rank, 2338);

    final restored = Anime.fromJson(
      jsonDecode(jsonEncode(anime.toJson())) as Map<String, dynamic>,
    );
    expect(restored.originalTitle, 'Tensei shitara Ken deshita');
    expect(restored.titleJapanese, '転生したら剣でした');
    expect(restored.type, 'TV');
    expect(restored.studios, ['C2C']);
    expect(restored.members, 361345);
    expect(restored.rank, 2338);

    final bare = Anime.fromJikan({
      'mal_id': 1,
      'title': 'Kimi',
      'images': <String, dynamic>{},
    });
    expect(bare.originalTitle, isNull);
    expect(bare.type, isNull);
    expect(bare.studios, isEmpty);
    expect(bare.members, isNull);
  });
  test('unknown language data is not marked unavailable', () {
    final a = Availability({
      'provider': 'Test',
      'region': 'DE',
      'status': 'announced',
    });
    expect(a.audio, null);
    expect(a.subtitles, null);
    expect(a.status, 'announced');
  });
  test(
    'date-only dub announcement has no fabricated time and expires by day',
    () {
      final event = ReleaseEvent({
        'kind': 'dub',
        'starts_on': '2026-10-15',
        'status': 'confirmed',
      });
      expect(event.startsAt, isNull);
      expect(event.startsOn, DateTime(2026, 10, 15));
      expect(event.isUpcoming(DateTime(2026, 10, 15, 23, 59)), isTrue);
      expect(event.isUpcoming(DateTime(2026, 10, 16)), isFalse);
      final unknown = ReleaseEvent({'kind': 'dub', 'status': 'announced'});
      expect(unknown.date, isNull);
      expect(unknown.isUpcoming(DateTime(2027)), isTrue);
    },
  );
  test('season follows current month', () {
    expect(currentSeason(DateTime(2026, 10, 8)), 'fall');
    expect(currentSeason(DateTime(2027, 1, 1)), 'winter');
  });
}
