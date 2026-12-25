import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:partake/watch/server_address.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<String?> saved(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    return savedServerAddress(await SharedPreferences.getInstance());
  }

  test('the retired Deck address counts as not set', () async {
    expect(await saved({}), isNull);
    for (final address in [
      'http://100.98.120.41:8797',
      'http://100.98.120.41:8797/',
    ]) {
      expect(await saved({'watch.address': address}), isNull);
    }
  });

  test('any other saved address is kept, also an empty one', () async {
    for (final address in [
      defaultServerAddress,
      'https://server.test:8797',
      '',
    ]) {
      expect(await saved({'watch.address': address}), address);
    }
  });

  test('Android allows plain http for the default server', () {
    final config = File(
      'android/app/src/main/res/xml/network_security_config.xml',
    ).readAsStringSync();
    expect(config, contains('>${Uri.parse(defaultServerAddress).host}<'));
  });
}
