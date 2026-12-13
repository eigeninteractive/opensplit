import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// The message `service_worker/src/messages.ts` calls `SKIP_WAITING`.
const _skipWaiting = 'SKIP_WAITING';

/// How often a tab that is never reloaded asks whether a release has shipped.
///
/// Browsers only look on navigation, and an installed web app can go days
/// without one.
const _checkEvery = Duration(hours: 1);

web.ServiceWorkerRegistration? _registration;
Timer? _checkTimer;
DateTime? _nextCheck;

/// Set once the person has asked to restart, so the switch of worker it causes
/// reloads this tab rather than offering the same restart again.
bool _restarting = false;
bool _newController = false;

/// Calls [onReady] when a newer release has installed and is waiting for this
/// tab, or once another tab has already switched to it.
///
/// Routine updates wait for Restart. Older web installations that cannot
/// show the prompt are recovered once by `service_worker/src/sw.ts`.
/// May call [onReady] more than once for the same release.
void watchForNewRelease(void Function() onReady) {
  // Absent outside a secure context, such as a LAN address during development.
  if (!web.window.navigator.has('serviceWorker')) return;
  final container = web.window.navigator.serviceWorker;

  // The first worker claiming a tab that had none is an install, not an update.
  var controlled = container.controller != null;
  container.addEventListener(
    'controllerchange',
    (web.Event _) {
      if (_restarting) {
        web.window.location.reload();
      } else if (controlled) {
        _newController = true;
        onReady();
      }
      controlled = true;
    }.toJS,
  );

  unawaited(_watchRegistration(container, onReady));
}

/// Moves every tab to the waiting release, and reloads this one into it.
void restartIntoNewRelease() {
  _restarting = true;
  final waiting = _registration?.waiting;
  if (waiting == null) {
    // Another tab already switched; this one only has to load what it serves.
    web.window.location.reload();
    return;
  }
  // The worker activates and claims every tab, and `controllerchange` above
  // reloads this one.
  waiting.postMessage({'type': _skipWaiting}.jsify());
}

/// Checks for a release before switching workers, without clearing app data.
Future<void> updateAndRestart() async {
  if (!web.window.navigator.has('serviceWorker')) {
    web.window.location.reload();
    return;
  }
  final container = web.window.navigator.serviceWorker;
  final registration =
      _registration ??
      await container.ready.toDart.timeout(const Duration(seconds: 20));
  _registration = registration;
  if (registration.waiting != null || _newController) {
    restartIntoNewRelease();
    return;
  }
  await registration.update().toDart.timeout(const Duration(seconds: 20));
  final installing = registration.installing;
  if (installing != null) {
    final installed = Completer<void>();
    void check(web.Event _) {
      if (installing.state == 'installed' || installing.state == 'redundant') {
        if (!installed.isCompleted) installed.complete();
      }
    }

    final listener = check.toJS;
    installing.addEventListener('statechange', listener);
    try {
      check(web.Event('statechange'));
      await installed.future.timeout(const Duration(seconds: 30));
    } finally {
      installing.removeEventListener('statechange', listener);
    }
  }
  if (registration.waiting == null && !_newController) {
    throw StateError(
      'The new web release is not available yet. Try again shortly.',
    );
  }
  restartIntoNewRelease();
}

Future<void> _watchRegistration(
  web.ServiceWorkerContainer container,
  void Function() onReady,
) async {
  final registration = await container.ready.toDart;
  _registration = registration;

  void offerIfWaiting() {
    if (registration.waiting != null && container.controller != null) {
      onReady();
    }
  }

  final installationChanged = ((web.Event _) => offerIfWaiting()).toJS;
  void watchInstalling() {
    registration.installing?.addEventListener(
      'statechange',
      installationChanged,
    );
  }

  registration.addEventListener(
    'updatefound',
    ((web.Event _) => watchInstalling()).toJS,
  );
  // A browser can start an update before Dart attaches its listener.
  watchInstalling();
  offerIfWaiting();
  _scheduleCheck(registration, DateTime.now());
}

void _scheduleCheck(web.ServiceWorkerRegistration registration, DateTime now) {
  _nextCheck = now.add(_checkEvery);
  _checkTimer?.cancel();
  _checkTimer = Timer(_checkEvery, () => _check(registration, DateTime.now()));
}

/// Catches up on resume if the browser suspended the hourly timer.
void checkForNewRelease(DateTime now) {
  final registration = _registration;
  final due = _nextCheck;
  if (registration != null && due != null && !now.isBefore(due)) {
    _check(registration, now);
  }
}

void _check(web.ServiceWorkerRegistration registration, DateTime now) {
  _scheduleCheck(registration, now);
  if (registration.installing != null || registration.waiting != null) return;
  // Offline checks can fail. The next scheduled check will try again.
  registration.update().toDart.ignore();
}
