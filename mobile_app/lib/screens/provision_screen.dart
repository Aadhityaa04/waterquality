import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../api.dart';
import '../main.dart';
import '../theme.dart';
import '../widgets/ui.dart';

// Must match WaterQualityMonitorV2.ino
final svcUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f53455256');
final ssidUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f53534944');
final passUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f50415353');
final cmdUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f434d4400');
final statusUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f53544154');
final infoUuid = Guid('5f6d4f53-5f43-4f4e-4649-475f494e464f');

const namePrefix = 'WQ-Setup-';

/// Add a board: find one advertising "WQ-Setup-xxxxxxxx", pair with the PIN printed on
/// its label, add it to this account with the claim code it shares over the encrypted
/// link, send the Wi-Fi name + password, and watch it test the network.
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
      appBar: AppBar(title: const Text('Add a board')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          AppCard(
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const IconBubble(Icons.power_settings_new_rounded),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Power the board. A new board, or one whose BOOT button was held for 3 seconds at power-up, '
                  'waits in setup mode and appears below.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ]),
          ),
          SectionTitle(_scanning ? 'Searching…' : 'Boards nearby'),
          if (_error != null) ...[
            InfoCard(icon: Icons.bluetooth_disabled_rounded, title: 'Bluetooth problem', message: _error!, error: true),
            const SizedBox(height: 12),
          ],
          if (_scanning) const Padding(padding: EdgeInsets.only(bottom: 12), child: LinearProgressIndicator()),
          for (final r in boards) ...[
            AppCard(
              onTap: () async {
                await FlutterBluePlus.stopScan();
                if (!context.mounted) return;
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => _AddBoardForm(device: r.device)));
              },
              child: Row(children: [
                const IconBubble(Icons.memory_rounded, size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r.advertisementData.advName, style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text('Signal ${r.rssi} dBm', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
                Icon(Icons.chevron_right_rounded, color: context.palette.inkSoft),
              ]),
            ),
            const SizedBox(height: 10),
          ],
          if (!_scanning && boards.isEmpty && _error == null)
            const InfoCard(
              icon: Icons.bluetooth_searching_rounded,
              title: 'No boards found',
              message: 'Keep the phone within a few metres of the board and make sure it is in setup mode.',
            ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _scanning ? null : _scan,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Scan again'),
          ),
        ],
      ),
    );
  }
}

class _AddBoardForm extends StatefulWidget {
  final BluetoothDevice device;
  const _AddBoardForm({required this.device});
  @override
  State<_AddBoardForm> createState() => _AddBoardFormState();
}

enum _Step { pair, claim, wifi, done }

class _AddBoardFormState extends State<_AddBoardForm> {
  final _name = TextEditingController();
  final _ssid = TextEditingController();
  final _pass = TextEditingController();
  String _status = 'Fill in the details, then tap Add board. You will be asked for the 6-digit PIN on the board label.';
  _Step? _step;          // the step in progress, null when idle
  bool _claimed = false;
  bool _failed = false;
  bool _showPass = false;
  String? _deviceId;
  StreamSubscription<List<int>>? _statusSub;

  bool get _busy => _step != null && _step != _Step.done;
  bool get _done => _step == _Step.done;

  @override
  void dispose() {
    _statusSub?.cancel();
    widget.device.disconnect();
    super.dispose();
  }

  void _set(String s, {bool failed = false}) {
    if (!mounted) return;
    setState(() {
      _status = s;
      _failed = failed;
    });
  }

