import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../api.dart';
import '../main.dart';
import '../metrics.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'device_detail_screen.dart';
import 'provision_screen.dart';

/// Home tab: the selected board's latest values at a glance.
class DashboardScreen extends StatefulWidget {
  final VoidCallback onOpenDevices;
  const DashboardScreen({super.key, required this.onOpenDevices});
  @override
  State<DashboardScreen> createState() => DashboardScreenState();
}

class DashboardScreenState extends State<DashboardScreen> {
  List<Device> _devices = [];
  Device? _device;
  List<Reading> _history = [];
  bool _loading = true;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    reload();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => reload(quiet: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> reload({bool quiet = false}) async {
    if (!quiet && mounted) setState(() => _loading = true);
    try {
      final devices = await api.devices();
      Device? device;
      if (devices.isNotEmpty) {
        device = devices.firstWhere((d) => d.id == selectedDeviceId.value, orElse: () => devices.first);
      }
      final history = device == null ? <Reading>[] : await api.history(device.id, limit: 300);
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _device = device;
        _history = history;
        _error = null;
      });
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
    } catch (e) {
      if (mounted && !quiet) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _openDetail([Metric? metric]) {
    final d = _device;
    if (d == null) return;
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => DeviceDetailScreen(device: d, initialMetric: metric?.key)))
        .then((_) => reload(quiet: true));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final latest = _history.isEmpty ? null : _history.first;
    final alerts = alertsFor(latest);
    final shown = latest == null ? <Metric>[] : availableMetrics(_history);

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: reload,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          children: [
            _Header(username: api.username, alertCount: alerts.length),
            const SizedBox(height: 18),
            if (_loading && _devices.isEmpty && _error == null)
              const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
            else if (_error != null && _devices.isEmpty)
              InfoCard(
                icon: Icons.cloud_off_outlined,
                title: 'Can\'t reach the server',
                message: _error!,
                error: true,
                action: FilledButton(onPressed: reload, child: const Text('Try again')),
              )
            else if (_device == null)
              InfoCard(
                icon: Icons.sensors_outlined,
                title: 'No boards yet',
                message: 'Boards registered to your account appear here. Add a board over Bluetooth to get it online.',
                action: FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProvisionScreen())),
                  icon: const Icon(Icons.bluetooth_searching),
                  label: const Text('Add a board'),
                ),
              )
            else ...[
              _DeviceCard(device: _device!, latest: latest, deviceCount: _devices.length, onTap: widget.onOpenDevices),
              if (latest != null) ...[
                const SizedBox(height: 14),
                if (alerts.isEmpty) _AllGoodCard(at: latest.measuredAt) else _AlertsCard(alerts: alerts, onTap: _openDetail),
              ],
              SectionTitle('My metrics', action: latest == null ? null : 'Details', onAction: _openDetail),
              if (latest == null)
                const InfoCard(
                  icon: Icons.hourglass_empty_rounded,
                  title: 'Waiting for the first reading',
                  message: 'Once the board is on Wi-Fi it sends readings at its scheduled times.',
                )
              else
                GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.15,
                  children: [for (final m in shown) _MetricTile(metric: m, reading: latest, onTap: () => _openDetail(m))],
                ),
            ],
            if (_error != null && _devices.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('Last refresh failed: $_error', style: TextStyle(color: p.rose, fontSize: 12)),
              ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final String? username;
  final int alertCount;
  const _Header({required this.username, required this.alertCount});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final hour = DateTime.now().hour;
    final greeting = hour < 12 ? 'Good morning' : (hour < 17 ? 'Good afternoon' : 'Good evening');
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$greeting${username == null ? '' : ', $username'}', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: p.inkSoft)),
          const SizedBox(height: 2),
          Text('Water health', style: Theme.of(context).textTheme.headlineMedium),
        ]),
      ),
      Stack(clipBehavior: Clip.none, children: [
        IconBubble(Icons.notifications_none_rounded, background: p.card, color: p.ink, size: 44),
        if (alertCount > 0)
          Positioned(
            right: -2,
            top: -2,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(color: p.rose, shape: BoxShape.circle, border: Border.all(color: p.canvas, width: 2)),
              child: Text('$alertCount', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700)),
            ),
          ),
      ]),
      const SizedBox(width: 10),
      Avatar(username, size: 44),
    ]);
  }
}

class _DeviceCard extends StatelessWidget {
  final Device device;
  final Reading? latest;
  final int deviceCount;
  final VoidCallback onTap;
  const _DeviceCard({required this.device, required this.latest, required this.deviceCount, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final online = device.isOnline;
    final updated = latest == null ? 'No readings yet' : 'Updated ${_ago(latest!.measuredAt)}';
    return Container(
      decoration: BoxDecoration(gradient: p.headerGradient, borderRadius: BorderRadius.circular(cardRadius), boxShadow: p.cardShadow),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(cardRadius),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(children: [
              IconBubble(Icons.water_rounded, size: 48, color: Colors.white, background: Colors.white.withValues(alpha: 0.25)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(device.name, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(updated, style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 13)),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                StatusPill(online ? 'Online' : 'Offline',
                    color: online ? p.green : p.inkSoft, background: online ? p.greenSoft : p.card),
                if (deviceCount > 1) ...[
                  const SizedBox(height: 8),
                  Text('Switch ›', style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12, fontWeight: FontWeight.w600)),
                ],
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

class _AllGoodCard extends StatelessWidget {
  final DateTime at;
  const _AllGoodCard({required this.at});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      child: Row(children: [
        IconBubble(Icons.verified_outlined, color: p.green, background: p.greenSoft),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('All readings in range', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text('Latest check ${DateFormat('HH:mm').format(at)}', style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
      ]),
    );
  }
}

class _AlertsCard extends StatelessWidget {
  final List<Alert> alerts;
  final void Function(Metric) onTap;
  const _AlertsCard({required this.alerts, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.favorite_rounded, color: p.rose, size: 16),
          const SizedBox(width: 6),
          Expanded(child: Text('Needs attention', style: Theme.of(context).textTheme.labelLarge?.copyWith(color: p.inkSoft))),
          StatusPill('${alerts.length}', color: Colors.white, background: p.rose),
        ]),
        const SizedBox(height: 6),
        for (final a in alerts)
          InkWell(
            onTap: () => onTap(a.metric),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                IconBubble(a.level == Level.low ? Icons.south_rounded : Icons.north_rounded,
                    size: 34, color: p.rose, background: p.roseSoft),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text('${a.detail} · ${DateFormat('HH:mm').format(a.at)}', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
                Icon(Icons.chevron_right_rounded, color: p.inkSoft),
              ]),
            ),
          ),
      ]),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final Metric metric;
  final Reading reading;
  final VoidCallback onTap;
  const _MetricTile({required this.metric, required this.reading, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final v = metric.read(reading);
    final level = metric.level(v);
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          IconBubble(metric.icon, size: 36),
          const Spacer(),
          StatusPill(levelText(level), color: levelColor(p, level), background: levelSoftColor(p, level)),
        ]),
        const Spacer(),
        Text(metric.label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 2),
        Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
          Flexible(
            child: Text(metric.format(v),
                style: Theme.of(context).textTheme.headlineSmall, overflow: TextOverflow.ellipsis),
          ),
          if (metric.unit.isNotEmpty) ...[
            const SizedBox(width: 4),
            Text(metric.unit, style: Theme.of(context).textTheme.bodySmall),
          ],
        ]),
      ]),
    );
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return DateFormat('d MMM, HH:mm').format(t);
}
