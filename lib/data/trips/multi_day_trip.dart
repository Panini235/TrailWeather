import 'dart:convert';

import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';
import '../routes/route_models.dart';
import '../routes/route_sampling.dart';
import '../weather/eta.dart';

/// A plan independent of route catalogs, location, and weather downloads.
///
/// [route] preserves the input geometry order; only the legs follow [reversed].
/// A leg boundary requires an interior camp snapped to the route. No calendar
/// or hiking-hour heuristic adds boundaries or invents a departure from camp.
class MultiDayTripPlan {
  factory MultiDayTripPlan({
    required String id,
    required HikingRoute route,
    required DateTime departureUtc,
    bool reversed = false,
    PaceConfig pace = PaceConfig.defaults,
    Map<int, DateTime> legDeparturesUtc = const {},
  }) {
    if (id.trim().isEmpty || route.id.trim().isEmpty) {
      throw ArgumentError('Trip ID and route ID must not be empty');
    }
    if (!pace.speedKmh.isFinite ||
        pace.speedKmh <= 0 ||
        !pace.ascentMinPer100m.isFinite ||
        pace.ascentMinPer100m < 0 ||
        !pace.descentMinPer100m.isFinite ||
        pace.descentMinPer100m < 0 ||
        pace.restMinutesTotal < 0) {
      throw ArgumentError('Invalid trip pace');
    }
    final snapshot = route.copyWith(
      segments: List<List<LatLng>>.unmodifiable([
        for (final segment in route.segments)
          List<LatLng>.unmodifiable(segment),
      ]),
      elevationsM: List.unmodifiable(route.elevationsM),
      waypoints: List.unmodifiable(route.waypoints),
    );
    final departure = departureUtc.toUtc();
    final departures = Map<int, DateTime>.unmodifiable({
      for (final entry in legDeparturesUtc.entries)
        entry.key: entry.value.toUtc(),
    });
    return MultiDayTripPlan._(
      id,
      snapshot,
      departure,
      reversed,
      pace,
      departures,
      _buildLegs(snapshot, reversed, departure, departures, pace),
    );
  }

  const MultiDayTripPlan._(
    this.id,
    this.route,
    this.departureUtc,
    this.reversed,
    this.pace,
    this.legDeparturesUtc,
    this.legs,
  );

  final String id;
  final HikingRoute route;
  final DateTime departureUtc;
  final bool reversed;
  final PaceConfig pace;

  /// Optional explicit departures keyed by zero-based walking order (>= 1).
  /// The first leg uses [departureUtc]. Keys refer to this route and direction.
  final Map<int, DateTime> legDeparturesUtc;
  final List<MultiDayTripLeg> legs;

  String encode() => jsonEncode({
    'version': 1,
    'id': id,
    'route': route.toJson(),
    'departureUtc': departureUtc.toIso8601String(),
    'reversed': reversed,
    'pace': {
      'speed': pace.speedKmh,
      'ascent': pace.ascentMinPer100m,
      'descent': pace.descentMinPer100m,
      'rest': pace.restMinutesTotal,
    },
    'legDeparturesUtc': legDeparturesUtc.map(
      (i, departure) => MapEntry('$i', departure.toIso8601String()),
    ),
  });

  static MultiDayTripPlan decode(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['version'] != 1) {
        throw const FormatException('Unsupported trip plan version');
      }
      final pace = json['pace'] as Map<String, dynamic>;
      final departures = json['legDeparturesUtc'] as Map<String, dynamic>;
      return MultiDayTripPlan(
        id: json['id'] as String,
        route: HikingRoute.fromJson(json['route'] as Map<String, dynamic>),
        departureUtc: DateTime.parse(json['departureUtc'] as String),
        reversed: json['reversed'] as bool,
        pace: PaceConfig(
          speedKmh: (pace['speed'] as num).toDouble(),
          ascentMinPer100m: (pace['ascent'] as num).toDouble(),
          descentMinPer100m: (pace['descent'] as num).toDouble(),
          restMinutesTotal: pace['rest'] as int,
        ),
        legDeparturesUtc: {
          for (final entry in departures.entries)
            int.parse(entry.key): DateTime.parse(entry.value as String),
        },
      );
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException('Invalid trip plan');
    }
  }
}

class MultiDayTripLeg {
  const MultiDayTripLeg._({
    required this.nodes,
    required this.departureUtc,
    required this.earliestDepartureUtc,
    required this.nodeEtasUtc,
    required this.nodeElapsed,
    required this.endCamp,
  });

  /// Indices refer to the directed analysis path; distances start at zero for
  /// each leg. The camp node is shared by adjacent legs at different times.
  final List<RouteNode> nodes;
  final DateTime? departureUtc;