  Future<void> _run() async {
    if (_ssid.text.isEmpty) {
      _set('Enter the Wi-Fi name', failed: true);
      return;
    }
    final dev = widget.device;
    try {
      setState(() => _step = _Step.pair);
      _set('Connecting to the board…');
      await dev.connect(timeout: const Duration(seconds: 15));
      // The board's characteristics need an encrypted link. Android shows the system
      // pairing dialog here; enter the 6-digit PIN from the board's label. iOS asks
      // automatically on the first encrypted read.
      if (Platform.isAndroid) {
        _set('Pairing - enter the PIN from the board label');
        try {
          await dev.createBond(timeout: 60);
        } catch (e) {
          // Already paired from an earlier attempt is fine; a wrong PIN surfaces on the
          // encrypted read below.
          debugPrint('createBond: $e');
        }
      }
      final services = await dev.discoverServices();
      final svc = services.firstWhere((s) => s.uuid == svcUuid,
          orElse: () => throw _Failure('This is not a water-quality board.'));
      BluetoothCharacteristic ch(Guid id) => svc.characteristics.firstWhere((c) => c.uuid == id);

      Map<String, dynamic> info;
      try {
        info = jsonDecode(utf8.decode(await ch(infoUuid).read())) as Map<String, dynamic>;
      } catch (_) {
        throw _Failure('Pairing failed. Check the PIN on the board label and try again '
            '(if it keeps failing, forget "${dev.advName}" in the phone\'s Bluetooth settings).');
      }
      _deviceId = info['device_id'] as String?;
      final claimCode = info['claim_code'] as String?;
      if (_deviceId == null || claimCode == null) {
        throw _Failure('This board runs older firmware without account pairing. Re-flash it with the latest firmware.');
      }

      // Add it to this account before it goes online, so its first reading is already yours.
      if (!_claimed) {
        setState(() => _step = _Step.claim);
        _set('Adding $_deviceId to your account…');
        try {
          await api.claimDevice(_deviceId!, claimCode, name: _name.text.trim());
          _claimed = true;
        } on UnauthorizedException {
          if (mounted) goToLogin(context);
          return;
        } on ApiException catch (e) {
          throw _Failure(e.status == 409
              ? 'This board already belongs to another account. Its owner has to remove it first.'
              : 'Could not add the board: ${e.message}');
        }
      }

      setState(() => _step = _Step.wifi);
      final statusC = ch(statusUuid);
      await statusC.setNotifyValue(true);
      final result = Completer<String>();
      _statusSub = statusC.onValueReceived.listen((v) {
        final s = utf8.decode(v);
        if (s == 'TESTING') _set('The board is trying to join the Wi-Fi…');
        if ((s == 'OK' || s.startsWith('FAIL')) && !result.isCompleted) result.complete(s);
      });

      _set('Sending Wi-Fi details…');
      await ch(ssidUuid).write(utf8.encode(_ssid.text), withoutResponse: false);
      await ch(passUuid).write(utf8.encode(_pass.text), withoutResponse: false);
      await ch(cmdUuid).write(utf8.encode('SAVE'), withoutResponse: false);

      // The board tries the network for up to 20 s, then reports OK (and restarts) or FAIL.
      final outcome = await result.future.timeout(const Duration(seconds: 40), onTimeout: () => 'TIMEOUT');
      switch (outcome) {
        case 'OK':
          setState(() => _step = _Step.done);
          _set('All set. The board joined your Wi-Fi and is restarting; its first reading arrives '
              'at the next scheduled time (hourly by default).');
        case 'FAIL:wifi':
          throw _Failure('The board could not join that Wi-Fi. Check the name and password '
              '(2.4 GHz networks only), then tap Try again.');
        case 'FAIL:no ssid':
          throw _Failure('The board did not receive the Wi-Fi name. Tap Try again.');
        default:
          throw _Failure('No answer from the board. Check it is still in setup mode, then tap Try again.');
      }
    } on _Failure catch (f) {
      _set(f.message, failed: true);
    } catch (e) {
      _set('Something went wrong: $e', failed: true);
    } finally {
      _statusSub?.cancel();
      _statusSub = null;
      if (!_done) {
        await dev.disconnect();
        if (mounted) setState(() => _step = null);
      }
    }
  }

  Widget _stepRow(String label, _Step step) {
    final p = context.palette;
    final order = _Step.values.indexOf(step);
    final current = _step == null ? -1 : _Step.values.indexOf(_step!);
    final complete = _done || current > order || (step == _Step.claim && _claimed && current != order);
    final active = _step == step && !_done;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        SizedBox(
          width: 28,
          height: 28,
          child: complete
              ? Icon(Icons.check_circle_rounded, color: p.green)
              : active
                  ? const Padding(padding: EdgeInsets.all(4), child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Icon(Icons.radio_button_unchecked_rounded, color: p.line),
        ),
        const SizedBox(width: 12),
        Text(label, style: TextStyle(fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: complete || active ? p.ink : p.inkSoft)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final editable = !_busy && !_done;
    return Scaffold(
      appBar: AppBar(title: Text(widget.device.advName.isEmpty ? 'Add a board' : widget.device.advName)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          AppCard(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const IconBubble(Icons.memory_rounded),
                const SizedBox(width: 12),
                Expanded(child: Text('Board details', style: Theme.of(context).textTheme.titleMedium)),
              ]),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                enabled: editable && !_claimed,
                maxLength: 100,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'e.g. Fish tank 1',
                  prefixIcon: Icon(Icons.label_outline_rounded),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ssid,
                enabled: editable,
                decoration: const InputDecoration(
                  labelText: 'Wi-Fi name (SSID)',
                  helperText: 'The board supports 2.4 GHz networks only',
                  prefixIcon: Icon(Icons.router_outlined),
                ),
                autocorrect: false,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pass,
                enabled: editable,
                obscureText: !_showPass,
                decoration: InputDecoration(
                  labelText: 'Wi-Fi password',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(_showPass ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    onPressed: () => setState(() => _showPass = !_showPass),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: editable ? _run : null,
                child: Text(_failed ? 'Try again' : 'Add board'),
              ),
            ]),
          ),
          const SizedBox(height: 14),
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _stepRow('Pair with the PIN on the label', _Step.pair),
              _stepRow('Add to your account', _Step.claim),
              _stepRow('Connect the board to Wi-Fi', _Step.wifi),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _done ? p.greenSoft : (_failed ? p.roseSoft : p.canvas),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(_status, style: TextStyle(color: _done ? p.green : (_failed ? p.rose : p.ink))),
              ),
            ]),
          ),
          if (_done) ...[
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst),
              child: const Text('Back to my boards'),
            ),
          ],
        ],
      ),
    );
  }
}

class _Failure implements Exception {
  final String message;
  _Failure(this.message);
}
