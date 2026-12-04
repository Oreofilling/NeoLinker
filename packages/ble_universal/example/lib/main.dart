/// CT-Prov hardware diagnostic UI: scan, select, connect, device.info.get, and
/// session.close, with each step recorded in the log pane.
///
/// Requires a Windows host with BLE and a device advertising in configuration mode
/// according to the protocol.
library;

import 'dart:async';

import 'package:ble_universal/ble_universal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provisioning_session/provisioning_session.dart';
import 'package:universal_ble/universal_ble.dart';

void main(List<String> arguments) {
  runApp(CtProvPocApp(autoRun: arguments.contains('--auto')));
}

class CtProvPocApp extends StatelessWidget {
  const CtProvPocApp({super.key, this.autoRun = false});

  final bool autoRun;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CT-Prov PoC',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2A4C0B)),
      home: PocHomePage(autoRun: autoRun),
    );
  }
}

class PocHomePage extends StatefulWidget {
  const PocHomePage({super.key, this.autoRun = false});

  final bool autoRun;

  @override
  State<PocHomePage> createState() => _PocHomePageState();
}

class _PocHomePageState extends State<PocHomePage> {
  final UniversalCtScanner _scanner = UniversalCtScanner();
  final Map<String, CtScanRecord> _devices = <String, CtScanRecord>{};
  final List<String> _log = <String>[];
  StreamSubscription<CtScanRecord>? _recordSub;
  StreamSubscription<BleDevice>? _rawSub;
  int _rawSeen = 0;
  bool _scanning = false;
  bool _busy = false;
  CtEnvironmentReport? _environment;

  @override
  void initState() {
    super.initState();
    // Run the self-check at startup, entering SessionPhase.selfChecking.
    unawaited(widget.autoRun ? _runAutomatic() : _selfCheck());
  }

  Future<void> _runAutomatic() async {
    await _selfCheck();
    if (!mounted) return;
    _appendLog('auto: scan and roundtrip enabled');
    await _toggleScan();
    if (!mounted || !_scanning) return;

    final deadline = DateTime.now().add(const Duration(seconds: 20));
    CtScanRecord? target;
    while (mounted && DateTime.now().isBefore(deadline)) {
      for (final record in _devices.values) {
        if (record.info.displayName?.startsWith('NE101-') ?? false) {
          target = record;
          break;
        }
      }
      if (target != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted) return;
    if (target == null) {
      await _stopScan('auto: NE101 target not found');
      return;
    }
    _appendLog('auto: selected ${target.info.displayName}');
    await _runRoundtrip(target.deviceId);
  }

  Future<void> _selfCheck() async {
    final report = await UniversalCtEnvironment.probe();
    _appendLog('self-check: ${report.readiness.name} (${report.detail})');
    if (mounted) setState(() => _environment = report);
  }

  void _appendLog(String line) {
    if (!mounted) return;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      unawaited(kWindowsPairingChannel.invokeMethod<void>('log', line));
    }
    setState(() {
      _log.insert(0, line);
      if (_log.length > 200) _log.removeLast();
    });
  }

  Future<void> _toggleScan() async {
    if (_busy) return;
    if (_scanning) {
      await _stopScan('scan stopped');
      return;
    }
    setState(() => _scanning = true);
    // Before scanning, attempt permission/radio repair if needed; do not start until
    // ready.
    final environment = _environment;
    if (environment == null || !environment.canScan) {
      final report = await UniversalCtEnvironment.ensureReady();
      _appendLog('self-check: ${report.readiness.name} (${report.detail})');
      if (mounted) setState(() => _environment = report);
      if (!report.canScan) {
        setState(() => _scanning = false);
        _appendLog('scan aborted: environment not ready');
        return;
      }
    }
    _recordSub = _scanner.records.listen((record) {
      if (!_devices.containsKey(record.deviceId)) {
        _appendLog('found ${record.info.displayName}');
      }
      setState(() => _devices[record.deviceId] = record);
    });
    // Subscribe to raw universal_ble advertisements. Log the first 30 and every 50
    // thereafter to distinguish missing plugin delivery from CT parsing failures.
    _rawSeen = 0;
    _rawSub = UniversalBle.scanStream.listen((device) {
      _rawSeen++;
      if (_rawSeen <= 30 || _rawSeen % 50 == 0) {
        _appendLog(
          'raw#$_rawSeen: ${device.name ?? '(no name)'} '
          'id=${device.deviceId} rssi=${device.rssi} '
          'svcData=${device.serviceData.keys.toList()}',
        );
      }
    });
    try {
      await _scanner.start();
      _appendLog('scanning for CT-Prov service UUID...');
    } catch (error) {
      await _recordSub?.cancel();
      _recordSub = null;
      await _rawSub?.cancel();
      _rawSub = null;
      if (mounted) setState(() => _scanning = false);
      _appendLog('scan start failed: $error');
    }
  }

