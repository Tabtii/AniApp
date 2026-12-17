import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/anime.dart';

class CatalogException implements Exception {
  const CatalogException(this.message);
  final String message;
  @override
  String toString() => message;
}

class Catalog {
  Catalog({
    http.Client? client,
    this.backend,
    this.preferences,
    this.requestTimeout = const Duration(seconds: 12),
    this.backendTimeout = const Duration(seconds: 4),
  }) : _client = client ?? http.Client();
  final http.Client _client;
  final SupabaseClient? backend;
  final SharedPreferences? preferences;
  final Duration requestTimeout, backendTimeout;
  final Map<String, (DateTime, Map<String, dynamic>)> _cache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlight = {};
  DateTime _backendRetryAfter = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _queue = Future.value();
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  // The last successful answer per request key survives restarts and is used
  // when the network fails. Null means the data on screen is fresh.
  DateTime? cachedAt;
  static const _diskKey = 'catalog_cache';
  static const _diskLimit = 8;

  // Serialise public catalog requests: at most one request per second per client.
  Future<Map<String, dynamic>> _get(
    String path,
    Map<String, String> query,
    DateTime deadline,
  ) async {
    final uri = Uri.https('api.tenrai.org', '/v1/$path', query);
    final waitFor = _queue;
    final completion = Completer<void>();
    _queue = completion.future;
    await waitFor;
    try {
      final remaining =
          1000 - DateTime.now().difference(_lastRequest).inMilliseconds;
      if (remaining > 0) {
        await Future<void>.delayed(Duration(milliseconds: remaining));
      }
      final budget = deadline.difference(DateTime.now());
      if (budget <= Duration.zero) throw TimeoutException('Catalog deadline');
      _lastRequest = DateTime.now();
      final response = await _client.get(uri).timeout(budget);
      if (response.statusCode == 429) {
        throw const CatalogException(
          'Zu viele Anfragen. Bitte warte kurz und versuche es erneut.',
        );
      }
      if (response.statusCode != 200) {
        throw const CatalogException(
          'Anime-Daten sind gerade nicht erreichbar.',
        );
      }
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      return json;
    } on TimeoutException {
      throw const CatalogException(
        'Die Anfrage dauert zu lange. Bitte versuche es erneut.',
      );
    } on http.ClientException {
      throw const CatalogException(
        'Keine Verbindung. Bitte prüfe dein Internet.',
      );
    } finally {
      completion.complete();
    }
  }

