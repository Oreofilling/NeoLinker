/// Concrete universal_ble implementation of the ble_adapter interfaces.
///
/// Normalizes platform service data into 27-byte advertisements for ble_adapter and
/// exposes candidates through [BleDiscoverySource]. Implements [CtGattChannel]
/// connection/subscription setup; [establishSystemBond] owns pairing.
library;

export 'package:ble_adapter/ble_adapter.dart'
    show CtDiscoveredDevice, CtGattChannel, CtMetaInfo, parseMeta;

export 'package:discovery_domain/discovery_domain.dart';

export 'src/ble_discovery_source.dart';
export 'src/ct_adv_source.dart';
export 'src/environment_check.dart';
export 'src/link_events.dart';
export 'src/link_injector.dart';
export 'src/system_pairing.dart';
export 'src/universal_ct_channel.dart';
export 'src/universal_ct_scanner.dart';
