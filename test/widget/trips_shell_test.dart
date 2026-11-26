import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trailweather/app.dart';
import 'package:trailweather/data/app_providers.dart';
import 'package:trailweather/data/location/location_service.dart';
import 'package:trailweather/data/offline/offline_providers.dart';
import 'package:trailweather/data/offline/offline_repository.dart';
import 'package:trailweather/data/offline/offline_trip.dart';
import 'package:trailweather/data/routes/incoming_file_source.dart';
import 'package:trailweather/data/routes/route_models.dart';
import 'package:trailweather/data/settings/favorites_repository.dart';
import 'package:trailweather/data/settings/settings_repository.dart';
import 'package:trailweather/data/weather/weather_models.dart';
import 'package:trailweather/data/weather/weather_repository.dart';
import 'package:trailweather/ui/strings.dart';
import 'package:trailweather/ui/onboarding/onboarding_screen.dart';
import 'package:trailweather/ui/settings/settings_screen.dart';

import '../support/offline_fixtures.dart';

class _DeniedLocationService implements LocationService {
  @override
  Future<LocationFix> currentPosition({
    void Function(LatLng)? onLastKnown,
    bool requestPermission = true,
  }) async =>
      throw const LocationFailure(LocationFailureKind.denied, '未获得定位权限。');

  @override
  Future<bool> openSettings(LocationFailureKind kind) async => false;
}

class _FakeIncoming implements IncomingFileSource {
  _FakeIncoming({this.initial, required this.bytes});

  final IncomingFile? initial;
  final Uint8List bytes;
  final controller = StreamController<IncomingFile>.broadcast();

  @override
  Stream<IncomingFile> get files => controller.stream;

  @override
  Future<IncomingFile?> initialFile() async => initial;

  @override
  Future<Uint8List> readBytes(IncomingFile file) async => bytes;
}

const _gpx = '''<?xml version="1.0"?>
<gpx version="1.1"><trk><name>外部传入线路</name><trkseg>
<trkpt lat="39.05" lon="113.65"><ele>2500</ele></trkpt>
<trkpt lat="39.06" lon="113.66"><ele>2600</ele></trkpt>
</trkseg></trk></gpx>''';

HikingRoute _trip(String id, String name) => HikingRoute(
  id: id,
  name: name,
  origin: RouteOrigin.import,
  segments: const [
    [LatLng(39.05, 113.65), LatLng(39.06, 113.66)],
  ],
  elevationsM: const [2500, 2600],
  sourceName: '用户导入',
);

Future<SharedPreferences> _prefs({List<HikingRoute> trips = const []}) async {
  SharedPreferences.setMockInitialValues({
    'settings.v1': jsonEncode(
      const AppSettings()
          .copyWith(
            hasCompletedOnboarding: true,
            privacyAcceptedVersion: AppSettings.privacyNoticeVersion,
          )
          .toJson(),
    ),
    'favorites.v1': jsonEncode([for (final t in trips) t.toJson()]),
  });
  return SharedPreferences.getInstance();
}

Future<void> _pumpApp(
  WidgetTester tester,
  SharedPreferences prefs, {
  IncomingFileSource incoming = const NoIncomingFiles(),
}) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        locationServiceProvider.overrideWithValue(_DeniedLocationService()),
        sampleRoutesProvider.overrideWith((ref) async => const []),
        incomingFileSourceProvider.overrideWithValue(incoming),
      ],
      child: const TrailWeatherApp(),
    ),
  );
  await tester.pumpAndSettle();
}

