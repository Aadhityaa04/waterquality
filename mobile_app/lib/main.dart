import 'package:flutter/material.dart';

import 'api.dart';
import 'screens/devices_screen.dart';
import 'screens/login_screen.dart';

final api = Api();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final loggedIn = await api.loadSession();
  runApp(WaterQualityApp(loggedIn: loggedIn));
}

class WaterQualityApp extends StatelessWidget {
  final bool loggedIn;
  const WaterQualityApp({super.key, required this.loggedIn});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Water Quality',
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      home: loggedIn ? const DevicesScreen() : const LoginScreen(),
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
