import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../routes/route_models.dart';
import 'settings_repository.dart';

/// 收藏与用户导入的线路：本地保存（不上传任何用户数据）。
class FavoritesNotifier extends Notifier<List<HikingRoute>> {
  static const _key = 'favorites.v1';

  @override
  List<HikingRoute> build() {
    final prefs = ref.read(prefsProvider);
    final raw = prefs.getString(_key);
    if (raw == null) return const [];
    try {
      final list = jsonDecode(raw) as List;
      return [
        for (final e in list) HikingRoute.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _persist() async {
    final prefs = ref.read(prefsProvider);
    await prefs.setString(
      _key,
      jsonEncode([for (final r in state) r.toJson()]),
    );
  }

  bool isFavorite(String id) => state.any((r) => r.id == id);

  Future<void> add(HikingRoute route) async {
    state = [...state.where((r) => r.id != route.id), route];
    await _persist();
  }

  Future<void> remove(String id) async {
    state = state.where((r) => r.id != id).toList();
    await _persist();
  }

  Future<void> toggle(HikingRoute route) async {
    if (isFavorite(route.id)) {
      await remove(route.id);
    } else {
      await add(route);
    }
  }

  Future<void> rename(String id, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    state = [
      for (final r in state)
        if (r.id == id) r.copyWith(name: trimmed) else r,
    ];
    await _persist();
  }

  /// 从导出的 JSON 数组恢复并合并线路（按 id 去重覆盖，保留现有其他线路）。
  Future<int> importJson(String raw) async {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('备份数据必须是 JSON 数组');
    }
    final imported = <HikingRoute>[];
    for (final item in decoded) {
      if (item is Map<String, dynamic>) {
        try {
          imported.add(HikingRoute.fromJson(item));
        } catch (_) {
          // 跳过单条损坏记录，继续尝试恢复其余有效线路
        }
      }
    }
    if (imported.isEmpty) {
      throw const FormatException('未找到有效的线路记录');
    }
    final byId = <String, HikingRoute>{
      for (final r in state) r.id: r,
    };
    for (final r in imported) {
      byId[r.id] = r;
    }
    state = byId.values.toList();
    await _persist();
    return imported.length;
  }

  /// 导出用户自有数据（收藏+导入线路）为 JSON 文本。
  String exportJson() =>
      const JsonEncoder.withIndent('  ')
          .convert([for (final r in state) r.toJson()]);
}

final favoritesProvider =
    NotifierProvider<FavoritesNotifier, List<HikingRoute>>(
      FavoritesNotifier.new,
    );
