import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../application/local_providers.dart';
import '../../data/local/ledger_connection.dart';
import '../launch_hold.dart';
import 'inline_notice.dart';
import 'page_body.dart';

/// Keeps the route in place while its account opens local storage.
class LedgerGate extends ConsumerWidget {
  const LedgerGate({
    super.key,
    required this.child,
    this.allowSignedOut = false,
  });

  final Widget child;
  final bool allowSignedOut;

  Future<void> _showDetails(
    BuildContext context,
    LedgerOpenFailure error,
  ) async {
    var version = 'OpenSplit';
    try {
      version = 'OpenSplit ${(await PackageInfo.fromPlatform()).version}';
    } catch (_) {
      // The browser might not have cached version.json.
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Storage details'),
        content: SelectableText('$version\n${error.details}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(currentAccountIdProvider);
    if (account == null) {
      return allowSignedOut ? child : const SizedBox.shrink();
    }
    final ledger = ref.watch(ledgerProvider).unwrapPrevious();
    if (ledger.asData?.value != null) {
      return KeyedSubtree(key: ValueKey(account), child: child);
    }
    if (ledger.hasError) {
      final error = ledger.error;
      return Scaffold(
        body: SafeArea(
          child: PageBody(
            alignment: Alignment.center,
            maxWidth: 480,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: InlineNotice(
                icon: Icons.storage_outlined,
                title: error is LedgerOpenFailure && error.timedOut
                    ? 'Opening saved data took too long'
                    : 'Could not open saved data',
                message: kIsWeb
                    ? 'OpenSplit needs browser storage. Try a regular browser '
                          'window with site data enabled. Avoid clearing site data '
                          'if you have unsynced changes.'
                    : 'Try again or check the available space on this device. '
                          'Keep your app data to protect unsynced changes.',
                actions: [
                  if (error is LedgerOpenFailure)
                    TextButton(
                      onPressed: () => _showDetails(context, error),
                      child: const Text('Details'),
                    ),
                  TextButton(
                    onPressed: () => context.go('/settings'),
                    child: const Text('Settings'),
                  ),
                  FilledButton(
                    onPressed: () => ref.invalidate(ledgerProvider),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return const Scaffold(
      body: LaunchPlaceholder(child: Center(child: Text('Opening saved data'))),
    );
  }
}
