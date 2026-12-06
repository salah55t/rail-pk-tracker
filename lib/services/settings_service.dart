/// App settings persisted in SharedPreferences (all offline-readable).
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppSettings {
  final int broadcastIntervalSec; // 20 | 60 | 300 | 600
  final double pkOffsetM; // absolute SNTF chainage of PK 0+000 (Réghaïa)
  final String languageCode; // ar | fr | en
  final String? pairingCode;
  final int pairingExpiresAtMs;
  final String? ownSessionId; // sender: session this device broadcasts to
  final String? watchingSessionId;
  final bool backgroundTrackingEnabled;

  const AppSettings({
    this.broadcastIntervalSec = 20,
    this.pkOffsetM = 0,
    this.languageCode = 'ar',
    this.pairingCode,
    this.pairingExpiresAtMs = 0,
    this.ownSessionId,
    this.watchingSessionId,
    this.backgroundTrackingEnabled = false,
  });

  AppSettings copyWith({
    int? broadcastIntervalSec,
    double? pkOffsetM,
    String? languageCode,
    String? Function()? pairingCode,
    int? pairingExpiresAtMs,
    String? Function()? ownSessionId,
    String? Function()? watchingSessionId,
    bool? backgroundTrackingEnabled,
  }) =>
      AppSettings(
        broadcastIntervalSec:
            broadcastIntervalSec ?? this.broadcastIntervalSec,
        pkOffsetM: pkOffsetM ?? this.pkOffsetM,
        languageCode: languageCode ?? this.languageCode,
        pairingCode: pairingCode != null ? pairingCode() : this.pairingCode,
        pairingExpiresAtMs: pairingExpiresAtMs ?? this.pairingExpiresAtMs,
        ownSessionId: ownSessionId != null ? ownSessionId() : this.ownSessionId,
        watchingSessionId:
            watchingSessionId != null ? watchingSessionId() : this.watchingSessionId,
        backgroundTrackingEnabled:
            backgroundTrackingEnabled ?? this.backgroundTrackingEnabled,
      );
}

class SettingsService extends ChangeNotifier {
  static const _kIntervalSec = 'broadcast_interval_sec';
  static const _kIntervalMinLegacy = 'broadcast_interval_min';
  static const _kOffset = 'pk_offset_m';
  static const _kLang = 'language_code';
  static const _kPairingCode = 'pairing_code';
  static const _kPairingExp = 'pairing_expires_ms';
  static const _kOwnSession = 'own_session_id';
  static const _kWatch = 'watching_session_id';
  static const _kBg = 'background_tracking_enabled';

  SharedPreferences? _prefs;
  AppSettings _current = const AppSettings();
  AppSettings get settings => _current;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final p = _prefs!;
    // Cadence in seconds (default 20 s). Migrate the legacy minutes key.
    final legacyMin = p.getInt(_kIntervalMinLegacy);
    final sec = p.getInt(_kIntervalSec) ??
        (legacyMin != null && legacyMin > 0 ? legacyMin * 60 : 20);
    _current = AppSettings(
      broadcastIntervalSec: sec < 5 ? 20 : sec,
      pkOffsetM: p.getDouble(_kOffset) ?? 0,
      languageCode: p.getString(_kLang) ?? 'ar',
      pairingCode: p.getString(_kPairingCode),
      pairingExpiresAtMs: p.getInt(_kPairingExp) ?? 0,
      ownSessionId: p.getString(_kOwnSession),
      watchingSessionId: p.getString(_kWatch),
      backgroundTrackingEnabled: p.getBool(_kBg) ?? false,
    );
    notifyListeners();
  }

  Future<void> update(AppSettings next) async {
    _current = next;
    // If update() is called before load() the change used to be silently
    // dropped (never persisted). Make sure prefs are available.
    _prefs ??= await SharedPreferences.getInstance();
    final p = _prefs;
    if (p != null) {
      await p.setInt(_kIntervalSec, next.broadcastIntervalSec);
      await p.remove(_kIntervalMinLegacy);
      await p.setDouble(_kOffset, next.pkOffsetM);
      await p.setString(_kLang, next.languageCode);
      if (next.pairingCode == null) {
        await p.remove(_kPairingCode);
        await p.remove(_kPairingExp);
      } else {
        await p.setString(_kPairingCode, next.pairingCode!);
        await p.setInt(_kPairingExp, next.pairingExpiresAtMs);
      }
      if (next.ownSessionId == null) {
        await p.remove(_kOwnSession);
      } else {
        await p.setString(_kOwnSession, next.ownSessionId!);
      }
      if (next.watchingSessionId == null) {
        await p.remove(_kWatch);
      } else {
        await p.setString(_kWatch, next.watchingSessionId!);
      }
      await p.setBool(_kBg, next.backgroundTrackingEnabled);
    }
    notifyListeners();
  }
}
