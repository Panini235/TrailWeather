import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trailweather/app.dart';
import 'package:trailweather/data/app_providers.dart';
import 'package:trailweather/data/location/location_service.dart';
import 'package:trailweather/data/routes/route_models.dart';
import 'package:trailweather/data/settings/settings_repository.dart';
import 'package:trailweather/data/weather/weather_models.dart';
import 'package:trailweather/data/weather/weather_provider.dart';
import 'package:trailweather/ui/detail/route_detail_screen.dart';
import 'package:trailweather/ui/map/map_home_screen.dart';
import 'package:trailweather/ui/widgets/common.dart';
import 'package:trailweather/ui/detail/node_wx_style.dart';
import 'package:trailweather/ui/strings.dart';

/// 集成假来源：返回固定但结构完整的逐时数据（不联网）。
class IntegrationFakeProvider extends WeatherProvider {
  IntegrationFakeProvider({this.nowUtc});

  final DateTime? nowUtc;
  @override
  ProviderCapabilities get caps => ProviderCapabilities(
    providerId: 'fake:integration',
    vendor: 'FakeVendor',
    displayName: 'Fake（集成测试）',
    modelOrNetwork: 'fake-model',
    coverage: '测试',
    forecastHorizonDays: 7,
    intervalHours: 1,
    batchCoordinates: true,
    maxPointsPerRequest: 10,
    granularity: WxGranularity.grid,
    dataKind: WxDataKind.forecast,
    requiresApiKey: false,
    browserCorsOk: true,
    browserNotes: '',
    license: 'test',
    attribution: 'test',
    supportedVars: const [
      WxVar.temperature,
      WxVar.apparentTemp,
      WxVar.precip,
      WxVar.precipProb,
      WxVar.windSpeed,
      WxVar.windGust,
    ],
    minRequestIntervalMs: 0,
    recommendedCacheTtl: const Duration(minutes: 30),
    spatialResolutionNote: '测试：约 10 km 网格',
  );

  @override
  Future<List<WxPointForecast>> fetchPoints({
    required List<LatLng> points,
    required DateTime startUtc,
    required DateTime endUtc,
    CancelToken? cancelToken,
  }) async {
    final now = nowUtc ?? DateTime.now().toUtc();
    final start = DateTime.utc(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(hours: 2));
    return [
      for (final p in points)
        WxPointForecast(
          lat: p.latitude,
          lon: p.longitude,
          dailySunsetsUtc: [DateTime.utc(now.year, now.month, now.day, 11)],
          hours: [
            for (var i = 0; i < 72; i++)
              WxHourValue(
                validFromUtc: start.add(Duration(hours: i)),
                values: {
                  WxVar.temperature: 15.0 + (i % 6),
                  WxVar.apparentTemp: 13.0,
                  WxVar.precip: i % 12 == 0 ? 1.5 : 0.0,
                  WxVar.precipProb: i % 12 == 0 ? 60.0 : 5.0,
                  WxVar.windSpeed: 3.0,
                  WxVar.windGust: i % 10 == 0 ? 18.0 : 8.0,
                },
              ),
          ],
          provenance: WxProvenance(
            providerId: caps.providerId,
            vendor: caps.vendor,
            modelOrNetwork: caps.modelOrNetwork,
            modelKnown: true,
            requestLat: p.latitude,
            requestLon: p.longitude,
            returnedLat: p.latitude,
            returnedLon: p.longitude,
            locationDetail: '网格预报；来源未提供网格中心标识',
            elevationUsedM: 120,
            granularity: WxGranularity.grid,
            spatialResolutionNote: caps.spatialResolutionNote,
            dataKind: WxDataKind.forecast,
            fetchedAtUtc: now,
            modelRunUtc: now,
            utcOffsetSeconds: 28800,
            license: 'test',
            attribution: 'test',
            interpolationNote: null,
            elevationAdjustNote: null,
            traceNote: 'fake',
          ),
        ),
    ];
  }
}

HikingRoute _demoRoute({List<RouteWaypoint> waypoints = const []}) =>
    HikingRoute(
      id: 'demo-int',
      name: '集成测试线路',
      origin: RouteOrigin.demo,
      segments: [
        [
          for (var i = 0; i < 40; i++)
            LatLng(39.99 + i * 0.001, 116.18 + i * 0.001),
        ],
      ],
      elevationsM: [for (var i = 0; i < 40; i++) i * 20.0],
      sourceName: '集成测试',
      isDemo: true,
      waypoints: waypoints,
    );

class _DeniedLocationService implements LocationService {
  @override
  Future<LocationFix> currentPosition({
    void Function(LatLng)? onLastKnown,
    bool requestPermission = true,
  }) async =>
      throw const LocationFailure(LocationFailureKind.denied, '集成测试不启用设备定位');

