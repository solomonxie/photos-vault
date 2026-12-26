import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/upload/network_policy.dart';

void main() {
  test('cellular alone is not Wi-Fi; Wi-Fi, wired and offline are fine', () {
    expect(NetworkPolicy.onWifi([ConnectivityResult.mobile]), isFalse);
    expect(
      NetworkPolicy.onWifi([ConnectivityResult.vpn, ConnectivityResult.mobile]),
      isFalse,
    );
    expect(NetworkPolicy.onWifi([ConnectivityResult.wifi]), isTrue);
    expect(NetworkPolicy.onWifi([ConnectivityResult.ethernet]), isTrue);
    expect(NetworkPolicy.onWifi([ConnectivityResult.none]), isTrue);
  });
}
