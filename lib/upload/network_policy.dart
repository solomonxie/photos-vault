import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';

import '../storage/asset_record_store.dart';

/// Wi-Fi only: transfers wait for Wi-Fi instead of running the cellular
/// radio, which on a weak signal heats the phone and drains the battery
/// with the app closed. Native uploads and downloads carry
/// `requiresWiFi`; every Dart HTTP connection is refused on cellular by
/// [install].
class NetworkPolicy {
  static const stateKey = 'wifi_only_v1';

  static bool wifiOnly = true;
  static bool _onWifi = true;
  static StreamSubscription<List<ConnectivityResult>>? _watch;

  static bool get blocked => wifiOnly && !_onWifi;

  /// Whether a link with these [results] is Wi-Fi (or wired). Offline
  /// counts as fine: nothing is sent, and the radio is not the question.
  static bool onWifi(List<ConnectivityResult> results) =>
      results.isEmpty ||
      results.contains(ConnectivityResult.none) ||
      results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet);

  /// Before the first connection: refuses cellular sockets while [blocked].
  static void install() {
    HttpOverrides.global = _WifiOnlyOverrides();
  }

  static Future<void> load(AssetRecordStore store) async {
    wifiOnly = await store.getAppState(stateKey) != 'off';
    try {
      final connectivity = Connectivity();
      _onWifi = onWifi(await connectivity.checkConnectivity());
      await _watch?.cancel();
      _watch = connectivity.onConnectivityChanged.listen(
        (results) => _onWifi = onWifi(results),
      );
    } catch (_) {
      _onWifi = true;
    }
  }

  static Future<void> setWifiOnly(AssetRecordStore store, bool value) async {
    wifiOnly = value;
    await store.setAppState(stateKey, value ? 'on' : 'off');
  }
}

class _WifiOnlyOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (NetworkPolicy.blocked) {
        throw const SocketException('Wi-Fi only: cellular transfers are off');
      }
      return Socket.startConnect(proxyHost ?? uri.host, proxyPort ?? uri.port);
    };
    return client;
  }
}
