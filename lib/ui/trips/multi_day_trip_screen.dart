import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import '../../core/units.dart';
import '../../data/app_providers.dart';
import '../../data/location/location_service.dart';
import '../../data/settings/settings_repository.dart';
import '../../data/trips/multi_day_trip.dart';
import '../../data/trips/multi_day_trip_repository.dart';
import '../../data/trips/trip_progress.dart';
import '../map/point_weather_sheet.dart';
import '../strings.dart';
import '../widgets/common.dart';

final _repository = Provider(
  (ref) => MultiDayTripRepository(ref.watch(prefsProvider)),
);

final _plans = FutureProvider.autoDispose((ref) async {
  final repository = ref.watch(_repository);
  return Future.wait([
    for (final id in (await repository.ids()).reversed)
      () async {
        try {
          return (id: id, plan: await repository.load(id));
        } on FormatException {
          return (id: id, plan: null);
        } on TypeError {
          return (id: id, plan: null);
        }
      }(),
  ]);
});

final _plan = FutureProvider.autoDispose.family((ref, String id) {
  return ref.watch(_repository).load(id);
});

String _time(DateTime time) =>
    DateFormat('yyyy-MM-dd HH:mm').format(time.toLocal());

class MultiDayTripsScreen extends ConsumerWidget {
  const MultiDayTripsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text(S.multiDayTitle)),
    body: ref
        .watch(_plans)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => const Center(child: Text(S.multiDayLoadFailed)),
          data: (items) => items.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(S.multiDayEmpty),
                  ),
                )
              : ListView(
                  children: [
                    for (final item in items)
                      ListTile(
                        title: Text(
                          item.plan?.route.name ?? S.multiDayLoadFailed,
                        ),
                        subtitle: item.plan == null
                            ? null
                            : Text(_time(item.plan!.departureUtc)),
                        leading: item.plan?.route.isDemo == true
                            ? const DemoBadge()
                            : null,
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => context.push(
                          '/trips/plans/${Uri.encodeComponent(item.id)}',
                        ),
                      ),
                  ],
                ),
        ),
  );
}

class MultiDayTripScreen extends ConsumerWidget {
  const MultiDayTripScreen({super.key, this.id, this.draft})
    : assert((id == null) != (draft == null));

  final String? id;
  final MultiDayTripPlan? draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (draft case final initial?) {
      return _PlanEditor(initial: initial, isDraft: true);
    }
    return ref
        .watch(_plan(id!))
        .when(
          loading: () =>
              const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (_, _) => Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text(S.multiDayLoadFailed)),
          ),
          data: (plan) => plan == null
              ? Scaffold(
                  appBar: AppBar(),
                  body: const Center(child: Text(S.multiDayMissing)),
                )
              : _PlanEditor(initial: plan, isDraft: false),
        );
  }
}

class _PlanEditor extends ConsumerStatefulWidget {
  const _PlanEditor({required this.initial, required this.isDraft});

  final MultiDayTripPlan initial;
  final bool isDraft;

  @override
  ConsumerState<_PlanEditor> createState() => _PlanEditorState();
}

