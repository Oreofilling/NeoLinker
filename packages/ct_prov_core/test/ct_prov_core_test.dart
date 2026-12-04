import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:test/test.dart';

void main() {
  test('operation set contains all six v2.0 operations', () {
    expect(ProvOp.values.length, 6);
    expect(ProvOp.configSet.wireName, 'config.set');
  });

  test('nine error codes exclude runtime networking failures', () {
    expect(ProvErrorCode.values.length, 9);
    expect(ProvErrorCode.values.map((e) => e.wireName),
        isNot(contains('WIFI_AUTH_FAILED')));
  });
}
