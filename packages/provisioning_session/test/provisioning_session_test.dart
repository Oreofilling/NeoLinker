import 'package:provisioning_session/provisioning_session.dart';
import 'package:test/test.dart';

void main() {
  test('state machine includes the self-check starting phase', () {
    expect(SessionPhase.values.first, SessionPhase.selfChecking);
    expect(SessionPhase.values.contains(SessionPhase.cleaning), isTrue);
  });
}
