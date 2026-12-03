import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Thrown when the server rejects the stored token; the UI sends the user back to login.
class UnauthorizedException implements Exception {}

class ApiException implements Exception {
  final int status;
  final String body;
  ApiException(this.status, this.body);
  @override
  String toString() => 'Server error $status: $body';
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
        j['last_seen'] == null ? null : DateTime.parse(j['last_seen'] as String).toLocal(),
      );
}

class Reading {
  final DateTime measuredAt;
  final double? ph, orp, dissolvedOxygen, oxygenSaturation, temperature, tds, turbidity;
  Reading(this.measuredAt, this.ph, this.orp, this.dissolvedOxygen, this.oxygenSaturation,
      this.temperature, this.tds, this.turbidity);

  static double? _d(dynamic v) => v == null ? null : (v as num).toDouble();

  factory Reading.fromJson(Map<String, dynamic> j) => Reading(
        DateTime.parse(j['measured_at'] as String).toLocal(),
        _d(j['ph']),
        _d(j['orp']),
        _d(j['dissolved_oxygen']),
        _d(j['oxygen_saturation']),
        _d(j['temperature']),
        _d(j['tds']),
        _d(j['turbidity']),
      );
}

/// Talks to the FastAPI server. The server URL and JWT live in the platform keystore.
class Api {
  static const _storage = FlutterSecureStorage();
  String? baseUrl;
  String? _token;

  Future<bool> loadSession() async {
    baseUrl = await _storage.read(key: 'base_url');
    _token = await _storage.read(key: 'token');
    return baseUrl != null && _token != null;
  }

  Future<void> login(String url, String username, String password) async {
    final base = url.trim().replaceAll(RegExp(r'/+$'), '');
    if (!base.startsWith('https://') && !base.startsWith('http://')) {
      throw ApiException(0, 'URL must start with https://');
    }
    final r = await http.post(
      Uri.parse('$base/api/v1/auth/login'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'username': username, 'password': password},
    ).timeout(const Duration(seconds: 60)); // Render free/starter instances can cold-start slowly
    if (r.statusCode == 401) throw UnauthorizedException();
    if (r.statusCode != 200) throw ApiException(r.statusCode, r.body);
    baseUrl = base;
    _token = (jsonDecode(r.body) as Map<String, dynamic>)['access_token'] as String;
    await _storage.write(key: 'base_url', value: baseUrl);
    await _storage.write(key: 'token', value: _token);
  }

  Future<void> logout() async {
    _token = null;
    await _storage.delete(key: 'token');
  }

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final uri = Uri.parse('$baseUrl$path');
    final headers = {
      'Authorization': 'Bearer $_token',
      if (body != null) 'Content-Type': 'application/json',
    };
    final http.Response r;
    switch (method) {
      case 'PUT':
        r = await http.put(uri, headers: headers, body: jsonEncode(body));
        break;
      default:
        r = await http.get(uri, headers: headers);
    }
    if (r.statusCode == 401) {
      await logout();
      throw UnauthorizedException();
    }
    if (r.statusCode == 404) return null;
    if (r.statusCode >= 300) throw ApiException(r.statusCode, r.body);
    return jsonDecode(r.body);
  }

  Future<List<Device>> devices() async {
    final list = await _send('GET', '/api/v1/devices') as List<dynamic>;
    return list.map((e) => Device.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<Reading?> latest(String deviceId) async {
    final j = await _send('GET', '/api/v1/devices/${Uri.encodeComponent(deviceId)}/readings/latest');
    return j == null ? null : Reading.fromJson(j as Map<String, dynamic>);
  }

  Future<List<Reading>> history(String deviceId, {int limit = 200}) async {
    final j = await _send('GET', '/api/v1/devices/${Uri.encodeComponent(deviceId)}/readings?limit=$limit');
    if (j == null) return [];
    return (j as List<dynamic>).map((e) => Reading.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<int> setSchedule(String deviceId, int perDay) async {
    final j = await _send('PUT', '/api/v1/devices/${Uri.encodeComponent(deviceId)}/schedule',
        {'frequency_count': perDay});
    return (j as Map<String, dynamic>)['frequency_count'] as int;
  }
}
