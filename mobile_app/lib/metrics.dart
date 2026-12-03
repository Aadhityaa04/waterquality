import 'package:flutter/material.dart';

import 'api.dart';
import 'theme.dart';

/// Where a reading sits relative to its healthy range.
enum Level { ok, low, high, unknown }

/// A measured quantity: label, units, formatting, icon, how to read it, and a healthy
/// range. The ranges are general-purpose defaults for fresh water; adjust them for
/// your tank or species in [metrics].
class Metric {
  final String key, label, unit;
  final int digits;
  final IconData icon;
  final double? Function(Reading) read;
  final double? min, max;

  const Metric(this.key, this.label, this.unit, this.digits, this.icon, this.read, {this.min, this.max});

  String format(double? v) => v == null ? '–' : v.toStringAsFixed(digits);
  String formatWithUnit(double? v) => v == null ? '–' : (unit.isEmpty ? format(v) : '${format(v)} $unit');

  Level level(double? v) {
    if (v == null) return Level.unknown;
    if (min != null && v < min!) return Level.low;
    if (max != null && v > max!) return Level.high;
    return Level.ok;
  }

  String get rangeText {
    if (min != null && max != null) return '${format(min)}–${format(max)} $unit'.trim();
    if (min != null) return '≥ ${format(min)} $unit'.trim();
    if (max != null) return '≤ ${format(max)} $unit'.trim();
    return 'no range set';
  }
}

final metrics = <Metric>[
  Metric('ph', 'pH', '', 2, Icons.science_outlined, (r) => r.ph, min: 6.5, max: 8.5),
  Metric('orp', 'ORP', 'mV', 0, Icons.bolt_outlined, (r) => r.orp, min: 200, max: 650),
  Metric('do', 'Dissolved oxygen', 'mg/L', 2, Icons.air, (r) => r.dissolvedOxygen, min: 5),
  Metric('sat', 'Oxygen saturation', '%', 1, Icons.bubble_chart_outlined, (r) => r.oxygenSaturation, min: 80, max: 120),
  Metric('temp', 'Temperature', '°C', 1, Icons.thermostat_outlined, (r) => r.temperature, min: 15, max: 32),
  Metric('tds', 'TDS', 'ppm', 0, Icons.grain, (r) => r.tds, max: 500),
  Metric('turb', 'Turbidity', 'NTU', 1, Icons.water_drop_outlined, (r) => r.turbidity, max: 5),
];

/// Metrics that appear in at least one of [readings] (boards without a TDS or
/// turbidity probe never send those).
List<Metric> availableMetrics(List<Reading> readings) =>
    [for (final m in metrics) if (readings.any((r) => m.read(r) != null)) m];

Color levelColor(AppPalette p, Level l) => switch (l) {
      Level.ok => p.green,
      Level.low || Level.high => p.rose,
      Level.unknown => p.inkSoft,
    };

Color levelSoftColor(AppPalette p, Level l) => switch (l) {
      Level.ok => p.greenSoft,
      Level.low || Level.high => p.roseSoft,
      Level.unknown => p.canvas,
    };

String levelText(Level l) => switch (l) {
      Level.ok => 'Normal',
      Level.low => 'Low',
      Level.high => 'High',
      Level.unknown => 'No data',
    };

/// One alert per out-of-range metric in the latest reading.
class Alert {
  final Metric metric;
  final double value;
  final Level level;
  final DateTime at;
  const Alert(this.metric, this.value, this.level, this.at);

  String get title => '${metric.label} ${level == Level.low ? 'low' : 'high'}: ${metric.formatWithUnit(value)}';
  String get detail => 'Healthy range ${metric.rangeText}';
}

List<Alert> alertsFor(Reading? latest) {
  if (latest == null) return [];
  return [
    for (final m in metrics)
      if (m.read(latest) != null && (m.level(m.read(latest)) == Level.low || m.level(m.read(latest)) == Level.high))
        Alert(m, m.read(latest)!, m.level(m.read(latest)), latest.measuredAt),
  ];
}
