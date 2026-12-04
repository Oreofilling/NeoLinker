import 'app_localizations.dart';

import 'package:discovery_domain/discovery_domain.dart';

/// Maps channel, capability, and readiness identifiers to ARB copy. Unknown reasons
/// pass through so pages can show diagnostic details.
extension ChannelL10n on AppLocalizations {
  String channelLabel(DiscoveryChannel channel) => switch (channel) {
    DiscoveryChannel.ble => channelBle,
    DiscoveryChannel.accessPoint => channelAp,
    DiscoveryChannel.ctDisc => channelCtDisc,
  };

  String capabilityLabel(ChannelCapability capability) => switch (capability) {
    ChannelCapability.available => capAvailable,
    ChannelCapability.limited => capLimited,
    ChannelCapability.unavailable => capUnavailable,
  };

  String reasonLabel(String reason) => switch (reason) {
    'ready' => reasonReady,
    'transient' => reasonTransient,
    'poweredOff' => reasonPoweredOff,
    'unauthorized' => reasonUnauthorized,
    'unsupported' => reasonUnsupported,
    'no_wlan_adapter' => reasonNoWlanAdapter,
    'wlan_disabled' => reasonWlanDisabled,
    'location_denied' => reasonLocationDenied,
    'location_pending' => reasonLocationPending,
    'adapter_probe_failed' => reasonAdapterProbeFailed,
    'reserved' => reasonReserved,
    'no_nic' => reasonNoNic,
    'only_virtual_nics' => reasonOnlyVirtualNics,
    'nic_probe_failed' => reasonAdapterProbeFailed,
    _ => reason,
  };
}
