import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// The live server. Shown pre-filled on the login screen; the user can change it.
const defaultServerUrl = 'https://waterquality-api-hr8d.onrender.com';

/// Render's free plan sleeps after 15 min idle and needs ~50 s to wake up.
const _requestTimeout = Duration(seconds: 75);

/// Thrown when the server rejects the stored token; the UI sends the user back to login.
class UnauthorizedException implements Exception {}

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);
  @override
  String toString() => status == 0 ? message : 'Server error $status: $message';
}

/// Parses server timestamps. Postgres sends an offset ("...Z"/"+00:00"); SQLite (local
/// development) sends none, and those values are UTC too, so never read them as local time.
DateTime parseServerTime(String s) {
  final hasOffset = s.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(s);
  return DateTime.parse(hasOffset ? s : '${s}Z').toLocal();
}

/// Pulls FastAPI's {"detail": "..."} out of an error body, if present.
String _detail(String body) {
  try {
    final d = (jsonDecode(body) as Map<String, dynamic>)['detail'];
    if (d is String) return d;
    if (d is List && d.isNotEmpty && d.first is Map) return (d.first as Map)['msg']?.toString() ?? body;
  } catch (_) {}
  return body.length > 200 ? '${body.substring(0, 200)}…' : body;
}

class Device {
  final String id;
  final String name;
  final int frequencyCount;
  final DateTime? lastSeen;
  Device(this.id, this.name, this.frequencyCount, this.lastSeen);

  factory Device.fromJson(Map<String, dynamic> j) => Device(
        j['id'] as String,
        (j['name'] as String?)?.isNotEmpty == true ? j['name'] as String : j['id'] as String,
        j['frequency_count'] as int,
        j['last_seen'] == null ? null : parseServerTime(j['last_seen'] as String),
      );

  /// Reported within the last two scheduled intervals (at least 2 h).
  bool get isOnline {
    if (lastSeen == null) return false;
    final interval = Duration(minutes: (1440 / frequencyCount).ceil());
    final window = interval * 2 > const Duration(hours: 2) ? interval * 2 : const Duration(hours: 2);
    return DateTime.now().difference(lastSeen!) < window;
  }
}

class Reading {
  final DateTime measuredAt;
  final double? ph, orp, dissolvedOxygen, oxygenSaturation, temperature, tds, turbidity;
  Reading(this.measuredAt, this.ph, this.orp, this.dissolvedOxygen, this.oxygenSaturation,
      this.temperature, this.tds, this.turbidity);

  static double? _d(dynamic v) => v == null ? null : (v as num).toDouble();

  factory Reading.fromJson(Map<String, dynamic> j) => Reading(
        parseServerTime(j['measured_at'] as String),
        _d(j['ph']),
        _d(j['orp']),
        _d(j['dissolved_oxygen']),
        _d(j['oxygen_saturation']),
        _d(j['temperature']),
        _d(j['tds']),
        _d(j['turbidity']),
      );
}

/// Talks to the FastAPI server. The server URL and JWT live in the platform keystore
/// (Android Keystore / iOS Keychain) via flutter_secure_storage.
class Api {
  static const _storage = FlutterSecureStorage();
  final http.Client _client;
  String? baseUrl;
  String? _token;
  String? username;

  Api({http.Client? client}) : _client = client ?? http.Client();

  Future<bool> loadSession() async {
    baseUrl = await _storage.read(key: 'base_url');
    _token = await _storage.read(key: 'token');
    username = await _storage.read(key: 'username');
    return baseUrl != null && _token != null;
  }

