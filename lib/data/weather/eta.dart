import '../../data/routes/route_models.dart';
import '../../data/routes/route_sampling.dart';

/// 徒步配速模型（可配置、假设透明）。
///
/// 模型：每段耗时 = 平距/速度 + 爬升×上升系数 + 下降×下降系数；
/// 总休息时长按距离比例分摊到各节点。
/// 这是估算，不是导航保证；所有假设在 UI 中展示。
class PaceConfig {
  const PaceConfig({
    this.speedKmh = 3.6,
    this.ascentMinPer100m = 12.0,
    this.descentMinPer100m = 6.0,
    this.restMinutesTotal = 0,
  });

  /// 平地行走速度（km/h）。
  final double speedKmh;

  /// 每上升 100 m 额外耗时（分钟，Naismith 式修正）。
  final double ascentMinPer100m;

  /// 每下降 100 m 额外耗时（分钟）。
  final double descentMinPer100m;

  /// 全程休息总时长（分钟）。
  final int restMinutesTotal;

  static const defaults = PaceConfig();

  List<String> assumptionNotes() => [
    '平地速度 $speedKmh km/h',
    '每上升 100 m 加时 $ascentMinPer100m 分钟、每下降 100 m 加时 $descentMinPer100m 分钟',
    '休息共 $restMinutesTotal 分钟，按距离比例分摊',
    '预计到达时间为估算，不构成导航保证',
  ];
}

/// 计算各节点的预计到达时间（UTC）。
///
/// 时间运算全部使用 UTC（跨午夜、跨时区、夏令时安全）；
/// 展示时再按线路当地偏移或设备时区格式化。
/// 若海拔缺失，地形加时不计（并在 UI 注明“无海拔数据，未计入爬升影响”）。
List<DateTime> computeEtas({
  required List<RouteNode> nodes,
  required DateTime startUtc,
  PaceConfig pace = PaceConfig.defaults,
}) {
  if (nodes.isEmpty) return const [];
  final out = <DateTime>[startUtc];
  var elapsedMin = 0.0;
  for (var i = 1; i < nodes.length; i++) {
    final segDistKm =
        (nodes[i].distFromStartM - nodes[i - 1].distFromStartM) / 1000;
    var segMin = segDistKm / pace.speedKmh * 60;
    final e0 = nodes[i - 1].elevationM;
    final e1 = nodes[i].elevationM;
    if (e0 != null && e1 != null) {
      final d = e1 - e0;
      if (d > 0) {
        segMin += d / 100 * pace.ascentMinPer100m;
      } else {
        segMin += (-d) / 100 * pace.descentMinPer100m;
      }
    }
    // 休息按距离比例分摊。
    segMin +=
        pace.restMinutesTotal *
        (segDistKm *
                1000 /
                ((nodes.last.distFromStartM == 0
                    ? 1
                    : nodes.last.distFromStartM)))
            .clamp(0.0, 1.0);
    // 上一节点若是带停留时长的航点（如休息点），在离开前计入停留。
    elapsedMin += nodes[i - 1].waypoint?.stopMinutes ?? 0;
    elapsedMin += segMin;
    out.add(
      startUtc.add(Duration(milliseconds: (elapsedMin * 60 * 1000).round())),
    );
  }
  return out;
}

/// 找出可作为多日营地分界的中间营地节点索引（不含起终点）。
List<int> campSplitIndices(List<RouteNode> nodes) {
  if (nodes.length < 3) return const [];
  final out = <int>[];
  for (var i = 1; i < nodes.length - 1; i++) {
    if (nodes[i].waypoint?.type == WaypointType.camp) {
      out.add(i);
    }
  }
  return out;
}

/// 多日行程中的单日阶段信息（按营地分天时的估算摘要）。
class TripDayStage {
  const TripDayStage({
    required this.dayNumber,
    required this.startNodeIndex,
    required this.endNodeIndex,
    required this.departureUtc,
    required this.arrivalUtc,
    this.campName,
  });

  /// 从 1 开始的天数序号。
  final int dayNumber;

  /// 本日在 `nodes` 中的起始节点索引（第 2 天起为上一天营地所在索引）。
  final int startNodeIndex;

  /// 本日在 `nodes` 中的结束节点索引（含）。
  final int endNodeIndex;

  /// 本日出发时间（UTC，估算基准）。
  final DateTime departureUtc;

