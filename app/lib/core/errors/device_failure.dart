/// @file        device_failure.dart
/// @description Whether an error says that this device could not do its part (disk, database, keychain, state not
///              loaded yet). Such an error says nothing about the message in hand: it is never a reason to give a
///              message up, to tell its sender anything or to reset a session (design
///              Documentation/TO-DO/2026-12-22-audit-fixes-design.md §3).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-22
/// @lastUpdated 2026-12-30 (DatabaseDamagedException is a failure of this device). Earlier 2026-12-22
///
/// @functions
///  - isDeviceFailure(e): the device's failures, also inside the errors that wrap a cause
///  - errorLabel(e): an error's kind and numeric code — the only form of an error that is logged or stored
///
/// Notes:
///  - Never print or store an error's own text: a SqliteException's holds the bound values, which can be the plaintext
///    of a message.
///  - NOTADB and CORRUPT are not here: a retry does not help. A message database that does not open at all is
///    DatabaseDamagedException, which is: nothing is lost while the user has yet to decide (encrypted_database.dart).
library;

import 'dart:io';

import 'package:dio/dio.dart' show DioException;
import 'package:drift/drift.dart' show CouldNotRollBackException;
import 'package:drift/remote.dart' show DriftRemoteException;
import 'package:flutter/services.dart' show MissingPluginException, PlatformException;
import 'package:sqlite3/common.dart' show SqliteException;

import '../crypto/encrypted_message_handler.dart' show SealedDecryptException;
import '../crypto/signal_state_store.dart' show SignalNotReady, SignalStoreUnavailable;
import '../storage/database_key_manager.dart' show DatabaseKeyUnavailableException;
import '../storage/encrypted_database.dart' show DatabaseDamagedException;

/// SQLite primary result codes: PERM, BUSY, LOCKED, NOMEM, READONLY, INTERRUPT, IOERR, FULL, CANTOPEN, PROTOCOL.
const Set<int> _sqliteDevice = {3, 5, 6, 7, 8, 9, 10, 13, 14, 15};

/// The error inside [e] that caused it, or null when [e] wraps none.
Object? _causeOf(Object e) => switch (e) {
      SealedDecryptException(:final cause) => cause,
      // The database runs in its own isolate: its errors arrive wrapped.
      DriftRemoteException(:final remoteCause) => remoteCause,
      // A full disk fails the rollback too, and that is what is thrown.
      CouldNotRollBackException(:final cause) => cause,
      _ => null,
    };

bool isDeviceFailure(Object? e) {
  for (var depth = 0; e != null && depth < 8; depth++) {
    switch (e) {
      case SignalStoreUnavailable() ||
            SignalNotReady() ||
            DatabaseKeyUnavailableException() ||
            DatabaseDamagedException() ||
            FileSystemException() ||
            PlatformException() ||
            MissingPluginException():
        return true;
      case SqliteException(:final resultCode):
        return _sqliteDevice.contains(resultCode);
      default:
        e = _causeOf(e);
    }
  }
  return false;
}

/// The kind of [e] and of the errors inside it, with SQLite's, the operating system's and HTTP's numeric codes.
String errorLabel(Object e) {
  final parts = <String>[];
  Object? at = e;
  for (var depth = 0; at != null && depth < 8; depth++) {
    parts.add(switch (at) {
      SqliteException(:final extendedResultCode) => 'SqliteException($extendedResultCode)',
      FileSystemException(:final osError) => '${at.runtimeType}(${osError?.errorCode})',
      DioException(:final type, :final response) => 'DioException(${response?.statusCode ?? type.name})',
      _ => '${at.runtimeType}',
    });
    at = switch (at) {
      SignalStoreUnavailable(:final cause) => cause,
      SignalNotReady(:final cause) => cause,
      _ => _causeOf(at),
    };
  }
  return parts.join(' < ');
}
