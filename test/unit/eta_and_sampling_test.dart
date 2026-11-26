import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:trailweather/data/routes/route_models.dart';
import 'package:trailweather/data/routes/route_sampling.dart';
import 'package:trailweather/data/weather/eta.dart';

RouteNode _node(
  double distKm,
  double? ele, {
  String? label,
  int idx = 0,
  RouteWaypoint? waypoint,
}) => RouteNode(
  pointIndex: idx,
  pos: LatLng(0, distKm / 111),
  elevationM: ele,
  distFromStartM: distKm * 1000,
  label: label,
  waypoint: waypoint,
);

void main() {
  group('computeEtas', () {
    test('平地 4 km/h 无爬升无休息', () {
      final nodes = [_node(0, 100), _node(2, 100), _node(4, 100)];
      final start = DateTime.utc(2026, 10, 13, 22, 0); // 跨午夜场景起点
      final etas = computeEtas(
        nodes: nodes,
        startUtc: start,
        pace: const PaceConfig(
          speedKmh: 4,
          ascentMinPer100m: 0,
          descentMinPer100m: 0,
        ),
      );
      expect(etas.length, 3);
      expect(etas[0], start);
      expect(etas[1], start.add(const Duration(minutes: 30)));
      expect(etas[2], start.add(const Duration(minutes: 60)));
      // 跨午夜：22:00 + 60min = 次日 23:00? 不：22:00+1h=23:00 同日；改断言
      expect(etas[2].day, 13);
    });

    test('跨午夜正确', () {
      final nodes = [_node(0, 0), _node(4, 0)];
      final start = DateTime.utc(2026, 10, 13, 23, 30);
      final etas = computeEtas(
        nodes: nodes,
        startUtc: start,
        pace: const PaceConfig(
          speedKmh: 4,
          ascentMinPer100m: 0,
          descentMinPer100m: 0,
        ),
      );
      expect(etas[1], DateTime.utc(2026, 10, 14, 0, 30));
      expect(etas[1].day, 14);
    });

    test('爬升加时', () {
      final nodes = [_node(0, 0), _node(1, 200)]; // 1km + 200m 上升
      final etas = computeEtas(
        nodes: nodes,
        startUtc: DateTime.utc(2026, 1, 1),
        pace: const PaceConfig(
          speedKmh: 6,
          ascentMinPer100m: 12,
          descentMinPer100m: 6,
        ),
      );
      // 1km/6km/h = 10min + 2*12min = 34min
      expect(etas[1].difference(etas[0]).inMinutes, 34);
    });

    test('海拔缺失不计爬升加时', () {
      final nodes = [_node(0, null), _node(1, null)];
      final etas = computeEtas(
        nodes: nodes,
        startUtc: DateTime.utc(2026, 1, 1),
        pace: const PaceConfig(
          speedKmh: 6,
          ascentMinPer100m: 60,
          descentMinPer100m: 30,
        ),
      );
      expect(etas[1].difference(etas[0]).inMinutes, 10);
    });

    test('休息按距离比例分摊', () {
      final nodes = [_node(0, 0), _node(5, 0), _node(10, 0)];
      final etas = computeEtas(
        nodes: nodes,
        startUtc: DateTime.utc(2026, 1, 1),
        pace: const PaceConfig(
          speedKmh: 10,
          ascentMinPer100m: 0,
          descentMinPer100m: 0,
          restMinutesTotal: 60,
        ),
      );
      // 每段 30min 步行 + 30min 分摊休息
      expect(etas[1].difference(etas[0]).inMinutes, 60);
      expect(etas[2].difference(etas[0]).inMinutes, 120);
    });
  });

  group('sampleRoute', () {
    List<LatLng> line(int n, {double stepDeg = 0.01}) => [
      for (var i = 0; i < n; i++) LatLng(0, i * stepDeg),
    ];

    test('起终点必含', () {
      final pts = line(50);
      final eles = List<double?>.filled(50, 100);
      final nodes = sampleRoute(
        points: pts,
        elevations: eles,
        spacingM: 1500,
        maxNodes: 24,
      );
      expect(nodes.first.pointIndex, 0);
      expect(nodes.last.pointIndex, 49);
      expect(nodes.first.label, '起点');
      expect(nodes.last.label, '终点');
    });

    test('高点必含并标注', () {
      final pts = line(50);
      final eles = List<double?>.filled(50, 100.0);
      eles[25] = 900;
      final nodes = sampleRoute(
        points: pts,
        elevations: eles,
        spacingM: 1500,
        maxNodes: 24,
      );
      final high = nodes.where((n) => n.label == '高点').toList();
      expect(high, isNotEmpty);
      expect(high.first.pointIndex, 25);
    });

    test('maxNodes 上限生效且保留关键点', () {
      final pts = line(500);
      final eles = List<double?>.filled(500, 10.0);
      eles[300] = 999;
      final nodes = sampleRoute(
        points: pts,
        elevations: eles,
        spacingM: 200,
        maxNodes: 10,
      );
      expect(nodes.length, lessThanOrEqualTo(10));
      expect(nodes.first.pointIndex, 0);
      expect(nodes.last.pointIndex, 499);
      expect(nodes.any((n) => n.pointIndex == 300), isTrue);
    });

    test('空保护', () {
      expect(
        sampleRoute(
          points: const [],
          elevations: const [],
          spacingM: 1500,
          maxNodes: 5,
        ),
        isEmpty,
      );
    });
  });

  group('computeMultiDayEtas', () {
    RouteWaypoint campWp(String name) => RouteWaypoint(
      name: name,
      point: const LatLng(0, 0),
      type: WaypointType.camp,
    );

    test('campSplitIndices 仅返回中间营地，忽略起终点', () {
      final nodes = [
        _node(0, 100, idx: 0, waypoint: campWp('起点营地')),
        _node(5, 200, idx: 1),
        _node(10, 300, idx: 2, waypoint: campWp('山脊营地')),
        _node(15, 100, idx: 3, waypoint: campWp('终点营地')),
      ];
      expect(campSplitIndices(nodes), [2]);
    });

    test('按中间营地拆分两天并独立按次日出发时刻起算', () {
      final nodes = [
        _node(0, 100, idx: 0),
        _node(4, 100, idx: 1, label: '一号营地', waypoint: campWp('一号营地')),
        _node(8, 100, idx: 2),
      ];
      // UTC+8 本地 2026-10-13 08:00 = UTC 00:00
      final day1StartUtc = DateTime.utc(2026, 10, 13, 0, 0);
      const pace = PaceConfig(
        speedKmh: 4,
        ascentMinPer100m: 0,
        descentMinPer100m: 0,
      );
      final res = computeMultiDayEtas(
        nodes: nodes,
        startUtc: day1StartUtc,
        pace: pace,
        dayStartTimes: const {2: (hour: 6, minute: 30)},
        tzOffsetSeconds: 8 * 3600,
      );
      expect(res.stages.length, 2);
      // 第 1 天：1 小时到达营地（本地 09:00 = UTC 01:00）
      expect(res.stages[0].dayNumber, 1);
      expect(res.stages[0].campName, '一号营地');
      expect(res.etas[1], DateTime.utc(2026, 10, 13, 1, 0));
      // 第 2 天：本地 2026-10-14 06:30（UTC 2026-10-13 22:30）出发，1 小时后到达终点
      expect(res.stages[1].dayNumber, 2);
      expect(res.stages[1].departureUtc, DateTime.utc(2026, 10, 13, 22, 30));
      expect(res.etas[2], DateTime.utc(2026, 10, 13, 23, 30));
    });

    test('关闭 splitByCamps 时退化为单日连续计算', () {
      final nodes = [
        _node(0, 100, idx: 0),
        _node(4, 100, idx: 1, waypoint: campWp('营地')),
        _node(8, 100, idx: 2),
      ];
      final startUtc = DateTime.utc(2026, 10, 13, 0, 0);
      const pace = PaceConfig(
        speedKmh: 4,
        ascentMinPer100m: 0,
        descentMinPer100m: 0,
      );
      final res = computeMultiDayEtas(
        nodes: nodes,
        startUtc: startUtc,
        pace: pace,
        splitByCamps: false,
      );
      expect(res.stages.length, 1);
      expect(res.etas, computeEtas(nodes: nodes, startUtc: startUtc, pace: pace));
    });
  });
}
