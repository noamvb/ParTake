import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:parlvu/parlvu.dart';

import '../core/library.dart';
import '../platform/live_captions.dart';
import '../ui/open_request.dart';
import 'caption_index.dart';
import 'media_engine.dart';

enum PlayerPhase { loading, ready, error }

class PlayerController extends ChangeNotifier {
  PlayerController({
    required this.source,
    required this.library,
    required this.engine,
    LiveCaptionFeed? liveCaptions,
    DateTime Function()? now,
    this.saveEvery = const Duration(seconds: 15),
    this.audioOnlySwapsStream = true,
  }) : now = now ?? DateTime.now {
    if (liveCaptions != null) {
      _subscriptions.add(
        liveCaptions.text.listen((value) {
          if (liveCaptionText == value) return;
          liveCaptionText = value;
          notifyListeners();
        }),
      );
    }
    _subscriptions.addAll([
      engine.positionStream.listen(_positionChanged),
      engine.durationStream.listen((_) {
        _recompute();
        notifyListeners();
      }),
      engine.playingStream.listen((value) {
        if (!value) unawaited(_save());
        _recompute();
      }),
      engine.errorStream.listen((value) {
        error = value;
        notifyListeners();
      }),
    ]);
  }

  final EventSource source;
  final Library library;
  final MediaEngine engine;
  final DateTime Function() now;
  final Duration saveEvery;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  PlayerPhase phase = PlayerPhase.loading;
  Object? error;
  ListingEvent? event;
  EventDetail? detail;
  StreamVariant? stream;
  AudioLanguage language = AudioLanguage.floor;
  bool captionsOn = true;
  List<SpeakerMark> speakers = [];
  List<LanguageSwitch> floorSwitches = [];

  /// Floor switches read from the captions' interpretation markers; used
  /// until Hansard (and with it [floorSwitches]) is published.
  List<LanguageSwitch> captionSwitches = [];
  bool speakersLoading = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool playing = false;
  static const holdRate = 2.0;
  bool holdingFast = false;
  bool holdBlockedAtLive = false;
  double rate = 1;
  Caption? currentCaption;
  String? liveCaptionText;
  SpeakerMark? currentSpeaker;
  DateTime? _lastSave;

  /// Whether playback has reached the position it was opened at. Until then
  /// the engine reports zero (or an earlier moment), which must not replace
  /// the stored resume position.
  bool _started = false;
  Duration? _startAt;

  /// Seeking lands on a keyframe, which can be a segment early.
  static const _startSlack = Duration(seconds: 15);
  int? _eventId;
  bool _closed = false;

  Set<AudioLanguage> get availableLanguages =>
      detail?.streams.map((s) => s.language).toSet() ?? {};
  bool get isLive => stream?.isLive ?? false;
  bool get canHoldFast => !isLive || behindLive;

  /// Whether [setAudioOnly] switches to the audio-only stream (saving data)
  /// or only covers the video. The web covers: a browser pauses media_kit's
  /// <video> element while a reopened audio-only stream leaves it detached.
  final bool audioOnlySwapsStream;
  bool _videoCovered = false;
  bool get audioOnly => _videoCovered || (stream?.audioOnly ?? false);

  /// Text for the caption overlay.
  String? get captionText =>
      isLive ? (captionsOn ? liveCaptionText : null) : currentCaption?.text;
  bool get behindLive => isLive && duration - position > liveBehindThreshold;
  List<Caption> get _captionList {
    final map = detail?.captions ?? const <AudioLanguage, List<Caption>>{};
    final wall = stream == null || detail == null
        ? null
        : detail!.wallClockAt(position, stream!);
    final switches = floorSwitches.isNotEmpty ? floorSwitches : captionSwitches;
    final wanted =
        language == AudioLanguage.floor && switches.isNotEmpty && wall != null
        ? floorLanguageAt(switches, wall) ?? AudioLanguage.english
        : language == AudioLanguage.french
        ? AudioLanguage.french
        : AudioLanguage.english;
    final preferred = map[wanted];
    if (preferred != null && preferred.isNotEmpty) return preferred;
    return map[wanted == AudioLanguage.french
            ? AudioLanguage.english
            : AudioLanguage.french] ??
        const [];
  }

