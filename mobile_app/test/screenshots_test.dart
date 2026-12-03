// Renders the main screens with sample data, in light and dark mode, to PNG files under
// test/screenshots/. Not part of the normal test run:
//   flutter test test/screenshots_test.dart --update-goldens --dart-define=SCREENSHOTS=true
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:water_quality_app/api.dart';
import 'package:water_quality_app/main.dart' as app;
import 'package:water_quality_app/screens/account_screen.dart';
import 'package:water_quality_app/screens/device_detail_screen.dart';
import 'package:water_quality_app/screens/home_shell.dart';
import 'package:water_quality_app/screens/login_screen.dart';
import 'package:water_quality_app/theme.dart';

const enabled = bool.fromEnvironment('SCREENSHOTS');

/// Sample data: one board reporting hourly for 4 days; the latest pH is slightly high.
http.Client sampleServer() {
  final now = DateTime.now().toUtc();
  final rnd = math.Random(7);
  final readings = [
    for (var i = 0; i < 96; i++)
      {
        'id': 96 - i,
        'measured_at': now.subtract(Duration(hours: i)).toIso8601String(),
        'received_at': now.subtract(Duration(hours: i)).toIso8601String(),
        'ph': double.parse((i == 0 ? 8.72 : 7.4 + 0.35 * math.sin(i / 4) + rnd.nextDouble() * 0.1).toStringAsFixed(2)),
        'orp': (420 + 40 * math.sin(i / 6) + rnd.nextInt(10)).toDouble(),
        'dissolved_oxygen': double.parse((6.8 + 0.8 * math.cos(i / 5) + rnd.nextDouble() * 0.2).toStringAsFixed(2)),
        'oxygen_saturation': double.parse((88 + 6 * math.cos(i / 5)).toStringAsFixed(1)),
        'temperature': double.parse((27 + 1.5 * math.sin(i / 8)).toStringAsFixed(1)),
        'tds': null,
        'turbidity': null,
        'transmission_index': i % 24,
      },
  ];
  return MockClient((req) async {
    final path = req.url.path;
    if (path == '/api/v1/devices') {
      return http.Response(jsonEncode([
        {'id': 'wq-3f9a1c2b', 'name': 'Fish tank 1', 'frequency_count': 24, 'last_seen': now.toIso8601String()},
        {'id': 'wq-71bd04e9', 'name': 'Pond', 'frequency_count': 48, 'last_seen': now.subtract(const Duration(days: 2)).toIso8601String()},
      ]), 200, headers: {'content-type': 'application/json; charset=utf-8'});
    }
    if (path.endsWith('/readings')) {
      final limit = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 100;
      return http.Response(jsonEncode(readings.take(limit).toList()), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    return http.Response('{"detail":"Not found"}', 404);
  });
}

Future<void> loadFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['USERPROFILE']}/dev/flutter';
  final dir = Directory('$root/bin/cache/artifacts/material_fonts');
  final roboto = FontLoader('Roboto');
  bool isRoboto(File f) {
    final name = f.uri.pathSegments.last.toLowerCase();
    return name.startsWith('roboto-') && name.endsWith('.ttf');
  }

  for (final f in dir.listSync().whereType<File>().where(isRoboto)) {
    roboto.addFont(Future.value(ByteData.view(f.readAsBytesSync().buffer)));
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.view(File('${dir.path}/MaterialIcons-Regular.otf').readAsBytesSync().buffer)));
  await icons.load();
}

Future<void> shoot(WidgetTester tester, Widget screen, Brightness b, String name) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.light),
    darkTheme: buildTheme(Brightness.dark),
    themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    home: screen,
  ));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('screenshots/${name}_${b.name}.png'));
  await tester.pumpWidget(const SizedBox());   // dispose screens and their refresh timers
}

void main() {
  setUpAll(() async {
    if (!enabled) return;
    await loadFonts();
    app.api = Api(client: sampleServer())
      ..baseUrl = 'https://waterquality-api-hr8d.onrender.com'
      ..username = 'aadhi';
  });

  for (final b in Brightness.values) {
    testWidgets('dashboard ${b.name}', (t) => shoot(t, const HomeShell(), b, 'dashboard'), skip: !enabled);
    testWidgets('detail ${b.name}', (t) async {
      final dev = (await app.api.devices()).first;
      await shoot(t, DeviceDetailScreen(device: dev, initialMetric: 'ph'), b, 'detail');
    }, skip: !enabled);
    testWidgets('account ${b.name}', (t) => shoot(t, const AccountScreen(), b, 'account'), skip: !enabled);
    testWidgets('login ${b.name}', (t) => shoot(t, const LoginScreen(), b, 'login'), skip: !enabled);
  }
}
