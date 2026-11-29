/// @file        boot_clock.dart
/// @description A clock the user cannot set: milliseconds since the device
///              booted, counting the time it slept. The passcode waits are
///              measured with it (SC-24) — moving the wall clock forward does
///              not end them. Android / Linux: clock_gettime(CLOCK_BOOTTIME);
///              iOS / macOS: clock_gettime(CLOCK_MONOTONIC), which on Darwin
///              keeps counting while the device sleeps. Read through dart:ffi
///              from the C library — no platform channel.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-11-29
/// @lastUpdated 2026-11-29
///
/// @functions
///  - bootClockMillis(): milliseconds since boot (sleep included)
///
/// Notes:
///  - The value restarts from zero at every boot; callers must treat a value
///    smaller than one they stored as "the device restarted since".
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// struct timespec { time_t tv_sec; long tv_nsec; } — time_t is a C long on
/// the platforms this app runs on.
final class _Timespec extends Struct {
  @Long()
  external int tvSec;

  @Long()
  external int tvNsec;
}

typedef _ClockGettimeNative = Int32 Function(Int32, Pointer<_Timespec>);
typedef _ClockGettime = int Function(int, Pointer<_Timespec>);

/// Linux / Android: CLOCK_BOOTTIME — monotonic, includes suspend.
const int _clockBoottimeLinux = 7;

/// Darwin: CLOCK_MONOTONIC — monotonic, keeps counting while asleep.
const int _clockMonotonicDarwin = 6;

final ({_ClockGettime fn, int clockId}) _clock = () {
  if (Platform.isAndroid || Platform.isLinux) {
    final libc = DynamicLibrary.open(Platform.isAndroid ? 'libc.so' : 'libc.so.6');
    return (
      fn: libc.lookupFunction<_ClockGettimeNative, _ClockGettime>('clock_gettime'),
      clockId: _clockBoottimeLinux,
    );
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return (
      fn: DynamicLibrary.process()
          .lookupFunction<_ClockGettimeNative, _ClockGettime>('clock_gettime'),
      clockId: _clockMonotonicDarwin,
    );
  }
  throw UnsupportedError('no boot clock on ${Platform.operatingSystem}');
}();

/// Milliseconds since the device booted, sleep included. Throws
/// [StateError] when the C library refuses (it does not on supported
/// platforms).
int bootClockMillis() {
  final ts = calloc<_Timespec>();
  try {
    if (_clock.fn(_clock.clockId, ts) != 0) {
      throw StateError('clock_gettime failed');
    }
    return ts.ref.tvSec * 1000 + ts.ref.tvNsec ~/ 1000000;
  } finally {
    calloc.free(ts);
  }
}
