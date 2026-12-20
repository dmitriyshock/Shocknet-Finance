/// Legacy call sites sometimes pass raw financial objects or exceptions.
/// Neither debug nor release builds should write those to logcat.
abstract final class Logger {
  static void printDebug(Object? message) {}
}
