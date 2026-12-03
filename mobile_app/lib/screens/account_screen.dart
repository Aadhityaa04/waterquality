import 'package:flutter/material.dart';

import '../main.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'provision_screen.dart';

/// Account tab: who is signed in, appearance, board setup, sign out.
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final host = Uri.tryParse(api.baseUrl ?? '')?.host ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          AppCard(
            padding: const EdgeInsets.all(18),
            child: Row(children: [
              Avatar(api.username, size: 56),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(api.username ?? 'Signed in', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 2),
                  Text(host, style: Theme.of(context).textTheme.bodySmall, overflow: TextOverflow.ellipsis),
                ]),
              ),
            ]),
          ),
          const SectionTitle('Appearance'),
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const IconBubble(Icons.palette_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Theme', style: TextStyle(fontWeight: FontWeight.w600)),
                    Text('System follows your phone\'s setting', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
              ]),
              const SizedBox(height: 14),
              ValueListenableBuilder<ThemeMode>(
                valueListenable: themeMode,
                builder: (_, mode, __) => SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto_outlined), label: Text('System')),
                      ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_outlined), label: Text('Light')),
                      ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_outlined), label: Text('Dark')),
                    ],
                    selected: {mode},
                    onSelectionChanged: (s) => setThemeMode(s.first),
                  ),
                ),
              ),
            ]),
          ),
          const SectionTitle('Boards'),
          AppCard(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProvisionScreen())),
            child: Row(children: [
              const IconBubble(Icons.bluetooth_searching_rounded),
              const SizedBox(width: 12),
              const Expanded(child: Text('Add a board', style: TextStyle(fontWeight: FontWeight.w600))),
              Icon(Icons.chevron_right_rounded, color: p.inkSoft),
            ]),
          ),
          const SizedBox(height: 28),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: p.rose, side: BorderSide(color: p.roseSoft, width: 1.5)),
            onPressed: () async {
              await api.logout();
              if (context.mounted) goToLogin(context);
            },
            icon: const Icon(Icons.logout_rounded),
            label: const Text('Sign out'),
          ),
        ],
      ),
    );
  }
}
