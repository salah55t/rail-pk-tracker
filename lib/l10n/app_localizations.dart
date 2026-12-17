import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_ar.dart';
import 'app_localizations_en.dart';
import 'app_localizations_fr.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
      : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ar'),
    Locale('en'),
    Locale('fr')
  ];

  /// No description provided for @appName.
  ///
  /// In en, this message translates to:
  /// **'Rail PK Tracker'**
  String get appName;

  /// No description provided for @programmedBy.
  ///
  /// In en, this message translates to:
  /// **'App programmed by Ferkos salah'**
  String get programmedBy;

  /// No description provided for @pkLabel.
  ///
  /// In en, this message translates to:
  /// **'Chainage'**
  String get pkLabel;

  /// No description provided for @speedLabel.
  ///
  /// In en, this message translates to:
  /// **'Speed'**
  String get speedLabel;

  /// No description provided for @statusOnTrack.
  ///
  /// In en, this message translates to:
  /// **'ON TRACK'**
  String get statusOnTrack;

  /// No description provided for @statusOffTrack.
  ///
  /// In en, this message translates to:
  /// **'OFF TRACK'**
  String get statusOffTrack;

  /// No description provided for @statusEstimated.
  ///
  /// In en, this message translates to:
  /// **'ESTIMATED (tunnel)'**
  String get statusEstimated;

  /// No description provided for @statusLowAccuracy.
  ///
  /// In en, this message translates to:
  /// **'LOW GPS ACCURACY'**
  String get statusLowAccuracy;

  /// No description provided for @statusNoFix.
  ///
  /// In en, this message translates to:
  /// **'NO GPS FIX'**
  String get statusNoFix;

  /// No description provided for @statusStopped.
  ///
  /// In en, this message translates to:
  /// **'STOPPED'**
  String get statusStopped;

  /// No description provided for @directionEast.
  ///
  /// In en, this message translates to:
  /// **'Eastbound (towards Tadjenant)'**
  String get directionEast;

  /// No description provided for @directionWest.
  ///
  /// In en, this message translates to:
  /// **'Westbound (towards Réghaïa)'**
  String get directionWest;

  /// No description provided for @directionStopped.
  ///
  /// In en, this message translates to:
  /// **'Stopped'**
  String get directionStopped;

  /// No description provided for @nextStation.
  ///
  /// In en, this message translates to:
  /// **'Next station'**
  String get nextStation;

  /// No description provided for @distanceToNext.
  ///
  /// In en, this message translates to:
  /// **'{km} km away'**
  String distanceToNext(String km);

  /// No description provided for @startTracking.
  ///
  /// In en, this message translates to:
  /// **'Start tracking'**
  String get startTracking;

  /// No description provided for @stopTracking.
  ///
  /// In en, this message translates to:
  /// **'Stop tracking'**
  String get stopTracking;

  /// No description provided for @broadcastInterval.
  ///
  /// In en, this message translates to:
  /// **'Broadcast interval'**
  String get broadcastInterval;

  /// No description provided for @minutes.
  ///
  /// In en, this message translates to:
  /// **'{n} min'**
  String minutes(int n);

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @pairing.
  ///
  /// In en, this message translates to:
  /// **'Pairing & watching'**
  String get pairing;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @corridorInfo.
  ///
  /// In en, this message translates to:
  /// **'Corridor: Réghaïa → Tadjenant'**
  String get corridorInfo;

  /// No description provided for @corridorLength.
  ///
  /// In en, this message translates to:
  /// **'Length (OSM): {km} km'**
  String corridorLength(String km);

  /// No description provided for @stationCount.
  ///
  /// In en, this message translates to:
  /// **'Stations on line: {n}'**
  String stationCount(int n);

  /// No description provided for @pkOffset.
  ///
  /// In en, this message translates to:
  /// **'PK offset (absolute SNTF chainage of Réghaïa, meters)'**
  String get pkOffset;

  /// No description provided for @queuedPackets.
  ///
  /// In en, this message translates to:
  /// **'Offline queue: {n} packets'**
  String queuedPackets(int n);

  /// No description provided for @syncDisabled.
  ///
  /// In en, this message translates to:
  /// **'Sync not configured (LOCAL-ONLY mode). Add Firebase keys in assets/firebase_config.json.'**
  String get syncDisabled;

  /// No description provided for @syncActive.
  ///
  /// In en, this message translates to:
  /// **'Sync active'**
  String get syncActive;

  /// No description provided for @syncQueued.
  ///
  /// In en, this message translates to:
  /// **'Offline – packets queued'**
  String get syncQueued;

  /// No description provided for @yourCode.
  ///
  /// In en, this message translates to:
  /// **'Your pairing code'**
  String get yourCode;

  /// No description provided for @generateCode.
  ///
  /// In en, this message translates to:
  /// **'Generate pairing code'**
  String get generateCode;

  /// No description provided for @codeValidity.
  ///
  /// In en, this message translates to:
  /// **'Code validity'**
  String get codeValidity;

  /// No description provided for @ttlHours.
  ///
  /// In en, this message translates to:
  /// **'{h} h'**
  String ttlHours(int h);

  /// No description provided for @ttlDays.
  ///
  /// In en, this message translates to:
  /// **'{d} days'**
  String ttlDays(int d);

  /// No description provided for @cancelCode.
  ///
  /// In en, this message translates to:
  /// **'Revoke code'**
  String get cancelCode;

  /// No description provided for @cancelCodeConfirm.
  ///
  /// In en, this message translates to:
  /// **'The pairing code and its session will be deleted from the server; watchers will no longer see your location. You can generate a new code afterwards. Continue?'**
  String get cancelCodeConfirm;

  /// No description provided for @codeCancelled.
  ///
  /// In en, this message translates to:
  /// **'Pairing code revoked. Generate a new one when needed.'**
  String get codeCancelled;

  /// No description provided for @revokeFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to revoke the code: {reason}'**
  String revokeFailed(String reason);

  /// No description provided for @autoStartFailed.
  ///
  /// In en, this message translates to:
  /// **'Auto-start failed — press the start button to retry.'**
  String get autoStartFailed;

  /// No description provided for @enterCode.
  ///
  /// In en, this message translates to:
  /// **'Enter a sender code to watch'**
  String get enterCode;

  /// No description provided for @watch.
  ///
  /// In en, this message translates to:
  /// **'Watch'**
  String get watch;

  /// No description provided for @watchMode.
  ///
  /// In en, this message translates to:
  /// **'Watching train'**
  String get watchMode;

  /// No description provided for @accuracy.
  ///
  /// In en, this message translates to:
  /// **'GPS accuracy'**
  String get accuracy;

  /// No description provided for @permissionNeeded.
  ///
  /// In en, this message translates to:
  /// **'Location permission required'**
  String get permissionNeeded;

  /// No description provided for @backgroundRationale.
  ///
  /// In en, this message translates to:
  /// **'To keep tracking while the screen is off, allow location all the time in App info.'**
  String get backgroundRationale;

  /// No description provided for @startFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not start tracking: {reason}'**
  String startFailed(String reason);

  /// No description provided for @allowAllTheTime.
  ///
  /// In en, this message translates to:
  /// **'For tracking while the screen is off, set location to “All the time” in App info.'**
  String get allowAllTheTime;

  /// No description provided for @openSettings.
  ///
  /// In en, this message translates to:
  /// **'Open App info'**
  String get openSettings;

  /// No description provided for @batteryHint.
  ///
  /// In en, this message translates to:
  /// **'Disable battery optimization for reliable background tracking.'**
  String get batteryHint;

  /// No description provided for @ok.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get ok;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @rawPosition.
  ///
  /// In en, this message translates to:
  /// **'Raw GPS'**
  String get rawPosition;

  /// No description provided for @snappedPosition.
  ///
  /// In en, this message translates to:
  /// **'Snapped on rail'**
  String get snappedPosition;

  /// No description provided for @corridor.
  ///
  /// In en, this message translates to:
  /// **'Rail line (OSM)'**
  String get corridor;

  /// No description provided for @waitingGps.
  ///
  /// In en, this message translates to:
  /// **'Waiting for GPS fixes…'**
  String get waitingGps;

  /// No description provided for @dataUnknown.
  ///
  /// In en, this message translates to:
  /// **'–'**
  String get dataUnknown;

  /// No description provided for @notPaired.
  ///
  /// In en, this message translates to:
  /// **'Not paired yet'**
  String get notPaired;

  /// No description provided for @etaToNext.
  ///
  /// In en, this message translates to:
  /// **'Time to next station'**
  String get etaToNext;

  /// No description provided for @etaMinutes.
  ///
  /// In en, this message translates to:
  /// **'≈ {n} min'**
  String etaMinutes(int n);

  /// No description provided for @updateEverySeconds.
  ///
  /// In en, this message translates to:
  /// **'Broadcast to Firebase every {n} s (GPS itself always updates at max rate)'**
  String updateEverySeconds(int n);

  /// No description provided for @errorLog.
  ///
  /// In en, this message translates to:
  /// **'Error log'**
  String get errorLog;

  /// No description provided for @viewLog.
  ///
  /// In en, this message translates to:
  /// **'View log'**
  String get viewLog;

  /// No description provided for @clearLog.
  ///
  /// In en, this message translates to:
  /// **'Clear log'**
  String get clearLog;

  /// No description provided for @copyLog.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copyLog;

  /// No description provided for @logEmpty.
  ///
  /// In en, this message translates to:
  /// **'Log is empty — no errors recorded.'**
  String get logEmpty;

  /// No description provided for @copiedToClipboard.
  ///
  /// In en, this message translates to:
  /// **'Copied to clipboard.'**
  String get copiedToClipboard;

  /// No description provided for @viewStrip.
  ///
  /// In en, this message translates to:
  /// **'Strip view along the line'**
  String get viewStrip;

  /// No description provided for @viewNorthUp.
  ///
  /// In en, this message translates to:
  /// **'North-up view'**
  String get viewNorthUp;

  /// No description provided for @nearestPkLabel.
  ///
  /// In en, this message translates to:
  /// **'Nearest rail point (PK)'**
  String get nearestPkLabel;

  /// No description provided for @offTrackNearest.
  ///
  /// In en, this message translates to:
  /// **'You are off the rail — nearest point {km} km away'**
  String offTrackNearest(String km);

  /// No description provided for @locateMe.
  ///
  /// In en, this message translates to:
  /// **'Show my GPS position'**
  String get locateMe;

  /// No description provided for @fullView.
  ///
  /// In en, this message translates to:
  /// **'Back to full line view'**
  String get fullView;

  /// No description provided for @gpsSignalExcellent.
  ///
  /// In en, this message translates to:
  /// **'Excellent signal'**
  String get gpsSignalExcellent;

  /// No description provided for @gpsSignalGood.
  ///
  /// In en, this message translates to:
  /// **'Good signal'**
  String get gpsSignalGood;

  /// No description provided for @gpsSignalFair.
  ///
  /// In en, this message translates to:
  /// **'Fair signal'**
  String get gpsSignalFair;

  /// No description provided for @gpsSignalPoor.
  ///
  /// In en, this message translates to:
  /// **'Poor signal'**
  String get gpsSignalPoor;

  /// No description provided for @gpsStale.
  ///
  /// In en, this message translates to:
  /// **'Data outdated'**
  String get gpsStale;

  /// No description provided for @gpsAcquiring.
  ///
  /// In en, this message translates to:
  /// **'Acquiring GPS…'**
  String get gpsAcquiring;

  /// No description provided for @approxLocation.
  ///
  /// In en, this message translates to:
  /// **'Approximate position (network) — connecting to satellites…'**
  String get approxLocation;

  /// No description provided for @panelGpsLabel.
  ///
  /// In en, this message translates to:
  /// **'GPS signal'**
  String get panelGpsLabel;
  /// No description provided for @panelSatsLabel.
  ///
  /// In en, this message translates to:
  /// **'Satellites'**
  String get panelSatsLabel;
  /// No description provided for @panelSpeedLabel.
  ///
  /// In en, this message translates to:
  /// **'Speed'**
  String get panelSpeedLabel;
  /// No description provided for @panelNetLabel.
  ///
  /// In en, this message translates to:
  /// **'Network'**
  String get panelNetLabel;
  /// No description provided for @satsUsedInView.
  ///
  /// In en, this message translates to:
  /// **'used · in view'**
  String get satsUsedInView;
  /// No description provided for @satsStandby.
  ///
  /// In en, this message translates to:
  /// **'Standby'**
  String get satsStandby;
  /// No description provided for @trainMoving.
  ///
  /// In en, this message translates to:
  /// **'Moving'**
  String get trainMoving;
  /// No description provided for @trainStopped.
  ///
  /// In en, this message translates to:
  /// **'Stationary'**
  String get trainStopped;
  /// No description provided for @netWifi.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi'**
  String get netWifi;
  /// No description provided for @netCellular.
  ///
  /// In en, this message translates to:
  /// **'Mobile data'**
  String get netCellular;
  /// No description provided for @netEthernet.
  ///
  /// In en, this message translates to:
  /// **'Ethernet'**
  String get netEthernet;
  /// No description provided for @netOther.
  ///
  /// In en, this message translates to:
  /// **'Other network'**
  String get netOther;
  /// No description provided for @netNoInternet.
  ///
  /// In en, this message translates to:
  /// **'No internet'**
  String get netNoInternet;
  /// No description provided for @netDisconnected.
  ///
  /// In en, this message translates to:
  /// **'No connection'**
  String get netDisconnected;
  /// No description provided for @netChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get netChecking;
  /// No description provided for @netOnline.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get netOnline;

  /// No description provided for @acqSearching.
  ///
  /// In en, this message translates to:
  /// **'Searching for satellites… ({n} s)'**
  String acqSearching(int n);
  /// No description provided for @acqSats.
  ///
  /// In en, this message translates to:
  /// **'Satellites in view/used: {counts}'**
  String acqSats(String counts);
  /// No description provided for @acqTipCold.
  ///
  /// In en, this message translates to:
  /// **'Cold start can take 1–2 minutes — keep the phone still under an open sky (internet ON speeds it up).'**
  String get acqTipCold;
  /// No description provided for @acqTipPoorSky.
  ///
  /// In en, this message translates to:
  /// **'Very few satellites visible — the sky is blocked. Move outdoors, away from buildings, roofs and windows.'**
  String get acqTipPoorSky;
  /// No description provided for @acqTipAgps.
  ///
  /// In en, this message translates to:
  /// **'Satellites visible but not locking — make sure mobile data/Wi-Fi is ON so A-GPS downloads fresh orbit data, and keep still.'**
  String get acqTipAgps;

  /// No description provided for @gpsLost.
  ///
  /// In en, this message translates to:
  /// **'GPS lost — last known position'**
  String get gpsLost;

  /// No description provided for @lastUpdate.
  ///
  /// In en, this message translates to:
  /// **'Last update'**
  String get lastUpdate;

  /// No description provided for @secondsShort.
  ///
  /// In en, this message translates to:
  /// **'{n} s'**
  String secondsShort(int n);
  /// No description provided for @alarm.
  ///
  /// In en, this message translates to:
  /// **'Arrival alarm'**
  String get alarm;

  /// No description provided for @alarmIntro.
  ///
  /// In en, this message translates to:
  /// **'Ring when the train approaches the chosen station, and optionally send an SMS to another phone.'**
  String get alarmIntro;

  /// No description provided for @alarmTargetStation.
  ///
  /// In en, this message translates to:
  /// **'Target station'**
  String get alarmTargetStation;

  /// No description provided for @alarmTriggerDistance.
  ///
  /// In en, this message translates to:
  /// **'Alert distance before the station'**
  String get alarmTriggerDistance;

  /// No description provided for @alarmSoundOn.
  ///
  /// In en, this message translates to:
  /// **'Alarm sound'**
  String get alarmSoundOn;

  /// No description provided for @alarmSmsOn.
  ///
  /// In en, this message translates to:
  /// **'Send an SMS on arrival'**
  String get alarmSmsOn;

  /// No description provided for @alarmSmsPhone.
  ///
  /// In en, this message translates to:
  /// **'Recipient phone number'**
  String get alarmSmsPhone;

  /// No description provided for @alarmSmsMessage.
  ///
  /// In en, this message translates to:
  /// **'Message text'**
  String get alarmSmsMessage;

  /// No description provided for @alarmSmsTokensHint.
  ///
  /// In en, this message translates to:
  /// **'{station}, {pk} and {time} are filled in automatically'**
  String alarmSmsTokensHint(String station, String pk, String time);

  /// No description provided for @alarmDefaultMessage.
  ///
  /// In en, this message translates to:
  /// **'Train arrived at {station} ({pk}) at {time}'**
  String alarmDefaultMessage(String station, String pk, String time);

  /// No description provided for @alarmArm.
  ///
  /// In en, this message translates to:
  /// **'Arm the alarm'**
  String get alarmArm;

  /// No description provided for @alarmDisarm.
  ///
  /// In en, this message translates to:
  /// **'Disarm the alarm'**
  String get alarmDisarm;

  /// No description provided for @alarmArmedFor.
  ///
  /// In en, this message translates to:
  /// **'Alarm armed — watching {station}'**
  String alarmArmedFor(String station);

  /// No description provided for @alarmNeedStation.
  ///
  /// In en, this message translates to:
  /// **'Choose the target station first'**
  String get alarmNeedStation;

  /// No description provided for @alarmNeedPhone.
  ///
  /// In en, this message translates to:
  /// **'Enter the recipient phone number'**
  String get alarmNeedPhone;

  /// No description provided for @alarmInvalidPhone.
  ///
  /// In en, this message translates to:
  /// **'Invalid phone number'**
  String get alarmInvalidPhone;

  /// No description provided for @alarmNeedTracking.
  ///
  /// In en, this message translates to:
  /// **'Start tracking so the alarm can watch the position'**
  String get alarmNeedTracking;

  /// No description provided for @alarmAlreadyInRange.
  ///
  /// In en, this message translates to:
  /// **'You are already inside the alert zone — it will fire after leaving then approaching again'**
  String get alarmAlreadyInRange;

  /// No description provided for @alarmWaitingFix.
  ///
  /// In en, this message translates to:
  /// **'Waiting for a GPS fix…'**
  String get alarmWaitingFix;

  /// No description provided for @alarmDistanceNow.
  ///
  /// In en, this message translates to:
  /// **'{km} km from {station}'**
  String alarmDistanceNow(String km, String station);

  /// No description provided for @alarmFiredTitle.
  ///
  /// In en, this message translates to:
  /// **'Arriving at {station}'**
  String alarmFiredTitle(String station);

  /// No description provided for @alarmStop.
  ///
  /// In en, this message translates to:
  /// **'Stop the alarm'**
  String get alarmStop;

  /// No description provided for @alarmSmsQueued.
  ///
  /// In en, this message translates to:
  /// **'SMS handed to the phone for {phone}'**
  String alarmSmsQueued(String phone);

  /// No description provided for @alarmSmsSentOk.
  ///
  /// In en, this message translates to:
  /// **'SMS sent'**
  String get alarmSmsSentOk;

  /// No description provided for @alarmSmsFailed.
  ///
  /// In en, this message translates to:
  /// **'SMS failed: {error}'**
  String alarmSmsFailed(String error);

  /// No description provided for @alarmSmsOpenComposer.
  ///
  /// In en, this message translates to:
  /// **'Open the SMS app'**
  String get alarmSmsOpenComposer;

  /// No description provided for @alarmSmsNoPermission.
  ///
  /// In en, this message translates to:
  /// **'SMS permission missing — the message was opened in the SMS app, press send'**
  String get alarmSmsNoPermission;

  /// No description provided for @alarmGrantSms.
  ///
  /// In en, this message translates to:
  /// **'Grant SMS permission'**
  String get alarmGrantSms;

  /// No description provided for @alarmSmsPermissionOk.
  ///
  /// In en, this message translates to:
  /// **'SMS permission granted — the message will be sent automatically'**
  String get alarmSmsPermissionOk;

  /// No description provided for @alarmLastEvent.
  ///
  /// In en, this message translates to:
  /// **'Last alarm'**
  String get alarmLastEvent;

  /// No description provided for @alarmFiredAt.
  ///
  /// In en, this message translates to:
  /// **'{station} at {time}'**
  String alarmFiredAt(String station, String time);

  /// No description provided for @alarmThresholdShort.
  ///
  /// In en, this message translates to:
  /// **'{m} m'**
  String alarmThresholdShort(int m);

  /// No description provided for @alarmDistanceShort.
  ///
  /// In en, this message translates to:
  /// **'{km} km'**
  String alarmDistanceShort(String km);

}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['ar', 'en', 'fr'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'ar':
      return AppLocalizationsAr();
    case 'en':
      return AppLocalizationsEn();
    case 'fr':
      return AppLocalizationsFr();
  }

  throw FlutterError(
      'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
      'an issue with the localizations generation tool. Please file an issue '
      'on GitHub with a reproducible sample app and the gen-l10n configuration '
      'that was used.');
  /// No description provided for @recordTrack.
  ///
  /// In en, this message translates to:
  /// **'Record track'**
  String get recordTrack;

  /// No description provided for @stopRecording.
  ///
  /// In en, this message translates to:
  /// **'Stop and save track'**
  String get stopRecording;

  /// No description provided for @tracks.
  ///
  /// In en, this message translates to:
  /// **'Tracks'**
  String get tracks;

  /// No description provided for @tracksEmpty.
  ///
  /// In en, this message translates to:
  /// **'No saved tracks yet — tap the red record button when you leave, stop it on arrival and the trip is saved.'**
  String get tracksEmpty;

  /// No description provided for @trackSaved.
  ///
  /// In en, this message translates to:
  /// **'Track saved'**
  String get trackSaved;

  /// No description provided for @trackTooShort.
  ///
  /// In en, this message translates to:
  /// **'Track too short — move a little before stopping'**
  String get trackTooShort;

  /// No description provided for @trackName.
  ///
  /// In en, this message translates to:
  /// **'Track name (optional)'**
  String get trackName;

  /// No description provided for @trackRecordingStarted.
  ///
  /// In en, this message translates to:
  /// **'Recording started — move and the trip is recorded'**
  String get trackRecordingStarted;

  /// No description provided for @trackDiscarded.
  ///
  /// In en, this message translates to:
  /// **'Track discarded'**
  String get trackDiscarded;

  /// No description provided for @trackDeleted.
  ///
  /// In en, this message translates to:
  /// **'Track deleted'**
  String get trackDeleted;

  /// No description provided for @deleteTrack.
  ///
  /// In en, this message translates to:
  /// **'Delete track'**
  String get deleteTrack;

  /// No description provided for @showTrack.
  ///
  /// In en, this message translates to:
  /// **'Show track'**
  String get showTrack;

  /// No description provided for @hideTrack.
  ///
  /// In en, this message translates to:
  /// **'Hide track'**
  String get hideTrack;

  /// No description provided for @trackStats.
  ///
  /// In en, this message translates to:
  /// **'{km} km · {time} · {n} points'**
  String trackStats(String km, String time, int n);

}
