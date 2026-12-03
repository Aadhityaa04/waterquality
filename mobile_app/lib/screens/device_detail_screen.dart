import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../main.dart';

class DeviceDetailScreen extends StatefulWidget {
  final Device device;
  const DeviceDetailScreen({super.key, required this.device});
  @override
  State<DeviceDetailScreen> createState() => _DeviceDetailScreenState();
}

class _DeviceDetailScreenState extends State<DeviceDetailScreen> {
  late Future<(Reading?, List<Reading>)> _future;
  late int _perDay = widget.device.frequencyCount;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<(Reading?, List<Reading>)> _load() async {
    try {
      final latest = await api.latest(widget.device.id);
      final history = await api.history(widget.device.id, limit: 100);
      return (latest, history);
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
      return (null, <Reading>[]);
    }
  }

  Future<void> _editSchedule() async {
    final ctrl = TextEditingController(text: '$_perDay');
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Readings per day'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(helperText: '1 to 1440 (1440 = every minute)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final n = int.tryParse(ctrl.text);
              if (n != null && n >= 1 && n <= 1440) Navigator.pop(ctx, n);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null) return;
    try {
      final saved = await api.setSchedule(widget.device.id, value);
      setState(() => _perDay = saved);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved. The board picks it up within 5 minutes.')),
        );
      }
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('d MMM yyyy, HH:mm');
    return Scaffold(
      appBar: AppBar(title: Text(widget.device.name)),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => _future = _load());
          await _future;
        },
        child: FutureBuilder<(Reading?, List<Reading>)>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}'))]);
            }
            final (latest, history) = snap.data!;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.schedule),
                  title: Text('$_perDay readings per day'),
                  subtitle: Text('Device id ${widget.device.id}'),
                  trailing: TextButton(onPressed: _editSchedule, child: const Text('Change')),
                ),
                const SizedBox(height: 8),
                if (latest == null)
                  const Text('No readings yet.')
                else ...[
                  Text('Latest - ${fmt.format(latest.measuredAt)}', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    _Tile('pH', latest.ph, ''),
                    _Tile('ORP', latest.orp, 'mV', digits: 0),
                    _Tile('Dissolved O2', latest.dissolvedOxygen, 'mg/L'),
                    _Tile('O2 saturation', latest.oxygenSaturation, '%', digits: 1),
                    _Tile('Temperature', latest.temperature, '°C', digits: 1),
                    if (latest.tds != null) _Tile('TDS', latest.tds, 'ppm', digits: 0),
                    if (latest.turbidity != null) _Tile('Turbidity', latest.turbidity, 'NTU', digits: 1),
                  ]),
                ],
                const SizedBox(height: 24),
                Text('History', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columnSpacing: 16,
                    columns: const [
                      DataColumn(label: Text('Time')),
                      DataColumn(label: Text('pH'), numeric: true),
                      DataColumn(label: Text('ORP'), numeric: true),
                      DataColumn(label: Text('DO'), numeric: true),
                      DataColumn(label: Text('°C'), numeric: true),
                    ],
                    rows: [
                      for (final r in history)
                        DataRow(cells: [
                          DataCell(Text(DateFormat('d/M HH:mm').format(r.measuredAt))),
                          DataCell(Text(_f(r.ph, 2))),
                          DataCell(Text(_f(r.orp, 0))),
                          DataCell(Text(_f(r.dissolvedOxygen, 2))),
                          DataCell(Text(_f(r.temperature, 1))),
                        ]),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

String _f(double? v, int digits) => v == null ? '-' : v.toStringAsFixed(digits);

class _Tile extends StatelessWidget {
  final String label;
  final double? value;
  final String unit;
  final int digits;
  const _Tile(this.label, this.value, this.unit, {this.digits = 2});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 160,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 4),
            Text('${_f(value, digits)} $unit', style: Theme.of(context).textTheme.headlineSmall),
          ]),
        ),
      ),
    );
  }
}