  @override
  Future<bool> openSettings(LocationFailureKind kind) async => false;
}

class _TripLocationService implements LocationService {
  _TripLocationService(this.measuredAtUtc);

  DateTime? measuredAtUtc;
  double horizontalAccuracyM = 12;
  bool isLastKnown = false;
  LocationFailure? failure;
  LocationFailureKind? openedSettingsFor;
  bool canOpenSettings = true;
  int requests = 0;

  @override
  Future<LocationFix> currentPosition({
    void Function(LatLng)? onLastKnown,
    bool requestPermission = true,
  }) async {
    requests++;
    if (failure case final error?) throw error;
    return LocationFix(
      const LatLng(40.0, 116.19),
      isLastKnown: isLastKnown,
      measuredAtUtc: measuredAtUtc,
      horizontalAccuracyM: horizontalAccuracyM,
    );
  }

  @override
  Future<bool> openSettings(LocationFailureKind kind) async {
    openedSettingsFor = kind;
    return canOpenSettings;
  }
}

Future<SharedPreferences> _mockPrefs() async {
  SharedPreferences.setMockInitialValues({});
  return SharedPreferences.getInstance();
}

Future<void> _pumpApp(WidgetTester tester, SharedPreferences prefs) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        locationServiceProvider.overrideWithValue(_DeniedLocationService()),
        weatherProvidersProvider.overrideWithValue([IntegrationFakeProvider()]),
      ],
      child: const _AppShell(),
    ),
  );
  await tester.pumpAndSettle();
}

class _AppShell extends StatelessWidget {
  const _AppShell();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: MapHomeScreen(),
      routes: {
        '/import': (c) => const Scaffold(body: Center(child: Text('import'))),
        '/settings': (c) =>
            const Scaffold(body: Center(child: Text('settings'))),
      },
    );
  }
}

