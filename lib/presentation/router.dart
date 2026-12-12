import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:animations/animations.dart';

import '../l10n/app_localizations.dart';
import 'detail_transition.dart';
import 'navigation.dart';
import 'widgets/brand_mark.dart';
import 'widgets/group_access.dart';
import 'widgets/ledger_gate.dart';
import 'widgets/update_required_notice.dart';
import 'screens/about_screen.dart';
import 'screens/account_screen.dart';
import 'screens/activity_screen.dart';
import 'screens/avatar_picker_screen.dart';
import 'screens/edit_profile_screen.dart';
import 'screens/entry_detail_screen.dart';
import 'screens/entry_editor_screen.dart';
import 'screens/group_detail_screen.dart';
import 'screens/group_list_screen.dart';
import 'screens/group_settings_screen.dart';
import 'screens/insights_screen.dart';
import 'screens/join_screen.dart';
import 'screens/members_screen.dart';
import 'screens/not_found_screen.dart';
import 'screens/save_account_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/settle_up_screen.dart';
import 'screens/welcome_screen.dart';

/// The app's three top-level destinations, in the order the branches below
/// declare them.
const _destinations = <_Destination>[
  _Destination(
    kind: _DestinationKind.groups,
    icon: Icons.groups_outlined,
    selectedIcon: Icons.groups,
  ),
  _Destination(
    kind: _DestinationKind.account,
    icon: Icons.person_outline,
    selectedIcon: Icons.person,
  ),
  _Destination(
    kind: _DestinationKind.settings,
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings,
  ),
];

class _Destination {
  const _Destination({
    required this.kind,
    required this.icon,
    required this.selectedIcon,
  });

  final _DestinationKind kind;
  final IconData icon;
  final IconData selectedIcon;

  String label(AppLocalizations l10n) => switch (kind) {
    _DestinationKind.groups => l10n.navigationGroups,
    _DestinationKind.account => l10n.navigationAccount,
    _DestinationKind.settings => l10n.navigationSettings,
  };
}

enum _DestinationKind { groups, account, settings }

