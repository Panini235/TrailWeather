import 'package:flutter_test/flutter_test.dart';
import 'package:trailweather/core/units.dart';

void main() {
  test('温度换算', () {
    expect(Units.cToF(0), 32);
    expect(Units.cToF(100), 212);
    expect(Units.cToF(-40), -40);
    expect(Units.temp(25.4, imperial: false), '25°C');
    expect(Units.temp(25.4, imperial: true), '78°F');
    expect(Units.temp(-0.2, imperial: false), '0°C');
    expect(Units.temp(-0.04, imperial: false, digits: 1), '0.0°C');
    expect(Units.temp(-17.8, imperial: true), '0°F');
  });

  test('风速换算', () {
    expect(Units.msToKmh(10), 36);
    expect(Units.msToMph(10), closeTo(22.37, 0.01));
    expect(Units.windMs(10, unit: 'm/s'), '10.0 m/s');
    expect(Units.windMs(10, unit: 'km/h'), '36 km/h');
    expect(Units.windMs(10, unit: 'mph'), '22 mph');
  });

  test('降水与距离换算', () {
    expect(Units.mmToIn(25.4), closeTo(1.0, 0.001));
    expect(Units.kmToMi(10), closeTo(6.2137, 0.001));
    expect(Units.precipMm(2.5, imperial: false), '2.5 mm');
    expect(Units.distanceKm(0.5, imperial: false), '500 m');
    expect(Units.distanceKm(12.34, imperial: false), '12.3 km');
    expect(Units.distanceKm(12.34, imperial: true), '7.7 mi');
    expect(Units.elevationM(1500, imperial: true), '4921 ft');
    expect(Units.snowfallCmPerH(2.5, imperial: false), '2.5 cm/h');
    expect(Units.snowfallCmPerH(2.54, imperial: true), '1.00 in/h');
    expect(Units.snowDepthM(0.25, imperial: false), '25 cm');
    expect(Units.snowDepthM(0.254, imperial: true), '10.0 in');
  });

  test('风向十六方位', () {
    expect(Units.windDirectionLabel(0), '北风 0°');
    expect(Units.windDirectionLabel(90), '东风 90°');
    expect(Units.windDirectionLabel(180), '南风 180°');
    expect(Units.windDirectionLabel(270), '西风 270°');
    expect(Units.windDirectionLabel(45), '东北风 45°');
    expect(Units.windDirectionLabel(360), '北风 0°');
    // 用户反馈：东南向（120°上下）不能显示成十六方位的“东东南”。
    expect(Units.windDirectionLabel(120), '东南风 120°');
    expect(Units.windDirectionLabel(332), '西北风 332°');
    // 八方位边界：每个方位 ±22.5°。
    expect(Units.windDirectionLabel(112.4), '东风 112°');
    expect(Units.windDirectionLabel(112.5), '东南风 113°');
    expect(Units.windDirectionLabel(337.5), '北风 338°');
    expect(Units.windDirectionLabel(359.6), '北风 0°');
    expect(Units.windDirectionLabel(-45), '西北风 315°');
  });

  test('蒲福风级', () {
    expect(Units.beaufort(0.1), 0);
    expect(Units.beaufort(5.0), 3);
    expect(Units.beaufort(17.2), 8);
    expect(Units.beaufort(33), 12);
  });
}
