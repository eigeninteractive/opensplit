import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../data/fx/drift_fx_repository.dart';
import '../data/local/database.dart';
import '../data/local/ledger_connection.dart';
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
FutureOr<AppDatabase?> ledger(Ref ref) {
  final accountId = ref.watch(currentAccountIdProvider);
  if (accountId == null) return null;

  final connection = LedgerConnection(AppDatabase.forAccount(accountId));
  ref.onDispose(connection.close);
  return connection.ready;
}

Duration? _noRetry(int count, Object error) => null;

/// Background work must wait for this account, even during a refresh.
@Riverpod(keepAlive: true)
AppDatabase? readyLedger(Ref ref) =>
    ref.watch(ledgerProvider).unwrapPrevious().asData?.value;

/// Repositories are only available after the ledger opens.
@Riverpod(keepAlive: true)
AppDatabase appDatabase(Ref ref) =>
    ref.watch(readyLedgerProvider) ??
    (throw StateError('The ledger is not ready.'));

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