/// 解析在 compute（真实 isolate）中进行，需让出真实时间再推进帧。
Future<void> _settleIsolate(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('首页是“我的行程”；空状态引导导入与手绘', (tester) async {
    await _pumpApp(tester, await _prefs());

    expect(find.text(S.myTrips), findsOneWidget);
    expect(find.text(S.emptyTripsTitle), findsOneWidget);
    expect(find.widgetWithText(FilledButton, S.importRoute), findsOneWidget);
    expect(find.textContaining('徒步星球'), findsNothing);
    // 底部导航三个分支
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text(S.tabMap), findsOneWidget);
  });

  testWidgets('行程列表展示线路要点，可删除；底部导航切换到设置再回来', (tester) async {
    final prefs = await _prefs(trips: [_trip('t1', '五台山大朝台')]);
    await _pumpApp(tester, prefs);

    expect(find.text('五台山大朝台'), findsOneWidget);
    expect(find.textContaining('↑100 m'), findsOneWidget);
    expect(find.text(S.emptyTripsTitle), findsNothing);

    await tester.tap(find.text(S.tabSettings));
    await tester.pumpAndSettle();
    expect(find.text(S.myTrips), findsNothing);
    expect(find.textContaining('山晴 Pro'), findsNothing);
    expect(find.text('查看方案预览'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('查看使用指引'),
      350,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('会员方案与权益对比'), findsNothing);
    expect(find.textContaining('(PRO)'), findsNothing);
    await tester.tap(find.text(S.tabTrips));
    await tester.pumpAndSettle();
    expect(find.text('五台山大朝台'), findsOneWidget);

    await tester.tap(find.byTooltip(S.more));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.delete).last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, S.delete));
    await tester.pumpAndSettle();
    expect(find.text('五台山大朝台'), findsNothing);
    expect(find.text(S.emptyTripsTitle), findsOneWidget);
  });

  testWidgets('旧付费墙链接返回首页，不展示套餐', (tester) async {
    await _pumpApp(tester, await _prefs());
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
    );
    container.read(appRouterProvider).go('/paywall');
    await tester.pumpAndSettle();
    expect(find.text(S.myTrips), findsOneWidget);
    expect(find.text('年度会员'), findsNothing);
    expect(find.textContaining('山晴 Pro'), findsNothing);
  });

  testWidgets('已移除的线路目录旧链接返回首页', (tester) async {
    await _pumpApp(tester, await _prefs());
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
    );
    final router = container.read(appRouterProvider);
    router.go('/planet');
    await tester.pumpAndSettle();

    expect(router.routeInformationProvider.value.uri.path, '/');
    expect(find.text(S.myTrips), findsOneWidget);
    expect(find.textContaining('徒步星球'), findsNothing);
  });

  testWidgets('旧目录收藏与导入线路混存仍可读取，不清空或重标来源', (tester) async {
    final prefs = await _prefs();
    final legacy = _trip('legacy-route', '历史收藏线路').toJson()
      ..['origin'] = 'planet'
      ..['sourceName'] = '历史目录来源'
      ..['sourceLicense'] = '许可未核验';
    final saved = jsonEncode([
      legacy,
      _trip('imported-route', '用户导入线路').toJson(),
    ]);
    await prefs.setString('favorites.v1', saved);
    await _pumpApp(tester, prefs);

    expect(find.text('历史收藏线路'), findsOneWidget);
    expect(find.text('用户导入线路'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
    );
    final routes = container.read(favoritesProvider);
    expect(routes, hasLength(2));
    expect(routes.first.toJson(), legacy);
    expect(prefs.getString('favorites.v1'), saved);
    expect(find.textContaining('历史线路（原目录已移除）'), findsOneWidget);
  });

  testWidgets('外部应用传入文件：解析 → 确认 → 保存到行程', (tester) async {
    final prefs = await _prefs();
    final incoming = _FakeIncoming(
      initial: const IncomingFile(uri: 'content://x/1', name: 'a.gpx'),
      bytes: Uint8List.fromList(utf8.encode(_gpx)),
    );
    await _pumpApp(tester, prefs, incoming: incoming);
    await _settleIsolate(tester);

    expect(find.text('导入：外部传入线路'), findsOneWidget);
    await tester.tap(find.text(S.saveToTrips));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
    );
    expect(
      container.read(favoritesProvider).map((r) => r.name),
      contains('外部传入线路'),
    );
  });

  testWidgets('首次启动：先同意隐私说明，再处理外部传入的文件', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final incoming = _FakeIncoming(
      initial: const IncomingFile(uri: 'content://x/3', name: 'c.gpx'),
      bytes: Uint8List.fromList(utf8.encode(_gpx)),
    );
    await _pumpApp(tester, prefs, incoming: incoming);
    await _settleIsolate(tester);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.text('导入：外部传入线路'), findsNothing);

    await tester.tap(find.text(S.privacyAgree));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('先看示例线路'));
    await tester.tap(find.text('先看示例线路'));
    await _settleIsolate(tester);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.text('导入：外部传入线路'), findsOneWidget);
  });

  testWidgets('老用户未同意过隐私说明：再次进入引导页', (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.v1': '{"hasCompletedOnboarding":true}',
    });
    await _pumpApp(tester, await SharedPreferences.getInstance());
    expect(find.byType(OnboardingScreen), findsOneWidget);
  });

  testWidgets('外部传入无法识别的文件给出明确错误，不保存', (tester) async {
    final prefs = await _prefs();
    final incoming = _FakeIncoming(
      bytes: Uint8List.fromList(utf8.encode('not a track')),
    );
    await _pumpApp(tester, prefs, incoming: incoming);

    incoming.controller.add(
      const IncomingFile(uri: 'content://x/2', name: 'b.bin'),
    );
    await _settleIsolate(tester);
    expect(find.textContaining('无法导入 b.bin'), findsOneWidget);
    expect(find.text(S.emptyTripsTitle), findsOneWidget);
  });

  testWidgets('行程菜单可重命名线路；离线卡片显示包数量与过期数量', (tester) async {
    final prefs = await _prefs(trips: [_trip('t1', '原始线路名')]);
    final plan = offlinePlan();
    final staleTrip = OfflineTrip(
      id: 'o1',
      plan: plan,
      bundle: RouteWeatherBundle(
        result: WxSourceResult(
          providerId: 'open-meteo:best_match',
          points: const [],
          fetchedAtUtc: DateTime.utc(2026, 10, 16, 0),
          cachedAtUtc: DateTime.utc(2026, 10, 16, 0),
          fromCache: false,
          stale: false,
        ),
        nodeQueryIndex: List.filled(plan.nodes.length, 0),
      ),
      queryPoints: [plan.nodes.first.pos],
      sourceName: 'Open-Meteo',
      freshFor: const Duration(minutes: 30),
      savedAtUtc: DateTime.utc(2026, 10, 16, 0),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          locationServiceProvider.overrideWithValue(_DeniedLocationService()),
          sampleRoutesProvider.overrideWith((ref) async => const []),
          incomingFileSourceProvider.overrideWithValue(const NoIncomingFiles()),
          weatherNowProvider.overrideWithValue(
            () => DateTime.utc(2026, 10, 16, 2),
          ),
          offlineEntriesProvider.overrideWith(
            (_) async => [OfflineEntry(id: 'o1', trip: staleTrip)],
          ),
        ],
        child: const TrailWeatherApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(S.tripsOfflineStatus(1, 1)), findsOneWidget);
    await tester.tap(find.byTooltip(S.more));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.tripsRename));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '重命名后的线路');
    await tester.tap(find.widgetWithText(FilledButton, S.save));
    await tester.pumpAndSettle();

    expect(find.text('重命名后的线路'), findsOneWidget);
    expect(find.text('原始线路名'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行程菜单可跳转规划工坊编辑现有线路', (tester) async {
    final prefs = await _prefs(trips: [_trip('t-edit', '待编辑轨迹')]);
    await _pumpApp(tester, prefs);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(S.more));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.tripsEditInPlanner));
    await tester.pumpAndSettle();

    expect(find.text(S.plannerEditTitle), findsOneWidget);
    expect(find.textContaining('2 点 / 0 航点'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
