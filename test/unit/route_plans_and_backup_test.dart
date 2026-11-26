import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trailweather/data/routes/route_models.dart';
import 'package:trailweather/data/settings/favorites_repository.dart';
import 'package:trailweather/data/settings/route_plans_repository.dart';
import 'package:trailweather/data/settings/settings_repository.dart';
import 'package:trailweather/data/weather/eta.dart';

HikingRoute _sampleRoute(String id, String name) => HikingRoute(
  id: id,
  name: name,
  origin: RouteOrigin.import,
  segments: const [
    [LatLng(39.9, 116.1), LatLng(39.91, 116.11)],
  ],
  elevationsM: const [100, 200],
  sourceName: '测试',
);

void main() {
  test('RoutePlansNotifier 保存、读取与删除单条线路计划', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs)],
    );
    addTearDown(c.dispose);

    await c.read(routePlansProvider.notifier).save(
      'r1',
      const SavedRoutePlan(
        mode: 'trip',
        dateIso: '2026-10-25',
        fixedHour: 11,
        startHour: 6,
        startMinute: 30,
        pace: PaceConfig(
          speedKmh: 4.0,
          ascentMinPer100m: 10.0,
          descentMinPer100m: 5.0,
          restMinutesTotal: 30,
        ),
        reversed: true,
        providerId: 'open-meteo:ecmwf_ifs025',
        updatedAtMs: 123456,
      ),
    );

    final restoredContainer = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs)],
    );
    addTearDown(restoredContainer.dispose);
    final loaded = restoredContainer.read(routePlansProvider)['r1'];
    expect(loaded, isNotNull);
    expect(loaded!.mode, 'trip');
    expect(loaded.parseLocalDate(), DateTime(2026, 10, 25));
    expect(loaded.startHour, 6);
    expect(loaded.startMinute, 30);
    expect(loaded.pace.speedKmh, 4.0);
    expect(loaded.reversed, isTrue);
    expect(loaded.providerId, 'open-meteo:ecmwf_ifs025');

    await restoredContainer.read(routePlansProvider.notifier).remove('r1');
    expect(restoredContainer.read(routePlansProvider)['r1'], isNull);
  });

  test('FavoritesNotifier 重命名与 JSON 备份恢复（去重合并与异常校验）', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs)],
    );
    addTearDown(c.dispose);

    final notifier = c.read(favoritesProvider.notifier);
    await notifier.add(_sampleRoute('r1', '旧名字'));
    await notifier.add(_sampleRoute('r2', '保留线路'));

    await notifier.rename('r1', '   ');
    expect(c.read(favoritesProvider).first.name, '旧名字');

    await notifier.rename('r1', '新名字');
    expect(c.read(favoritesProvider).first.name, '新名字');

    final backup = jsonEncode([
      _sampleRoute('r1', '备份覆盖名').toJson(),
      _sampleRoute('r3', '新增备份线路').toJson(),
    ]);
    final count = await notifier.importJson(backup);
    expect(count, 2);
    final list = c.read(favoritesProvider);
    expect(list.map((r) => r.id).toSet(), {'r1', 'r2', 'r3'});
    expect(list.firstWhere((r) => r.id == 'r1').name, '备份覆盖名');
    expect(list.firstWhere((r) => r.id == 'r2').name, '保留线路');

    await expectLater(notifier.importJson('{"bad": true}'), throwsFormatException);
    await expectLater(notifier.importJson('[]'), throwsFormatException);
  });
}
