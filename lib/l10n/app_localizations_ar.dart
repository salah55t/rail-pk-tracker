// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Arabic (`ar`).
class AppLocalizationsAr extends AppLocalizations {
  AppLocalizationsAr([String locale = 'ar']) : super(locale);

  @override
  String get appName => 'متتبع أعمدة السكة';

  @override
  String get programmedBy => 'برمجة التطبيق من طرف Ferkos salah';

  @override
  String get pkLabel => 'عمود الكيلومتر (PK)';

  @override
  String get speedLabel => 'السرعة';

  @override
  String get statusOnTrack => 'على السكة';

  @override
  String get statusOffTrack => 'خارج السكة';

  @override
  String get statusEstimated => 'تقدير (نفق)';

  @override
  String get statusLowAccuracy => 'دقة GPS ضعيفة';

  @override
  String get statusNoFix => 'لا توجد إشارة GPS';

  @override
  String get statusStopped => 'متوقف';

  @override
  String get directionEast => 'اتجاه شرقي (نحو تاجنانت)';

  @override
  String get directionWest => 'اتجاه غربي (نحو الرغاية)';

  @override
  String get directionStopped => 'متوقف';

  @override
  String get nextStation => 'المحطة التالية';

  @override
  String distanceToNext(String km) {
    return 'على بُعد $km كم';
  }

  @override
  String get startTracking => 'بدء التتبع';

  @override
  String get stopTracking => 'إيقاف التتبع';

  @override
  String get broadcastInterval => 'فترة الإرسال';

  @override
  String minutes(int n) {
    return '$n دقيقة';
  }

  @override
  String get settings => 'الإعدادات';

  @override
  String get pairing => 'الاقتران والمتابعة';

  @override
  String get language => 'اللغة';

  @override
  String get corridorInfo => 'الممر: الرغاية ← تاجنانت';

  @override
  String corridorLength(String km) {
    return 'الطول (OSM): $km كم';
  }

  @override
  String stationCount(int n) {
    return 'المحطات على الخط: $n';
  }

  @override
  String get pkOffset =>
      'إزاحة PK (العمود المطلق لـ SNTF عند الرغاية، بالأمتار)';

  @override
  String queuedPackets(int n) {
    return 'قائمة عدم الاتصال: $n حزمة';
  }

  @override
  String get syncDisabled =>
      'المزامنة غير مهيأة (وضع محلي فقط). أضف مفاتيح Firebase في assets/firebase_config.json.';

  @override
  String get syncActive => 'المزامنة نشطة';

  @override
  String get syncQueued => 'غير متصل – الحزم في القائمة';

  @override
  String get yourCode => 'رمز الاقتران الخاص بك';

  @override
  String get generateCode => 'إنشاء رمز اقتران';

  @override
  String get codeValidity => 'مدة صلاحية الرمز';

  @override
  String ttlHours(int h) {
    return '$h سا';
  }

  @override
  String ttlDays(int d) {
    return '$d أيام';
  }

  @override
  String get cancelCode => 'إلغاء الرمز';

  @override
  String get cancelCodeConfirm =>
      'سيتم حذف رمز الاقتران وجلسته من الخادم، ولن يستطيع المتابعون بعد الآن رؤية موقعك. يمكن إنشاء رمز جديد بعد ذلك. هل تريد المتابعة؟';

  @override
  String get codeCancelled =>
      'تم إلغاء رمز الاقتران. أنشئ رمزاً جديداً عند الحاجة.';

  @override
  String revokeFailed(String reason) {
    return 'تعذّر إلغاء الرمز: $reason';
  }

  @override
  String get autoStartFailed =>
      'تعذّر بدء التتبع تلقائياً — اضغط زر البدء للمحاولة.';

  @override
  String get enterCode => 'أدخل رمز المُرسل للمتابعة';

  @override
  String get watch => 'متابعة';

  @override
  String get watchMode => 'متابعة القطار';

  @override
  String get accuracy => 'دقة GPS';

  @override
  String get permissionNeeded => 'إذن الموقع مطلوب';

  @override
  String get backgroundRationale =>
      'لمواصلة التتبع مع الشاشة مطفأة، اختر «السماح دائماً» للموقع في معلومات التطبيق.';