class _PlanEditorState extends ConsumerState<_PlanEditor> {
  late MultiDayTripPlan _current = widget.initial;
  bool _busy = false;
  bool _dirty = false;
  bool _locating = false;
  String? _locationStatus;
  LocationFailureKind? _locationSettingsKind;
  int _activeLeg = 0;
  TripProgress? _progress;
  ({LatLng point, DateTime measuredAtUtc})? _freshLocation;
  String? _progressStatus;
  Timer? _expiryTimer;
  late final AppLifecycleListener _lifecycle;
  static const _maxFixAge = Duration(minutes: 2);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _watchFixExpiry);
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  DateTime? get _estimatedArrival {
    final progress = _progress;
    return progress == null
        ? null
        : _freshLocation?.measuredAtUtc.add(progress.remaining);
  }

  String? _fixTimeIssue(DateTime measuredAt, DateTime now) {
    final age = now.difference(measuredAt);
    if (age < const Duration(seconds: -5)) return S.multiDayFutureFix;
    if (age > _maxFixAge) return S.multiDayOldFix;
    return null;
  }

  void _watchFixExpiry() {
    _expiryTimer?.cancel();
    final location = _freshLocation;
    if (location == null) return;
    final now = ref.read(weatherNowProvider)();
    if (_fixTimeIssue(location.measuredAtUtc, now) case final issue?) {
      _discardFix(issue);
      return;
    }
    final remaining = location.measuredAtUtc.add(_maxFixAge).difference(now);
    _expiryTimer = Timer(
      remaining + const Duration(milliseconds: 1),
      _watchFixExpiry,
    );
  }

  void _discardFix(String issue) {
    _expiryTimer?.cancel();
    setState(() {
      _freshLocation = null;
      _progress = null;
      _progressStatus = null;
      _locationStatus = issue;
    });
  }

  Future<void> _locate() async {
    if (_locating) return;
    _expiryTimer?.cancel();
    setState(() {
      _locating = true;
      _locationStatus = null;
      _locationSettingsKind = null;
      _freshLocation = null;
      _progress = null;
      _progressStatus = null;
    });
    String status;
    LocationFailureKind? settingsKind;
    ({LatLng point, DateTime measuredAtUtc})? freshLocation;
    TripProgress? progress;
    String? progressStatus;
    try {
      final fix = await ref.read(locationServiceProvider).currentPosition();
      if (!mounted) return;
      if (fix.isLastKnown) {
        status = S.multiDayCachedFix;
      } else {
        final now = ref.read(weatherNowProvider)();
        final measuredAt = fix.measuredAtUtc;
        if (measuredAt == null) {
          status = S.multiDayMissingFixTime;
        } else if (_fixTimeIssue(measuredAt, now) case final issue?) {
          status = issue;
        } else {
          freshLocation = (point: fix.point, measuredAtUtc: measuredAt.toUtc());
          status = S.multiDayFixMeasured(_time(measuredAt));
          final accuracy = fix.horizontalAccuracyM;
          // Medium accuracy is enough for grid weather, not necessarily for
          // assigning a position to a route segment.
          if (accuracy == null ||
              !accuracy.isFinite ||
              accuracy <= 0 ||
              accuracy > 50) {
            progressStatus = S.multiDayCoarseFix;
          } else {
            progress = estimateTripProgress(_current, _activeLeg, fix.point);
            if (progress == null) {
              progressStatus = S.multiDayProgressUnavailable;
            }
          }
        }
      }
    } on LocationFailure catch (failure) {
      if (failure.kind == LocationFailureKind.serviceDisabled ||
          failure.kind == LocationFailureKind.deniedForever) {
        settingsKind = failure.kind;
      }
      status = failure.kind == LocationFailureKind.denied
          ? S.multiDayNoFix
          : failure.message;
    } catch (_) {
      status = S.multiDayNoFix;
    }
    if (!mounted) return;
    setState(() {
      _locating = false;
      _locationStatus = status;
      _locationSettingsKind = settingsKind;
      _freshLocation = freshLocation;
      _progress = progress;
      _progressStatus = progressStatus;
    });
    _watchFixExpiry();
  }

  Future<void> _openLocationSettings(LocationFailureKind kind) async {
    try {
      if (await ref.read(locationServiceProvider).openSettings(kind)) return;
    } on Exception {
      // Some platforms have no settings shortcut.
    }
    if (mounted) _notify(S.multiDayOpenSettingsFailed);
  }

  Future<void> _showWeather() async {
    final location = _freshLocation;
    if (location == null) return;
    final requestedAtUtc = ref.read(weatherNowProvider)().toUtc();
    if (_fixTimeIssue(location.measuredAtUtc, requestedAtUtc)
        case final issue?) {
      _discardFix(issue);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.82,
        child: PointWeatherSheet(
          point: location.point,
          label: S.multiDayWeatherTitle,
          requestedAtUtc: requestedAtUtc,
          locationMeasuredAtUtc: location.measuredAtUtc,
        ),
      ),
    );
  }

  void _notify(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void _setDeparture(int index, DateTime? value) {
    final times = {..._current.legDeparturesUtc};
    if (index > 0) {
      if (value == null) {
        times.remove(index);
      } else {
        times[index] = value;
      }
    }
    try {
      final next = MultiDayTripPlan(
        id: _current.id,
        route: _current.route,
        departureUtc: index == 0 ? value! : _current.departureUtc,
        reversed: _current.reversed,
        pace: _current.pace,
        legDeparturesUtc: times,
      );
      setState(() {
        _current = next;
        _dirty = true;
      });
    } on ArgumentError {
      _notify(S.multiDayInvalidTime);
    }
  }

  Future<void> _pickDeparture(int index) async {
    final leg = _current.legs[index];
    final earliest = leg.earliestDepartureUtc.toLocal();
    final minute = DateTime.fromMicrosecondsSinceEpoch(
      earliest.microsecondsSinceEpoch -
          earliest.second * Duration.microsecondsPerSecond -
          earliest.millisecond * Duration.microsecondsPerMillisecond -
          earliest.microsecond,
    );
    // Round up so accepting the minute-precision suggestion is valid even
    // when an intervening leg has no scheduled departure.
    final suggested = minute.isBefore(earliest)
        ? minute.add(const Duration(minutes: 1))
        : minute;
    final scheduled = leg.departureUtc?.toLocal();
    final initial = scheduled == null || scheduled.isBefore(suggested)
        ? suggested
        : scheduled;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(initial.year - 1),
      lastDate: DateTime(initial.year + 5),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;
    _setDeparture(
      index,
      DateTime(date.year, date.month, date.day, time.hour, time.minute).toUtc(),
    );
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await ref.read(_repository).save(_current);
    } on Object {
      if (mounted) {
        setState(() => _busy = false);
        _notify(S.multiDayWriteFailed);
      }
      return;
    }
    if (!mounted) return;
    ref.invalidate(_plans);
    ref.invalidate(_plan(_current.id));
    if (widget.isDraft) {
      context.pushReplacement(
        '/trips/plans/${Uri.encodeComponent(_current.id)}',
      );
    } else {
      setState(() {
        _busy = false;
        _dirty = false;
      });
      _notify(S.saved);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_current.route.name)),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_current.route.isDemo)
          const Align(alignment: Alignment.centerLeft, child: DemoBadge()),
        Text(S.detailDirection(reversed: _current.reversed)),
        Text(S.multiDayPace(_current.pace.speedKmh.toStringAsFixed(1))),
        const Text(S.multiDayTimeNote),
        for (final (index, leg) in _current.legs.indexed)
          Card(
            child: ListTile(
              title: Text(S.multiDayLeg(index + 1)),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    leg.endCamp == null
                        ? S.multiDayFinish
                        : S.multiDayCamp(leg.endCamp!.name),
                  ),
                  if (leg.departureUtc case final departure?)
                    Text(S.multiDayDepart(_time(departure))),
                  if (leg.nodeEtasUtc case final etas?)
                    Text(S.multiDayArrive(_time(etas.last)))
                  else
                    const Text(S.multiDayUnknownTime),
                ],
              ),
              onTap: _busy ? null : () => _pickDeparture(index),
              trailing: index > 0 && leg.departureUtc != null
                  ? IconButton(
                      tooltip: S.multiDayClearTime,
                      icon: const Icon(Icons.clear),
                      onPressed: _busy
                          ? null
                          : () => _setDeparture(index, null),
                    )
                  : const Icon(Icons.edit_calendar_outlined),
            ),
          ),
        if (widget.isDraft || _dirty)
          FilledButton(
            onPressed: _busy ? null : _save,
            child: const Text(S.multiDaySave),
          ),
        if (!widget.isDraft) ...[
          const SizedBox(height: 16),
          const Text(S.multiDayLocationNote),
          if (_current.legs.length > 1)
            DropdownButton<int>(
              value: _activeLeg,
              isExpanded: true,
              hint: const Text(S.multiDayActiveLeg),
              items: [
                for (final (index, _) in _current.legs.indexed)
                  DropdownMenuItem(
                    value: index,
                    child: Text(
                      '${S.multiDayActiveLeg}：${S.multiDayLeg(index + 1)}',
                    ),
                  ),
              ],
              onChanged: _locating || _busy
                  ? null
                  : (index) {
                      if (index == null || index == _activeLeg) return;
                      _expiryTimer?.cancel();
                      setState(() {
                        _activeLeg = index;
                        _progress = null;
                        _progressStatus = null;
                        _locationStatus = S.multiDayLegChanged;
                        _locationSettingsKind = null;
                        _freshLocation = null;
                      });
                    },
            ),
          OutlinedButton.icon(
            icon: const Icon(Icons.my_location),
            onPressed: _locating || _busy ? null : _locate,
            label: Text(_locating ? S.locating : S.multiDayLocate),
          ),
          if (_locationStatus case final status?)
            Semantics(liveRegion: true, child: Text(status)),
          if (_locationSettingsKind case final kind?)
            OutlinedButton(
              onPressed: _busy ? null : () => _openLocationSettings(kind),
              child: const Text(S.locationSettings),
            ),
          if (_progressStatus case final status?) Text(status),
          if (_estimatedArrival case final arrival?)
            Text(S.multiDayProgressArrival(_time(arrival))),
          if (_freshLocation != null)
            OutlinedButton.icon(
              icon: const Icon(Icons.cloud_outlined),
              onPressed: _busy ? null : _showWeather,
              label: const Text(S.multiDayWeather),
            ),
          if (_progress case final progress?)
            Text(
              S.multiDayProgress(
                Units.distanceKm(
                  progress.walkedM / 1000,
                  imperial: ref.watch(settingsProvider).imperial,
                ),
                Units.distanceKm(
                  progress.remainingM / 1000,
                  imperial: ref.watch(settingsProvider).imperial,
                ),
              ),
            ),
        ],
      ],
    ),
  );
}