  static String normalizeUrl(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');

  Future<void> login(String url, String user, String password) async {
    final base = normalizeUrl(url);
    final uri = Uri.tryParse(base);
    if (uri == null || !uri.hasAuthority || !(uri.scheme == 'https' || uri.scheme == 'http')) {
      throw ApiException(0, 'Enter a full server URL, e.g. $defaultServerUrl');
    }
    final r = await _guard(() => _client.post(
          Uri.parse('$base/api/v1/auth/login'),
          headers: {'Content-Type': 'application/x-www-form-urlencoded'},
          body: {'username': user, 'password': password},
        ));
    if (r.statusCode == 401) throw UnauthorizedException();
    if (r.statusCode != 200) throw ApiException(r.statusCode, _detail(r.body));
    baseUrl = base;
    username = user;
    _token = (jsonDecode(r.body) as Map<String, dynamic>)['access_token'] as String;
    await _storage.write(key: 'base_url', value: baseUrl);
    await _storage.write(key: 'username', value: user);
    await _storage.write(key: 'token', value: _token);
  }

  /// Forgets the token but keeps the server URL and username for the next login.
  Future<void> logout() async {
    _token = null;
    await _storage.delete(key: 'token');
  }

  /// Turns network failures into readable messages.
  Future<http.Response> _guard(Future<http.Response> Function() call) async {
    try {
      return await call().timeout(_requestTimeout);
    } on TimeoutException {
      throw ApiException(0, 'The server did not answer in time. It may still be waking up - try again.');
    } on SocketException {
      throw ApiException(0, 'No connection to the server. Check your internet connection.');
    } on http.ClientException catch (e) {
      throw ApiException(0, 'Network error: ${e.message}');
    }
  }

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final uri = Uri.parse('$baseUrl$path');
    final headers = {
      'Authorization': 'Bearer $_token',
      if (body != null) 'Content-Type': 'application/json',
    };
    final payload = body == null ? null : jsonEncode(body);
    final r = await _guard(() => switch (method) {
          'PUT' => _client.put(uri, headers: headers, body: payload),
          'POST' => _client.post(uri, headers: headers, body: payload),
          'PATCH' => _client.patch(uri, headers: headers, body: payload),
          'DELETE' => _client.delete(uri, headers: headers),
          _ => _client.get(uri, headers: headers),
        });
    if (r.statusCode == 401) {
      await logout();
      throw UnauthorizedException();
    }
    if (r.statusCode == 404 && method == 'GET') return null;
    if (r.statusCode >= 300) throw ApiException(r.statusCode, _detail(r.body));
    return r.body.isEmpty ? null : jsonDecode(r.body);
  }

  Future<List<Device>> devices() async {
    final list = await _send('GET', '/api/v1/devices') as List<dynamic>;
    return list.map((e) => Device.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<Reading?> latest(String deviceId) async {
    final j = await _send('GET', '/api/v1/devices/${Uri.encodeComponent(deviceId)}/readings/latest');
    return j == null ? null : Reading.fromJson(j as Map<String, dynamic>);
  }

  /// Newest first, as the server returns them. [since] limits it to a time window, so
  /// a board that reports every 5 minutes still gets its whole week (2016 readings).
  Future<List<Reading>> history(String deviceId, {int limit = 200, DateTime? since}) async {
    final q = 'limit=$limit${since == null ? '' : '&since=${Uri.encodeQueryComponent(since.toUtc().toIso8601String())}'}';
    final j = await _send('GET', '/api/v1/devices/${Uri.encodeComponent(deviceId)}/readings?$q');
    if (j == null) return [];
    return (j as List<dynamic>).map((e) => Reading.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<int> setSchedule(String deviceId, int perDay) async {
    final j = await _send('PUT', '/api/v1/devices/${Uri.encodeComponent(deviceId)}/schedule',
        {'frequency_count': perDay});
    return (j as Map<String, dynamic>)['frequency_count'] as int;
  }

  /// Adds a board to this account with the claim code it shared over Bluetooth.
  Future<Device> claimDevice(String deviceId, String claimCode, {String name = ''}) async {
    final j = await _send('POST', '/api/v1/devices/claim',
        {'device_id': deviceId, 'claim_code': claimCode, 'name': name});
    return Device.fromJson(j as Map<String, dynamic>);
  }

  Future<Device> renameDevice(String deviceId, String name) async {
    final j = await _send('PATCH', '/api/v1/devices/${Uri.encodeComponent(deviceId)}', {'name': name});
    return Device.fromJson(j as Map<String, dynamic>);
  }

  /// Removes the board from this account; it can then be added again (by anyone holding it).
  Future<void> removeDevice(String deviceId) =>
      _send('DELETE', '/api/v1/devices/${Uri.encodeComponent(deviceId)}');
}
