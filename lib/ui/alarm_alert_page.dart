// ignore_for_file: deprecated_member_use

/// Full-screen arrival alert: shown when the alarm fires. Red pulsing
/// surface, station + PK + time, the SMS outcome, and a single big STOP
/// button (the back gesture is blocked so the alarm cannot be dismissed
/// accidentally). The native ringer keeps ringing until STOP is pressed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';

import '../providers/providers.dart';
import '../services/arrival_alarm_service.dart';
import 'corridor_painter.dart';

class AlarmAlertPage extends ConsumerStatefulWidget {
  const AlarmAlertPage({super.key});

  @override
  ConsumerState<AlarmAlertPage> createState() => _AlarmAlertPageState();
}

class _AlarmAlertPageState extends ConsumerState<AlarmAlertPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  bool _stopped = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 700))
      ..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    // Safety net: never leave the native ringer running after this page is
    // closed by any path.
    if (!_stopped) {
      try {
        unawaited(ref.read(arrivalAlarmProvider).stopRinger());
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _stop() async {
    _stopped = true;
    final svc = ref.read(arrivalAlarmProvider);
    await svc.stopRinger();
    svc.dismissAlert();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final svc = ref.watch(arrivalAlarmProvider);
    final event = svc.pendingEvent;
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFF1A0505),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScaleTransition(
                  scale: Tween(begin: 0.85, end: 1.15).animate(
                      CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
                  child: const Icon(Icons.notifications_active,
                      color: CorridorPainter.neonRed, size: 110),
                ),
                const SizedBox(height: 28),
                Text(
                  event != null
                      ? l.alarmFiredTitle(event.stationLabel)
                      : l.alarm,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 30,
                      fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  event != null
                      ? '${l.alarmFiredAt(event.stationLabel, _hhmm(event.firedAt))} · ${event.stationPkM > 0 ? 'PK ${_pkText(event.stationPkM)}' : ''}'
                      : '',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade300, fontSize: 15),
                ),
                const SizedBox(height: 20),
                if (event != null) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: CorridorPainter.neonRed.withValues(alpha: 0.5)),
                    ),
                    child: Column(children: [
                      Row(children: [
                        Icon(_smsIcon(event.smsStatus),
                            color: _smsColor(event.smsStatus), size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(_smsText(l, event),
                              style: TextStyle(
                                  color: _smsColor(event.smsStatus),
                                  fontSize: 13.5)),
                        ),
                      ]),
                      if (event.smsStatus == AlarmSmsStatus.failed ||
                          event.smsStatus == AlarmSmsStatus.noPermission) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white38),
                          ),
                          icon: const Icon(Icons.sms_outlined, size: 18),
                          label: Text(l.alarmSmsOpenComposer),
                          onPressed: () {
                            ref
                                .read(arrivalAlarmProvider)
                                .openSmsComposer(event.phone, event.message);
                          },
                        ),
                      ],
                    ]),
                  ),
                ],
                const SizedBox(height: 34),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: CorridorPainter.neonRed,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    textStyle: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  icon: const Icon(Icons.alarm_off, size: 26),
                  label: Text(l.alarmStop),
                  onPressed: _stop,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  String _pkText(double m) {
    final km = m ~/ 1000;
    final rem = (m - km * 1000).round();
    return '${km.toString().padLeft(3, '0')}+${rem.toString().padLeft(3, '0')}';
  }

  IconData _smsIcon(AlarmSmsStatus s) {
    switch (s) {
      case AlarmSmsStatus.queued:
        return Icons.sms;
      case AlarmSmsStatus.failed:
        return Icons.sms_failed;
      case AlarmSmsStatus.noPermission:
        return Icons.sms_outlined;
      case AlarmSmsStatus.notRequested:
        return Icons.notifications;
    }
  }

  Color _smsColor(AlarmSmsStatus s) {
    switch (s) {
      case AlarmSmsStatus.queued:
        return CorridorPainter.neonGreen;
      case AlarmSmsStatus.failed:
      case AlarmSmsStatus.noPermission:
        return Colors.orange.shade300;
      case AlarmSmsStatus.notRequested:
        return Colors.white70;
    }
  }

  String _smsText(AppLocalizations l, ArrivalAlarmEvent e) {
    switch (e.smsStatus) {
      case AlarmSmsStatus.queued:
        return l.alarmSmsQueued(e.phone);
      case AlarmSmsStatus.failed:
        return l.alarmSmsFailed(e.smsError ?? 'error');
      case AlarmSmsStatus.noPermission:
        return l.alarmSmsNoPermission;
      case AlarmSmsStatus.notRequested:
        return e.message;
    }
  }
}