  /// 本日预计到达本段终点（营地或全线终点）的时间（UTC）。
  final DateTime arrivalUtc;

  /// 本日终点的营地名称（若有且非全线终点）。
  final String? campName;
}

/// 多日分段 ETA 计算结果。
class MultiDayEtaResult {
  const MultiDayEtaResult({
    required this.etas,
    required this.stages,
  });

  /// 与输入 `nodes` 一一对应的预计到达时间（UTC）。
  final List<DateTime> etas;

  /// 按营地拆分后的各天行程阶段（未拆天时仅 1 个阶段）。
  final List<TripDayStage> stages;
}

/// 按中间营地航点分段计算多日行程 ETA（UTC）。
///
/// 规则：
/// - 若 `splitByCamps` 为 false 或没有中间营地，退化为单日 [computeEtas]；
/// - 营地节点记录前一日的预计到达时间；次日从该营地的海拔与累计距离重新起算；
/// - 若当天出发时间早于前一晚到达营地的时间，自动顺延到同一本地日或次日，保证时间单调递增；
/// - 全部时间计算保持 UTC，按线路 `tzOffsetSeconds` 换算“次日 HH:mm”。
MultiDayEtaResult computeMultiDayEtas({
  required List<RouteNode> nodes,
  required DateTime startUtc,
  PaceConfig pace = PaceConfig.defaults,
  bool splitByCamps = true,
  Map<int, ({int hour, int minute})> dayStartTimes = const {},
  int tzOffsetSeconds = 8 * 3600,
  ({int hour, int minute}) defaultNextDayStart = (hour: 7, minute: 0),
}) {
  if (nodes.isEmpty) {
    return const MultiDayEtaResult(etas: [], stages: []);
  }
  final splits = splitByCamps ? campSplitIndices(nodes) : const <int>[];
  if (splits.isEmpty) {
    final etas = computeEtas(nodes: nodes, startUtc: startUtc, pace: pace);
    return MultiDayEtaResult(
      etas: etas,
      stages: [
        TripDayStage(
          dayNumber: 1,
          startNodeIndex: 0,
          endNodeIndex: nodes.length - 1,
          departureUtc: startUtc,
          arrivalUtc: etas.last,
        ),
      ],
    );
  }

  final boundaries = [0, ...splits, nodes.length - 1];
  final etas = List<DateTime>.filled(nodes.length, startUtc);
  final stages = <TripDayStage>[];
  var currentStartUtc = startUtc;

  for (var s = 0; s < boundaries.length - 1; s++) {
    final dayNumber = s + 1;
    final fromIdx = boundaries[s];
    final toIdx = boundaries[s + 1];
    if (s > 0) {
      final prevArrivalUtc = etas[fromIdx];
      final pref = dayStartTimes[dayNumber] ?? defaultNextDayStart;
      final localPrev = prevArrivalUtc.add(Duration(seconds: tzOffsetSeconds));
      var nextLocal = DateTime.utc(
        localPrev.year,
        localPrev.month,
        localPrev.day + 1,
        pref.hour,
        pref.minute,
      );
      if (!nextLocal.isAfter(localPrev)) {
        nextLocal = nextLocal.add(const Duration(days: 1));
      }
      currentStartUtc = nextLocal.subtract(Duration(seconds: tzOffsetSeconds));
    }

    final sliceNodes = nodes.sublist(fromIdx, toIdx + 1);
    // 营地节点自身保留前一晚的预计到达时间；若最后一段以营地结束不会进入这里。
    final sliceEtas = computeEtas(
      nodes: sliceNodes,
      startUtc: currentStartUtc,
      pace: pace,
    );
    for (var k = 0; k < sliceEtas.length; k++) {
      if (k == 0 && s > 0) continue;
      etas[fromIdx + k] = sliceEtas[k];
    }

    final endNode = nodes[toIdx];
    stages.add(
      TripDayStage(
        dayNumber: dayNumber,
        startNodeIndex: fromIdx,
        endNodeIndex: toIdx,
        departureUtc: currentStartUtc,
        arrivalUtc: sliceEtas.last,
        campName: s < boundaries.length - 2
            ? endNode.waypoint?.name ?? endNode.label
            : null,
      ),
    );
  }

  return MultiDayEtaResult(etas: etas, stages: stages);
}
