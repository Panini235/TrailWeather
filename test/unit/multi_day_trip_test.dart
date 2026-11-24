import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trailweather/data/routes/route_models.dart';
import 'package:trailweather/data/trips/multi_day_trip.dart';
import 'package:trailweather/data/trips/multi_day_trip_repository.dart';
import 'package:trailweather/data/weather/eta.dart';

const _start = LatLng(0, 0);
const _middle = LatLng(0, 0.01);
const _finish = LatLng(0, 0.02);
const _camp = RouteWaypoint(
  name: 'Camp',
  point: _middle,
  type: WaypointType.camp,
  stopMinutes: 720,
);
final _departure = DateTime.utc(2026, 11, 24, 8);
final _nextDeparture = DateTime.utc(2026, 11, 25, 7);

HikingRoute _route([List<RouteWaypoint> waypoints = const []]) => HikingRoute(
  id: 'route-42',
  name: 'Ridge walk',
  origin: RouteOrigin.import,
  segments: [
    const [_start, _middle, _finish],
  ],
  elevationsM: const [0, 100, 100],
  sourceName: 'test',
  waypoints: waypoints,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a reopened repository restores a standalone reverse trip', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repository = MultiDayTripRepository(prefs);
    await repository.save(
      MultiDayTripPlan(
        id: 'trip-1',
        route: _route([_camp]),
        departureUtc: DateTime.parse('2026-11-24T16:00:00+08:00'),
        reversed: true,
        pace: const PaceConfig(
          speedKmh: 4,
          ascentMinPer100m: 10,
          descentMinPer100m: 3,
          restMinutesTotal: 15,
        ),
        legDeparturesUtc: {1: DateTime.parse('2026-11-25T15:00:00+08:00')},
      ),
    );

    // Recreate the preferences client against the same backing platform store.
    SharedPreferences.resetStatic();
    final reopened = MultiDayTripRepository(
      await SharedPreferences.getInstance(),
    );
    expect(await reopened.ids(), ['trip-1']);
    final trip = (await reopened.load('trip-1'))!;
    expect(trip.id, 'trip-1');
    expect(trip.route.id, 'route-42');
    expect(trip.route.flatPoints, [_start, _middle, _finish]);
    expect(trip.reversed, isTrue);
    expect(trip.departureUtc, _departure);
    expect(trip.pace.speedKmh, 4);
    expect(trip.pace.ascentMinPer100m, 10);
    expect(trip.pace.descentMinPer100m, 3);
    expect(trip.pace.restMinutesTotal, 15);
    expect(trip.legs.first.nodes.first.pos, _finish);
    expect(trip.legs.first.endCamp?.name, 'Camp');
    expect(trip.legs.last.nodeEtasUtc?.first, _nextDeparture);
    expect(trip.legs.last.nodes.last.pos, _start);
    await reopened.delete('trip-1');
    SharedPreferences.resetStatic();
    final afterDelete = MultiDayTripRepository(
      await SharedPreferences.getInstance(),
    );
    expect(await afterDelete.load('trip-1'), isNull);
  });

  test('a camp splits arrival from the next explicit departure', () {
    // A rest marker on the same vertex must not hide the explicit camp.
    final route = _route([
      const RouteWaypoint(
        name: 'Rest',
        point: _middle,
        type: WaypointType.rest,
        stopMinutes: 30,
      ),
      _camp,
    ]);
    final trip = MultiDayTripPlan(
      id: 'trip-1',
      route: route,
      departureUtc: _departure,
      legDeparturesUtc: {1: _nextDeparture},
    );
    expect(trip.legs, hasLength(2));
    final first = trip.legs.first;
    final second = trip.legs.last;
    expect(first.endCamp?.name, 'Camp');
    expect(first.nodes.last.pos, second.nodes.first.pos);
    expect(second.nodes.first.distFromStartM, 0);
    // 1.112 km at 3.6 km/h takes ~18m32s; the climb adds 12m only on leg 1.
    expect(first.nodeEtasUtc!.last, DateTime.utc(2026, 11, 24, 8, 30, 31, 951));
    expect(second.nodeEtasUtc!.first, _nextDeparture);
    expect(
      second.nodeEtasUtc!.last,
      DateTime.utc(2026, 11, 25, 7, 18, 31, 951),
    );
  });

  test('an unscheduled departure from camp stays unknown after decoding', () {
    final trip = MultiDayTripPlan.decode(
      MultiDayTripPlan(
        id: 'trip-1',
        route: _route([_camp]),
        departureUtc: _departure,
      ).encode(),
    );
    expect(trip.legs, hasLength(2));
    expect(trip.legs.first.nodeEtasUtc, isNotNull);
    expect(trip.legs.last.departureUtc, isNull);
    expect(trip.legs.last.nodeEtasUtc, isNull);
  });

  test(
    'endpoint and off-route camps do not create legs or add overnight time',
    () {
      final start = DateTime.utc(2026, 11, 24, 23, 30);
      final trip = MultiDayTripPlan(
        id: 'trip-1',
        route: _route([
          const RouteWaypoint(
            name: 'Trailhead camp',
            point: _start,
            type: WaypointType.camp,
            stopMinutes: 720,
          ),
          const RouteWaypoint(
            name: 'Finish camp',
            point: _finish,
            type: WaypointType.camp,
          ),
          const RouteWaypoint(
            name: 'Off-route camp',
            point: LatLng(1, 1),
            type: WaypointType.camp,
          ),
          const RouteWaypoint(
            name: 'Lunch',
            point: _middle,
            type: WaypointType.rest,
            stopMinutes: 30,
          ),
        ]),
        departureUtc: start,
      );
      expect(trip.legs, hasLength(1));
      expect(trip.legs.single.endCamp, isNull);
      // Midnight does not split the walk; the ordinary 30m rest still counts.
      expect(
        trip.legs.single.nodeEtasUtc!.last,
        DateTime.utc(2026, 11, 25, 0, 49, 3, 902),
      );
    },
  );

  test('multiple camps are visited in walking order with one rest budget', () {
    const west = LatLng(0, -0.01);
    final route =
        _route([
          _camp,
          const RouteWaypoint(
            name: 'West camp',
            point: _start,
            type: WaypointType.camp,
          ),
        ]).copyWith(
          segments: [
            const [west, _start, _middle, _finish],
          ],
          elevationsM: const [0, 0, 0, 0],
        );
    final trip = MultiDayTripPlan(
      id: 'trip-1',
      route: route,
      departureUtc: _departure,
      reversed: true,
      pace: const PaceConfig(restMinutesTotal: 15),
      legDeparturesUtc: {
        1: _nextDeparture,
        2: _nextDeparture.add(const Duration(days: 1)),
      },
    );
    expect(trip.legs.map((leg) => leg.endCamp?.name), [
      'Camp',
      'West camp',
      null,
    ]);
    expect(
      trip.legs.map(
        (leg) => leg.nodeEtasUtc!.last.difference(leg.departureUtc!),
      ),
      List.filled(
        3,
        const Duration(minutes: 23, seconds: 31, milliseconds: 951),
      ),
    );
  });

  test('departure from camp cannot precede estimated arrival', () {
    expect(
      () => MultiDayTripPlan(
        id: 'trip-1',
        route: _route([_camp]),
        departureUtc: _departure,
        legDeparturesUtc: {1: _departure.add(const Duration(minutes: 10))},
      ),
      throwsArgumentError,
    );
  });
}
