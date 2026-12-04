# CT-Prov hardware diagnostic app

A small Flutter app for inspecting BLE readiness, raw advertisements, and
CT-Prov connection steps. It scans for a device, performs system pairing
and GATT setup, reads `device.info.get`, then sends `session.close`.
Each step is recorded in the log pane.

## Run on Windows

Use Flutter 3.47.8, a Windows host with a Bluetooth adapter, and a device
advertising in configuration mode. From the repository root:

```powershell
cd packages/ble_universal/example
flutter pub get
flutter run -d windows
```

Select **Start scan**, choose a device, and inspect the step log. A
`roundtrip failed` entry identifies connection, pairing, MTU, write, or
response-timeout failures. The raw advertisement log distinguishes missing
plugin delivery from CT-Prov parsing failures.

The example has a committed Windows runner and is included in
`bash tool/ci.sh check`. Its widget smoke test builds the UI without
requiring a radio; hardware behavior still requires a physical device.
See [CT-Prov](../../../docs/ct-prov-protocol.md) for the wire format.