/// One route table serving both Android and the web.
GoRouter buildRouter({
  required GoRouterRedirect redirect,

  /// Notifies the router to reconsider [redirect] after a session change.
  Listenable? refresh,
}) => GoRouter(
  initialLocation: '/',
  refreshListenable: refresh,
  errorBuilder: (context, state) => _ReadingOrderScreen(
    child: NotFoundScreen(location: state.uri.toString()),
  ),

  redirect: redirect,
  // Every screen that can be pushed is a page on the one root navigator,
  // which is also where dialogs, date and time pickers and most sheets open.
  // A second navigator around these, as a ShellRoute would add, makes two
  // stacks with two tops: the system back gesture then pops the page that is
  // top of its own stack while a picker sits over it on the other. The
  // destinations' branches below are the only nested navigators, and each
  // holds just its destination, so there is never anything in them to pop.
  routes: [
    // No transition, in both directions.
    GoRoute(
      path: '/welcome',
      pageBuilder: (context, state) => NoTransitionPage(
        child: _ReadingOrderScreen(
          child: RequireCurrentApp(
            child: WelcomeScreen(
              signInFailed: state.uri.queryParameters.containsKey('error'),
            ),
          ),
        ),
      ),
    ),
    // The link a friend sends.
    GoRoute(
      path: '/join/:token',
      builder: (context, state) => _ReadingOrderScreen(
        child: RequireCurrentApp(
          child: JoinScreen(
            key: ValueKey(state.pathParameters['token']),
            token: state.pathParameters['token']!,
          ),
        ),
      ),
    ),
    // Above the shell rather than inside Settings' branch, so it arrives
    // with a back arrow instead of a menu button -- it is a screen reached
    // from a destination, not a destination.
    GoRoute(
      path: '/about',
      builder: (context, state) =>
          const _ReadingOrderScreen(child: AboutScreen()),
    ),
    // Reached from the Account destination, above the shell for the same
    // reason as About.
    GoRoute(
      path: '/account/edit',
      builder: (context, state) => _ReadingOrderScreen(
        child: RequireCurrentApp(
          child: LedgerGate(
            child: EditProfileScreen(
              focus:
                  ProfileField.values
                      .asNameMap()[state.uri.queryParameters['field']] ??
                  ProfileField.name,
            ),
          ),
        ),
      ),
    ),
    GoRoute(
      path: '/account/save',
      builder: (context, state) => const _ReadingOrderScreen(
        child: LedgerGate(child: RequireCurrentApp(child: SaveAccountScreen())),
      ),
    ),
    GoRoute(
      path: '/account/picture',
      builder: (context, state) => const _ReadingOrderScreen(
        child: LedgerGate(
          child: RequireCurrentApp(child: AvatarPickerScreen.profile()),
        ),
      ),
    ),
    GoRoute(
      path: '/g/:groupId',
      builder: (context, state) => _GroupScreen(
        groupId: state.pathParameters['groupId']!,
        child: GroupDetailScreen(groupId: state.pathParameters['groupId']!),
      ),
      routes: [
        GoRoute(
          path: 'add',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: RequireCurrentApp(
              child: EntryEditorScreen(
                groupId: state.pathParameters['groupId']!,
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'activity',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: ActivityScreen(
              groupId: state.pathParameters['groupId']!,
              newSince: switch (int.tryParse(
                state.uri.queryParameters['since'] ?? '',
              )) {
                final since? => DateTime.fromMillisecondsSinceEpoch(since),
                null => null,
              },
            ),
          ),
        ),
        GoRoute(
          path: 'insights',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: InsightsScreen(groupId: state.pathParameters['groupId']!),
          ),
        ),
        GoRoute(
          path: 'settings',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: GroupSettingsScreen(
              groupId: state.pathParameters['groupId']!,
            ),
          ),
        ),
        GoRoute(
          path: 'members',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: MembersScreen(groupId: state.pathParameters['groupId']!),
          ),
        ),
        GoRoute(
          path: 'picture',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: RequireCurrentApp(
              child: AvatarPickerScreen.group(
                groupId: state.pathParameters['groupId']!,
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'settle',
          builder: (context, state) => _GroupScreen(
            groupId: state.pathParameters['groupId']!,
            child: RequireCurrentApp(
              child: SettleUpScreen(
                groupId: state.pathParameters['groupId']!,
                fromMemberId: state.uri.queryParameters['from'],
                toMemberId: state.uri.queryParameters['to'],
                amountMinor: int.tryParse(
                  state.uri.queryParameters['amount'] ?? '',
                ),
                currency: state.uri.queryParameters['currency'],
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'e/:entryId',
          pageBuilder: (context, state) => detailPage(
            state,
            _GroupScreen(
              groupId: state.pathParameters['groupId']!,
              child: EntryDetailScreen(
                groupId: state.pathParameters['groupId']!,
                entryId: state.pathParameters['entryId']!,
              ),
            ),
          ),
          routes: [
            GoRoute(
              path: 'edit',
              builder: (context, state) => _GroupScreen(
                groupId: state.pathParameters['groupId']!,
                child: EntryEditorScreen(
                  groupId: state.pathParameters['groupId']!,
                  entryId: state.pathParameters['entryId'],
                ),
              ),
            ),
          ],
        ),
      ],
    ),
    // The other half of that, and the half that actually does the work: an
    // outgoing page is only removed once the *incoming* one has finished
    // arriving, so silencing the welcome screen alone changed nothing while
    // the destinations still animated in over it.
    StatefulShellRoute(
      pageBuilder: (context, state, shell) =>
          NoTransitionPage(child: AdaptiveNavigation(shell: shell)),
      navigatorContainerBuilder: (context, shell, children) =>
          _FadeThroughBranches(index: shell.currentIndex, children: children),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => const _ReadingOrderScreen(
                child: LedgerGate(child: GroupListScreen()),
              ),
            ),
          ],
        ),
        // A top-level destination, not a detail reached from Settings.
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/account',
              builder: (context, state) => const _ReadingOrderScreen(
                child: LedgerGate(child: AccountScreen()),
              ),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/settings',
              builder: (context, state) =>
                  const _ReadingOrderScreen(child: SettingsScreen()),
            ),
          ],
        ),
      ],
    ),
  ],
);