  @override
  String startFailed(String reason) {
    return 'تعذّر بدء التتبع: $reason';
  }

  @override
  String get allowAllTheTime =>
      'للتتبع مع الشاشة مطفأة، اختر «السماح دائماً» للموقع في معلومات التطبيق.';

  @override
  String get openSettings => 'فتح معلومات التطبيق';

  @override
  String get batteryHint =>
      'أوقف تحسين البطارية لهذا التطبيق لتتبع موثوق في الخلفية.';

  @override
  String get ok => 'حسناً';

  @override
  String get cancel => 'إلغاء';

  @override
  String get save => 'حفظ';

  @override
  String get rawPosition => 'GPS الخام';

  @override
  String get snappedPosition => 'الموضع المُلصق على السكة';

  @override
  String get corridor => 'خط السكة (OSM)';

  @override
  String get waitingGps => 'في انتظار إشارات GPS…';

  @override
  String get dataUnknown => '–';

  @override
  String get notPaired => 'غير مقترن';

  @override
  String get etaToNext => 'الوصول للمحطة التالية';

  @override
  String etaMinutes(int n) {
    return '≈ $n د';
  }

  @override
  String updateEverySeconds(int n) {
    return 'الإرسال إلى Firebase كل $n ثانية (تتبع GPS يتحدث دائماً بأقصى معدل)';
  }

  @override
  String get errorLog => 'سجل الأخطاء';

  @override
  String get viewLog => 'عرض السجل';

  @override
  String get clearLog => 'مسح السجل';

  @override
  String get copyLog => 'نسخ';

  @override
  String get logEmpty => 'السجل فارغ — لا توجد أخطاء مسجّلة.';

  @override
  String get copiedToClipboard => 'تم النسخ إلى الحافظة.';

  @override
  String get viewStrip => 'عرض شريطي على طول السكة';

  @override
  String get viewNorthUp => 'عرض بالشمال للأعلى';

  @override
  String get nearestPkLabel => 'أقرب نقطة على السكة (PK)';

  @override
  String offTrackNearest(String km) {
    return 'أنت خارج السكة — أقرب نقطة على بُعد $km كم';
  }

  @override
  String get locateMe => 'إظهار موقعي';

  @override
  String get fullView => 'العودة إلى العرض الكامل للخط';

  @override
  String get gpsSignalExcellent => 'إشارة ممتازة';

  @override
  String get gpsSignalGood => 'إشارة جيدة';

  @override
  String get gpsSignalFair => 'إشارة متوسطة';

  @override
  String get gpsSignalPoor => 'إشارة ضعيفة';

  @override
  String get gpsStale => 'بيانات قديمة';

  @override

  @override
  String get approxLocation => 'موقع تقريبي (شبكة) — جارٍ الاتصال بالأقمار…';

  @override
  String get panelGpsLabel => 'إشارة GPS';

  @override
  String get panelSatsLabel => 'الأقمار';

  @override
  String get panelSpeedLabel => 'السرعة';

  @override
  String get panelNetLabel => 'الشبكة';

  @override
  String get satsUsedInView => 'مستخدم · مرئي';

  @override
  String get satsStandby => 'استعداد';

  @override
  String get trainMoving => 'في حركة';

  @override
  String get trainStopped => 'متوقف';

  @override
  String get netWifi => 'واي فاي';

  @override
  String get netCellular => 'بيانات الجوال';

  @override
  String get netEthernet => 'إيثرنت';

  @override
  String get netOther => 'شبكة أخرى';

  @override
  String get netNoInternet => 'بدون إنترنت';

  @override
  String get netDisconnected => 'لا يوجد اتصال';

  @override
  String get netChecking => 'جارٍ الفحص…';

  @override
  String get netOnline => 'متصلة';

  @override
  String acqSearching(int n) {
    return 'جارٍ البحث عن الأقمار… ($n ث)';
  }

  @override
  String acqSats(String counts) {
    return 'أقمار مرئية/مستخدمة: $counts';
  }

  @override
  String get acqTipCold => 'الإقفال البارد قد يستغرق 1–2 دقيقة — أبقِ الهاتف ثابتاً تحت سماء مكشوفة، وشغّل الإنترنت لتسريع القفل.';

