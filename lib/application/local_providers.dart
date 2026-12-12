import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../data/fx/drift_fx_repository.dart';
import '../data/local/database.dart';
import '../data/local/open_database.dart';
import '../data/platform/device_time_zone.dart';
import '../data/repositories/drift_category_repository.dart';
import '../data/repositories/drift_currency_repository.dart';
import '../data/repositories/drift_conflict_repository.dart';
import '../data/repositories/drift_entry_repository.dart';
import '../data/repositories/drift_group_repository.dart';
import '../data/repositories/drift_activity_repository.dart';
import '../data/repositories/drift_profile_repository.dart';
import '../data/sync/outbox_queue.dart';
import '../domain/fx/fx_quote.dart';
import 'session_providers.dart';

import 'backend_providers.dart';

part 'local_providers.g.dart';

/// Who holds the session, synchronously.
@Riverpod(keepAlive: true)
String? currentAccountId(Ref ref) => ref.watch(sessionControllerProvider)?.id;

/// This device's IANA time zone: where an expense recorded here happened.
/// Null when the platform will not say.
@Riverpod(keepAlive: true)
Future<String?> deviceZone(Ref ref) => deviceTimeZone();

/// Opens one ledger per signed-in account. A failed open needs a new
/// connection, so only an explicit retry starts another attempt.
@Riverpod(keepAlive: true, retry: _noRetry)
Future<AppDatabase?> ledger(Ref ref) async {
  final accountId = ref.watch(currentAccountIdProvider);
  if (accountId == null) return null;

  final timer = Stopwatch()..start();
  AppDatabase? database;
  var abandoned = false;
  void close() {
    abandoned = true;
    final db = database;
    database = null;
    if (db != null) unawaited(db.close());
  }

  ref.onDispose(close);
  Future<AppDatabase?> open() async {
    final db = await AppDatabase.forAccount(accountId);
    database = db;
    if (abandoned) {
      close();
      return null;
    }
    // Include schema creation and beforeOpen in the readiness check.
    await db.customSelect('SELECT 1').getSingle();
    return db;
  }

  try {
    return await open().timeout(const Duration(seconds: 15));
  } catch (error, stack) {
    final stage = database == null ? 'Connection' : 'First query';
    close();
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

/// A failed attempt with diagnostics that exclude identities and ledger data.
class LedgerOpenFailure implements Exception {
  const LedgerOpenFailure({required this.timedOut, required this.details});

  final bool timedOut;
  final String details;
}

Duration? _noRetry(int count, Object error) => null;

/// Only expose the current account's successfully opened database.
@Riverpod(keepAlive: true)
AppDatabase appDatabase(Ref ref) =>
    ref.watch(ledgerProvider).unwrapPrevious().requireValue ??
    (throw StateError('There is no account to open a ledger for.'));

/// Pending writes waiting for a server.
@Riverpod(keepAlive: true)
OutboxQueue outboxQueue(Ref ref) {
  final queue = OutboxQueue(
    ref.watch(appDatabaseProvider),
    access: ref.watch(apiAccessProvider),
  );
  ref.onDispose(queue.dispose);
  return queue;
}

/// Edits the server refused because the expense had moved underneath them.
@Riverpod(keepAlive: true)
DriftConflictRepository conflictRepository(Ref ref) =>
    DriftConflictRepository(ref.watch(appDatabaseProvider));

/// The same, as they happen.
@Riverpod(keepAlive: true)
Stream<List<PendingConflict>> pendingConflicts(Ref ref) =>
    ref.watch(conflictRepositoryProvider).watchAll();

/// Writes the server refused outright, and will not accept on a retry.
@Riverpod(keepAlive: true)
Stream<List<FailedWrite>> failedWrites(Ref ref) =>
    ref.watch(outboxQueueProvider).watchDeadLetters();

@Riverpod(keepAlive: true)
DriftGroupRepository groupRepository(Ref ref) => DriftGroupRepository(
  ref.watch(appDatabaseProvider),
  outbox: ref.watch(outboxQueueProvider),
  accountId: ref.watch(currentAccountIdProvider),
);

@Riverpod(keepAlive: true)
DriftEntryRepository entryRepository(Ref ref) => DriftEntryRepository(
  ref.watch(appDatabaseProvider),
  outbox: ref.watch(outboxQueueProvider),
  accountId: ref.watch(currentAccountIdProvider),
);

@Riverpod(keepAlive: true)
DriftCurrencyRepository currencyRepository(Ref ref) =>
    DriftCurrencyRepository(ref.watch(appDatabaseProvider));

/// Display-only exchange rates, read from the locally mirrored table.
@Riverpod(keepAlive: true)
DriftFxRepository fxRepository(Ref ref) =>
    DriftFxRepository(ref.watch(appDatabaseProvider));

/// The rate for one pair, as it stood on a given date.
@riverpod
Future<FxQuote?> fxQuote(Ref ref, String base, String quote, DateTime asOf) =>
    ref.watch(fxRepositoryProvider).quote(base: base, quote: quote, asOf: asOf);

@Riverpod(keepAlive: true)
DriftProfileRepository profileRepository(Ref ref) => DriftProfileRepository(
  ref.watch(appDatabaseProvider),
  outbox: ref.watch(outboxQueueProvider),
);

/// Every profile this device knows about, keyed by id.
@Riverpod(keepAlive: true)
DriftActivityRepository activityRepository(Ref ref) =>
    DriftActivityRepository(ref.watch(appDatabaseProvider));

@Riverpod(keepAlive: true)
DriftCategoryRepository categoryRepository(Ref ref) =>
    DriftCategoryRepository(ref.watch(appDatabaseProvider));
