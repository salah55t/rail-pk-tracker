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
  String get programmedBy => 'App programmed by Ferkos salah';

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
  String get yourCode => 'Your pairing code';

  @override
  String get generateCode => 'Generate pairing code';

  @override
  String get codeValidity => 'Code validity';

  @override
  String ttlHours(int h) {
    return '$h h';
  }

  @override
  String ttlDays(int d) {
    return '$d days';
  }

  @override
  String get cancelCode => 'Revoke code';

  @override
  String get cancelCodeConfirm =>
      'The pairing code and its session will be deleted from the server; watchers will no longer see your location. You can generate a new code afterwards. Continue?';

  @override
  String get codeCancelled =>
      'Pairing code revoked. Generate a new one when needed.';

  @override
  String revokeFailed(String reason) {
    return 'Failed to revoke the code: $reason';
  }

  @override
  String get autoStartFailed =>
      'Auto-start failed — press the start button to retry.';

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

  @override
  String get approxLocation => 'Approximate position (network) — connecting to satellites…';

  @override
  String get panelGpsLabel => 'GPS signal';

  @override
  String get panelSatsLabel => 'Satellites';

  @override
  String get panelSpeedLabel => 'Speed';

  @override
  String get panelNetLabel => 'Network';

  @override
  String get satsUsedInView => 'used · in view';

  @override
  String get satsStandby => 'Standby';

  @override
  String get trainMoving => 'Moving';

  @override
  String get trainStopped => 'Stationary';

  @override
  String get netWifi => 'Wi-Fi';

  @override
  String get netCellular => 'Mobile data';

  @override
  String get netEthernet => 'Ethernet';

  @override
  String get netOther => 'Other network';

  @override
  String get netNoInternet => 'No internet';

  @override
  String get netDisconnected => 'No connection';

  @override
  String get netChecking => 'Checking…';

  @override
  String get netOnline => 'Online';

  @override
  String acqSearching(int n) {
    return 'Searching for satellites… ($n s)';
  }

  @override
  String acqSats(String counts) {
    return 'Satellites in view/used: $counts';
  }

  @override
  String get acqTipCold => 'Cold start can take 1–2 minutes — keep the phone still under an open sky (internet ON speeds it up).';

  @override
  String get acqTipPoorSky => 'Very few satellites visible — the sky is blocked. Move outdoors, away from buildings, roofs and windows.';

  @override
  String get acqTipAgps => 'Satellites visible but not locking — make sure mobile data/Wi-Fi is ON so A-GPS downloads fresh orbit data, and keep still.';
  String get gpsAcquiring => 'Acquiring GPS…';

  @override
  String get gpsLost => 'GPS lost — last known position';

  @override
  String get lastUpdate => 'Last update';

  @override
  String secondsShort(int n) {
    return '$n s';
  }

  @override
  String get alarm => 'Arrival alarm';

  @override
  String get alarmIntro => 'Ring when the train approaches the chosen station, and optionally send an SMS to another phone.';

  @override
  String get alarmTargetStation => 'Target station';

  @override
  String get alarmTriggerDistance => 'Alert distance before the station';

  @override
  String get alarmSoundOn => 'Alarm sound';

  @override
  String get alarmSmsOn => 'Send an SMS on arrival';

  @override
  String get alarmSmsPhone => 'Recipient phone number';

  @override
  String get alarmSmsMessage => 'Message text';

  @override
  String alarmSmsTokensHint(String station, String pk, String time) {
    return '$station, $pk and $time are filled in automatically';
  }

  @override
  String alarmDefaultMessage(String station, String pk, String time) {
    return 'Train arrived at $station ($pk) at $time';
  }

  @override
  String get alarmArm => 'Arm the alarm';

  @override
  String get alarmDisarm => 'Disarm the alarm';

  @override
  String alarmArmedFor(String station) {
    return 'Alarm armed — watching $station';
  }

  @override
  String get alarmNeedStation => 'Choose the target station first';

  @override
  String get alarmNeedPhone => 'Enter the recipient phone number';

  @override
  String get alarmInvalidPhone => 'Invalid phone number';

  @override
  String get alarmNeedTracking => 'Start tracking so the alarm can watch the position';

  @override
  String get alarmAlreadyInRange => 'You are already inside the alert zone — it will fire after leaving then approaching again';

  @override
  String get alarmWaitingFix => 'Waiting for a GPS fix…';

  @override
  String alarmDistanceNow(String km, String station) {
    return '$km km from $station';
  }

  @override
  String alarmFiredTitle(String station) {
    return 'Arriving at $station';
  }

  @override
  String get alarmStop => 'Stop the alarm';

  @override
  String alarmSmsQueued(String phone) {
    return 'SMS handed to the phone for $phone';
  }

  @override
  String get alarmSmsSentOk => 'SMS sent';

  @override
  String alarmSmsFailed(String error) {
    return 'SMS failed: $error';
  }

  @override
  String get alarmSmsOpenComposer => 'Open the SMS app';

  @override
  String get alarmSmsNoPermission => 'SMS permission missing — the message was opened in the SMS app, press send';

  @override
  String get alarmGrantSms => 'Grant SMS permission';

  @override
  String get alarmSmsPermissionOk => 'SMS permission granted — the message will be sent automatically';

  @override
  String get alarmLastEvent => 'Last alarm';

  @override
  String alarmFiredAt(String station, String time) {
    return '$station at $time';
  }

  @override
  String alarmThresholdShort(int m) {
    return '$m m';
  }

  @override
  String alarmDistanceShort(String km) {
    return '$km km';
  }
  @override
  String get recordTrack => 'Record track';

  @override
  String get stopRecording => 'Stop and save track';

  @override
  String get tracks => 'Tracks';

  @override
  String get tracksEmpty => 'No saved tracks yet — tap the red record button when you leave, stop it on arrival and the trip is saved.';

  @override
  String get trackSaved => 'Track saved';

  @override
  String get trackTooShort => 'Track too short — move a little before stopping';

  @override
  String get trackName => 'Track name (optional)';

  @override
  String get trackRecordingStarted => 'Recording started — move and the trip is recorded';

  @override
  String get trackDiscarded => 'Track discarded';

  @override
  String get trackDeleted => 'Track deleted';

  @override
  String get deleteTrack => 'Delete track';

  @override
  String get showTrack => 'Show track';

  @override
  String get hideTrack => 'Hide track';

  @override
  String trackStats(String km, String time, int n) {
    return '$km km · $time · $n points';
  }

}
