// Server configuration must be reachable through the widgets, not only by
// assigning controller drafts: a missing MQTT host input escaped that coverage.
library;

import 'package:desktop_app/app.dart';
import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/services/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provisioning_session/provisioning_session.dart';

import 'provisioning_fakes.dart';
import 'package:desktop_app/l10n/app_localizations_zh.dart';

final _zh = AppLocalizationsZh();

// The NE101 profile exposes a Webhook header rather than NE301's secret.
// The form must follow these advertised fields, independently of the model.
const _ne101ServerSections = <Map<String, Object?>>[
  {
    'name': 'wifi',
    'kind': 'network',
    'configurable': true,
    'scannable': true,
    'fields': ['ssid', 'password'],
  },
  {
    'name': 'mqtt',
    'kind': 'service',
    'configurable': true,
    'fields': [
      'enable',
      'host',
      'port',
      'client_id',
      'username',
      'password',
      'tls',
      'topic',
      'qos',
    ],
  },
  {
    'name': 'webhook',
    'kind': 'service',
    'configurable': true,
    'fields': ['enable', 'url', 'header'],
  },
];

FakeCtDevice _serverDevice(
  String model, {
  Map<String, Map<String, Object?>> storedConfig = const {},
}) =>
    FakeCtDevice(
      model: model,
      capsShape: 'ne301-firmware',
      capabilitySections: model == 'NE101' ? _ne101ServerSections : null,
      storedConfig: storedConfig,
    );

ProvisioningController _controller(
  FakeSource source,
  FakeCtDevice Function(String deviceId) deviceFor,
) =>
    ProvisioningController(
      environmentProbe: readyProbe(),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (deviceId, _) async => deviceFor(deviceId),
      linkEvents: (_) => const Stream<bool>.empty(),
      selfCheckHold: Duration.zero,
    );

