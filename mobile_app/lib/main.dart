import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'theme.dart';

/// The app's server client. Replaceable so tests and screenshots can use canned data.
Api api = Api();

/// Light / dark / follow-the-phone. Changed from the Account tab and remembered.
final themeMode = ValueNotifier<ThemeMode>(ThemeMode.system);
const _prefs = FlutterSecureStorage();

Future<void> setThemeMode(ThemeMode mode) async {
  themeMode.value = mode;
  await _prefs.write(key: 'theme_mode', value: mode.name);
}

/// The board shown on the Dashboard. Chosen on the Devices tab and remembered.
final selectedDeviceId = ValueNotifier<String?>(null);

Future<void> selectDevice(String id) async {
  selectedDeviceId.value = id;
  await _prefs.write(key: 'selected_device', value: id);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final saved = await _prefs.read(key: 'theme_mode');
  themeMode.value = ThemeMode.values.firstWhere((m) => m.name == saved, orElse: () => ThemeMode.system);
  selectedDeviceId.value = await _prefs.read(key: 'selected_device');
  final loggedIn = await api.loadSession();
  runApp(WaterQualityApp(loggedIn: loggedIn));
}

class WaterQualityApp extends StatelessWidget {
  final bool loggedIn;
  const WaterQualityApp({super.key, required this.loggedIn});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'Water Quality',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: mode,
        home: loggedIn ? const HomeShell() : const LoginScreen(),
      ),
    );
  }
}

/// Sends the user back to the login screen (token expired or rejected).
void goToLogin(BuildContext context) {
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const LoginScreen()),
    (_) => false,
  );
}
