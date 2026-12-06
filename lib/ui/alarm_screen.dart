// ignore_for_file: deprecated_member_use

/// Arrival alarm setup: choose the target station, the alert distance, the
/// alarm sound and an optional automatic SMS to a phone number. Shows the
/// live distance while armed and the outcome of the last alarm.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/arrival_alarm_service.dart';
import '../services/alarm_logic.dart';
import '../services/geo_utils.dart';
import 'corridor_painter.dart';

class AlarmScreen extends ConsumerStatefulWidget {
  const AlarmScreen({super.key});

  @override
  ConsumerState<AlarmScreen> createState() => _AlarmScreenState();
}

class _AlarmScreenState extends ConsumerState<AlarmScreen> {
  Station? _station;
  double _threshold = 1000;
  bool _sound = true;
  bool _sms = false;
  bool _prefilled = false;
  String? _info; // non-blocking hint under the arm button
  final _phoneCtl = TextEditingController();
  final _msgCtl = TextEditingController();

  @override
  void dispose() {
    _phoneCtl.dispose();
    _msgCtl.dispose();
    super.dispose();
  }

  void _prefillFromService(ArrivalAlarmService svc, AppLocalizations l) {
    // Wait until the persisted config has been restored, then prefill once.
    if (_prefilled || !svc.loaded) return;
    _prefilled = true;
    _sound = svc.soundEnabled;
    _sms = svc.smsEnabled;
    _threshold = svc.thresholdM;
    if (svc.phone.isNotEmpty) _phoneCtl.text = svc.phone;
    _msgCtl.text = svc.messageTemplate.isNotEmpty
        ? svc.messageTemplate
        : l.alarmDefaultMessage('{station}', '{pk}', '{time}');
    final cfg = svc.config;
    if (cfg != null) {
      // Preselect the previously armed station.
      final corridorAsync = ref.read(corridorProvider).asData;
      if (corridorAsync != null) {
        for (final s in corridorAsync.value.stations) {
          if (s.osmId == cfg.stationOsmId || s.pkM == cfg.stationPkM) {
            _station = s;
            break;
          }
        }
      }
    }
  }

  String _stationLabel(Station s, String lang) {
    if (lang == 'ar' && s.nameAr.isNotEmpty) return s.nameAr;
    return s.name.isNotEmpty ? s.name : s.nameFr;
  }