Future<void> _pump(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _mount(
  WidgetTester tester,
  ProvisioningController controller,
) async {
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.localesTestValue = const [Locale('zh')];
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  await tester.pumpWidget(
    NeoLinkerApp(controller: controller, settings: SettingsStore.none()),
  );
  await _pump(tester);
}

Future<void> _connect(
  WidgetTester tester,
  FakeSource source,
  ProvisioningController controller, {
  required String model,
  String candidateId = 'server-device',
  String suffix = 'AABBCC',
}) async {
  source.emit(
    sampleCandidate(
      candidateId: candidateId,
      modelHint: model,
      macSuffix: suffix,
    ),
  );
  await _pump(tester);
  expect(controller.phase, SessionPhase.resultsAvailable);
  await tester.tap(find.text(_zh.scanSelect).first);
  await _pump(tester);
  expect(controller.phase, SessionPhase.choosingSections);
  expect(controller.deviceInfo?.model, model);
}

Future<void> _openModule(WidgetTester tester, String label) async {
  final module = find.text(label).first;
  await tester.ensureVisible(module);
  await tester.tap(module);
  await _pump(tester);
}

Finder _field(String section, String name) =>
    find.byKey(ValueKey<String>('config.$section.$name'));

Future<void> _enter(
  WidgetTester tester,
  String section,
  String field,
  String value,
) async {
  final input = _field(section, field);
  expect(input, findsOneWidget);
  await tester.ensureVisible(input);
  await tester.enterText(input, value);
  await _pump(tester, 2);
}

Future<void> _submit(WidgetTester tester) async {
  final submit = find.text(_zh.formSubmit);
  await tester.ensureVisible(submit);
  await tester.tap(submit);
  await _pump(tester);
}

void main() {
  for (final model in ['NE101', 'NE301']) {
    testWidgets('$model MQTT server address is editable and reaches the device',
        (
      tester,
    ) async {
      final source = FakeSource();
      final device = _serverDevice(model);
      final controller = _controller(source, (_) => device);
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await _mount(tester, controller);
      await _connect(tester, source, controller, model: model);

      final services = find.text(_zh.cfgGroupService);
      final networks = find.text(_zh.cfgGroupNetwork);
      expect(services, findsOneWidget);
      expect(networks, findsOneWidget);
      expect(
        tester.getTopLeft(services).dy,
        lessThan(tester.getTopLeft(networks).dy),
      );

      await _openModule(tester, _zh.secMqtt);
      final host = tester.widget<TextField>(_field('mqtt', 'host'));
      expect(host.controller?.text, 'mqtt.example.com');
      await _enter(tester, 'mqtt', 'host', '$model-broker.example.com');
      await _enter(tester, 'mqtt', 'port', '1884');
      await _submit(tester);

      expect(controller.phase, SessionPhase.completed);
      expect(device.lastConfigSet, {
        'mqtt': {
          'enable': true,
          'host': '$model-broker.example.com',
          'port': 1884,
        },
      });
    });

    testWidgets('$model Webhook exposes and sends only its declared auth field',
        (
      tester,
    ) async {
      final source = FakeSource();
      final device = _serverDevice(model);
      final controller = _controller(source, (_) => device);
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await _mount(tester, controller);
      await _connect(tester, source, controller, model: model);
      await _openModule(tester, _zh.secWebhook);
      final authField = model == 'NE101' ? 'header' : 'secret';
      final otherAuthField = model == 'NE101' ? 'secret' : 'header';
      expect(_field('webhook', otherAuthField), findsNothing);
      await _enter(
          tester, 'webhook', 'url', 'https://$model.example.com/images');
      final authValue = model == 'NE101'
          ? 'Authorization: Bearer device-token'
          : 'device-secret';
      await _enter(tester, 'webhook', authField, authValue);
      final enable = find.byType(Switch);
      await tester.ensureVisible(enable);
      await tester.tap(enable);
      await _pump(tester, 2);
      await _submit(tester);

      expect(controller.phase, SessionPhase.completed);
      expect(device.lastConfigSet, {
        'webhook': {
          'enable': true,
          'url': 'https://$model.example.com/images',
          authField: authValue,
        },
      });
    });
  }

  testWidgets('server prefill and edited drafts survive switching modules', (
    tester,
  ) async {
    final source = FakeSource();
    final device = _serverDevice(
      'NE301',
      storedConfig: const {
        'mqtt': {'enable': true, 'host': 'saved.example.com', 'port': 8883},
      },
    );
    final controller = _controller(source, (_) => device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await _mount(tester, controller);
    await _connect(tester, source, controller, model: 'NE301');
    await _openModule(tester, _zh.secMqtt);
    expect(
      tester.widget<TextField>(_field('mqtt', 'host')).controller?.text,
      'saved.example.com',
    );
    await _enter(tester, 'mqtt', 'host', 'edited.example.com');
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);
    await _openModule(tester, _zh.secWebhook);
    await _enter(tester, 'webhook', 'url', 'https://hooks.example.com/images');
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);
    await _openModule(tester, _zh.secMqtt);
    expect(
      tester.widget<TextField>(_field('mqtt', 'host')).controller?.text,
      'edited.example.com',
    );
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);
    await _openModule(tester, _zh.secWebhook);
    expect(
      tester.widget<TextField>(_field('webhook', 'url')).controller?.text,
      'https://hooks.example.com/images',
    );
    expect(device.lastConfigSet, isNull);
  });

  testWidgets('the next device gets its own server values and capabilities', (
    tester,
  ) async {
    final source = FakeSource();
    final first = _serverDevice('NE301');
    final second = _serverDevice(
      'NE101',
      storedConfig: const {
        'mqtt': {'enable': false, 'host': 'second.example.com', 'port': 1883},
      },
    );
    final controller = _controller(
      source,
      (id) => id == 'next-device' ? second : first,
    );
    addTearDown(source.close);
    addTearDown(first.close);
    addTearDown(second.close);
    addTearDown(controller.dispose);

    await _mount(tester, controller);
    await _connect(tester, source, controller, model: 'NE301');
    await _openModule(tester, _zh.secMqtt);
    await _enter(tester, 'mqtt', 'host', 'first-device.example.com');
    await _submit(tester);
    expect(controller.phase, SessionPhase.completed);
    await tester.tap(find.text(_zh.resultNextDevice));
    await _pump(tester);
    expect(controller.phase, SessionPhase.scanning);
    await _connect(
      tester,
      source,
      controller,
      model: 'NE101',
      candidateId: 'next-device',
      suffix: 'DDEEFF',
    );
    await _openModule(tester, _zh.secMqtt);
    expect(
      tester.widget<TextField>(_field('mqtt', 'host')).controller?.text,
      'second.example.com',
    );
    expect(controller.editingSections, ['mqtt']);
    expect(second.lastConfigSet, isNull);
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);
    await _openModule(tester, _zh.secWebhook);
    expect(_field('webhook', 'header'), findsOneWidget);
    expect(_field('webhook', 'secret'), findsNothing);
  });

  testWidgets(
      'removing an accidentally opened Webhook lets MQTT deliver alone', (
    tester,
  ) async {
    final source = FakeSource();
    final device = _serverDevice('NE301');
    final controller = _controller(source, (_) => device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await _mount(tester, controller);
    await _connect(tester, source, controller, model: 'NE301');

    // Open MQTT and fill host, then open Webhook by mistake and remove it
    // from inside the module pane.
    await _openModule(tester, _zh.secMqtt);
    await _enter(tester, 'mqtt', 'host', 'broker.example.com');
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);

    await _openModule(tester, _zh.secWebhook);
    // Focus and type into a field before removing the active section to cover
    // safe controller disposal while EditableText unmounts.
    await _enter(tester, 'webhook', 'url', 'https://temp.example.com/hook');
    expect(controller.editingSections, ['mqtt', 'webhook']);
    final removeActive = find.byKey(const ValueKey('config.removeActive.webhook'));
    expect(removeActive, findsOneWidget);
    await tester.tap(removeActive);
    await _pump(tester);
    expect(controller.editingSections, ['mqtt']);

    // Reopen Webhook, return to list, and remove it via the row close button.
    await _openModule(tester, _zh.secWebhook);
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);
    expect(controller.editingSections, ['mqtt', 'webhook']);
    final removeRow = find.byKey(const ValueKey('config.remove.webhook'));
    expect(removeRow, findsOneWidget);
    await tester.tap(removeRow);
    await _pump(tester);
    expect(controller.editingSections, ['mqtt']);

    await _submit(tester);
    expect(controller.phase, SessionPhase.completed);
    expect(device.lastConfigSet, {
      'mqtt': {
        'enable': true,
        'host': 'broker.example.com',
        'port': 8883,
      },
    });
  });

  testWidgets('disabled Webhook submits without requiring a URL', (
    tester,
  ) async {
    final source = FakeSource();
    final device = _serverDevice('NE301');
    final controller = _controller(source, (_) => device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await _mount(tester, controller);
    await _connect(tester, source, controller, model: 'NE301');

    await _openModule(tester, _zh.secMqtt);
    await _enter(tester, 'mqtt', 'host', 'broker.example.com');
    await tester.tap(find.text(_zh.cfgBackToModules));
    await _pump(tester);

    // Open Webhook without enabling it or entering a URL.
    await _openModule(tester, _zh.secWebhook);
    await _submit(tester);

    expect(controller.phase, SessionPhase.completed);
    expect(device.lastConfigSet, {
      'mqtt': {
        'enable': true,
        'host': 'broker.example.com',
        'port': 8883,
      },
      'webhook': {'enable': false},
    });
  });

  testWidgets(
      'clearing MQTT port fails validation instead of sending the old port', (
    tester,
  ) async {
    final source = FakeSource();
    final device = _serverDevice('NE301');
    final controller = _controller(source, (_) => device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await _mount(tester, controller);
    await _connect(tester, source, controller, model: 'NE301');
    await _openModule(tester, _zh.secMqtt);

    // Clearing the port must keep the box empty (not snap to '0') and block
    // submission instead of silently sending the prefilled 8883.
    await _enter(tester, 'mqtt', 'port', '');
    expect(tester.widget<TextField>(_field('mqtt', 'port')).controller?.text, '');
    await _submit(tester);

    expect(controller.phase, SessionPhase.editingConfig);
    expect(device.lastConfigSet, isNull);

    // Entering a valid port unblocks submission.
    await _enter(tester, 'mqtt', 'port', '1884');
    await _submit(tester);
    expect(controller.phase, SessionPhase.completed);
    expect((device.lastConfigSet!['mqtt'] as Map)['port'], 1884);
  });
}
