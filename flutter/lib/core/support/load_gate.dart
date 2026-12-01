import 'dart:async';

/// Thrown to whoever waited for a load that was called off.
class LoadCancelled implements Exception {
  const LoadCancelled();
  @override
  String toString() => 'LoadCancelled';
}

/// Calls off a load, the stand-in for cancelling a Swift task: a cell that leaves the screen
/// cancels what it asked for.
class LoadCancel {
  final _done = Completer<void>();

  bool get isCancelled => _done.isCompleted;

  /// Completes when [cancel] is called; never with an error.
  Future<void> get whenCancelled => _done.future;

  void cancel() {
    if (!_done.isCompleted) _done.complete();
  }

  /// Throws [LoadCancelled] once cancelled.
  void check() {
    if (isCancelled) throw const LoadCancelled();
  }
}

/// `LoadGate`: lets a few picture downloads run at once and starts the newest waiting one next.
/// A list scrolled far down asks for hundreds of pictures; started all at once, they queued on the
/// network and the website began refusing them, so the cells on screen, asked for last, waited
/// longest or failed. A waiting download whose cell has gone (its [LoadCancel] called off) leaves
/// the line without running.
class LoadGate {
  LoadGate({int limit = 6}) : limit = limit < 1 ? 1 : limit;

  final int limit;
  int _running = 0;
  final _waiting = <Completer<void>>[];

  /// How many are waiting, for tests.
  int get waitingCount => _waiting.length;

  /// How many are running, for tests.
  int get runningCount => _running;

  Future<T> run<T>(Future<T> Function() work, {LoadCancel? cancel}) async {
    await _acquire(cancel);
    try {
      return await work();
    } finally {
      _release();
    }
  }

  Future<void> _acquire(LoadCancel? cancel) async {
    cancel?.check();
    if (_running < limit) {
      _running++;
      return;
    }
    final turn = Completer<void>();
    _waiting.add(turn);
    if (cancel != null) {
      unawaited(
        cancel.whenCancelled.then((_) {
          if (_waiting.remove(turn)) turn.completeError(const LoadCancelled());
        }),
      );
    }
    await turn.future;
  }

  void _release() {
    // The newest first: it is the one on screen now. Its slot passes straight on.
    if (_waiting.isNotEmpty) {
      _waiting.removeLast().complete();
    } else {
      _running--;
    }
  }
}