  @override
  String get acqTipPoorSky => 'أقمار مرئية قليلة جداً — السماء محجوبة. انتقل إلى مكان مكشوف بعيد عن المباني والأسقف والزجاج.';

  @override
  String get acqTipAgps => 'الأقمار تُرى لكن بلا إقفال — تأكد من تشغيل بيانات الجوال أو Wi-Fi لتحميل بيانات المدار (A-GPS)، وابقَ ثابتاً.';
  String get gpsAcquiring => 'جارٍ اكتساب إشارة GPS…';

  @override
  String get gpsLost => 'انقطع GPS — آخر موقع معروف';

  @override
  String get lastUpdate => 'آخر تحديث';

  @override
  String secondsShort(int n) {
    return '$n ث';
  }

  @override
  String get alarm => 'منبه الوصول';

  @override
  String get alarmIntro => 'يُشغّل المنبه عند الاقتراب من المحطة المختارة، ويمكنه إرسال رسالة SMS إلى هاتف آخر.';

  @override
  String get alarmTargetStation => 'المحطة المستهدفة';

  @override
  String get alarmTriggerDistance => 'مسافة التنبيه قبل المحطة';

  @override
  String get alarmSoundOn => 'صوت المنبه';

  @override
  String get alarmSmsOn => 'إرسال SMS عند الوصول';

  @override
  String get alarmSmsPhone => 'رقم هاتف المستلم';

  @override
  String get alarmSmsMessage => 'نص الرسالة';

  @override
  String alarmSmsTokensHint(String station, String pk, String time) {
    return 'تُستبدل الرموز $station و$pk و$time تلقائياً';
  }

  @override
  String alarmDefaultMessage(String station, String pk, String time) {
    return 'وصل القطار إلى $station ($pk) على الساعة $time';
  }

  @override
  String get alarmArm => 'تفعيل المنبه';

  @override
  String get alarmDisarm => 'إلغاء المنبه';

  @override
  String alarmArmedFor(String station) {
    return 'المنبه مفعّل — يراقب $station';
  }

  @override
  String get alarmNeedStation => 'اختر المحطة المستهدفة أولاً';

  @override
  String get alarmNeedPhone => 'أدخل رقم هاتف المستلم';

  @override
  String get alarmInvalidPhone => 'رقم الهاتف غير صالح';

  @override
  String get alarmNeedTracking => 'شغّل التتبع حتى يتمكن المنبه من مراقبة الموقع';

  @override
  String get alarmAlreadyInRange => 'أنت الآن داخل نطاق التنبيه — سيعمل بعد مغادرة النطاق ثم الاقتراب مجدداً';

  @override
  String get alarmWaitingFix => 'في انتظار إشارة GPS…';

  @override
  String alarmDistanceNow(String km, String station) {
    return '$km كم من $station';
  }

  @override
  String alarmFiredTitle(String station) {
    return 'الوصول إلى $station';
  }

  @override
  String get alarmStop => 'إيقاف المنبه';

  @override
  String alarmSmsQueued(String phone) {
    return 'تم تسليم الرسالة إلى الهاتف لإرسالها إلى $phone';
  }

  @override
  String get alarmSmsSentOk => 'أُرسلت الرسالة بنجاح';

  @override
  String alarmSmsFailed(String error) {
    return 'فشل إرسال الرسالة: $error';
  }

  @override
  String get alarmSmsOpenComposer => 'فتح تطبيق الرسائل';

  @override
  String get alarmSmsNoPermission => 'إذن الرسائل غير ممنوح — فُتحت الرسالة في تطبيق الرسائل، اضغط إرسال';

  @override
  String get alarmGrantSms => 'منح إذن الرسائل';

  @override
  String get alarmSmsPermissionOk => 'تم منح إذن الرسائل — ستُرسل الرسالة تلقائياً';

  @override
  String get alarmLastEvent => 'آخر تنبيه';

  @override
  String alarmFiredAt(String station, String time) {
    return '$station على الساعة $time';
  }

  @override
  String alarmThresholdShort(int m) {
    return '$m م';
  }

  @override
  String alarmDistanceShort(String km) {
    return '$km كم';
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
