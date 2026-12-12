import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/brand_mark.dart';
import '../widgets/identity_choices.dart';
import '../widgets/page_body.dart';
import '../widgets/status_bar_surface.dart';

/// Where somebody with no session lands.
class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key, this.signInFailed = false});

  /// The provider returned an error instead of completing sign-in.
  final bool signInFailed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return StatusBarSurface(
      child: Scaffold(
        body: BrandWash(
          child: PageBody(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 40,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const BrandHeader(
                        title: 'OpenSplit',
                        subtitle: brandTagline,
                      ),
                      const SizedBox(height: 40),

                      if (signInFailed) ...[
                        const Text(
                          'Google sign-in did not finish. Try again in this window or use an email code.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                      ],
                      const IdentityChoices(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