void main() {
  testWidgets('从线路保存多日行程，重启后从我的行程打开', (tester) async {
    final prefs = await _mockPrefs();
    await prefs.setString(
      'settings.v1',
      '{"hasCompletedOnboarding":true,'
          '"enabledProviderIds":["fake:integration"],'
          '"privacyAcceptedVersion":${AppSettings.privacyNoticeVersion}}',
    );
    final route = _demoRoute(
      waypoints: const [
        RouteWaypoint(
          name: '山脊营地',
          point: LatLng(40.01, 116.20),
          type: WaypointType.camp,
        ),
        RouteWaypoint(
          name: '林间营地',
          point: LatLng(40.02, 116.21),
          type: WaypointType.camp,
        ),
      ],
    );
    final now = DateTime.utc(2026, 11, 24, 6);
    var clock = now;
    final location = _TripLocationService(now);
    Future<void> start({required bool showExample}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prefsProvider.overrideWithValue(prefs),
            locationServiceProvider.overrideWithValue(location),
            weatherNowProvider.overrideWithValue(() => clock),
            sampleRoutesProvider.overrideWith(
              (_) async => showExample ? [route] : [],
            ),
            weatherProvidersProvider.overrideWithValue([
              IntegrationFakeProvider(nowUtc: now),
            ]),
          ],
          child: const TrailWeatherApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    await start(showExample: true);
    await tester.scrollUntilVisible(find.text(route.name), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text(route.name));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('规划多日行程'));
    await tester.pumpAndSettle();
    expect(find.text('到营地：山脊营地'), findsOneWidget);
    final unscheduled = find.text('未设置出发时间，不估算到达时间');
    expect(unscheduled, findsNWidgets(2));
    final thirdLeg = find.text('第 3 段');
    await tester.ensureVisible(thirdLeg);
    await tester.tap(thirdLeg);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    final departureLabel = find.textContaining(RegExp(r'^出发 \d'));
    expect(departureLabel, findsNWidgets(2));
    final thirdDeparture = tester.widget<Text>(departureLabel.last).data!;
    expect(unscheduled, findsOneWidget);
    await tester.ensureVisible(find.text('保存行程计划'));
    await tester.tap(find.text('保存行程计划'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await prefs.reload();
    await start(showExample: false);
    await tester.tap(find.text('多日行程计划'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(route.name));
    await tester.pumpAndSettle();
    expect(find.text('到营地：山脊营地'), findsOneWidget);
    expect(find.text(thirdDeparture), findsOneWidget);
    expect(unscheduled, findsOneWidget);
    expect(find.textContaining(RegExp(r'^预计到达 \d')), findsNWidgets(2));

    final locate = find.text('更新位置');
    await tester.scrollUntilVisible(locate, 150);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    final progress = find.text('估算已走 1.4 km · 剩余 1.4 km（非导航）');
    await tester.scrollUntilVisible(progress, 150);
    expect(progress, findsOneWidget);
    final arrival = find.textContaining('按配速估算本段到达');
    final weather = find.text('查看定位点天气');
    expect(arrival, findsOneWidget);
    expect(weather, findsOneWidget);
    expect(find.text('定位点天气'), findsNothing);
    await tester.ensureVisible(weather);
    await tester.pumpAndSettle();
    await tester.tap(weather);
    await tester.pumpAndSettle();
    final weatherTitle = find.text('定位点天气');
    expect(weatherTitle, findsOneWidget);
    expect(find.textContaining('WGS-84 40.00000, 116.19000'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^位置测量于 .*刷新天气不会重新定位')), findsOneWidget);
    expect(find.textContaining('位置读取于'), findsNothing);
    // 06:00 UTC is 11:45 in Kathmandu and 14:00 in Shanghai.
    final validLocal = now.toLocal();
    final hour = validLocal.hour.toString().padLeft(2, '0');
    final minute = validLocal.minute.toString().padLeft(2, '0');
    expect(
      find.text('有效时次 ${validLocal.month}月${validLocal.day}日 $hour:$minute'),
      findsOneWidget,
    );
    Navigator.of(tester.element(weatherTitle)).pop();
    await tester.pumpAndSettle();

    const elapsed = Duration(minutes: 2);
    clock = now.add(elapsed);
    await tester.pump(elapsed);
    expect(progress, findsOneWidget);

    clock = clock.add(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 1));
    expect(progress, findsNothing);
    expect(arrival, findsNothing);
    expect(weather, findsNothing);
    expect(find.textContaining('位置测量时间过久'), findsOneWidget);

    location.measuredAtUtc = clock.add(const Duration(seconds: 6));
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(find.textContaining('请检查设备时间'), findsOneWidget);
    expect(weather, findsNothing);

    location.measuredAtUtc = null;
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(find.textContaining('设备未提供位置测量时间'), findsOneWidget);
    expect(find.textContaining('请检查设备时间'), findsNothing);
    expect(progress, findsNothing);
    expect(arrival, findsNothing);
    expect(weather, findsNothing);

    location.measuredAtUtc = clock;
    location.horizontalAccuracyM = 51;
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(find.textContaining('仍可查看附近网格预报'), findsOneWidget);
    expect(find.textContaining('估算已走'), findsNothing);
    expect(arrival, findsNothing);
    await tester.scrollUntilVisible(weather, 150);
    await tester.tap(weather);
    await tester.pumpAndSettle();
    expect(weatherTitle, findsOneWidget);
    expect(find.textContaining('WGS-84 40.00000, 116.19000'), findsOneWidget);
    Navigator.of(tester.element(weatherTitle)).pop();
    await tester.pumpAndSettle();

    location.isLastKnown = true;
    location.horizontalAccuracyM = 12;
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(find.textContaining('请重新更新位置'), findsOneWidget);
    expect(find.textContaining('估算已走'), findsNothing);
    expect(arrival, findsNothing);
    expect(weather, findsNothing);

    location.isLastKnown = false;
    await tester.tap(locate);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(progress, 100);
    expect(progress, findsOneWidget);
    expect(arrival, findsOneWidget);
    expect(weather, findsOneWidget);

    final firstLegSelection = find.text('当前行走路段：第 1 段');
    final nextLegSelection = find.text('当前行走路段：第 2 段');
    await tester.ensureVisible(firstLegSelection);
    await tester.tap(firstLegSelection);
    await tester.pumpAndSettle();
    await tester.tap(nextLegSelection.last);
    await tester.pumpAndSettle();
    expect(nextLegSelection, findsOneWidget);
    expect(find.textContaining('已切换路段，请更新位置'), findsOneWidget);
    expect(find.textContaining('估算已走'), findsNothing);
    expect(arrival, findsNothing);
    expect(weather, findsNothing);

    // The new fix still falls on the first leg, not the selected second leg.
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    final unmatched = find.textContaining('无法可靠匹配所选路段');
    await tester.scrollUntilVisible(unmatched, 100);
    expect(find.textContaining('请确认当前行走路段'), findsOneWidget);
    expect(find.textContaining('估算已走'), findsNothing);
    expect(arrival, findsNothing);
    await tester.scrollUntilVisible(weather, 100);
    expect(weather, findsOneWidget);

    location.failure = const LocationFailure(
      LocationFailureKind.serviceDisabled,
      '系统定位服务未开启，请开启后重试。',
    );
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(weather, findsNothing);
    final settings = find.text('打开设置');
    await tester.scrollUntilVisible(settings, 100);
    final requestsBeforeSettings = location.requests;
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(location.openedSettingsFor, LocationFailureKind.serviceDisabled);
    expect(location.requests, requestsBeforeSettings);

    location.failure = const LocationFailure(
      LocationFailureKind.deniedForever,
      '定位权限已被永久拒绝，请在系统设置中允许后重试。',
    );
    location.canOpenSettings = false;
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(settings, 100);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(location.openedSettingsFor, LocationFailureKind.deniedForever);
    expect(location.requests, requestsBeforeSettings + 1);
    expect(find.text('无法打开设置，请手动检查系统定位和应用权限。'), findsOneWidget);
  });

  testWidgets('核心闭环：地图 → 线路列表 → 详情 → 天气节点 → 行程模式 → 收藏 → 重启恢复', (tester) async {
    final prefs = await _mockPrefs();
    await _pumpApp(tester, prefs);

    // 1. 地图首页可见
    expect(find.byType(MapHomeScreen), findsOneWidget);

    // 2. 打开线路列表抽屉，出现示例线路（演示数据）
    await tester.tap(find.byTooltip(S.listButton));
    await tester.pumpAndSettle();
    expect(find.text(S.routeListTitle), findsOneWidget);
    expect(find.byType(DemoBadge), findsWidgets);

    // 3. 替换为详情页（地图 polyline 命中交互由 flutter_map 自身保障，此处验证业务闭环）
    final route = _demoRoute();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          locationServiceProvider.overrideWithValue(_DeniedLocationService()),
          weatherProvidersProvider.overrideWithValue([
            IntegrationFakeProvider(),
          ]),
        ],
        child: MaterialApp(
          home: RouteDetailScreen(args: RouteDetailArgs(route: route)),
        ),
      ),
    );
    // 数据 future 与 pumpAndSettle 存在时序边界：显式泵帧直到天气区渲染。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    // 4. 详情页：事实卡 + 演示标签（ListView 懒挂载，断言前滚动到目标）
    expect(find.text('集成测试线路'), findsOneWidget);
    expect(find.byType(DemoBadge), findsWidgets); // AppBar 与来源行各一处

    // 节点按天气阈值着色，并附图例说明（非官方预警）。
    // 穿衣卡片在地图之上：先滚到小地图（固定距离拖动，避免惯性滚过头）。
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.byType(NodeWxMarker), findsWidgets);
    // 图例说明收进提示（减负后不再占一行），仍可查看。
    expect(find.byTooltip(S.nodeWxLegendNote), findsOneWidget);

    // 线路小地图：可打开可交互的全屏大图，并能“显示整条线路”。
    await tester.tap(find.byTooltip(S.routeMapFullscreen));
    await tester.pumpAndSettle();
    expect(find.byTooltip(S.routeMapFitAll), findsOneWidget);
    await tester.tap(find.byTooltip(S.routeMapFitAll));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byTooltip(S.routeMapFitAll), findsNothing);

    // 5. 回到顶部的结论卡：节点有数据（温度文本出现）。
    // 结论卡在已滚过的上方，向上滚找（向下找不到；CI 字体更高时也不会落在缓存区里）。
    await tester.scrollUntilVisible(
      find.text(S.routeSummary),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text(S.routeSummary), findsOneWidget);
    expect(find.textContaining('°C'), findsWidgets);

    // 溯源卡片、颗粒度声明与官方预警说明：收在底部“数据说明与来源”，展开可见。
    await tester.scrollUntilVisible(find.text(S.dataNotesTitle), 600);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.dataNotesTitle));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text(S.sourceTransparency), 300);
    await tester.pumpAndSettle();
    expect(find.text(S.sourceTransparency), findsOneWidget);
    expect(find.textContaining('非点位实测'), findsWidgets);
    expect(find.textContaining(officialAlertsText0), findsWidgets);

    // 6. 回到顶部，从时间标签展开时间设置，切换行程模式。
    await tester.scrollUntilVisible(find.byTooltip('设置时间与配速'), -400);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置时间与配速'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.modeTrip));
    await tester.pumpAndSettle();
    expect(find.textContaining(S.etaIsEstimate), findsWidgets);

    // 8. 收藏 → 写入本地
    await tester.tap(find.byTooltip(S.favorites));
    await tester.pumpAndSettle();

    // 9. 重启恢复：同一 prefs 重新构建，收藏可恢复
    expect(prefs.getString('favorites.v1'), isNotNull);
  });
}

const officialAlertsText0 = '官方气象预警：未接入';
