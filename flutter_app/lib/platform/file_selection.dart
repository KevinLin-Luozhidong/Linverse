import 'dart:async';

class FileSelection<T> {
  FileSelection(this.current) {
    _deadline = Timer(const Duration(minutes: 3), cancel);
  }

  final T? Function() current;
  final _result = Completer<T?>();
  late final Timer _deadline;
  Timer? _fallback;

  Future<T?> get result => _result.future;

  void focusReturned() {
    if (_result.isCompleted) return;
    _fallback ??= Timer(const Duration(milliseconds: 500), changed);
  }

  void changed() {
    if (!_result.isCompleted) _finish(current());
  }

  void cancel() => _finish(null);

  void _finish(T? file) {
    _deadline.cancel();
    _fallback?.cancel();
    if (!_result.isCompleted) _result.complete(file);
  }
}
