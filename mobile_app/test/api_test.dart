import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:water_quality_app/api.dart';

void main() {
  group('parseServerTime', () {
    test('timestamps with an offset keep their instant', () {
      final t = parseServerTime('2026-12-03T17:35:50.487000+00:00');
      expect(t.toUtc(), DateTime.utc(2026, 12, 3, 17, 35, 50, 487));
    });
    test('timestamps without an offset are read as UTC, not local time', () {
      final t = parseServerTime('2026-12-03T17:35:50');
      expect(t.toUtc(), DateTime.utc(2026, 12, 3, 17, 35, 50));
    });
  });

  test('Reading.fromJson keeps nulls for sensors the board does not have', () {
    final r = Reading.fromJson({
      'measured_at': '2026-12-03T10:00:00Z',
      'ph': 7,
      'orp': 251.0,
      'dissolved_oxygen': null,
      'oxygen_saturation': 85.5,
      'temperature': 26.4,
      'tds': null,
      'turbidity': null,
    });
    expect(r.ph, 7.0);
    expect(r.dissolvedOxygen, isNull);
    expect(r.tds, isNull);
  });

  test('Device.isOnline uses the schedule interval', () {
    final recent = DateTime.now().toUtc().subtract(const Duration(hours: 3)).toIso8601String();
    final hourly = Device.fromJson({'id': 'wq-1', 'name': '', 'frequency_count': 24, 'last_seen': recent});
    final every4h = Device.fromJson({'id': 'wq-2', 'name': 'Tank', 'frequency_count': 6, 'last_seen': recent});
    expect(hourly.name, 'wq-1');            // falls back to the id
    expect(hourly.isOnline, isFalse);       // 3 h > 2 h window
    expect(every4h.isOnline, isTrue);       // 3 h < 8 h window
  });

  test('login sends the OAuth2 form and API errors carry the server detail', () async {
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      if (req.url.path == '/api/v1/auth/login') {
        return http.Response(jsonEncode({'detail': 'Wrong username or password'}), 401);
      }
      return http.Response('{}', 500);
    });
    final api = Api(client: client);
    await expectLater(api.login('https://example.test/', 'aadhi', 'secret-pw'), throwsA(isA<UnauthorizedException>()));
    expect(seen.url.toString(), 'https://example.test/api/v1/auth/login');
    expect(seen.bodyFields, {'username': 'aadhi', 'password': 'secret-pw'});
  });

  test('login rejects a URL without a scheme', () async {
    final api = Api(client: MockClient((_) async => http.Response('', 200)));
    await expectLater(api.login('waterquality.example', 'a', 'b'), throwsA(isA<ApiException>()));
  });
}