/// Keeps each screen's Tab sequence in visual reading order. The outer app
/// group orders route scopes without measuring their transitional geometry.
class _ReadingOrderScreen extends StatelessWidget {
  const _ReadingOrderScreen({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      FocusTraversalGroup(policy: ReadingOrderTraversalPolicy(), child: child);
}

/// Shows the selected destination, fading through from the last one.
///
/// Material's pattern for moving between top-level destinations, which are not
/// related to each other in the way a pushed screen is related to the one
/// below it. Every branch stays built, as in an `IndexedStack`, so each keeps
/// its scroll position and stack.
class _FadeThroughBranches extends StatefulWidget {
  const _FadeThroughBranches({required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  State<_FadeThroughBranches> createState() => _FadeThroughBranchesState();
}

class _FadeThroughBranchesState extends State<_FadeThroughBranches>
    with SingleTickerProviderStateMixin {
  late final _controller =
      AnimationController(vsync: this, duration: Durations.medium2, value: 1)
        ..addStatusListener((status) {
          if (status.isCompleted) setState(() => _leaving = null);
        });

  /// The destination fading out, while it does.
  int? _leaving;

  @override
  void didUpdateWidget(_FadeThroughBranches oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _leaving = oldWidget.index;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    // Behind both while neither is fully drawn. A phone has nothing else
    // under the destinations, so without it the midpoint would be black.
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Stack(
      fit: StackFit.expand,
      children: [
        for (final (index, child) in widget.children.indexed)
          _Branch(
            selected: index == widget.index,
            leaving: index == _leaving,
            fade: _controller,
            child: child,
          ),
      ],
    ),
  );
}

/// One destination: shown, fading out, or kept offstage.
///
/// The same widgets in every state, so starting or ending a fade never
/// rebuilds a branch's navigator from scratch.
class _Branch extends StatelessWidget {
  const _Branch({
    required this.selected,
    required this.leaving,
    required this.fade,
    required this.child,
  });

  final bool selected;
  final bool leaving;

  /// Runs forward over a switch: this branch fades in on it when [selected],
  /// and out on it when [leaving].
  final Animation<double> fade;
  final Widget child;

  @override
  Widget build(BuildContext context) => HeroMode(
    // The root navigator can collect heroes from nested navigators. Only the
    // active destination should participate in a pushed page's transition.
    enabled: selected,
    child: Offstage(
      offstage: !selected && !leaving,
      child: TickerMode(
        enabled: selected,
        child: IgnorePointer(
          ignoring: !selected,
          child: ExcludeSemantics(
            excluding: !selected,
            child: FadeThroughTransition(
              animation: selected ? fade : kAlwaysCompleteAnimation,
              secondaryAnimation: leaving ? fade : kAlwaysDismissedAnimation,
              // The one fill is painted behind every branch, by the parent.
              fillColor: Colors.transparent,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

/// The app's only navigation surface, in whichever form the window has room
/// for.
class AdaptiveNavigation extends StatelessWidget {
  const AdaptiveNavigation({super.key, required this.shell});

  /// Below this the destinations live in a drawer instead.
  static const double _railBreakpoint = 840;

  /// Material 3's own default destination width, and the rail's width outright:
  /// a destination is padded 8dp either side *within* this, and only pushes
  /// past it if a label needs more. None of the three labels is anywhere near,
  /// so the rail is a fixed 80dp.
  static const double _railWidth = 80;
  static const double _sidebarWidth = 192;

  final StatefulNavigationShell shell;

  /// The drawer a destination screen should hang off its own Scaffold, or null
  /// when the window is wide enough that the rail is already showing.
  static Widget? drawerFor(BuildContext context) =>
      MediaQuery.sizeOf(context).width < _railBreakpoint
      ? const _NavigationDrawer()
      : null;

  /// Switches destination, or returns to the top of the one already open.
  void _select(int index) =>
      shell.goBranch(index, initialLocation: index == shell.currentIndex);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= _railBreakpoint;
    final extended = width >= navigationSidebarMinWidth;
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    // Keep the navigator's ancestry stable across the drawer/rail breakpoint.
    // Reparenting it while a route restores keyboard focus can leave traversal
    // trying to measure a render object that has just been detached.
    return Scaffold(
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              selectedIndex: shell.currentIndex,
              extended: extended,
              leading: const _RailBrand(),
              scrollable: true,
              labelType: extended
                  ? NavigationRailLabelType.none
                  : NavigationRailLabelType.all,
              minWidth: _railWidth,
              minExtendedWidth: _sidebarWidth,
              backgroundColor: extended ? scheme.surfaceContainerLow : null,
              onDestinationSelected: _select,
              destinations: [
                for (final destination in _destinations)
                  NavigationRailDestination(
                    icon: Icon(destination.icon),
                    selectedIcon: Icon(destination.selectedIcon),
                    label: Text(destination.label(l10n)),
                  ),
              ],
            ),
          if (wide) const VerticalDivider(width: 1),
          Expanded(child: shell),
        ],
      ),
    );
  }
}

/// The compact rail uses the mark. Its wordmark fits once the rail extends.
class _RailBrand extends StatelessWidget {
  const _RailBrand();

  @override
  Widget build(BuildContext context) {
    final extension = NavigationRail.extendedAnimation(context);
    return AnimatedBuilder(
      animation: extension,
      builder: (context, _) => SizedBox(
        width:
            AdaptiveNavigation._railWidth +
            (AdaptiveNavigation._sidebarWidth - AdaptiveNavigation._railWidth) *
                extension.value,
        height: 56,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 22, end: 16),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: extension.isCompleted
                ? const _NavigationWordmark()
                : BrandMark(
                    size: 36,
                    semanticsLabel: AppLocalizations.of(context).appTitle,
                  ),
          ),
        ),
      ),
    );
  }
}

class _NavigationWordmark extends StatelessWidget {
  const _NavigationWordmark();

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: DefaultTextStyle.merge(
      style: Theme.of(
        context,
      ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
      child: const BrandLockup(),
    ),
  );
}

/// The three destinations, as a Material 3 navigation drawer.
class _NavigationDrawer extends StatelessWidget {
  const _NavigationDrawer();

  @override
  Widget build(BuildContext context) {
    final shell = StatefulNavigationShell.of(context).widget;
    final l10n = AppLocalizations.of(context);

    return NavigationDrawer(
      // Counts destinations only, so the heading below does not shift it.
      selectedIndex: shell.currentIndex,
      onDestinationSelected: (index) {
        // Closed first: a drawer that is still open while the destination
        // changes behind it animates two things at once and reads as a glitch.
        Navigator.of(context).pop();
        shell.goBranch(index, initialLocation: index == shell.currentIndex);
      },
      children: [
        const Padding(
          padding: EdgeInsetsDirectional.fromSTEB(24, 20, 20, 12),
          child: _NavigationWordmark(),
        ),
        for (final destination in _destinations)
          NavigationDrawerDestination(
            icon: Icon(destination.icon),
            selectedIcon: Icon(destination.selectedIcon),
            label: Text(destination.label(l10n)),
          ),
      ],
    );
  }
}

/// A shared access boundary for every group route, including direct links.
class _GroupScreen extends StatelessWidget {
  const _GroupScreen({required this.groupId, required this.child});

  final String groupId;
  final Widget child;

  @override
  Widget build(BuildContext context) => _ReadingOrderScreen(
    child: LedgerGate(
      child: GroupAccess(groupId: groupId, child: child),
    ),
  );
}