  Future<void> open(OpenRequest request) async {
    _requestDate = request.eventDate;
    _eventId = request.eventId;
    _started = false;
    _startAt = null;
    phase = PlayerPhase.loading;
    error = null;
    notifyListeners();
    try {
      final loaded = await source.detail(request.eventId);
      detail = loaded;
      captionSwitches = captionLanguageSwitches(loaded.captions);
      language = library.settings.language;
      captionsOn = library.settings.captions;
      stream = loaded.preferredStream(language);
      if (stream == null) throw StateError('No playable stream is available.');
      language = stream!.language;
      final seekTo = request.seekTo;
      // A finished recording plays from the start again.
      final finished = library.record(request.eventId)?.finished ?? false;
      Duration? start = stream!.isLive || finished ? null : request.resumeAt;
      if (seekTo != null && !stream!.isLive) {
        final moment = loaded.offsetOf(seekTo, stream!);
        const lead = Duration(seconds: 5);
        start = moment > lead ? moment - lead : Duration.zero;
      }
      _startAt = start;
      await engine.open(stream!.url, start: start);
      await engine.setRate(holdingFast ? holdRate : rate);
      position = engine.position;
      duration = engine.duration;
      playing = engine.playing;
      _lastSave = now();
      phase = PlayerPhase.ready;
      event = request.event;
      _recompute();
      notifyListeners();
      if (event != null) {
        unawaited(_loadSpeakers(event!, loaded));
      } else {
        unawaited(_findEvent(request, loaded));
      }
    } catch (e) {
      phase = PlayerPhase.error;
      error = e;
      notifyListeners();
    }
  }

  /// Looks up the listing row once the video is already open, so a slow or
  /// failed day listing never holds up playback.
  Future<void> _findEvent(OpenRequest request, EventDetail loaded) async {
    final ListingEvent? row;
    try {
      final day = await source.day(request.eventDate);
      row = day.where((row) => row.id == request.eventId).firstOrNull;
    } catch (_) {
      return;
    }
    if (_closed || row == null) return;
    event = row;
    notifyListeners();
    await _loadSpeakers(row, loaded);
  }

  Future<void> _loadSpeakers(ListingEvent row, EventDetail loaded) async {
    speakersLoading = true;
    speakers = [];
    floorSwitches = [];
    notifyListeners();
    try {
      speakers = await source.speakers(row, loaded);
      floorSwitches = floorLanguageSwitches(speakers, loaded.captions);
    } catch (_) {
      speakers = [];
      floorSwitches = [];
    }
    if (_closed) return;
    speakersLoading = false;
    _recompute();
    notifyListeners();
  }

  StreamVariant? _streamFor(AudioLanguage value, bool audio) {
    final candidates = detail?.streams
        .where((s) => s.language == value && s.audioOnly == audio)
        .toList();
    if (candidates == null || candidates.isEmpty) return null;
    candidates.sort((a, b) => (a.isSd ? 1 : 0).compareTo(b.isSd ? 1 : 0));
    return candidates.first;
  }

  Future<void> setAudioOnly(bool on, {bool keepStream = false}) async {
    if (on == audioOnly) return;
    if (!on && _videoCovered) {
      _videoCovered = false;
      notifyListeners();
      return;
    }
    if (on && (keepStream || !audioOnlySwapsStream)) {
      _videoCovered = true;
      notifyListeners();
      return;
    }
    final next = _streamFor(language, on);
    if (next == null) return;
    await _reopen(next);
  }

  Future<void> setLanguage(AudioLanguage value) async {
    if (value == language || detail == null) return;
    final next =
        _streamFor(value, stream?.audioOnly ?? false) ??
        detail!.preferredStream(value);
    if (next == null) return;
    await _reopen(next);
  }

  Future<void> _reopen(StreamVariant next) async {
    final at = _started ? position : _startAt ?? position;
    final wasPlaying = engine.playing;
    final start = next.isLive && !behindLive ? null : at;
    stream = next;
    language = next.language;
    _started = false;
    _startAt = start;
    await engine.open(next.url, start: start);
    await engine.setRate(holdingFast ? holdRate : rate);
    // Keep the play state across the reopen: on the web, media_kit swaps its
    // <video> element and the new one can come up paused.
    if (wasPlaying && !engine.playing) {
      await engine.play();
    } else if (!wasPlaying && engine.playing) {
      await engine.pause();
    }
    _recompute();
    notifyListeners();
  }

  /// Hides a playback error shown over a playing stream.
  void dismissError() {
    error = null;
    notifyListeners();
  }

  void setCaptions(bool on) {
    if (captionsOn == on) return;
    captionsOn = on;
    _recompute();
    notifyListeners();
  }

  Future<void> togglePlay() async {
    if (playing) {
      await engine.pause();
      playing = false;
    } else {
      await engine.play();
      playing = true;
    }
    notifyListeners();
  }

