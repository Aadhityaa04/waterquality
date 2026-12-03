import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../api.dart';
import '../main.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'device_detail_screen.dart';
import 'provision_screen.dart';

/// Devices tab: every board on the account, plus Bluetooth setup for new ones.
class DevicesScreen extends StatefulWidget {
  /// Called after the user picks a board to show on the Dashboard.
  final VoidCallback onDeviceSelected;
  const DevicesScreen({super.key, required this.onDeviceSelected});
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
    final p = context.palette;
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<Device>>(
          future: _future,
          builder: (context, snap) {
            final children = <Widget>[
              AppCard(
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => const ProvisionScreen()))
                    .then((_) => _refresh()),
                child: Row(children: [
                  const IconBubble(Icons.bluetooth_searching_rounded, size: 46),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Add a board', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text('Pair over Bluetooth and connect it to Wi-Fi', style: Theme.of(context).textTheme.bodySmall),
                    ]),
                  ),
                  Icon(Icons.add_circle_rounded, color: p.teal, size: 28),
                ]),
              ),
              const SectionTitle('Your boards'),
            ];

            if (snap.connectionState != ConnectionState.done) {
              children.add(const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())));
            } else if (snap.hasError) {
              children.add(InfoCard(
                icon: Icons.cloud_off_outlined,
                title: 'Can\'t load boards',
                message: '${snap.error}',
                error: true,
                action: FilledButton(onPressed: _refresh, child: const Text('Try again')),
              ));
            } else if (snap.data!.isEmpty) {
              children.add(const InfoCard(
                icon: Icons.sensors_off_outlined,
                title: 'No boards on your account',
                message: 'A board appears here once the administrator registers it to you (tools/provision.py).',
              ));
            } else {
              for (final d in snap.data!) {
                children
                  ..add(ValueListenableBuilder<String?>(
                    valueListenable: selectedDeviceId,
                    builder: (context, selected, _) => _DeviceTile(
                      device: d,
                      selected: selected == d.id || (selected == null && d == snap.data!.first),
                      onSelect: () async {
                        await selectDevice(d.id);
                        widget.onDeviceSelected();
                      },
                      onDetails: () => Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => DeviceDetailScreen(device: d)))
                          .then((_) => _refresh()),
                    ),
                  ))
                  ..add(const SizedBox(height: 12));
              }
            }
            return ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 28), children: children);
          },
        ),
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  final Device device;
  final bool selected;
  final VoidCallback onSelect, onDetails;
  const _DeviceTile({required this.device, required this.selected, required this.onSelect, required this.onDetails});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final online = device.isOnline;
    final seen = device.lastSeen == null ? 'Never reported' : 'Last seen ${DateFormat('d MMM, HH:mm').format(device.lastSeen!)}';
    return AppCard(
      onTap: onSelect,
      border: selected ? Border.all(color: p.teal, width: 1.5) : null,
      child: Row(children: [
        IconBubble(Icons.water_rounded,
            size: 46, color: online ? p.teal : p.inkSoft, background: online ? p.tealSoft : p.canvas),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(device.name,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis),
              ),
              if (selected) ...[const SizedBox(width: 6), Icon(Icons.check_circle_rounded, color: p.teal, size: 16)],
            ]),
            const SizedBox(height: 2),
            Text(seen, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 6),
            Row(children: [
              StatusPill(online ? 'Online' : 'Offline',
                  color: online ? p.green : p.inkSoft, background: online ? p.greenSoft : p.canvas),
              const SizedBox(width: 6),
              StatusPill('${device.frequencyCount}/day', color: p.tealStrong, background: p.tealSoft),
            ]),
          ]),
        ),
        IconButton(
          tooltip: 'Details',
          onPressed: onDetails,
          icon: Icon(Icons.chevron_right_rounded, color: p.inkSoft),
        ),
      ]),
    );
  }
}
