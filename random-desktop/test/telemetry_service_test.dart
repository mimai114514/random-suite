import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:random_desktop/services/telemetry_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Random Desktop',
      packageName: 'io.github.mimai114514.random_suite',
      version: '4.2.0',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  tearDown(() async {
    await TelemetryService.instance.shutdown();
  });

  Future<List<Map<String, dynamic>>> initWithSender() async {
    final payloads = <Map<String, dynamic>>[];
    await TelemetryService.instance.init(
      enabledOverride: true,
      sender: (uri, body) async {
        payloads.add(jsonDecode(body) as Map<String, dynamic>);
        return 204;
      },
    );
    return payloads;
  }

  test('sends a heartbeat and a draw event', () async {
    final payloads = await initWithSender();
    TelemetryService.instance.track('draw.run');
    await TelemetryService.instance.flush();

    expect(payloads, isNotEmpty);
    final payload = payloads.last;
    expect(payload['app'], 'random-suite');

    final events = (payload['events'] as List).cast<Map<String, dynamic>>();
    final heartbeat = events.firstWhere(
      (event) => event['event'] == 'heartbeat',
    );
    final draw = events.firstWhere((event) => event['event'] == 'draw.run');

    expect(heartbeat['installId'], hasLength(32));
    expect(heartbeat['os'], isNotEmpty);
    expect(heartbeat['count'], 1);
    expect(draw['count'], 1);
    expect(draw['ok'], 1);
    expect(draw['version'], '4.2.0');
    expect(draw['channel'], 'github');
  });

  test('sends at most one heartbeat per day', () async {
    final first = await initWithSender();
    await TelemetryService.instance.flush();
    expect(_count(first, 'heartbeat'), 1);

    final second = await initWithSender();
    await TelemetryService.instance.flush();
    expect(_count(second, 'heartbeat'), 0);
  });

  test('sends nothing when disabled', () async {
    final payloads = <Map<String, dynamic>>[];
    await TelemetryService.instance.init(
      enabledOverride: false,
      sender: (uri, body) async {
        payloads.add(jsonDecode(body) as Map<String, dynamic>);
        return 204;
      },
    );

    TelemetryService.instance.track('draw.run');
    await TelemetryService.instance.flush();

    expect(payloads, isEmpty);
  });

  test('requeues the batch on server errors', () async {
    final payloads = <String>[];
    var status = 500;

    await TelemetryService.instance.init(
      enabledOverride: true,
      sender: (uri, body) async {
        payloads.add(body);
        return status;
      },
    );

    TelemetryService.instance.track('draw.run');
    await TelemetryService.instance.flush();
    expect(payloads, hasLength(1));

    status = 204;
    await TelemetryService.instance.flush();
    expect(payloads, hasLength(2));
    expect(payloads[0], payloads[1]);
  });

  test('does not send paths or file names', () async {
    final payloads = await initWithSender();
    TelemetryService.instance.track('draw.run');
    await TelemetryService.instance.flush();

    final body = jsonEncode(payloads.last);
    expect(body.contains('/'), isFalse);
    expect(body.contains(r'\'), isFalse);
  });
}

int _count(List<Map<String, dynamic>> payloads, String event) {
  var count = 0;
  for (final payload in payloads) {
    final events = (payload['events'] as List).cast<Map<String, dynamic>>();
    count += events.where((entry) => entry['event'] == event).length;
  }
  return count;
}
