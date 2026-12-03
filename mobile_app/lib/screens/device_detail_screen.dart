import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../api.dart';
import '../main.dart';
import '../metrics.dart';
import '../theme.dart';
import '../widgets/trend_chart.dart';
import '../widgets/ui.dart';

enum _Range { day, week, all }

class DeviceDetailScreen extends StatefulWidget {
  final Device device;
  final String? initialMetric;
  const DeviceDetailScreen({super.key, required this.device, this.initialMetric});
  @override
  State<DeviceDetailScreen> createState() => _DeviceDetailScreenState();
}

class _DeviceDetailScreenState extends State<DeviceDetailScreen> {
  List<Reading> _history = [];
  bool _loading = true;
  String? _error;
  late String _metricKey = widget.initialMetric ?? metrics.first.key;
  _Range _range = _Range.day;
  late int _perDay = widget.device.frequencyCount;
  late String _name = widget.device.name;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _load(quiet: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final h = await api.history(widget.device.id,
          limit: 5000, since: DateTime.now().subtract(const Duration(days: 30)));
      if (!mounted) return;
      setState(() {
        _history = h;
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

  List<Reading> get _inRange {
    final now = DateTime.now();
    return switch (_range) {
      _Range.day => _history.where((r) => now.difference(r.measuredAt) <= const Duration(hours: 24)).toList(),
      _Range.week => _history.where((r) => now.difference(r.measuredAt) <= const Duration(days: 7)).toList(),
      _Range.all => _history,
    };
  }

  Future<void> _editSchedule() async {
    final ctrl = TextEditingController(text: '$_perDay');
    final value = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Readings per day', style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('The board picks up the change within 5 minutes.', style: Theme.of(ctx).textTheme.bodySmall),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (n, label) in const [(24, 'Hourly'), (48, 'Every 30 min'), (96, 'Every 15 min'), (288, 'Every 5 min')])
              ChoiceChip(label: Text(label), selected: _perDay == n, onSelected: (_) => Navigator.pop(ctx, n)),
          ]),
          const SizedBox(height: 16),
          TextField(
            controller: ctrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Custom (1–1440)'),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () {
                final n = int.tryParse(ctrl.text.trim());
                if (n != null && n >= 1 && n <= 1440) Navigator.pop(ctx, n);
              },
              child: const Text('Save'),
            ),
          ),
        ]),
      ),
    );
    if (value == null) return;
    try {
      final saved = await api.setSchedule(widget.device.id, value);
      setState(() => _perDay = saved);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Schedule saved')));
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _rename() async {
    final ctrl = TextEditingController(text: _name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename board'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 100,
          decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Fish tank 1'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || name.trim() == _name) return;
    try {
      final d = await api.renameDevice(widget.device.id, name.trim());
      setState(() => _name = d.name);
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this board?'),
        content: Text('$_name disappears from your account. Its readings are kept, and the board can be '
            'added again over Bluetooth (to this or another account).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: context.palette.rose),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await api.removeDevice(widget.device.id);
      if (mounted) Navigator.of(context).pop(true);
    } on UnauthorizedException {
      if (mounted) goToLogin(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  String _interval() {
    final minutes = 1440 / _perDay;
    if (minutes >= 60) return 'every ${(minutes / 60).toStringAsFixed(minutes % 60 == 0 ? 0 : 1)} h';
    return 'every ${minutes.toStringAsFixed(minutes % 1 == 0 ? 0 : 1)} min';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final shown = availableMetrics(_history);
    final m = shown.firstWhere((x) => x.key == _metricKey, orElse: () => shown.isEmpty ? metrics.first : shown.first);
    final latest = _history.isEmpty ? null : _history.first;
    final rows = _inRange;
    final values = [for (final r in rows) if (m.read(r) != null) m.read(r)!];
    final series = [for (final r in rows) if (m.read(r) != null) TrendPoint(r.measuredAt, m.read(r)!)];

    return Scaffold(
      appBar: AppBar(
        title: Text(_name),
        actions: [
          IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
          PopupMenuButton<String>(
            onSelected: (v) => v == 'rename' ? _rename() : _remove(),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Rename'))),
              PopupMenuItem(
                  value: 'remove', child: ListTile(leading: Icon(Icons.link_off_rounded), title: Text('Remove from account'))),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          children: [
            if (_loading && _history.isEmpty)
              const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())),
            if (_error != null)
              InfoCard(icon: Icons.cloud_off_outlined, title: 'Couldn\'t refresh', message: _error!, error: true),
            if (!_loading && _error == null && latest == null)
              const InfoCard(
                icon: Icons.hourglass_empty_rounded,
                title: 'No readings yet',
                message: 'Once the board is on Wi-Fi it sends its first reading at the next scheduled time.',
              ),
            if (latest != null) ...[
              SizedBox(
                height: 40,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: shown.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) => ChoiceChip(
                    avatar: Icon(shown[i].icon, size: 16, color: shown[i] == m ? p.tealStrong : p.inkSoft),
                    label: Text(shown[i].label),
                    selected: shown[i] == m,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _metricKey = shown[i].key),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              _MetricHero(metric: m, latest: latest, series: series, range: _range, onRange: (r) => setState(() => _range = r)),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _Stat('Min', values.isEmpty ? null : values.reduce((a, b) => a < b ? a : b), m)),
                const SizedBox(width: 10),
                Expanded(child: _Stat('Average', values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length, m)),
                const SizedBox(width: 10),
                Expanded(child: _Stat('Max', values.isEmpty ? null : values.reduce((a, b) => a > b ? a : b), m)),
              ]),
              const SectionTitle('Last 7 days'),
              AppCard(child: _WeekBars(history: _history, metric: m)),
            ],
            const SectionTitle('Schedule'),
            AppCard(
              onTap: _editSchedule,
              child: Row(children: [
                const IconBubble(Icons.schedule_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('$_perDay readings per day', style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text('${_interval()} · device ${widget.device.id}', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
                Text('Change', style: TextStyle(color: p.tealStrong, fontWeight: FontWeight.w600)),
              ]),
            ),
            if (rows.isNotEmpty) ...[
              const SectionTitle('Recent readings'),
              AppCard(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(children: [
                  for (final (i, r) in rows.take(20).indexed) ...[
                    if (i > 0) const Divider(indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      title: Text(m.formatWithUnit(m.read(r)), style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(DateFormat('EEE d MMM, HH:mm').format(r.measuredAt)),
                      trailing: StatusPill(levelText(m.level(m.read(r))),
                          color: levelColor(p, m.level(m.read(r))), background: levelSoftColor(p, m.level(m.read(r)))),
                    ),
                  ],
                ]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MetricHero extends StatelessWidget {
  final Metric metric;
  final Reading latest;
  final List<TrendPoint> series;
  final _Range range;
  final ValueChanged<_Range> onRange;
  const _MetricHero({required this.metric, required this.latest, required this.series, required this.range, required this.onRange});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final v = metric.read(latest);
    final level = metric.level(v);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconBubble(metric.icon, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(metric.label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: p.inkSoft)),
              Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                Text(metric.format(v), style: Theme.of(context).textTheme.headlineMedium),
                if (metric.unit.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Text(metric.unit, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: p.inkSoft)),
                ],
              ]),
            ]),
          ),
          StatusPill(levelText(level), color: levelColor(p, level), background: levelSoftColor(p, level)),
        ]),
        const SizedBox(height: 4),
        Text('Healthy range ${metric.rangeText} · ${DateFormat('HH:mm').format(latest.measuredAt)}',
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 14),
        TrendChart(points: series, digits: metric.digits, bandMin: metric.min, bandMax: metric.max),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<_Range>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: _Range.day, label: Text('24 h')),
              ButtonSegment(value: _Range.week, label: Text('7 days')),
              ButtonSegment(value: _Range.all, label: Text('All')),
            ],
            selected: {range},
            onSelectionChanged: (s) => onRange(s.first),
          ),
        ),
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final double? value;
  final Metric metric;
  const _Stat(this.label, this.value, this.metric);

  @override
  Widget build(BuildContext context) => AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 4),
          Text(metric.format(value), style: Theme.of(context).textTheme.titleLarge),
        ]),
      );
}

/// Daily averages for the last 7 days, today highlighted.
class _WeekBars extends StatelessWidget {
  final List<Reading> history;
  final Metric metric;
  const _WeekBars({required this.history, required this.metric});

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final days = [for (var i = 6; i >= 0; i--) DateTime(today.year, today.month, today.day).subtract(Duration(days: i))];
    final avgs = <double?>[];
    for (final d in days) {
      final vals = [
        for (final r in history)
          if (r.measuredAt.year == d.year && r.measuredAt.month == d.month && r.measuredAt.day == d.day && metric.read(r) != null)
            metric.read(r)!,
      ];
      avgs.add(vals.isEmpty ? null : vals.reduce((a, b) => a + b) / vals.length);
    }
    final todayAvg = avgs.last;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      BarStrip(values: avgs, labels: [for (final d in days) DateFormat('E').format(d).substring(0, 1)]),
      const SizedBox(height: 12),
      Row(children: [
        Text('Today\'s average', style: Theme.of(context).textTheme.labelMedium),
        const Spacer(),
        Text(metric.formatWithUnit(todayAvg), style: Theme.of(context).textTheme.titleMedium),
      ]),
    ]);
  }
}
