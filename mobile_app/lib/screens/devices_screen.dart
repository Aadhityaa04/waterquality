import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../main.dart';
import 'device_detail_screen.dart';
import 'provision_screen.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});
  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late Future<List<Device>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<List<Device>> _load() async {
    try {
      return await api.devices();
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
      return [];
    }
  }

  Future<void> _refresh() async {
    setState(() => _future = _load());
    await _future;
  }

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('d MMM, HH:mm');
    return Scaffold(
      appBar: AppBar(
        title: const Text('My devices'),
        actions: [
          IconButton(
            tooltip: 'Sign out',
            icon: const Icon(Icons.logout),
            onPressed: () async {
              await api.logout();
              if (context.mounted) goToLogin(context);
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.bluetooth_searching),
        label: const Text('Set up a board'),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProvisionScreen())),
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<Device>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}'))]);
            }
            final devices = snap.data!;
            if (devices.isEmpty) {
              return ListView(children: const [
                Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('No devices are assigned to your account yet. '
                      'Ask the administrator to register your board (tools/provision.py).'),
                ),
              ]);
            }
            return ListView.separated(
              itemCount: devices.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final d = devices[i];
                final online = d.lastSeen != null && DateTime.now().difference(d.lastSeen!).inHours < 2;
                return ListTile(
                  leading: Icon(Icons.water_drop, color: online ? Colors.teal : Colors.grey),
                  title: Text(d.name),
                  subtitle: Text(d.lastSeen == null ? 'Never reported' : 'Last seen ${fmt.format(d.lastSeen!)}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context)
                      .push(MaterialPageRoute(builder: (_) => DeviceDetailScreen(device: d)))
                      .then((_) => _refresh()),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
