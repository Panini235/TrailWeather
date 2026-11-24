import 'package:shared_preferences/shared_preferences.dart';

import 'multi_day_trip.dart';

/// Local trip plans, separate from cached and downloaded forecasts.
class MultiDayTripRepository {
  MultiDayTripRepository(this._prefs);

  final SharedPreferences _prefs;
  static const _prefix = 'multiDayTrips.';

  Future<List<String>> ids() async => [
    for (final key in _prefs.getKeys())
      if (key.startsWith(_prefix)) key.substring(_prefix.length),
  ]..sort();

  Future<MultiDayTripPlan?> load(String id) async {
    final raw = _prefs.getString(_key(id));
    if (raw == null) return null;
    final plan = MultiDayTripPlan.decode(raw);
    if (plan.id != id) throw const FormatException('Trip ID mismatch');
    return plan;
  }

  /// Creates a plan or replaces an existing plan with the same ID.
  Future<void> save(MultiDayTripPlan plan) async {
    final value = plan.encode();
    await _write(() => _prefs.setString(_key(plan.id), value));
  }

  Future<void> delete(String id) => _write(() => _prefs.remove(_key(id)));

  Future<void> _write(Future<bool> Function() operation) async {
    try {
      if (!await operation()) throw StateError('Trip storage write failed');
    } catch (_) {
      // Legacy preferences mutates its cache before writing to the platform.
      await _prefs.reload();
      rethrow;
    }
  }

  String _key(String id) {
    if (id.trim().isEmpty) throw ArgumentError.value(id, 'id');
    return '$_prefix$id';
  }
}
