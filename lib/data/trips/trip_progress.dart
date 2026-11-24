import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';
import 'multi_day_trip.dart';

/// Approximate snapshot on a user-selected leg, not a navigation fix.
typedef TripProgress = ({
  double walkedM,
  double remainingM,
  Duration remaining,
});

TripProgress? estimateTripProgress(
  MultiDayTripPlan plan,
  int legIndex,
  LatLng position,
) {
  final leg = plan.legs[legIndex];
  final path = plan.route.analysisPath.points;
  LatLng pointAt(int directedIndex) =>
      path[plan.reversed ? path.length - 1 - directedIndex : directedIndex];

  // The location service may report coarse fixes. Reject distant matches and
  // avoid selecting arbitrarily between plausible positions on folded routes.
  const maxOffsetM = 100.0;
  const competingOffsetM = 25.0;
  const competingProgressM = 200.0;
  final matches = <({double offset, double along})>[];
  var distance = 0.0;

  (double, double) local(LatLng point) {
    final radius = Geo.distanceM(position, point);
    final angle = Geo.bearingDeg(position, point) * math.pi / 180;
    return (radius * math.sin(angle), radius * math.cos(angle));
  }

  final first = leg.nodes.first.pointIndex;
  final last = leg.nodes.last.pointIndex;
  var a = pointAt(first);
  var (ax, ay) = local(a);
  for (var i = first + 1; i <= last; i++) {
    final b = pointAt(i);
    final (bx, by) = local(b);
    final length = Geo.distanceM(a, b);
    final dx = bx - ax;
    final dy = by - ay;
    final squaredLength = dx * dx + dy * dy;
    if (squaredLength > 0) {
      final t = (-(ax * dx + ay * dy) / squaredLength).clamp(0.0, 1.0);
      final x = ax + t * dx;
      final y = ay + t * dy;
      final offset = math.sqrt(x * x + y * y);
      if (offset <= maxOffsetM) {
        matches.add((offset: offset, along: distance + t * length));
      }
    }
    distance += length;
    a = b;
    ax = bx;
    ay = by;
  }
  if (matches.isEmpty) return null;
  final best = matches.reduce((a, b) => a.offset <= b.offset ? a : b);
  if (matches.any(
    (match) =>
        match.offset <= best.offset + competingOffsetM &&
        (match.along - best.along).abs() > competingProgressM,
  )) {
    return null;
  }
  final along = best.along.clamp(0.0, leg.nodes.last.distFromStartM);
  var elapsed = leg.nodeElapsed.last;
  for (var i = 1; i < leg.nodes.length; i++) {
    final end = leg.nodes[i].distFromStartM;
    final start = leg.nodes[i - 1].distFromStartM;
    if (end <= along || end <= start) continue;
    final fraction = (along - start) / (end - start);
    final before = leg.nodeElapsed[i - 1];
    final interval = leg.nodeElapsed[i] - before;
    elapsed =
        before +
        Duration(milliseconds: (interval.inMilliseconds * fraction).round());
    break;
  }
  return (
    walkedM: best.along,
    remainingM: distance - best.along,
    remaining: leg.nodeElapsed.last - elapsed,
  );
}
