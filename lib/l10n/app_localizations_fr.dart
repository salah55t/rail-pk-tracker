// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class AppLocalizationsFr extends AppLocalizations {
  AppLocalizationsFr([String locale = 'fr']) : super(locale);

  @override
  String get appName => 'Rail PK Tracker';

  @override
  String get programmedBy => 'Application programmée par Ferkos salah';

  @override
  String get pkLabel => 'PK (chaînage)';

  @override
  String get speedLabel => 'Vitesse';

  @override
  String get statusOnTrack => 'SUR LA VOIE';

  @override
  String get statusOffTrack => 'HORS VOIE';

  @override
  String get statusEstimated => 'ESTIMÉ (tunnel)';

  @override
  String get statusLowAccuracy => 'PRÉCISION GPS FAIBLE';

  @override
  String get statusNoFix => 'PAS DE FIX GPS';

  @override
  String get statusStopped => 'À L\'ARRÊT';

  @override
  String get directionEast => 'Direction Est (vers Tadjenant)';

  @override
  String get directionWest => 'Direction Ouest (vers Réghaïa)';

  @override
  String get directionStopped => 'À l\'arrêt';

  @override
  String get nextStation => 'Prochaine gare';

  @override
  String distanceToNext(String km) {
    return 'à $km km';
  }

  @override
  String get startTracking => 'Démarrer le suivi';

  @override
  String get stopTracking => 'Arrêter le suivi';

  @override
  String get broadcastInterval => 'Intervalle d\'émission';

  @override
  String minutes(int n) {
    return '$n min';
  }

  @override
  String get settings => 'Paramètres';

  @override
  String get pairing => 'Appairage & suivi';

  @override
  String get language => 'Langue';

  @override
  String get corridorInfo => 'Corridor : Réghaïa → Tadjenant';

  @override
  String corridorLength(String km) {
    return 'Longueur (OSM) : $km km';
  }

  @override
  String stationCount(int n) {
    return 'Gares sur la ligne : $n';
  }

  @override
  String get pkOffset =>
      'Décalage PK (chaînage SNTF absolu de Réghaïa, mètres)';

  @override
  String queuedPackets(int n) {
    return 'File hors-ligne : $n paquets';
  }

  @override
  String get syncDisabled =>
      'Sync non configurée (mode LOCAL-UNIQUE). Ajoutez les clés Firebase dans assets/firebase_config.json.';

  @override
  String get syncActive => 'Sync active';

  @override
  String get syncQueued => 'Hors ligne – paquets en file';

  @override
  String get yourCode => 'Votre code d\'appairage';

  @override
  String get generateCode => 'Générer un code d\'appairage';

  @override
  String get codeValidity => 'Durée de validité du code';

  @override
  String ttlHours(int h) {
    return '$h h';
  }

  @override
  String ttlDays(int d) {
    return '$d jours';
  }

  @override
  String get cancelCode => 'Révoquer le code';

  @override
  String get cancelCodeConfirm =>
      'Le code d\'appairage et sa session seront supprimés du serveur ; les observateurs ne verront plus votre position. Vous pourrez générer un nouveau code ensuite. Continuer ?';

  @override
  String get codeCancelled =>
      'Code d\'appairage révoqué. Générez-en un nouveau si besoin.';

  @override
  String revokeFailed(String reason) {
    return 'Échec de la révocation du code : $reason';
  }

  @override
  String get autoStartFailed =>
      'Démarrage automatique impossible — appuyez sur le bouton de démarrage.';

  @override
  String get enterCode => 'Saisir un code émetteur pour suivre';

  @override
  String get watch => 'Suivre';

  @override
  String get watchMode => 'Suivi du train';

  @override
  String get accuracy => 'Précision GPS';

  @override
  String get permissionNeeded => 'Autorisation de localisation requise';

  @override
  String get backgroundRationale =>
      'Pour continuer le suivi écran éteint, réglez la localisation sur « tout le temps » dans les infos de l\'application.';

  @override
  String startFailed(String reason) {
    return 'Impossible de démarrer le suivi : $reason';
  }

  @override
  String get allowAllTheTime =>
      'Pour le suivi écran éteint, réglez la localisation sur « tout le temps » dans les infos de l\'application.';

  @override
  String get openSettings => 'Ouvrir les infos de l\'application';

  @override
  String get batteryHint =>
      'Désactivez l\'optimisation de batterie pour un suivi fiable en arrière-plan.';

  @override
  String get ok => 'OK';

  @override
  String get cancel => 'Annuler';

  @override
  String get save => 'Enregistrer';

  @override
  String get rawPosition => 'GPS brut';

  @override
  String get snappedPosition => 'Position recalée sur voie';

  @override
  String get corridor => 'Ligne ferroviaire (OSM)';

  @override
  String get waitingGps => 'En attente des fixes GPS…';

  @override
  String get dataUnknown => '–';

  @override
  String get notPaired => 'Non appairé';

  @override
  String get etaToNext => 'Arrivée à la gare suivante';

  @override
  String etaMinutes(int n) {
    return '≈ $n min';
  }

  @override
  String updateEverySeconds(int n) {
    return 'Envoi à Firebase toutes les $n s (le GPS se met à jour en continu)';
  }

  @override
  String get errorLog => 'Journal d\'erreurs';

  @override
  String get viewLog => 'Afficher le journal';

  @override
  String get clearLog => 'Effacer le journal';

  @override
  String get copyLog => 'Copier';

  @override
  String get logEmpty => 'Journal vide — aucune erreur enregistrée.';

  @override
  String get copiedToClipboard => 'Copié dans le presse-papiers.';

  @override
  String get viewStrip => 'Vue bande le long de la ligne';

  @override
  String get viewNorthUp => 'Vue nord vers le haut';

  @override
  String get nearestPkLabel => 'Point le plus proche (PK)';

  @override
  String offTrackNearest(String km) {
    return 'Hors voie — point le plus proche à $km km';
  }

  @override
  String get locateMe => 'Afficher ma position GPS';

  @override
  String get fullView => 'Retour à la vue complète de la ligne';

  @override
  String get gpsSignalExcellent => 'Signal excellent';

  @override
  String get gpsSignalGood => 'Bon signal';

  @override
  String get gpsSignalFair => 'Signal moyen';

  @override
  String get gpsSignalPoor => 'Signal faible';

  @override
  String get gpsStale => 'Données anciennes';

  @override

  @override
  String get approxLocation => 'Position approximative (réseau) — connexion aux satellites…';

  @override
  String get panelGpsLabel => 'Signal GPS';

  @override
  String get panelSatsLabel => 'Satellites';

  @override
  String get panelSpeedLabel => 'Vitesse';

  @override
  String get panelNetLabel => 'Réseau';

  @override
  String get satsUsedInView => 'utilisés · visibles';

  @override
  String get satsStandby => 'Veille';

  @override
  String get trainMoving => 'En mouvement';

  @override
  String get trainStopped => 'À l\'arrêt';

  @override
  String get netWifi => 'Wi-Fi';

  @override
  String get netCellular => 'Données mobiles';

  @override
  String get netEthernet => 'Ethernet';

  @override
  String get netOther => 'Autre réseau';

  @override
  String get netNoInternet => 'Sans Internet';

  @override
  String get netDisconnected => 'Pas de connexion';

  @override
  String get netChecking => 'Vérification…';

  @override
  String get netOnline => 'En ligne';

  @override
  String acqSearching(int n) {
    return 'Recherche des satellites… ($n s)';
  }

  @override
  String acqSats(String counts) {
    return 'Satellites visibles/utilisés: $counts';
  }

  @override
  String get acqTipCold => 'Le premier verrouillage peut prendre 1–2 min — gardez le téléphone immobile sous un ciel dégagé (internet actif accélère).';

  @override
  String get acqTipPoorSky => 'Très peu de satellites visibles — ciel obstrué. Sortez à découvert, loin des bâtiments et des vitres.';

  @override
  String get acqTipAgps => 'Satellites visibles mais sans verrouillage — activez les données/Wi-Fi pour l’A-GPS et restez immobile.';
  String get gpsAcquiring => 'Acquisition GPS…';

  @override
  String get gpsLost => 'GPS perdu — dernière position connue';

  @override
  String get lastUpdate => 'Dernière mise à jour';

  @override
  String secondsShort(int n) {
    return '$n s';
  }

  @override
  String get alarm => 'Alarme d\'arrivée';

  @override
  String get alarmIntro => 'Sonner à l\'approche de la gare choisie et envoyer optionnellement un SMS vers un autre téléphone.';

  @override
  String get alarmTargetStation => 'Gare cible';

  @override
  String get alarmTriggerDistance => 'Distance d\'alerte avant la gare';

  @override
  String get alarmSoundOn => 'Sonnerie d\'alarme';

  @override
  String get alarmSmsOn => 'Envoyer un SMS à l\'arrivée';

  @override
  String get alarmSmsPhone => 'Numéro de téléphone du destinataire';

  @override
  String get alarmSmsMessage => 'Texte du message';

  @override
  String alarmSmsTokensHint(String station, String pk, String time) {
    return '$station, $pk et $time sont remplis automatiquement';
  }

  @override
  String alarmDefaultMessage(String station, String pk, String time) {
    return 'Le train est arrivé à $station ($pk) à $time';
  }

  @override
  String get alarmArm => 'Armer l\'alarme';

  @override
  String get alarmDisarm => 'Désarmer l\'alarme';

  @override
  String alarmArmedFor(String station) {
    return 'Alarme armée — surveillance de $station';
  }

  @override
  String get alarmNeedStation => 'Choisissez d\'abord la gare cible';

  @override
  String get alarmNeedPhone => 'Entrez le numéro du destinataire';

  @override
  String get alarmInvalidPhone => 'Numéro de téléphone invalide';

  @override
  String get alarmNeedTracking => 'Démarrez le suivi pour que l\'alarme surveille la position';

  @override
  String get alarmAlreadyInRange => 'Vous êtes déjà dans la zone — l\'alarme se déclenchera après la sortie puis un nouveau rapprochement';

  @override
  String get alarmWaitingFix => 'En attente d\'une position GPS…';

  @override
  String alarmDistanceNow(String km, String station) {
    return '$km km de $station';
  }

  @override
  String alarmFiredTitle(String station) {
    return 'Arrivée à $station';
  }

  @override
  String get alarmStop => 'Arrêter l\'alarme';

  @override
  String alarmSmsQueued(String phone) {
    return 'SMS remis au téléphone pour $phone';
  }

  @override
  String get alarmSmsSentOk => 'SMS envoyé';

  @override
  String alarmSmsFailed(String error) {
    return 'Échec du SMS : $error';
  }

  @override
  String get alarmSmsOpenComposer => 'Ouvrir l\'application SMS';

  @override
  String get alarmSmsNoPermission => 'Autorisation SMS manquante — le message a été ouvert dans l\'application SMS, appuyez sur envoyer';

  @override
  String get alarmGrantSms => 'Accorder l\'autorisation SMS';

  @override
  String get alarmSmsPermissionOk => 'Autorisation SMS accordée — le message sera envoyé automatiquement';

  @override
  String get alarmLastEvent => 'Dernière alarme';

  @override
  String alarmFiredAt(String station, String time) {
    return '$station à $time';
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
