import 'package:drift/drift.dart';

import 'open_database_native.dart'
    if (dart.library.js_interop) 'open_database_web.dart'
    as platform;

/// Device capabilities suitable for a user-visible storage report.
String storageDetails(Object error) => platform.storageDetails(error);

/// The stable storage name for an account's local ledger.
///
/// The `v1` label stays fixed across schema upgrades.
/// The pre-cutover `opensplit-` files are unused.
String accountDatabaseName(String accountId) => 'opensplit-v1-$accountId';

/// Opens the database file belonging to [accountId].
Future<QueryExecutor> openAccountDatabase(String accountId) async =>
    platform.openPlatformDatabase(accountDatabaseName(accountId));