  /// Stops scanning and releases both subscriptions for toggle and device selection.
  Future<void> _stopScan(String reason) async {
    await _scanner.stop();
    await _recordSub?.cancel();
    _recordSub = null;
    await _rawSub?.cancel();
    _rawSub = null;
    if (mounted) setState(() => _scanning = false);
    _appendLog(reason);
  }

  /// Runs a full connection, device.info.get, session.close, and disconnect sequence.
  /// Log any failure and always release the link.
  Future<void> _runRoundtrip(String deviceId) async {
    if (_busy) return;
    // Selecting a target during scanning stops discovery before connecting.
    if (_scanning) {
      await _stopScan('scan stopped (device selected)');
    }
    setState(() => _busy = true);
    final record = _devices[deviceId];
    _appendLog('connect ${record?.info.displayName ?? deviceId}');
    UniversalCtGattChannel? channel;
    try {
      // Complete system bonding before opening GATT. On Windows 10, use native
      // ConfirmOnly/Encryption pairing to avoid universal_ble's PIN/protection branch
      // and retain detailed statuses; establishSystemBond owns orchestration.
      await establishSystemBond(deviceId, onStep: _appendLog);

      // onStep logs connection, discovery, META, subscription, MTU, and security
      // progress. The final step before an exception identifies the failure.
      channel = await UniversalCtGattChannel.open(deviceId, onStep: _appendLog);
      _appendLog(
        'connected, mtu=${channel.mtu}, '
        'meta name=${channel.meta?.name ?? '?'} '
        'busy=${channel.meta?.busy ?? '?'}',
      );

      final client = CtSessionClient(channel);
      try {
        await client.open();
        final info = await client.fetchDeviceInfo();
        _appendLog(
          'device.info: ${info.deviceName} / sn=${info.serialNumber} '
          '/ model=${info.model} / fw=${info.firmware} / '
          'power=${info.power.join('|')} / proto=v${info.protocolVersion}',
        );
        await client.closeSession();
        _appendLog('session.close ok');
      } finally {
        await client.dispose();
      }
    } catch (error) {
      _appendLog('roundtrip failed: $error');
    } finally {
      try {
        await channel?.close();
      } catch (error) {
        _appendLog('disconnect cleanup failed: $error');
      } finally {
        if (mounted) setState(() => _busy = false);
        _appendLog('disconnected');
      }
    }
  }

  @override
  void dispose() {
    unawaited(_recordSub?.cancel());
    unawaited(_rawSub?.cancel());
    unawaited(_scanner.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices.values.toList()
      ..sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
    return Scaffold(
      appBar: AppBar(
        title: const Text('CT-Prov PoC'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(_scanning ? 'scanning' : 'idle'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          ListTile(
            dense: true,
            leading: Icon(switch (_environment?.readiness) {
              CtBleReadiness.ready => Icons.check_circle,
              CtBleReadiness.transient => Icons.hourglass_top,
              null => Icons.hourglass_top,
              _ => Icons.error_outline,
            }),
            title: Text('env: ${_environment?.readiness.name ?? 'checking'}'),
            subtitle: Text(_environment?.detail ?? 'probing...'),
            onTap: _busy ? null : _selfCheck,
          ),
          ListTile(
            leading: Icon(_scanning ? Icons.stop_circle : Icons.bluetooth),
            title: Text(_scanning ? 'Stop scan' : 'Start scan'),
            onTap: _toggleScan,
          ),
          const Divider(height: 1),
          Expanded(
            flex: 3,
            child: devices.isEmpty
                ? const Center(child: Text('No CT-Prov devices'))
                : ListView.builder(
                    itemCount: devices.length,
                    itemBuilder: (context, index) {
                      final record = devices[index];
                      final info = record.info;
                      return ListTile(
                        title: Text(info.displayName ?? record.deviceId),
                        subtitle: Text(
                          '${record.deviceId}  rssi=${record.rssi ?? '?'}  '
                          '${info.modelCodeName ?? 'unknown model'}',
                        ),
                        onTap: () => _runRoundtrip(record.deviceId),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Expanded(
            flex: 2,
            child: ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: _log.length,
              itemBuilder: (context, index) => Text(
                _log[index],
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