  Future<void> seek(Duration value) async {
    final clamped = value < Duration.zero
        ? Duration.zero
        : duration > Duration.zero && value > duration
        ? duration
        : value;
    if (!_started) _startAt = clamped;
    await engine.seek(clamped);
    position = clamped;
    _recompute();
    notifyListeners();
  }

  Future<void> seekRelative(Duration delta) => seek(position + delta);
  Future<void> seekToMark(SpeakerMark mark) =>
      seek(detail!.offsetOf(mark.wallClock, stream!));
  Future<void> seekToCaption(Caption caption) {
    final target =
        detail!.offsetOf(caption.begin, stream!) - const Duration(seconds: 2);
    return seek(target < Duration.zero ? Duration.zero : target);
  }

  /// How far short of the live edge [goLive] lands. ParlVU publishes 10 s
  /// segments (target duration 12 s); landing closer than about three of
  /// them plays into the edge and stalls repeatedly (measured 2026-09-24:
  /// 3.5 s at the edge, 9 s and 12 s stalls from 12 s short). hls.js itself
  /// opens a live stream 40-45 s behind.
  static const liveEdgeMargin = Duration(seconds: 36);

  /// Behind the edge by more than this, the player offers "Go live". Kept
  /// above hls.js's own live position so a freshly opened stream is "live".
  static const liveBehindThreshold = Duration(seconds: 60);

  Future<void> goLive() => seek(
    duration > liveEdgeMargin ? duration - liveEdgeMargin : Duration.zero,
  );
  Future<void> startHoldFast() async {
    if (holdingFast) return;
    if (!canHoldFast) {
      holdBlockedAtLive = true;
      notifyListeners();
      return;
    }
    holdingFast = true;
    await engine.setRate(holdRate);
    notifyListeners();
  }

  Future<void> endHoldFast() async {
    if (holdBlockedAtLive) {
      holdBlockedAtLive = false;
      notifyListeners();
    }
    if (!holdingFast) return;
    holdingFast = false;
    await engine.setRate(rate);
    notifyListeners();
  }

  Future<void> setRate(double value) async {
    const allowed = [0.75, 1, 1.25, 1.5, 1.75, 2];
    if (!allowed.contains(value)) throw ArgumentError.value(value, 'rate');
    holdingFast = false;
    rate = value;
    await engine.setRate(value);
    notifyListeners();
  }

  List<CaptionHit> search(String query) {
    final list = language == AudioLanguage.floor
        ? (detail?.captions[AudioLanguage.english] ?? const <Caption>[])
        : _captionList;
    return CaptionIndex(list).search(query);
  }

  void _positionChanged(Duration value) {
    final beforePosition = position;
    final beforeCaption = currentCaption;
    final beforeSpeaker = currentSpeaker;
    position = value;
    duration = engine.duration;
    playing = engine.playing;
    if (value > Duration.zero &&
        value + _startSlack >= (_startAt ?? Duration.zero)) {
      _started = true;
    }
    _recompute();
    if (holdingFast && isLive && !behindLive) {
      unawaited(endHoldFast());
    }
    if (playing &&
        !isLive &&
        (_lastSave == null || now().difference(_lastSave!) >= saveEvery)) {
      unawaited(_save());
    }
    if (position != beforePosition ||
        currentCaption != beforeCaption ||
        currentSpeaker != beforeSpeaker) {
      notifyListeners();
    }
  }

  void _recompute() {
    duration = engine.duration;
    playing = engine.playing;
    final caps = _captionList;
    final wall = stream == null || detail == null
        ? null
        : detail!.wallClockAt(position, stream!);
    currentCaption = captionsOn && wall != null && caps.isNotEmpty
        ? CaptionIndex(caps).at(wall)
        : null;
    currentSpeaker = null;
    for (final mark in speakers) {
      if (detail != null &&
          stream != null &&
          detail!.offsetOf(mark.wallClock, stream!) <= position) {
        currentSpeaker = mark;
      }
    }
  }

  Future<void> _save() async {
    final id = _eventId;
    final playingStream = stream;
    if (id == null ||
        !_started ||
        position <= Duration.zero ||
        playingStream == null ||
        playingStream.isLive ||
        detail == null) {
      return;
    }
    // Without a listing row (slow or failed lookup) a resumed event keeps
    // the title it was stored under.
    final title = event?.title ?? library.record(id)?.title;
    if (title == null) return;
    await library.saveProgress(
      WatchRecord(
        eventId: id,
        title: title,
        eventDate: _requestDate!,
        position: position,
        duration: playingStream.duration ?? duration,
        updatedAt: now(),
      ),
    );
    _lastSave = now();
  }

  DateTime? _requestDate;
  Future<void> close() async {
    _closed = true;
    await _save();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await engine.dispose();
  }
}
