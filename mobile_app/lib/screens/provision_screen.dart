import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

// Must match WaterQualityMonitorV2.ino
final svcUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f53455256');
final ssidUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f53534944');
final passUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f50415353');
final cmdUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f434d4400');
final statusUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f53544154');
final infoUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f494e464f');

const namePrefix = 'WQ-Setup-';

/// First-boot setup: find a board advertising "WQ-Setup-xxxxxxxx", pair with the PIN
/// printed on its label, send the Wi-Fi name + password, and watch it test the network.
class ProvisionScreen extends StatefulWidget {
  const ProvisionScreen({super.key});
  @override
  State<ProvisionScreen> createState() => _ProvisionScreenState();
}

class _ProvisionScreenState extends State<ProvisionScreen> {
  final Map<DeviceIdentifier, ScanResult> _found = {};
  StreamSubscription<List<ScanResult>>? _scanSub;
  bool _scanning = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    FlutterBluePlus.stopScan();
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() {
      _found.clear();
      _error = null;
    });
    try {
      if (await FlutterBluePlus.isSupported == false) {
        setState(() => _error = 'This phone does not support Bluetooth LE.');
        return;
      }
      if (Platform.isAndroid) await FlutterBluePlus.turnOn();
      await FlutterBluePlus.adapterState.where((s) => s == BluetoothAdapterState.on).first
          .timeout(const Duration(seconds: 10));
      _scanSub?.cancel();
      _scanSub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          if (r.advertisementData.advName.startsWith(namePrefix)) _found[r.device.remoteId] = r;
        }
        if (mounted) setState(() {});
      });
      setState(() => _scanning = true);
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12));
      await FlutterBluePlus.isScanning.where((s) => !s).first;
    } catch (e) {
      setState(() => _error = 'Bluetooth error: $e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final boards = _found.values.toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Set up a board')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Power the board. A new board (or one whose BOOT button was held for 3 seconds '
              'at power-up) waits in setup mode and appears below.'),
          const SizedBox(height: 16),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_scanning) const LinearProgressIndicator(),
          for (final r in boards)
            ListTile(
              leading: const Icon(Icons.memory),
              title: Text(r.advertisementData.advName),
              subtitle: Text('Signal ${r.rssi} dBm'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await FlutterBluePlus.stopScan();
                if (!context.mounted) return;
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => _WifiForm(device: r.device)));
              },
            ),
          if (!_scanning && boards.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No boards found.')),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _scanning ? null : _scan,
            icon: const Icon(Icons.refresh),
            label: const Text('Scan again'),
          ),
        ],
      ),
    );
  }
}

class _WifiForm extends StatefulWidget {
  final BluetoothDevice device;
  const _WifiForm({required this.device});
  @override
  State<_WifiForm> createState() => _WifiFormState();
}

class _WifiFormState extends State<_WifiForm> {
  final _ssid = TextEditingController();
  final _pass = TextEditingController();
  String _status = 'Not connected';
  String? _deviceId;
  bool _busy = false;
  bool _done = false;
  StreamSubscription<List<int>>? _statusSub;

  @override
  void dispose() {
    _statusSub?.cancel();
    widget.device.disconnect();
    super.dispose();
  }

  void _set(String s) {
    if (mounted) setState(() => _status = s);
  }

  Future<void> _send() async {
    if (_ssid.text.isEmpty) {
      _set('Enter the Wi-Fi name');
      return;
    }
    setState(() => _busy = true);
    final dev = widget.device;
    try {
      _set('Connecting…');
      await dev.connect(timeout: const Duration(seconds: 15));
      // The board's characteristics need an encrypted link. Android shows the system
      // pairing dialog here; enter the 6-digit PIN from the board's label. iOS asks
      // automatically on the first encrypted write.
      if (Platform.isAndroid) {
        _set('Pairing - enter the PIN from the board label');
        await dev.createBond(timeout: 60);
      }
      _set('Reading services…');
      final services = await dev.discoverServices();
      final svc = services.firstWhere((s) => s.uuid == svcUuid,
          orElse: () => throw Exception('This is not a water-quality board'));
      BluetoothCharacteristic ch(Guid id) => svc.characteristics.firstWhere((c) => c.uuid == id);

      final info = await ch(infoUuid).read();
      try {
        _deviceId = (jsonDecode(utf8.decode(info)) as Map<String, dynamic>)['device_id'] as String?;
      } catch (_) {}

      final statusC = ch(statusUuid);
      await statusC.setNotifyValue(true);
      final result = Completer<String>();
      _statusSub = statusC.onValueReceived.listen((v) {
        final s = utf8.decode(v);
        _set(_describe(s));
        if ((s == 'OK' || s.startsWith('FAIL')) && !result.isCompleted) result.complete(s);
      });

      _set('Sending Wi-Fi details…');
      await ch(ssidUuid).write(utf8.encode(_ssid.text), withoutResponse: false);
      await ch(passUuid).write(utf8.encode(_pass.text), withoutResponse: false);
      await ch(cmdUuid).write(utf8.encode('SAVE'), withoutResponse: false);

      // Board tries the network for up to 20 s, then reports OK (and reboots) or FAIL.
      final outcome = await result.future.timeout(const Duration(seconds: 40), onTimeout: () => 'TIMEOUT');
      if (outcome == 'OK') {
        setState(() => _done = true);
        _set('Done. The board saved the Wi-Fi details and is restarting. '
            '${_deviceId != null ? 'It will appear as $_deviceId once it reports.' : ''}');
      } else if (outcome == 'TIMEOUT') {
        _set('No answer from the board. Check it is still in setup mode and try again.');
      }
    } catch (e) {
      _set('Failed: $e');
    } finally {
      _statusSub?.cancel();
      _statusSub = null;
      if (!_done) await dev.disconnect();
      if (mounted) setState(() => _busy = false);
    }
  }

  String _describe(String s) {
    switch (s) {
      case 'READY':
        return 'Board ready';
      case 'TESTING':
        return 'Board is trying to join the Wi-Fi…';
      case 'OK':
        return 'Connected!';
      case 'FAIL:no ssid':
        return 'Board did not receive the Wi-Fi name. Try again.';
      case 'FAIL:wifi':
        return 'Board could not join that Wi-Fi. Check the name and password (2.4 GHz only).';
      default:
        return s;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.device.advName.isEmpty ? 'Board' : widget.device.advName)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _ssid,
            enabled: !_busy && !_done,
            decoration: const InputDecoration(labelText: 'Wi-Fi name (SSID)', helperText: 'ESP32 supports 2.4 GHz only'),
            autocorrect: false,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pass,
            enabled: !_busy && !_done,
            decoration: const InputDecoration(labelText: 'Wi-Fi password'),
            obscureText: true,
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy || _done ? null : _send,
            child: const Text('Send to board'),
          ),
          const SizedBox(height: 16),
          if (_busy) const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(_status),
          if (_done) ...[
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst),
              child: const Text('Back to my devices'),
            ),
          ],
        ],
      ),
    );
  }
}