  Future<Map<String, dynamic>> _request(
    String path,
    Map<String, String> query,
  ) {
    final key = Uri.https('api.tenrai.org', '/v1/$path', query).toString();
    final cached = _cache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 15)) {
      return Future.value(cached.$2);
    }
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final deadline = DateTime.now().add(requestTimeout);
    final operation = _fetch(path, query, deadline)
        .timeout(
          requestTimeout,
          onTimeout: () {
            throw const CatalogException(
              'Die Anime-Quelle antwortet gerade nicht. Bitte versuche es später erneut.',
            );
          },
        )
        .then((value) {
          if (path.endsWith('/full')
              ? value['data'] is! Map
              : value['data'] is! List) {
            throw const CatalogException(
              'Die Anime-Quelle liefert gerade ungültige Daten.',
            );
          }
          _cache[key] = (DateTime.now(), value);
          cachedAt = null;
          _saveDisk(key, value);
          return value;
        })
        .catchError((Object error) {
          // A switched-off source stays switched off; everything else may use
          // the last stored answer instead of showing an error.
          if (error is CatalogException &&
              error.message ==
                  'Der Anime-Katalog ist vorübergehend abgeschaltet.') {
            throw error;
          }
          final disk = _readDisk(key);
          if (disk == null) throw error;
          _cache[key] = (DateTime.now(), disk.$2);
          cachedAt = disk.$1;
          return disk.$2;
        })
        .whenComplete(() {
          _inFlight.remove(key);
        });
    _inFlight[key] = operation;
    return operation;
  }

  void _saveDisk(String key, Map<String, dynamic> value) {
    final store = preferences;
    if (store == null) return;
    try {
      final raw = store.getString(_diskKey);
      final entries = raw == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      entries.remove(key);
      entries[key] = {
        'saved_at': DateTime.now().toUtc().toIso8601String(),
        'data': value,
      };
      while (entries.length > _diskLimit) {
        entries.remove(entries.keys.first);
      }
      unawaited(store.setString(_diskKey, jsonEncode(entries)));
    } catch (_) {
      // A broken or full cache must not break a successful request.
    }
  }

  (DateTime, Map<String, dynamic>)? _readDisk(String key) {
    final store = preferences;
    if (store == null) return null;
    try {
      final raw = store.getString(_diskKey);
      if (raw == null) return null;
      final entries = jsonDecode(raw) as Map;
      final entry = entries[key] as Map?;
      if (entry == null) return null;
      return (
        DateTime.parse(entry['saved_at'] as String).toLocal(),
        Map<String, dynamic>.from(entry['data'] as Map),
      );
    } catch (_) {
      return null;
    }
  }

  // Only these paths exist on the catalog gateway; everything else (the
  // episode feed) goes straight to the public read-only catalog.
  bool _gatewayPath(String path) =>
      path == 'anime' ||
      path.startsWith('seasons/') ||
      RegExp(r'^anime/\d+/full$').hasMatch(path);

  Future<Map<String, dynamic>> _fetch(
    String path,
    Map<String, String> query,
    DateTime deadline,
  ) async {
    // The server keeps provider credentials private and can use MAL + Tenrai.
    if (backend != null &&
        _gatewayPath(path) &&
        DateTime.now().isAfter(_backendRetryAfter)) {
      try {
        final result = await backend!.functions
            .invoke('catalog', body: {'path': path, 'query': query})
            .timeout(backendTimeout);
        if (result.status == 200 && result.data is Map) {
          return Map<String, dynamic>.from(result.data as Map);
        }
      } on FunctionException catch (error) {
        // The server switched the catalog source off: no direct fallback either.
        if (error.status == 403 &&
            error.details is Map &&
            (error.details as Map)['blocked'] == true) {
          throw const CatalogException(
            'Der Anime-Katalog ist vorübergehend abgeschaltet.',
          );
        }
      } catch (_) {
        /* The read-only public catalog still works if the backend is unavailable. */
      }
      // Avoid repeating a slow, failed gateway attempt for every subsequent page.
      _backendRetryAfter = DateTime.now().add(const Duration(minutes: 1));
    }
    return _get(path, query, deadline);
  }

  Future<AnimePage> season(int year, String season, int page) async => _page(
    await _request('seasons/$year/$season', {'page': '$page', 'sfw': 'true'}),
  );
  Future<AnimePage> search(String query, int page, {String? genre}) async =>
      _page(
        await _request('anime', {
          'q': query.trim(),
          'page': '$page',
          'sfw': 'true',
          'order_by': 'score',
          'sort': 'desc',
          if (genre != null) 'genres': genre,
        }),
      );
  AnimePage _page(Map<String, dynamic> json) => AnimePage(
    (json['data'] as List)
        .map((e) => Anime.fromJikan(Map<String, dynamic>.from(e as Map)))
        .toList(),
    (json['pagination'] as Map?)?['has_next_page'] == true,
  );
  Future<Anime> detail(int id) async => Anime.fromJikan(
    Map<String, dynamic>.from(
      (await _request('anime/$id/full', {}))['data'] as Map,
    ),
  );

  /// All listed episodes with English and Japanese titles. Long series span
  /// several pages; a failure after the first page returns what is there.
  Future<List<Episode>> episodes(int id) async {
    final all = <Episode>[];
    var page = 1;
    while (true) {
      final Map<String, dynamic> json;
      try {
        json = await _request('anime/$id/episodes', {'page': '$page'});
      } on CatalogException {
        if (all.isEmpty) rethrow;
        break;
      }
      final data = json['data'] as List;
      all.addAll(
        data.map((e) => Episode.fromJikan(Map<String, dynamic>.from(e as Map))),
      );
      final next = (json['pagination'] as Map?)?['has_next_page'] == true;
      // 20 pages cover 2000 episodes and keep a stray flag from looping on.
      if (!next || page >= 20 || data.isEmpty) break;
      page++;
    }
    all.removeWhere((episode) => episode.number <= 0);
    return all;
  }

  void dispose() => _client.close();
}
