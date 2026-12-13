import 'dart:async';
import 'dart:developer' as developer;

import 'database.dart';
import 'open_database.dart';

/// Owns one attempt to open a ledger, including any late connection.
final class LedgerConnection {
  LedgerConnection(Future<AppDatabase> database) {
    ready = _open(database);
  }

  /// Completes after schema setup, or with null if disposed while opening.
  late final Future<AppDatabase?> ready;

  AppDatabase? _database;
  bool _disposed = false;

  Future<AppDatabase?> _open(Future<AppDatabase> database) async {
    final timer = Stopwatch()..start();
    try {
      return await _initialize(database).timeout(const Duration(seconds: 15));
    } catch (error, stack) {
      final stage = _database == null ? 'Connection' : 'First query';
      unawaited(close());
      Error.throwWithStackTrace(
        LedgerOpenFailure(
          timedOut: error is TimeoutException,
          details:
              '$stage after ${timer.elapsedMilliseconds} ms\n'
              '${storageDetails(error)}',
        ),
        stack,
      );
    }
  }

  Future<AppDatabase?> _initialize(Future<AppDatabase> database) async {
    final db = await database;
    _database = db;
    // A timeout stops waiting, but cannot cancel the browser handshake.
    if (_disposed) {
      await close();
      return null;
    }
    await db.customSelect('SELECT 1').getSingle();
    return _disposed ? null : db;
  }

  /// Prevents publishing a late result and releases the connection once.
  Future<void> close() async {
    _disposed = true;
    final db = _database;
    _database = null;
    try {
      await db?.close();
    } catch (error, stack) {
      developer.log(
        'Could not close the ledger',
        name: 'opensplit.storage',
        error: error,
        stackTrace: stack,
      );
    }
  }
}

/// A failed attempt with diagnostics that exclude identities and ledger data.
class LedgerOpenFailure implements Exception {
  const LedgerOpenFailure({required this.timedOut, required this.details});

  final bool timedOut;
  final String details;
}
