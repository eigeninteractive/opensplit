import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:opensplit_api/opensplit_api.dart' as api;

import '../../application/backend_providers.dart';
import '../../application/ledger_providers.dart';
import '../../application/local_providers.dart';
import '../../application/session_providers.dart';
import '../../application/sync_providers.dart';
import '../../data/sync/api_client.dart';
import '../../data/sync/invites.dart';
import '../widgets/brand_mark.dart';
import '../widgets/identity_choices.dart';
import '../widgets/ledger_gate.dart';
import '../widgets/page_body.dart';
import '../widgets/status_bar_surface.dart';
import '../widgets/sync_status_notice.dart';

/// The critical path: someone taps a link a friend sent them.
class JoinScreen extends ConsumerStatefulWidget {
  const JoinScreen({super.key, required this.token});

  final String token;

  @override
  ConsumerState<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends ConsumerState<JoinScreen> {
  api.LinkPreview? _preview;
  String? _error;
  bool _loading = true;
  bool _joining = false;

  /// The unclaimed places an open link's group is holding.
  List<api.Placeholder>? _places;
  bool _loadingPlaces = false;

  /// The place about to be claimed, or null for "I am not listed".
  String? _chosenMemberId;

  /// The name to arrive under, for somebody who is not one of the places.
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_peek());
  }

  Future<void> _peek() async {
    if (!mounted) return;
    final invites = ref.read(invitesProvider);
    if (invites == null) {
      setState(() {
        _loading = false;
        _error =
            'This build has no server configured, so links cannot be opened '
            'on it.';
      });
      return;
    }

    try {
      final preview = await invites.preview(widget.token);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _preview = preview;
        if (preview == null) _error = 'This is not a link we recognise.';
      });
      // An open link with a session already in hand can go straight to the
      // question that matters.
      if (preview?.isOpenLink ?? false) await _loadPlaces();
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Could not open this link. $e';
        });
      }
    }
  }

  /// The unclaimed places, once there is somebody to show them to.
  Future<void> _loadPlaces() async {
    final invites = ref.read(invitesProvider);
    if (invites == null || _places != null || _loadingPlaces) return;
    if (ref.read(sessionControllerProvider) == null) return;

    setState(() => _loadingPlaces = true);
    try {
      final places = await invites.placeholders(widget.token);
      if (mounted) setState(() => _places = places);
    } catch (_) {
      // Not fatal, and not worth an error banner in front of the button that
      // still works: without the list, joining simply adds a new member, which
      // is what "I am not listed" does anyway.
      if (mounted) setState(() => _places = const []);
    } finally {
      if (mounted) setState(() => _loadingPlaces = false);
    }
  }

  /// Spends the token as whoever holds the session now, in the place chosen
  /// on this screen. A named invite names the place; there is nothing to
  /// choose.
  Future<void> _join() => _spend((invites) {
    if (!(_preview?.isOpenLink ?? false)) return invites.join(widget.token);
    final name = _name.text.trim();
    return invites.join(
      widget.token,
      memberId: _chosenMemberId,
      displayName: name.isEmpty ? null : name,
    );
  });

  /// Comes back to the place this account left. The server gives that place
  /// back whatever the link offers, so there is nothing to ask for.
  Future<void> _rejoin() => _spend((invites) => invites.join(widget.token));

  Future<void> _spend(
    Future<api.Joined> Function(Invites invites) request,
  ) async {
    if (!mounted) return;
    final invites = ref.read(invitesProvider);
    if (invites == null) return;

    setState(() {
      _joining = true;
      _error = null;
    });
    try {
      // A named invitation can finish sign-in while storage is opening.
      final account = ref.read(currentAccountIdProvider);
      final db = await ref.read(ledgerProvider.future);
      if (!mounted ||
          db == null ||
          ref.read(currentAccountIdProvider) != account) {
        return;
      }
      final joined = await request(invites);
      if (!mounted || ref.read(currentAccountIdProvider) != account) return;
      // Pull the group down before showing it, so it is populated on arrival
      // rather than filling in underneath them.
      await ref.read(syncControllerProvider.notifier).syncGroup(joined.groupId);
      if (mounted && ref.read(currentAccountIdProvider) == account) {
        context.go('/g/${joined.groupId}');
      }
    } on ApiFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted && !ref.read(ledgerProvider).hasError) {
        setState(() => _error = 'Could not join. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  /// Leaves this account and comes back to the same link.
  Future<void> _switchAccount() async {
    await ref.read(sessionControllerProvider.notifier).signOut();
    if (mounted) {
      setState(() {
        // The list came from the account that is now gone, and the server
        // would refuse to give it to nobody.
        _places = null;
        _chosenMemberId = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return LedgerGate(
      allowSignedOut: true,
      child: StatusBarSurface(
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
                    child: _body(theme),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(ThemeData theme) {
    if (_loading) {
      return const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(semanticsLabel: 'Opening this link'),
        ],
      );
    }

    return switch (_preview) {
      null => _Dead(message: _error ?? 'Unknown problem.'),
      final preview when preview.isOpenLink => _openLink(theme, preview),
      // An invite hands over one named place; one with no name on it is not
      // an invite this app can show.
      final api.LinkPreview preview &&
          api.LinkPreview(:final String memberName) =>
        _invitation(theme, preview, memberName),
      _ => const _Dead(message: 'This is not a link we recognise.'),
    };
  }

  /// Somebody who left, coming back. Whatever the link offered, the server
  /// gives them their own place back, so that is the only thing to offer.
  Widget _rejoinView(ThemeData theme, api.LinkPreview preview) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      BrandHeader(
        title: 'Rejoin ${preview.groupName}',
        subtitle: 'Restore your membership, expenses and balances.',
      ),
      const SizedBox(height: 32),
      ..._errorIfAny(theme),
      FilledButton(
        onPressed: _joining ? null : _rejoin,
        child: Text(_joining ? 'Rejoining…' : 'Rejoin'),
      ),
    ],
  );

  /// A link naming one place, for one person.
  Widget _invitation(
    ThemeData theme,
    api.LinkPreview preview,
    String memberName,
  ) {
    if (preview.isRedeemed) {
      return _Dead(
        message:
            'This link has already been used. Links work once, so ask '
            '${preview.inviter} to send a new one.',
      );
    }
    if (preview.isExpired) {
      return _Dead(
        message:
            'This link has expired. Ask ${preview.inviter} to send a '
            'new one.',
      );
    }
    if (preview.hasLeft) return _rejoinView(theme, preview);
    if (preview.isMember) {
      return _Dead(
        message:
            'You are already in ${preview.groupName}, so there is nothing to '
            'claim here.',
        action: FilledButton(
          onPressed: () => context.go('/g/${preview.groupId}'),
          child: const Text('Open the group'),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        BrandHeader(
          title: '${preview.inviter} invited you to ${preview.groupName}',
          subtitle:
              'You would join as \u201c$memberName\u201d, alongside '
              '${preview.memberCount} '
              '${preview.memberCount == 1 ? 'person' : 'people'}.',
        ),
        const SizedBox(height: 32),
        ..._errorIfAny(theme),
        _Claim(
          preview: preview,
          memberName: memberName,
          joining: _joining,
          onJoin: _join,
          onSwitchAccount: _switchAccount,
        ),
      ],
    );
  }

  /// A link anybody may use, which is the one posted in a group chat.
  Widget _openLink(ThemeData theme, api.LinkPreview preview) {
    if (preview.isRevoked) {
      return _Dead(
        message:
            'This link has been turned off. Ask a group member for a new one.',
      );
    }
    if (preview.isExpired) {
      return _Dead(
        message: 'This link has expired. Ask a group member for a new one.',
      );
    }
    if (preview.hasLeft) return _rejoinView(theme, preview);
    if (preview.isMember) {
      return _Dead(
        message:
            'You are already in ${preview.groupName}, so there is nothing to '
            'do here.',
        action: FilledButton(
          onPressed: () => context.go('/g/${preview.groupId}'),
          child: const Text('Open the group'),
        ),
      );
    }

    final account = ref.watch(sessionControllerProvider);
    final profile = ref.watch(myProfileProvider).unwrapPrevious();
    final myName = profile.value?.displayName?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        BrandHeader(
          title: 'Join ${preview.groupName} on OpenSplit',
          subtitle:
              '${preview.memberCount} '
              '${preview.memberCount == 1 ? 'person is' : 'people are'} '
              'already here.',
        ),
        const SizedBox(height: 32),
        ..._errorIfAny(theme),

        // Who you are comes first, exactly as it does for a named invite, and
        // for the same reason: the list below is other people's names, and the
        // server will not show it to somebody who has not said who they are.
        if (account == null)
          IdentityChoices(onSignedIn: _peek)
        else if (profile.hasError && !profile.hasValue)
          SavedDataError(onRetry: () => ref.invalidate(myProfileProvider))
        else if (!profile.hasValue)
          const SavedDataLoading(label: 'Loading your profile')
        else if (ref.watch(profilePendingProvider))
          const Text('Checking your profile…')
        else
          _ChoosePlace(
            places: _places,
            loading: _loadingPlaces,
            chosen: _chosenMemberId,
            joining: _joining,
            // Asked for only when there is nowhere to take it from; left
            // empty, the server uses the name on the account's profile.
            name: myName == null || myName.isEmpty ? _name : null,
            onChoose: (memberId) => setState(() => _chosenMemberId = memberId),
            onJoin: _join,
            onSwitchAccount: _switchAccount,
          ),
      ],
    );
  }

  List<Widget> _errorIfAny(ThemeData theme) => [
    if (_error != null) ...[
      Text(
        _error!,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.error,
        ),
      ),
      const SizedBox(height: 16),
    ],
  ];
}

/// "Are you one of these people?"
class _ChoosePlace extends StatelessWidget {
  const _ChoosePlace({
    required this.places,
    required this.loading,
    required this.chosen,
    required this.joining,
    required this.name,
    required this.onChoose,
    required this.onJoin,
    required this.onSwitchAccount,
  });

  final List<api.Placeholder>? places;
  final bool loading;
  final String? chosen;
  final bool joining;

  /// Where to put the arrival's own name, or null when the account has one.
  final TextEditingController? name;

  final ValueChanged<String?> onChoose;
  final Future<void> Function() onJoin;
  final Future<void> Function() onSwitchAccount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(
            semanticsLabel: 'Looking at who is in this group',
          ),
        ),
      );
    }

    final waiting = places ?? const <api.Placeholder>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (waiting.isNotEmpty) ...[
          Text(
            'Are you one of these people?',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Someone here has already added them. Picking yourself keeps the '
            'expenses they are part of.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          // One RadioGroup around the set rather than a groupValue on each
          // tile: Material moved the selection to an ancestor after 3.32, so
          // the group is stated once and the tiles only carry their own value.
          RadioGroup<String?>(
            groupValue: chosen,
            // RadioGroup wants a handler rather than null while disabled, so
            // the joining guard sits inside it: once the join is under way a
            // tap changes nothing rather than being refused by the tile.
            onChanged: (value) {
              if (!joining) onChoose(value);
            },
            child: Column(
              children: [
                for (final place in waiting)
                  RadioListTile<String?>(
                    contentPadding: EdgeInsets.zero,
                    value: place.id,
                    title: Text(place.displayName),
                  ),
                const RadioListTile<String?>(
                  contentPadding: EdgeInsets.zero,
                  value: null,
                  title: Text("I'm not listed — add me"),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],

        // A guest arriving as somebody new has no name anywhere: not on their
        // account, and not on a placeholder they are declining to claim.
        if (name != null && chosen == null) ...[
          TextField(
            controller: name,
            autofocus: waiting.isEmpty,
            enabled: !joining,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => joining ? null : onJoin(),
            decoration: const InputDecoration(
              labelText: 'Your name',
              helperText: 'How the group will see you.',
            ),
          ),
          const SizedBox(height: 16),
        ],

        FilledButton(
          onPressed: joining ? null : onJoin,
          child: Text(joining ? 'Joining…' : 'Join group'),
        ),
        TextButton(
          onPressed: joining ? null : onSwitchAccount,
          child: const Text('Use a different account'),
        ),
        TextButton(
          onPressed: joining ? null : () => context.go('/'),
          child: const Text('Not now'),
        ),
      ],
    );
  }
}

/// Who is about to claim the place, and the chance to say it should not be you.
class _Claim extends ConsumerWidget {
  const _Claim({
    required this.preview,
    required this.memberName,
    required this.joining,
    required this.onJoin,
    required this.onSwitchAccount,
  });

  final api.LinkPreview preview;
  final String memberName;
  final bool joining;
  final Future<void> Function() onJoin;
  final Future<void> Function() onSwitchAccount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final account = ref.watch(sessionControllerProvider);

    // Nobody yet. The three ways to become somebody, then the claim happens
    // against whichever one they picked.
    if (account == null) {
      return IdentityChoices(onSignedIn: onJoin);
    }

    final me = ref.watch(myProfileProvider).unwrapPrevious().value;
    final myName = me?.displayName?.trim() ?? '';
    final who = myName.isEmpty ? account.email ?? 'this device' : myName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton(
          onPressed: joining ? null : onJoin,
          child: Text('Join as $memberName'),
        ),
        const SizedBox(height: 12),
        Text(
          // Stated plainly, because this is the moment somebody discovers they
          // opened a link meant for a different person.
          'You are signed in as $who. Joining puts you in the place '
          '${preview.inviter} labelled “$memberName”.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed: joining ? null : onSwitchAccount,
          child: const Text('Use a different account'),
        ),
        TextButton(
          onPressed: joining ? null : () => context.go('/'),
          child: const Text('Not now'),
        ),
      ],
    );
  }
}

/// A link that cannot be used, and why.
class _Dead extends StatelessWidget {
  const _Dead({required this.message, this.action});

  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.link_off, size: 40, color: theme.colorScheme.error),
        const SizedBox(height: 16),
        Text(
          'This link did not work',
          style: theme.textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          message,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),
        action ??
            FilledButton(
              onPressed: () => context.go('/'),
              child: const Text('Go to your groups'),
            ),
      ],
    );
  }
}
