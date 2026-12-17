import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:aniapp/data/catalog.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test(
    'slow gateway falls back, caches results and skips the failed gateway briefly',
    () async {
      var gatewayCalls = 0, directCalls = 0;
      final gatewayResponse = Completer<http.Response>();
      final backend = SupabaseClient(
        'https://example.supabase.co',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((_) {
          gatewayCalls++;
          return gatewayResponse.future;
        }),
      );
      final catalog = Catalog(
        backend: backend,
        backendTimeout: const Duration(milliseconds: 20),
        requestTimeout: const Duration(seconds: 2),
        client: MockClient((_) async {
          directCalls++;
          return http.Response(
            '{"data":[{"mal_id":1,"title":"Fallback"}]}',
            200,
          );
        }),
      );
      final results = await Future.wait([
        catalog.search('test', 1),
        catalog.search('test', 1),
      ]);
      expect(
        results.every((page) => page.items.single.title == 'Fallback'),
        isTrue,
      );
      await catalog.search('test', 1);
      expect(directCalls, 1);
      await catalog.search('another', 1);
      expect(gatewayCalls, 1);
      expect(directCalls, 2);
      gatewayResponse.complete(http.Response('{}', 503));
      catalog.dispose();
      await backend.dispose();
    },
  );

  test(
    'unresponsive sources stop at the deadline and can be retried',
    () async {
      var calls = 0;
      final slow = Completer<http.Response>();
      final catalog = Catalog(
        requestTimeout: const Duration(milliseconds: 100),
        client: MockClient((_) {
          calls++;
          return slow.future;
        }),
      );
      await expectLater(
        catalog.search('test', 1),
        throwsA(isA<CatalogException>()),
      );
      await expectLater(
        catalog.search('test', 1),
        throwsA(isA<CatalogException>()),
      );
      // An expired request queued for rate limiting must not reach the network.
      slow.complete(http.Response('{"data":[]}', 200));
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(calls, 1);
      catalog.dispose();
    },
  );
  test(
    'search encodes user query, safe filter and genre; repeated requests are cached',
    () async {
      var calls = 0;
      final catalog = Catalog(
        client: MockClient((request) async {
          calls++;
          expect(request.url.host, 'api.tenrai.org');
          expect(request.url.path, '/v1/anime');
          expect(request.url.queryParameters['q'], 'A & B');
          expect(request.url.queryParameters['sfw'], 'true');
          expect(request.url.queryParameters['genres'], '7');
          return http.Response(
            '{"data":[],"pagination":{"has_next_page":false}}',
            200,
          );
        }),
      );
      await catalog.search('A & B', 1, genre: '7');
      await catalog.search('A & B', 1, genre: '7');
      expect(calls, 1);
      catalog.dispose();
    },
  );
  test('rate limit becomes useful error, not empty results', () async {
    final catalog = Catalog(
      client: MockClient((_) async => http.Response('{}', 429)),
    );
    await expectLater(
      catalog.search('Test', 1),
      throwsA(isA<CatalogException>()),
    );
    catalog.dispose();
  });

  test('the last successful catalog page survives an offline start', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final first = Catalog(
      preferences: preferences,
      client: MockClient(
        (_) async =>
            http.Response('{"data":[{"mal_id":5,"title":"Stored"}]}', 200),
      ),
    );
    expect((await first.search('stored', 1)).items.single.title, 'Stored');
    first.dispose();

    final offline = Catalog(
      preferences: preferences,
      client: MockClient((_) async => throw http.ClientException('offline')),
    );
    final page = await offline.search('stored', 1);
    expect(page.items.single.title, 'Stored');
    expect(offline.cachedAt, isNotNull);
    offline.dispose();
  });

  test('a switched-off catalog source ignores the stored page', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final first = Catalog(
      preferences: preferences,
      client: MockClient(
        (_) async =>
            http.Response('{"data":[{"mal_id":5,"title":"Stored"}]}', 200),
      ),
    );
    await first.search('stored', 1);
    first.dispose();

    final backend = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(
        (_) async => http.Response(
          '{"error":"Catalog source is switched off","blocked":true}',
          403,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    final blocked = Catalog(
      backend: backend,
      preferences: preferences,
      client: MockClient((_) async => throw http.ClientException('offline')),
    );
    await expectLater(
      blocked.search('stored', 1),
      throwsA(isA<CatalogException>()),
    );
    blocked.dispose();
    await backend.dispose();
  });

  test('episode pages are combined with english and japanese titles', () async {
    final pages = <String>[];
    final catalog = Catalog(
      client: MockClient((request) async {
        final page = request.url.queryParameters['page'] ?? '';
        pages.add(page);
        return http.Response(
          page == '1'
              ? '{"pagination":{"has_next_page":true},"data":['
                    '{"mal_id":1,"title":"Asteroid Blues",'
                    '"title_japanese":"アステロイド・ブルース"},'
                    '{"mal_id":2,"title":"Stray Dog Strut","title_japanese":""}]}'
              : '{"pagination":{"has_next_page":false},"data":['
                    '{"mal_id":3,"title":"Honky Tonk Women",'
                    '"title_japanese":"ホンキィ・トンク・ウィメン"}]}',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final episodes = await catalog.episodes(1);
    expect(pages, ['1', '2']);
    expect(episodes.map((e) => e.number), [1, 2, 3]);
    expect(episodes.first.title, 'Asteroid Blues');
    expect(episodes.first.titleJapanese, 'アステロイド・ブルース');
    expect(episodes[1].titleJapanese, isNull);
    catalog.dispose();
  });

  test('the episode feed bypasses the catalog gateway', () async {
    var gatewayCalls = 0;
    final backend = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((_) async {
        gatewayCalls++;
        return http.Response('{}', 200);
      }),
    );
    final catalog = Catalog(
      backend: backend,
      client: MockClient(
        (_) async => http.Response(
          '{"pagination":{"has_next_page":false},"data":[{"mal_id":1,"title":"Pilot"}]}',
          200,
        ),
      ),
    );
    final episodes = await catalog.episodes(5);
    expect(gatewayCalls, 0);
    expect(episodes.single.title, 'Pilot');
    catalog.dispose();
    await backend.dispose();
  });

  test(
    'a catalog source switched off on the server is not fetched directly',
    () async {
      var directCalls = 0;
      final backend = SupabaseClient(
        'https://example.supabase.co',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient(
          (_) async => http.Response(
            '{"error":"Catalog source is switched off","blocked":true}',
            403,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      final catalog = Catalog(
        backend: backend,
        client: MockClient((_) async {
          directCalls++;
          return http.Response('{"data":[]}', 200);
        }),
      );
      await expectLater(
        catalog.search('test', 1),
        throwsA(isA<CatalogException>()),
      );
      expect(directCalls, 0);
      catalog.dispose();
      await backend.dispose();
    },
  );
}
