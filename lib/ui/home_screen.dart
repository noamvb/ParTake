import 'dart:async';

import 'package:flutter/material.dart';
import 'package:parlvu/parlvu.dart';

import '../calendar/sitting_calendar.dart';
import '../core/library.dart';
import 'event_tile.dart';
import 'load_view.dart';
import 'open_request.dart';

/// The first screen: what's live now, then where the viewer left off, then
/// today's schedule.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.source,
    required this.library,
    required this.onOpen,
    required this.now,
    this.showFollow = true,
    this.calendar,
  });

  final SittingCalendarClient? calendar;
  final bool showFollow;
  final EventSource source;
  final Library library;
  final OpenEvent onOpen;
  final DateTime Function() now;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeData {
  const _HomeData({required this.liveNow, required this.today});

  final List<ListingEvent> liveNow;
  final List<ListingEvent> today;
}

class _HomeScreenState extends State<HomeScreen> {
  final _loadKey = GlobalKey<LoadViewState<_HomeData>>();
  Timer? _timer;
  Future<String?>? _breakNotice;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _breakNotice = _loadBreakNotice();
    _lifecycle = AppLifecycleListener(onResume: _resumed);
  }

  void _resumed() {
    setState(() {
      _breakNotice = _loadBreakNotice();
    });
    _loadKey.currentState?.refresh();
  }

  @override
  void didUpdateWidget(HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.calendar != widget.calendar || oldWidget.now != widget.now) {
      _breakNotice = _loadBreakNotice();
    }
  }

  Future<String?> _loadBreakNotice() async {
    final calendar = widget.calendar;
    if (calendar == null) return null;
    try {
      final today = parliamentDate(widget.now());
      final monday = today.subtract(Duration(days: today.weekday - 1));
      final sunday = monday.add(const Duration(days: 6));
      final days = <DateTime>{};
      for (final year in {today.year, monday.year, sunday.year}) {
        final yearDays = await calendar.year(year);
        if (yearDays.isEmpty) return null;
        days.addAll(yearDays);
      }
      if (List.generate(
        7,
        (i) => monday.add(Duration(days: i)),
      ).any(days.contains)) {
        return null;
      }
      var next = nextSittingDay(today, days);
      next ??= nextSittingDay(today, await calendar.year(today.year + 1));
      if (next == null) return 'House not sitting';
      return 'House not sitting · returns ${calendarWeekdays[next.weekday - 1].substring(0, 3)} ${next.day} ${calendarMonths[next.month - 1].substring(0, 3)}';
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    super.dispose();
  }

  Future<_HomeData> _load({bool refresh = false}) async {
    try {
      final live = await widget.source.liveNow(refresh: refresh);
      final today = await widget.source.day(
        parliamentDate(widget.now()),
        refresh: refresh,
      );
      final data = _HomeData(liveNow: live, today: today);
      _scheduleRefresh(_needsRefresh(data));
      return data;
    } catch (_) {
      _scheduleRefresh(true);
      rethrow;
    }
  }

  static bool _active(ListingEvent e) =>
      e.status == EventStatus.live ||
      e.status == EventStatus.paused ||
      e.status == EventStatus.notStarted;

  bool _needsRefresh(_HomeData data) =>
      data.liveNow.any(_active) || data.today.any(_active);

  void _scheduleRefresh(bool needed) {
    _timer?.cancel();
    _timer = null;
    if (!needed || !mounted) return;
    _timer = Timer(const Duration(seconds: 60), () {
      _loadKey.currentState?.refresh();
    });
  }

  List<ListingEvent> _sortFollowedFirst(
    List<ListingEvent> events,
    Set<String> followed,
  ) {
    final followedList = <ListingEvent>[];
    final restList = <ListingEvent>[];
    for (final e in events) {
      (followed.contains(followKeyOf(e)) ? followedList : restList).add(e);
    }
    return [...followedList, ...restList];
  }

  static String _formatResume(Duration position) {
    final totalSeconds = position.inSeconds;
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    final ss = s.toString().padLeft(2, '0');
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:$ss';
    }
    return '$m:$ss';
  }

  EventTile _tileFor(ListingEvent e) {
    final key = followKeyOf(e);
    final followed = widget.library.follows.contains(key);
    return EventTile(
      event: e,
      followed: followed,
      onTap: () => widget.onOpen(
        OpenRequest(
          eventId: e.id,
          title: e.title,
          eventDate: parliamentDate(e.actualStart ?? e.scheduledStart),
          event: e,
          resumeAt: widget.library.record(e.id)?.position,
        ),
      ),
      onToggleFollow: widget.showFollow
          ? () => widget.library.setFollowed(key, !followed)
          : null,
      progress: widget.library.record(e.id),
    );
  }

  Widget _continueWatchingSection() {
    final records = widget.library.continueWatching;
    if (records.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: _SectionHeader('Continue watching')),
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 8),
              child: TextButton(
                onPressed: () => _confirmClearAll(records),
                child: const Text('Clear all'),
              ),
            ),
          ],
        ),
        for (final r in records) _continueWatchingTile(r),
      ],
    );
  }

  Future<void> _confirmClearAll(List<WatchRecord> records) async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Continue watching?'),
        content: Text(
          records.length == 1
              ? 'Forget where you left off in 1 event.'
              : 'Forget where you left off in ${records.length} events.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (clear == true) {
      await widget.library.removeProgress(records.map((r) => r.eventId));
    }
  }

  Widget _continueWatchingTile(WatchRecord r) {
    final duration = r.duration;
    return ListTile(
      title: Text(r.title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Resume at ${_formatResume(r.position)}'),
          if (duration != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(
                value: (r.position.inMilliseconds / duration.inMilliseconds)
                    .clamp(0.0, 1.0),
              ),
            ),
        ],
      ),
      trailing: IconButton(
        icon: const Icon(Icons.close),
        tooltip: 'Remove ${r.title}',
        onPressed: () => widget.library.removeProgress([r.eventId]),
      ),
      onTap: () => widget.onOpen(
        OpenRequest(
          eventId: r.eventId,
          title: r.title,
          eventDate: r.eventDate,
          resumeAt: r.position,
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, _HomeData data) {
    return ListenableBuilder(
      listenable: widget.library,
      builder: (context, _) {
        final followed = widget.library.follows;
        final today = _sortFollowedFirst(data.today, followed);

        return ListView(
          children: [
            if (data.liveNow.isNotEmpty) ...[
              const _SectionHeader('Live now'),
              for (final e in data.liveNow) _tileFor(e),
            ],
            _continueWatchingSection(),
            FutureBuilder<String?>(
              future: _breakNotice,
              builder: (context, snapshot) => snapshot.data == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: Text(snapshot.data!),
                    ),
            ),
            const _SectionHeader('Today'),
            if (today.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Nothing scheduled today.'),
              )
            else
              for (final e in today) _tileFor(e),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return LoadView<_HomeData>(
      key: _loadKey,
      loader: _load,
      builder: _buildContent,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}
