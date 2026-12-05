// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'Rail PK Tracker';

  @override
  String get pkLabel => 'Chainage';

  @override
  String get speedLabel => 'Speed';

  @override
  String get statusOnTrack => 'ON TRACK';

  @override
  String get statusOffTrack => 'OFF TRACK';

  @override
  String get statusEstimated => 'ESTIMATED (tunnel)';

  @override
  String get statusLowAccuracy => 'LOW GPS ACCURACY';

  @override
  String get statusNoFix => 'NO GPS FIX';

  @override
  String get statusStopped => 'STOPPED';

  @override
  String get directionEast => 'Eastbound (towards Tadjenant)';

  @override
  String get directionWest => 'Westbound (towards Réghaïa)';

  @override
  String get directionStopped => 'Stopped';

  @override
  String get nextStation => 'Next station';

  @override
  String distanceToNext(String km) {
    return '$km km away';
  }

  @override
  String get startTracking => 'Start tracking';

  @override
  String get stopTracking => 'Stop tracking';

  @override
  String get broadcastInterval => 'Broadcast interval';

  @override
  String minutes(int n) {
    return '$n min';
  }

  @override
  String get settings => 'Settings';

  @override
  String get pairing => 'Pairing & watching';

  @override
  String get language => 'Language';

  @override
  String get corridorInfo => 'Corridor: Réghaïa → Tadjenant';

  @override
  String corridorLength(String km) {
    return 'Length (OSM): $km km';
  }

  @override
  String stationCount(int n) {
    return 'Stations on line: $n';
  }

  @override
  String get pkOffset =>
      'PK offset (absolute SNTF chainage of Réghaïa, meters)';

  @override
  String queuedPackets(int n) {
    return 'Offline queue: $n packets';
  }

  @override
  String get syncDisabled =>
      'Sync not configured (LOCAL-ONLY mode). Add Firebase keys in assets/firebase_config.json.';

  @override
  String get syncActive => 'Sync active';

  @override
  String get syncQueued => 'Offline – packets queued';

  @override
  String get yourCode => 'Your pairing code (valid 12 h)';

  @override
  String get generateCode => 'Generate pairing code';

  @override
  String get enterCode => 'Enter a sender code to watch';

  @override
  String get watch => 'Watch';

  @override
  String get watchMode => 'Watching train';

  @override
  String get accuracy => 'GPS accuracy';

  @override
  String get permissionNeeded => 'Location permission required';

  @override
  String get backgroundRationale =>
      'To keep tracking while the screen is off, allow location all the time in App info.';

  @override
  String startFailed(String reason) {
    return 'Could not start tracking: $reason';
  }

  @override
  String get allowAllTheTime =>
      'For tracking while the screen is off, set location to “All the time” in App info.';

  @override
  String get openSettings => 'Open App info';

  @override
  String get batteryHint =>
      'Disable battery optimization for reliable background tracking.';

  @override
  String get ok => 'OK';

  @override
  String get cancel => 'Cancel';

  @override
  String get save => 'Save';

  @override
  String get rawPosition => 'Raw GPS';

  @override
  String get snappedPosition => 'Snapped on rail';

  @override
  String get corridor => 'Rail line (OSM)';

  @override
  String get waitingGps => 'Waiting for GPS fixes…';

  @override
  String get dataUnknown => '–';

  @override
  String get notPaired => 'Not paired yet';

  @override
  String get etaToNext => 'Time to next station';

  @override
  String etaMinutes(int n) {
    return '≈ $n min';
  }

  @override
  String updateEverySeconds(int n) {
    return 'Broadcast to Firebase every $n s (GPS itself always updates at max rate)';
  }

  @override
  String get errorLog => 'Error log';

  @override
  String get viewLog => 'View log';

  @override
  String get clearLog => 'Clear log';

  @override
  String get copyLog => 'Copy';

  @override
  String get logEmpty => 'Log is empty — no errors recorded.';

  @override
  String get copiedToClipboard => 'Copied to clipboard.';

  @override
  String get viewStrip => 'Strip view along the line';

  @override
  String get viewNorthUp => 'North-up view';

  @override
  String get nearestPkLabel => 'Nearest rail point (PK)';

  @override
  String offTrackNearest(String km) {
    return 'You are off the rail — nearest point $km km away';
  }

  @override
  String get locateMe => 'Show my GPS position';

  @override
  String get fullView => 'Back to full line view';

  @override
  String get gpsSignalExcellent => 'Excellent signal';

  @override
  String get gpsSignalGood => 'Good signal';

  @override
  String get gpsSignalFair => 'Fair signal';

  @override
  String get gpsSignalPoor => 'Poor signal';

  @override
  String get gpsStale => 'Data outdated';

  @override
  String get gpsAcquiring => 'Acquiring GPS…';

  @override
  String get gpsLost => 'GPS lost — last known position';

  @override
  String get lastUpdate => 'Last update';

  @override
  String secondsShort(int n) {
    return '$n s';
  }
}
