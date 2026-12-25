import 'package:flutter/material.dart';
import 'package:parlvu/parlvu.dart';

/// Loads (and reloads, with `refresh: true`) some data of type [T].
typedef AsyncLoader<T> = Future<T> Function({bool refresh});

/// Builds the content shown once [loader] has resolved.
typedef LoadViewBuilder<T> = Widget Function(BuildContext context, T data);

/// Runs [loader], showing a spinner while it is in flight, the built content
/// on success, and an error message with a retry button on failure. Supports
/// pull-to-refresh.
class LoadView<T> extends StatefulWidget {
  const LoadView({super.key, required this.loader, required this.builder});

  final AsyncLoader<T> loader;
  final LoadViewBuilder<T> builder;

  @override
  State<LoadView<T>> createState() => LoadViewState<T>();
}

class LoadViewState<T> extends State<LoadView<T>> {
  bool _loading = true;
  T? _data;
  bool _hasData = false;
  Object? _error;
  final _contentKey = GlobalKey();
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _run(widget.loader());
  }

  /// Reruns the loader and shows its result (or error) once it resolves.
  /// Exposed so a parent holding a `GlobalKey<LoadViewState<T>>` can trigger
  /// a reload from outside (e.g. a periodic timer), in addition to the
  /// built-in retry button and pull-to-refresh.
  void reload({bool refresh = false}) {
    setState(() {
      _loading = true;
      _error = null;
    });
    _run(widget.loader(refresh: refresh));
  }

  /// Reruns the loader without the spinner: what is shown stays until the new
  /// result (or error) arrives. Used for pull-to-refresh and by parents.
  Future<void> refresh() => _run(widget.loader(refresh: true));

  /// Runs [future] and applies its outcome, catching any error in the same
  /// synchronous step the future is created in so nothing is ever left
  /// unattended between one microtask and the next.
  Future<void> _run(Future<T> future) async {
    // A slower, older load must not overwrite a newer one.
    final generation = ++_generation;
    try {
      final data = await future;
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _data = data;
        _hasData = true;
        _error = null;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null && !_hasData) {
      return _ErrorView(error: error, onRetry: () => reload(refresh: true));
    }
    // The key keeps the scroll position when the failure banner comes and goes.
    final content = KeyedSubtree(
      key: _contentKey,
      child: RefreshIndicator(
        onRefresh: refresh,
        child: widget.builder(context, _data as T),
      ),
    );
    if (error == null) return content;
    // A failed refresh leaves what was loaded on screen. Browse gives this
    // view an unbounded height on narrow screens, hence min and Flexible.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MaterialBanner(
          content: Text('Not updated. ${_errorMessage(error)}'),
          actions: [
            TextButton(onPressed: refresh, child: const Text('Retry')),
          ],
        ),
        Flexible(child: content),
      ],
    );
  }
}

String _errorMessage(Object error) {
  if (error is ParlVuFormatException) {
    return 'ParlVU changed its page format. ParTake needs an update.';
  }
  if (error is ParlVuHttpException) {
    return 'ParlVU returned HTTP ${error.statusCode}.';
  }
  return 'Could not reach ParlVU. Check your connection.';
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final err = error;
    final message = _errorMessage(err);
    final detail = err is ParlVuFormatException ? err.message : null;

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(message, textAlign: TextAlign.center),
                  if (detail != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      detail,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 12),
                  ElevatedButton(
                    onPressed: onRetry,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
