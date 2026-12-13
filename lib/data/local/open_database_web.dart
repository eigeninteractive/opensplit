import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:web/web.dart' as web;

const _sqlite3Wasm = 'sqlite3.wasm';
const _driftWorker = 'drift_worker.js';

/// Opens [name] in the browser's Origin Private File System.
Future<DatabaseConnection> openPlatformDatabase(String name) async {
  final probe = await WasmDatabase.probe(
    sqlite3Uri: Uri.parse(_sqlite3Wasm),
    driftWorkerUri: Uri.parse(_driftWorker),
  );
  final WasmStorageImplementation storage;
  try {
    storage = selectOpfsStorage(probe.availableStorages);
  } on UnsupportedError {
    throw _NoStorage(
      probe.availableStorages.map((mode) => mode.name).join(', '),
      probe.missingFeatures.map((feature) => feature.name).join(', '),
    );
  }
  return probe.open(storage, name);
}

/// Selects the safest available OPFS implementation.
WasmStorageImplementation selectOpfsStorage(
  List<WasmStorageImplementation> available,
) {
  const preferred = [
    WasmStorageImplementation.opfsShared,
    WasmStorageImplementation.opfsLocks,
  ];
  for (final implementation in preferred) {
    if (available.contains(implementation)) {
      return implementation;
    }
  }

  throw UnsupportedError(
    'This browser cannot provide the OPFS storage OpenSplit requires.',
  );
}

class _NoStorage implements Exception {
  const _NoStorage(this.available, this.missing);

  final String available;
  final String missing;
}

/// Reports browser capabilities only. Exceptions may contain local data.
String storageDetails(Object error) {
  final lines = [
    'Cross-origin isolated: ${web.window.crossOriginIsolated}',
    if (error case _NoStorage(:final available, :final missing)) ...[
      'Available storage: ${available.isEmpty ? "none" : available}',
      'Missing features: ${missing.isEmpty ? "none" : missing}',
    ],
  ];
  try {
    final controlled = web.window.navigator.serviceWorker.controller != null;
    lines.add('Service worker controlling page: $controlled');
  } catch (_) {
    lines.add('Service worker unavailable');
  }
  return lines.join('\n');
}