  /// Scheduling lower bound, not an estimated departure or arrival.
  final DateTime earliestDepartureUtc;

  /// Parallel to [nodes], or null when departure is not scheduled.
  final List<DateTime>? nodeEtasUtc;

  /// Modeled time from the leg start, independent of the planned departure.
  final List<Duration> nodeElapsed;
  final RouteWaypoint? endCamp;
}

List<MultiDayTripLeg> _buildLegs(
  HikingRoute route,
  bool reversed,
  DateTime departure,
  Map<int, DateTime> departures,
  PaceConfig pace,
) {
  if (route.segments.isEmpty || route.segments.any((s) => s.isEmpty)) {
    throw ArgumentError('Trip requires a non-empty route');
  }
  final path = route.analysisPath;
  if (!path.coversAllSegments) {
    throw ArgumentError('Trip requires a connected route');
  }
  final points = reversed ? path.points.reversed.toList() : path.points;
  final elevations = reversed
      ? path.elevations.reversed.toList()
      : path.elevations;
  final distances = Geo.cumulativeDistancesM(points);
  final total = distances.last;
  if (!total.isFinite || total <= 0) {
    throw ArgumentError('Trip requires positive route distance');
  }
  // Resolve ties in the original direction so reversing keeps the same camps.
  // Camp markers win over non-camps at a shared vertex.
  final snapped = snapWaypoints(path.points, [
    ...route.waypoints.where((w) => w.type == WaypointType.camp),
    ...route.waypoints.where((w) => w.type != WaypointType.camp),
  ]);
  final nodes = sampleRoute(
    points: points,
    elevations: elevations,
    waypointsAt: {
      for (final entry in snapped.entries)
        (reversed ? points.length - 1 - entry.key : entry.key): entry.value,
    },
  );
  final cuts = <int>[0];
  for (var i = 1; i < nodes.length - 1; i++) {
    final node = nodes[i];
    if (node.waypoint?.type == WaypointType.camp &&
        node.distFromStartM > nodes[cuts.last].distFromStartM &&
        node.distFromStartM < total) {
      cuts.add(i);
    }
  }
  cuts.add(nodes.length - 1);
  if (departures.keys.any((i) => i < 1 || i >= cuts.length - 1)) {
    throw ArgumentError('Departure must refer to a post-camp leg');
  }

  final legs = <MultiDayTripLeg>[];
  // If a departure is missing, calculate only a lower bound for validation;
  // never publish these provisional timestamps as ETAs.
  var earliestDeparture = departure;
  // Round cumulative shares so the integer leg budgets sum to the trip budget.
  int restAt(double distance) =>
      (pace.restMinutesTotal * (distance / total)).round();
  for (var i = 0; i < cuts.length - 1; i++) {
    final first = nodes[cuts[i]].distFromStartM;
    final last = nodes[cuts[i + 1]];
    final legNodes = List<RouteNode>.unmodifiable([
      for (final node in nodes.getRange(cuts[i], cuts[i + 1] + 1))
        RouteNode(
          pointIndex: node.pointIndex,
          pos: node.pos,
          elevationM: node.elevationM,
          distFromStartM: node.distFromStartM - first,
          label: node.label,
          waypoint: node.waypoint,
          nearbyWaypoints: node.nearbyWaypoints,
        ),
    ]);
    final legDeparture = i == 0 ? departure : departures[i];
    if (legDeparture != null && legDeparture.isBefore(earliestDeparture)) {
      throw ArgumentError('Leg departure precedes estimated camp arrival');
    }
    final etas = computeEtas(
      nodes: [
        for (final node in legNodes)
          // An explicit departure already accounts for time spent at camp.
          if (node.waypoint?.type == WaypointType.camp)
            RouteNode(
              pointIndex: node.pointIndex,
              pos: node.pos,
              elevationM: node.elevationM,
              distFromStartM: node.distFromStartM,
            )
          else
            node,
      ],
      startUtc: legDeparture ?? earliestDeparture,
      pace: PaceConfig(
        speedKmh: pace.speedKmh,
        ascentMinPer100m: pace.ascentMinPer100m,
        descentMinPer100m: pace.descentMinPer100m,
        restMinutesTotal: restAt(last.distFromStartM) - restAt(first),
      ),
    );
    legs.add(
      MultiDayTripLeg._(
        nodes: legNodes,
        departureUtc: legDeparture,
        earliestDepartureUtc: earliestDeparture,
        nodeEtasUtc: legDeparture == null ? null : List.unmodifiable(etas),
        nodeElapsed: List.unmodifiable(
          etas.map((eta) => eta.difference(etas.first)),
        ),
        endCamp: i < cuts.length - 2 ? last.waypoint : null,
      ),
    );
    earliestDeparture = etas.last;
  }
  return List.unmodifiable(legs);
}