  Future<void> _arm() async {
    final l = AppLocalizations.of(context)!;
    final svc = ref.read(arrivalAlarmProvider);
    final controller = ref.read(trackingControllerProvider);
    final lang = Localizations.localeOf(context).languageCode;
    setState(() => _info = null);

    if (_station == null) {
      setState(() => _info = l.alarmNeedStation);
      return;
    }
    final phone = ArrivalAlarmLogic.normalizePhone(_phoneCtl.text);
    if (_sms && phone.isEmpty) {
      setState(() => _info = l.alarmInvalidPhone);
      return;
    }
    // SMS permission is requested AT ARM TIME so the automatic send works
    // later; a denial is not fatal (fallback: SMS app opens prefilled).
    if (_sms) {
      final granted = await svc.requestSmsPermission();
      if (!granted && mounted) {
        setState(() => _info = l.alarmSmsNoPermission);
      }
    }
    final s = _station!;
    final msg = _msgCtl.text.trim().isEmpty
        ? l.alarmDefaultMessage('{station}', '{pk}', '{time}')
        : _msgCtl.text.trim();
    final err = await svc.arm(ArrivalAlarmConfig(
      stationOsmId: s.osmId,
      stationNameAr: s.nameAr,
      stationNameFr: s.nameFr,
      stationLat: s.lat,
      stationLon: s.lon,
      stationPkM: s.pkM,
      thresholdM: _threshold,
      soundEnabled: _sound,
      smsEnabled: _sms,
      phone: phone,
      messageTemplate: msg,
    ));
    if (!mounted) return;
    if (err == 'invalid_phone') {
      setState(() => _info = l.alarmInvalidPhone);
      return;
    }
    if (err != null) {
      setState(() => _info = err);
      return;
    }
    // Heads-up when arming INSIDE the zone: edge-triggered, so the alarm
    // fires only after leaving + approaching again.
    if (controller.isRunning) {
      final snap = ref.read(snapStateProvider).asData?.value;
      final lat = (snap?['raw_lat'] as num?)?.toDouble();
      final lon = (snap?['raw_lon'] as num?)?.toDouble();
      if (lat != null && lon != null && (lat != 0 || lon != 0)) {
        final dist = haversineM(lat, lon, s.lat, s.lon);
        if (dist <= _threshold) {
          setState(() => _info = l.alarmAlreadyInRange);
        } else {
          setState(() => _info = l
              .alarmDistanceNow(
                  dist / 1000 < 0.1
                      ? (dist / 1000).toStringAsFixed(2)
                      : (dist / 1000).toStringAsFixed(1),
                  _stationLabel(s, lang)));
        }
      }
    } else {
      setState(() => _info = l.alarmNeedTracking);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final lang = Localizations.localeOf(context).languageCode;
    final svc = ref.watch(arrivalAlarmProvider);
    _prefillFromService(svc, l);
    final corridorAsync = ref.watch(corridorProvider);
    final stations = corridorAsync.asData?.value.stations ?? const <Station>[];
    final tracking = ref.watch(trackingControllerProvider).isRunning;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(l.alarm,
            style: const TextStyle(
                color: CorridorPainter.neonGreen,
                fontWeight: FontWeight.bold)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Text(l.alarmIntro,
                style: TextStyle(color: Colors.grey.shade400, fontSize: 13.5)),
            const SizedBox(height: 16),

            // ---- Armed status card ----
            if (svc.isArmed && svc.config != null) ...[
              _armedCard(l, lang, svc),
              const SizedBox(height: 16),
            ],

            // ---- Form ----
            if (!svc.isArmed) ...[
              _sectionTitle(l.alarmTargetStation),
              DropdownButtonFormField<Station>(
                value: _station,
                dropdownColor: const Color(0xFF101010),
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  prefixIcon:
                      const Icon(Icons.train, color: Colors.white54),
                  hintText: l.alarmNeedStation,
                  hintStyle: TextStyle(color: Colors.grey.shade600),
                ),
                items: stations
                    .map((s) => DropdownMenuItem(
                          value: s,
                          child: Text(
                              '${_stationLabel(s, lang)}  ·  ${_pkText(s.pkM)}',
                              style: const TextStyle(color: Colors.white)),
                        ))
                    .toList(),
                onChanged: (v) => setState(() => _station = v),
              ),
              const SizedBox(height: 16),
              _sectionTitle(l.alarmTriggerDistance),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [500.0, 1000.0, 2000.0, 3000.0]
                    .map((v) => ChoiceChip(
                          label: Text(l.alarmThresholdShort(v.round())),
                          selected: _threshold == v,
                          selectedColor:
                              CorridorPainter.neonGreen.withValues(alpha: 0.35),
                          backgroundColor: const Color(0xFF101010),
                          labelStyle: TextStyle(
                              color: _threshold == v
                                  ? CorridorPainter.neonGreen
                                  : Colors.white70),
                          side: BorderSide(
                              color: _threshold == v
                                  ? CorridorPainter.neonGreen
                                  : Colors.white24),
                          onSelected: (_) => setState(() => _threshold = v),
                        ))
                    .toList(),
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _sound,
                onChanged: (v) => setState(() => _sound = v),
                activeColor: CorridorPainter.neonGreen,
                secondary: const Icon(Icons.volume_up, color: Colors.white70),
                title: Text(l.alarmSoundOn,
                    style: const TextStyle(color: Colors.white)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _sms,
                onChanged: (v) => setState(() => _sms = v),
                activeColor: CorridorPainter.neonGreen,
                secondary: const Icon(Icons.sms, color: Colors.white70),
                title: Text(l.alarmSmsOn,
                    style: const TextStyle(color: Colors.white)),
              ),
              if (_sms) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _phoneCtl,
                  keyboardType: TextInputType.phone,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: l.alarmSmsPhone,
                    labelStyle: TextStyle(color: Colors.grey.shade500),
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.phone, color: Colors.white54),
                    hintText: '0555 12 34 56',
                    hintStyle: TextStyle(color: Colors.grey.shade700),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _msgCtl,
                  maxLines: 3,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: l.alarmSmsMessage,
                    labelStyle: TextStyle(color: Colors.grey.shade500),
                    border: const OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 6),
                Text(l.alarmSmsTokensHint('{station}', '{pk}', '{time}'),
                    style: TextStyle(
                        color: Colors.grey.shade600, fontSize: 12)),
              ],
              const SizedBox(height: 20),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: CorridorPainter.neonGreen,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                icon: const Icon(Icons.alarm_add),
                label: Text(l.alarmArm,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold)),
                onPressed: _arm,
              ),
              if (!tracking) ...[
                const SizedBox(height: 10),
                Row(children: [
                  Icon(Icons.info_outline,
                      size: 16, color: Colors.amber.shade300),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(l.alarmNeedTracking,
                        style: TextStyle(
                            color: Colors.amber.shade300, fontSize: 12.5)),
                  ),
                ]),
              ],
            ],

            if (_info != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF101010),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white24),
                ),
                child: Row(children: [
                  const Icon(Icons.notifications_active,
                      size: 18, color: CorridorPainter.neonGreen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_info!,
                        style: TextStyle(
                            color: Colors.grey.shade200, fontSize: 13)),
                  ),
                ]),
              ),
            ],

            // ---- Last fired event ----
            if (svc.lastEvent != null) ...[
              const SizedBox(height: 20),
              _sectionTitle(l.alarmLastEvent),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF101010),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: CorridorPainter.neonRed.withValues(alpha: 0.4)),
                ),
                child: Text(
                  l.alarmFiredAt(
                      svc.lastEvent!.stationLabel,
                      '${svc.lastEvent!.firedAt.hour.toString().padLeft(2, '0')}:${svc.lastEvent!.firedAt.minute.toString().padLeft(2, '0')}'),
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String t) => Text(t,
      style: const TextStyle(
          color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600));

  Widget _armedCard(AppLocalizations l, String lang, ArrivalAlarmService svc) {
    final cfg = svc.config!;
    final label = (lang == 'ar' && cfg.stationNameAr.isNotEmpty)
        ? cfg.stationNameAr
        : (cfg.stationNameFr.isNotEmpty
            ? cfg.stationNameFr
            : cfg.stationNameAr);
    final d = svc.distanceM;
    final inRange = d != null && d <= cfg.thresholdM;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0A140A),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: CorridorPainter.neonGreen.withValues(alpha: 0.6), width: 1.2),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.alarm_on, color: CorridorPainter.neonGreen),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
                l.alarmArmedFor(label),
                style: const TextStyle(
                    color: CorridorPainter.neonGreen,
                    fontWeight: FontWeight.bold,
                    fontSize: 14.5)),
          ),
        ]),
        const SizedBox(height: 8),
        Text(
          d == null
              ? l.alarmWaitingFix
              : l.alarmDistanceNow(
                      d / 1000 < 0.1
                          ? (d / 1000).toStringAsFixed(2)
                          : (d / 1000).toStringAsFixed(1), label),
          style: TextStyle(
              color: inRange ? CorridorPainter.neonRed : Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace'),
        ),
        const SizedBox(height: 4),
        Text(
            '${l.alarmTriggerDistance}: ${l.alarmThresholdShort(cfg.thresholdM.round())}'
            '${cfg.smsEnabled ? ' · SMS → ${cfg.phone}' : ''}',
            style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: CorridorPainter.neonRed,
            side: BorderSide(
                color: CorridorPainter.neonRed.withValues(alpha: 0.6)),
          ),
          icon: const Icon(Icons.alarm_off, size: 18),
          label: Text(l.alarmDisarm),
          onPressed: () => ref.read(arrivalAlarmProvider).disarm(),
        ),
      ]),
    );
  }

  String _pkText(double m) {
    final km = m ~/ 1000;
    final rem = (m - km * 1000).round();
    return 'PK ${km.toString().padLeft(3, '0')}+${rem.toString().padLeft(3, '0')}';
  }
}
