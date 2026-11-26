import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../weather/eta.dart';
import 'settings_repository.dart';

/// 单条线路最近一次使用的行程规划设置（仅存本机，不上传）。
class SavedRoutePlan {
  const SavedRoutePlan({
    required this.mode,
    this.dateIso,
    required this.fixedHour,
    required this.startHour,
    required this.startMinute,
    required this.pace,
    required this.reversed,
    this.splitByCamps = true,
    this.dayStartTimes = const {},
    this.providerId,
    required this.updatedAtMs,
  });

  /// `'fixed'` 或 `'trip'`。
  final String mode;

  /// 本地日期 `YYYY-MM-DD`。
  final String? dateIso;
  final int fixedHour;
  final int startHour;
  final int startMinute;
  final PaceConfig pace;
  final bool reversed;

  /// 是否按中间营地航点拆分为多日行程。
  final bool splitByCamps;

  /// 第 2 天起每天的计划出发时刻（key = 天数 2, 3, ...）。
  final Map<int, ({int hour, int minute})> dayStartTimes;
  final String? providerId;
  final int updatedAtMs;

  DateTime? parseLocalDate() {
    final raw = dateIso;
    if (raw == null) return null;
    final parts = raw.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static String formatLocalDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
    'mode': mode,
    if (dateIso != null) 'date': dateIso,
    'fixedHour': fixedHour,
    'startHour': startHour,
    'startMinute': startMinute,
    'pace': {
      'speed': pace.speedKmh,
      'ascent': pace.ascentMinPer100m,
      'descent': pace.descentMinPer100m,
      'rest': pace.restMinutesTotal,
    },
    'reversed': reversed,
    'splitByCamps': splitByCamps,
    if (dayStartTimes.isNotEmpty)
      'dayStartTimes': {
        for (final entry in dayStartTimes.entries)
          entry.key.toString(): {
            'hour': entry.value.hour,
            'minute': entry.value.minute,
          },
      },
    if (providerId != null) 'providerId': providerId,
    'updatedAtMs': updatedAtMs,
  };

  static SavedRoutePlan? fromJson(Map<String, dynamic> m) {
    try {
      final paceMap = m['pace'] as Map<String, dynamic>;
      final rawDays = m['dayStartTimes'];
      final dayStartTimes = <int, ({int hour, int minute})>{};
      if (rawDays is Map<String, dynamic>) {
        for (final entry in rawDays.entries) {
          final day = int.tryParse(entry.key);
          final val = entry.value;
          if (day != null && day >= 2 && val is Map<String, dynamic>) {
            final h = (val['hour'] as num?)?.toInt();
            final min = (val['minute'] as num?)?.toInt();
            if (h != null && min != null) {
              dayStartTimes[day] = (
                hour: h.clamp(0, 23),
                minute: min.clamp(0, 59),
              );
            }
          }
        }
      }
      return SavedRoutePlan(
        mode: m['mode'] as String? ?? 'fixed',
        dateIso: m['date'] as String?,
        fixedHour: (m['fixedHour'] as num?)?.toInt().clamp(0, 23) ?? 10,
        startHour: (m['startHour'] as num?)?.toInt().clamp(0, 23) ?? 7,
        startMinute: (m['startMinute'] as num?)?.toInt().clamp(0, 59) ?? 0,
        pace: PaceConfig(
          speedKmh: (paceMap['speed'] as num?)?.toDouble() ?? 3.6,
          ascentMinPer100m: (paceMap['ascent'] as num?)?.toDouble() ?? 12.0,
          descentMinPer100m: (paceMap['descent'] as num?)?.toDouble() ?? 6.0,
          restMinutesTotal: (paceMap['rest'] as num?)?.toInt() ?? 0,
        ),
        reversed: m['reversed'] as bool? ?? false,
        splitByCamps: m['splitByCamps'] as bool? ?? true,
        dayStartTimes: dayStartTimes.isEmpty
            ? const {}
            : Map.unmodifiable(dayStartTimes),
        providerId: m['providerId'] as String?,
        updatedAtMs: (m['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 按线路 id 保存最近一次使用的模式、时间、配速与行走方向。
class RoutePlansNotifier extends Notifier<Map<String, SavedRoutePlan>> {
  static const _key = 'route_plans.v1';
  static const _maxEntries = 100;

  @override
  Map<String, SavedRoutePlan> build() {
    final prefs = ref.read(prefsProvider);
    final raw = prefs.getString(_key);
    if (raw == null) return const {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, SavedRoutePlan>{};
      for (final entry in map.entries) {
        if (entry.value is Map<String, dynamic>) {
          final parsed = SavedRoutePlan.fromJson(
            entry.value as Map<String, dynamic>,
          );
          if (parsed != null) out[entry.key] = parsed;
        }
      }
      return Map.unmodifiable(out);
    } catch (_) {
      return const {};
    }
  }

  Future<void> _persist() async {
    final prefs = ref.read(prefsProvider);
    await prefs.setString(
      _key,
      jsonEncode({
        for (final entry in state.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  Future<void> save(String routeId, SavedRoutePlan plan) async {
    final next = Map<String, SavedRoutePlan>.from(state);
    next[routeId] = plan;
    if (next.length > _maxEntries) {
      final sorted = next.entries.toList()
        ..sort((a, b) => a.value.updatedAtMs.compareTo(b.value.updatedAtMs));
      for (final old in sorted.take(next.length - _maxEntries)) {
        next.remove(old.key);
      }
    }
    state = Map.unmodifiable(next);
    await _persist();
  }

  Future<void> remove(String routeId) async {
    if (!state.containsKey(routeId)) return;
    final next = Map<String, SavedRoutePlan>.from(state)..remove(routeId);
    state = Map.unmodifiable(next);
    await _persist();
  }
}

final routePlansProvider =
    NotifierProvider<RoutePlansNotifier, Map<String, SavedRoutePlan>>(
      RoutePlansNotifier.new,
    );
