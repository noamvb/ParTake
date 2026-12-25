import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:parlvu/parlvu.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'alerts/alert_runtime.dart';
import 'app.dart';
import 'calendar/sitting_calendar.dart';
import 'platform/background_audio.dart';
import 'platform/app_features.dart';
import 'update/update_check.dart';
import 'services/parlvu_event_source.dart';
import 'services/prefs_library.dart';
import 'ui/open_request.dart';
import 'watch/server_address.dart';
import 'watch/watch_follows.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();
  final library = PrefsLibrary(prefs);
  final features = AppFeatures.forPlatform();
  // Windows is viewer only: no server connection at all.
  final watch = features.deck
      ? WatchFollows(
          prefs: prefs,
          library: library,
          defaultAddress: kIsWeb ? Uri.base.origin : defaultServerAddress,
        )
      : null;
  final source = ParlVuEventSource(
    // In the browser ParlVU is only reachable through the home server's
    // same-origin proxy (ParlVU sends no CORS headers); see server/.
    parlvu: ParlVuClient(baseUri: kIsWeb ? Uri.base.resolve('/parlvu') : null),
    openParliament: OpenParliamentClient(),
  );

  final opens = StreamController<OpenRequest>.broadcast();
  OpenRequest fromAlert(int eventId) => OpenRequest(
    eventId: eventId,
    title: 'Live proceedings',
    eventDate: parliamentDate(DateTime.now()),
  );

  await AlertRuntime.initialize();
  AlertRuntime.tappedEventIds.listen((id) => opens.add(fromAlert(id)));
  final audioHandler = await initBackgroundAudio();

  runApp(
    PartakeApp(
      calendar: SittingCalendarClient(
        baseUri: kIsWeb ? Uri.base.resolve('/ourcommons/') : null,
      ),
      source: source,
      library: library,
      watch: watch,
      features: features,
      checkForUpdate: features.updateCheck
          ? UpdateChecker(currentVersion: partakeVersion).check
          : null,
      openRequests: opens.stream,
      audioHandler: audioHandler,
    ),
  );

  // After the first frame so the navigator exists; no-ops off Android.
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    if (watch != null) unawaited(watch.sync());
    final launched = await AlertRuntime.launchEventId();
    if (launched != null) opens.add(fromAlert(launched));
    await AlertRuntime.requestPermission();
  });
}
