/// @file        create_group_screen.dart
/// @description Group-chat and community creation screen — pick accounts, enter a name, create a
///              group protocol v2 group of either kind and invite them. A community (a roster,
///              design 2026-12-08-enterprise-admin-hidden-communities §4) takes a name,
///              description, category and picture, and may start with nobody invited. Picks from
///              this user's friends and the 1:1 peers they chose (design
///              2026-11-22-friend-graph-off-server §5.6), or — a new group opened from a
///              community — from that community's roster on this device. Either way the accounts this user
///              chose by an action of their own (VerifiedIdentityStore.isVouched) are listed as
///              known and "Select all" takes only them; the others are shown only after a
///              warning, because a roster and every name are the server's word and an invite
///              gives an account the group's key for good (AccountPickerList). Every account
///              shows its snowId.
///              Blocked accounts are not listed. A group holds up to gv2GroupSizeLimit accounts.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-03-31
/// @lastUpdated 2026-12-09 (the roster handler reads its providers before its first await and stops once the screen is gone — it used ref after the screen closed on a new group, found by the two-device test). Earlier 2026-12-09 (start-over mode — ?startOver=<groupId>: the group's members to pick from (an account proven deleted left out, one the server does not know marked), its kind and details carried over, a confirmation, then Gv2GroupStartOver.startOver; design 2026-12-08 §6.6). Earlier 2026-12-09 (one scroll view: the community form, the picked accounts and the count
///              scroll with the accounts (AccountPickerList.leading) — the form above a list in a
///              Column overflowed on a small screen when the keyboard was up). Earlier 2026-12-08 (community mode — create a roster with details and a picture; the roster mode picks from the community's confirmed members on this device, not a server answer). Earlier 2026-12-08 (the name limit of title format v2 — gv2TitleV2NameBytes). Earlier 2026-12-08 (text fields ask the keyboard not to learn what is typed — enableIMEPersonalizedLearning: false, W-16). Earlier 2026-11-22 (the picker's empty and error texts speak of friends — the candidates
///              are this device's friend list and chosen 1:1 peers, not a server contact list).
///              Earlier 2026-11-21 (X1: the blocked accounts left out of the roster are this device's list (BlockList), not a server call). Earlier 2026-11-21 (community roster mode; known = vouched for by the user, in both modes;
///              unknown accounts behind a warning; blocked accounts left out; the gv2GroupSizeLimit
///              cap — the list is AccountPickerList). Earlier 2026-11-20
///              (v1 groups removed: a new group is always a v2 group — no GMK, no server group
///              creation; one picked contact is enough). Earlier same day (group protocol v2: with
///              AppConfig.enableGroupsV2 a new group is a v2 group). Earlier 2026-11-10 (B-2 §5.7:
///              IdentityBindingInvalidException / IdentityKeyChangedException handled as terminal —
///              logged once, never retried). Earlier 2026-04-26 (header English translation;
///              previous: 2026-04-10 Phase 8.8: GMK-based group-name E2EE)
///
/// @functions
///  - CreateGroupScreen: creation ConsumerStatefulWidget ([community]: a community;
///    [rosterGroupId]: a chat group picked from that community's roster)
///  - _rosterChanged(): the community's roster on this device and the block list, each account
///    marked known or unknown
///  - _communityForm(): picture, name, description, category of a new community
///  - _createCommunity(): check the form and create the community
///  - _toggleMember(): pick / unpick one account (up to the group size limit)
///  - _selectAllKnown(): pick (or unpick) every known account
///  - _nameOf(): the name shown for a picked account
///  - _pickerList(): the roster or contact candidates in an AccountPickerList
///  - _showGroupNameDialog(): show group-name input dialog
///  - _create(): create a v2 group of the screen's kind, wait for the server to accept it, then
///    open its chat (a chat group) or its info screen after setting its picture (a community)
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/snow_avatar.dart';
import '../../../core/group_v2/gv2_avatar_blob.dart';
import '../../../core/group_v2/gv2_groups.dart';
import '../../../core/group_v2/gv2_keys.dart' show Gv2GroupKind;
import '../../../core/group_v2/gv2_payloads_v2.dart'
    show gv2TitleV2DescriptionBytes, gv2TitleV2NameBytes;
import '../../../core/storage/database.dart' show Gv2GroupRow;
import '../../../core/storage/tables/gv2_tables.dart';
import '../../../app/providers.dart';
import '../../group/providers/gv2_group_provider.dart';
import '../../group/providers/pick_candidates.dart';
import '../../community/widgets/community_details_dialog.dart';
import '../../group/widgets/account_picker_list.dart';
import '../../group/widgets/gv2_group_avatar.dart';
import '../providers/conversation_list_provider.dart';

class CreateGroupScreen extends ConsumerStatefulWidget {
  /// Pick from this community's roster (a group protocol v2 roster on this
  /// device) instead of the friends.
  final String? rosterGroupId;

  /// Create a community (a roster) instead of a chat group.
  final bool community;

  /// Start this group over (design 2026-12-08 §6.6): pick from its members;
  /// the kind and the details are carried over.
  final String? startOverGroupId;

  const CreateGroupScreen({
    super.key,
    this.rosterGroupId,
    this.community = false,
    this.startOverGroupId,
  });

  @override
  ConsumerState<CreateGroupScreen> createState() => _CreateGroupScreenState();
}

class _CreateGroupScreenState extends ConsumerState<CreateGroupScreen> {
  final PickSelection _picked = PickSelection(_maxPicks);
  bool _isCreating = false;

  /// Roster mode: the roster (null while it loads), the community's name,
  /// and whether the community is not on this device.
  List<PickCandidate>? _roster;
  String? _communityName;
  bool _rosterFailed = false;

  /// Community mode: the details of the new community.
  final TextEditingController _name = TextEditingController();
  final TextEditingController _description = TextEditingController();
  int _category = 0;
  Gv2Avatar? _avatar;

  /// How many accounts have to be picked. A chat group starts with its
  /// creator alone and grows by invites, so one is enough; a community may
  /// start with nobody invited.
  int get _minMembers =>
      widget.community || (_startOver && _startOverKind == Gv2GroupKind.roster) ? 0 : 1;

  /// Start-over mode: the group started over, and its kind once read.
  bool get _startOver => widget.startOverGroupId != null;
  Gv2GroupKind? _startOverKind;

  /// How many accounts can be picked: the group holds the creator too.
  static const int _maxPicks = gv2GroupSizeLimit - 1;

  bool get _rosterMode => _sourceGroupId != null;

  /// The group whose members are offered: a community's roster, or the
  /// group started over.
  String? get _sourceGroupId => widget.startOverGroupId ?? widget.rosterGroupId;

  @override
  void initState() {
    super.initState();
    final rosterId = _sourceGroupId;
    if (rosterId != null) {
      ref.listenManual<AsyncValue<Gv2Roster?>>(
        gv2RosterProvider(rosterId),
        (_, next) => unawaited(_rosterChanged(next)),
        fireImmediately: true,
      );
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  /// The roster of the community on this device, as it changes.
  Future<void> _rosterChanged(AsyncValue<Gv2Roster?> next) async {
    if (next.isLoading) return;
    final view = next.valueOrNull;
    if (view == null) {
      if (mounted) setState(() => _rosterFailed = true);
      return;
    }
    // Everything read from the providers before the first await: the roster
    // changes while the screen goes (a group just made closes it), and a
    // disposed screen has no ref.
    // The accounts this user blocked are not offered (this device's list).
    final blockList = ref.read(blockListProvider);
    final store = ref.read(verifiedIdentityStoreProvider);
    final me = ref.read(currentSnowIdProvider);
    // Start over: an account whose deletion was proven cannot be invited and
    // is not offered; one the server does not know is marked (design §6.6).
    final group = _startOver
        ? ref.read(gv2GroupViewProvider(_sourceGroupId!)).valueOrNull
        : null;
    await blockList.load();
    if (!mounted) return;
    final reach = {
      for (final m in group?.members ?? const <Gv2MemberView>[])
        if (m.snowId != null) m.snowId!: m.reach,
    };
    final roster = [
      for (final c in await rosterCandidates(
        members: [
          for (final m in view.members)
            if (reach[m.snowId] != Gv2Reach.deleted) m,
        ],
        mySnowId: me,
        blocked: blockList.blocked,
        isKnown: store.isVouched,
      ))
        reach[c.snowId] == Gv2Reach.unreachable
            ? PickCandidate(snowId: c.snowId, name: c.name, known: c.known, note: 'not reachable')
            : c,
    ];
    if (mounted) {
      setState(() {
        _roster = roster;
        _rosterFailed = false;
        _communityName = view.title;
        _startOverKind = group?.kind;
      });
    }
  }

  void _toggleMember(String snowId) {
    final picked = _picked.toggle(snowId);
    setState(() {});
    if (!picked) _say(_fullText);
  }

  static final String _fullText = gv2FailureText(
    const Gv2GroupException(Gv2GroupFailure.full),
  );

  /// The candidates on screen (empty while they load).
  List<PickCandidate> get _candidates => _rosterMode
      ? (_roster ?? const <PickCandidate>[])
      : (ref.read(contactPickCandidatesProvider).value ??
            const <PickCandidate>[]);

  /// Pick every known account (as many as fit), or unpick them all when
  /// they are all picked already (or the group is full).
  void _selectAllKnown() {
    final cut = _picked.selectAllKnown(_candidates);
    setState(() {});
    if (cut) _say(_fullText);
  }

  void _showGroupNameDialog() {
    String groupName = '';
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: SnowColors.surface,
          title: const Text(
            'Group Name',
            style: TextStyle(color: SnowColors.textPrimary),
          ),
          content: TextField(
            enableIMEPersonalizedLearning: false,
            autofocus: true,
            style: const TextStyle(color: SnowColors.textPrimary),
            decoration: const InputDecoration(
              hintText: 'Enter group name',
              hintStyle: TextStyle(color: SnowColors.textTertiary),
            ),
            onChanged: (v) => groupName = v.trim(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text(
                'Cancel',
                style: TextStyle(color: SnowColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                final name = groupName;
                Navigator.of(ctx).pop();
                if (name.isNotEmpty) {
                  _create(name);
                }
              },
              child: const Text(
                'Create',
                style: TextStyle(color: SnowColors.primary),
              ),
            ),
          ],
        );
      },
    );
  }

  /// How long the screen waits for the server to accept a new v2 group
  /// before it leaves the rest to the outbox.
  static const Duration _createWait = Duration(seconds: 20);

  void _say(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? SnowColors.error : SnowColors.surface,
      ),
    );
  }

  /// Check the community form and create the community.
  void _createCommunity() {
    final name = _name.text.trim();
    final description = _description.text.trim();
    if (name.isEmpty) {
      _say('A community needs a name.', error: true);
      return;
    }
    if (!communityTextFits(description, gv2TitleV2DescriptionBytes)) {
      _say('The description is too long.', error: true);
      return;
    }
    _create(name, description: description, category: _category);
  }

  /// Ask, then start the group over with the picked accounts (design
  /// 2026-12-08 §6.6).
  Future<void> _confirmStartOver() async {
    final community = _startOverKind == Gv2GroupKind.roster;
    final what = community ? 'community' : 'group';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Start over', style: TextStyle(color: SnowColors.textPrimary)),
        content: Text(
          'A new $what is made with a new key, its name, details and picture, '
          'and the people you picked are invited. Everyone in this $what is '
          'told it moved and can no longer write in it; its messages stay on '
          'their devices. Whoever you left out keeps only what this $what '
          'already had.',
          style: const TextStyle(color: SnowColors.textSecondary, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(color: SnowColors.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Start over', style: TextStyle(color: SnowColors.primary)),
          ),
        ],
      ),
    );
    if (ok == true) await _runStartOver();
  }

  /// The new group is made (its members invited); once the server has it the
  /// runtime copies the picture and tells the old group (finishStartOvers).
  /// This waits for the server's answer for a while, then opens the new
  /// group.
  Future<void> _runStartOver() async {
    if (_isCreating) return;
    final runtime = ref.read(gv2RuntimeProvider);
    if (runtime == null) {
      _say(gv2NotRunningText, error: true);
      return;
    }
    setState(() => _isCreating = true);
    try {
      final groupId = await runtime.groups.startOver(
        widget.startOverGroupId!,
        _picked.ids.toList(),
      );
      final store = ref.read(snowDatabaseProvider).gv2Store;
      Gv2GroupRow? row;
      var answered = true;
      try {
        row = await store
            .watchGroup(groupId)
            .firstWhere((g) => g == null || g.membership != Gv2Membership.creating)
            .timeout(_createWait);
      } on TimeoutException {
        answered = false;
      }
      if (!mounted) return;
      if (!answered) {
        _say(
          'No answer from the server yet. The new group appears once it is '
          'created; this one is told then.',
        );
        context.pop();
        return;
      }
      if (row == null) {
        _say('The server did not accept the new group.', error: true);
        return;
      }
      unawaited(runtime.groups.finishStartOvers());
      if (_startOverKind == Gv2GroupKind.roster) {
        if (mounted) context.pushReplacement('/group-info/$groupId');
        return;
      }
      await ref.read(conversationListProvider.notifier).syncGv2Group(groupId);
      if (mounted) context.pushReplacement('/chat/$groupId');
    } on Gv2GroupException catch (e) {
      _say(gv2FailureText(e), error: true);
    } catch (_) {
      _say('The group could not be started over.', error: true);
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  /// Pick the community's picture.
  Future<void> _pickAvatar() async {
    final avatar = await pickGv2Avatar();
    if (!mounted) return;
    if (avatar == null) {
      _say('This picture cannot be used.', error: true);
      return;
    }
    setState(() => _avatar = avatar);
  }

  /// Group protocol v2: the group is made on this device and its members
  /// are invited (design §9.1) — each of them becomes a member when their
  /// app accepts. The server is told by the outbox: this waits for its
  /// answer for a while, then opens the chat (a chat group) or sets the
  /// picture and opens the info screen (a community — the picture can only
  /// be stored once the server has the group). Without a connection the
  /// group is created later and shows up then.
  Future<void> _create(
    String groupName, {
    String description = '',
    int category = 0,
  }) async {
    if (_isCreating) return;
    final runtime = ref.read(gv2RuntimeProvider);
    if (runtime == null) {
      _say('Groups are not ready yet. Try again in a moment.', error: true);
      return;
    }
    if (utf8.encode(groupName).length > gv2TitleV2NameBytes) {
      _say('This name is too long.', error: true);
      return;
    }
    setState(() => _isCreating = true);
    try {
      final groupId = await runtime.groups.create(
        title: groupName,
        invite: _picked.ids.toList(),
        kind: widget.community ? Gv2GroupKind.roster : Gv2GroupKind.chat,
        description: description,
        category: category,
      );
      final store = ref.read(snowDatabaseProvider).gv2Store;
      Gv2GroupRow? row;
      var answered = true;
      try {
        row = await store
            .watchGroup(groupId)
            .firstWhere(
              (g) => g == null || g.membership != Gv2Membership.creating,
            )
            .timeout(_createWait);
      } on TimeoutException {
        answered = false;
      }
      if (!mounted) return;
      if (!answered) {
        _say(
          widget.community
              ? 'No answer from the server yet. The community appears once it '
                    'is created; set its picture then.'
              : 'No answer from the server yet. The group appears in your chats '
                    'once it is created.',
        );
        context.pop();
        return;
      }
      if (row == null) {
        _say('The server did not accept the group.', error: true);
        return;
      }
      if (widget.community) {
        final avatar = _avatar;
        if (avatar != null) {
          try {
            await runtime.groups.setAvatar(groupId, avatar);
          } catch (e) {
            _say(
              'The picture could not be set: ${gv2FailureText(e)}',
              error: true,
            );
          }
        }
        if (mounted) context.pushReplacement('/group-info/$groupId');
        return;
      }
      // The chat opens on the group's conversation row; the list learns of
      // it the same way it does for a group this account was invited to.
      await ref.read(conversationListProvider.notifier).syncGv2Group(groupId);
      if (mounted) context.pushReplacement('/chat/$groupId');
    } on Gv2GroupException catch (e) {
      _say(gv2FailureText(e), error: true);
    } catch (_) {
      _say('The group could not be created.', error: true);
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  /// The name shown for a picked account.
  String? _nameOf(String snowId) =>
      _candidates.where((c) => c.snowId == snowId).firstOrNull?.name;

  Widget _message(List<Widget> top, String text) => ListView(
    children: [
      ...top,
      Padding(
        padding: const EdgeInsets.all(SnowSizes.lg),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: SnowColors.textTertiary),
        ),
      ),
    ],
  );

  Widget _loading(List<Widget> top) => ListView(
    children: [
      ...top,
      const Padding(
        padding: EdgeInsets.all(SnowSizes.lg),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ),
    ],
  );

  Widget _list(
    List<Widget> top,
    List<PickCandidate> candidates,
    String emptyText,
  ) => AccountPickerList(
    leading: top,
    candidates: candidates,
    selected: _picked.ids,
    onToggle: _toggleMember,
    onSelectAllKnown: _selectAllKnown,
    allKnownTaken: _picked.allKnownTaken(candidates),
    emptyText: emptyText,
  );

  /// What stands above the accounts — the community form, the picked
  /// accounts, the count — scrolled with them (AccountPickerList.leading).
  List<Widget> _top() => [
    if (widget.community) _communityForm(),
    // Selected members chips
    if (_picked.ids.isNotEmpty)
      Container(
        height: 90,
        padding: const EdgeInsets.symmetric(
          horizontal: SnowSizes.md,
          vertical: SnowSizes.sm,
        ),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _picked.ids.length,
          separatorBuilder: (_, _) => const SizedBox(width: SnowSizes.sm),
          itemBuilder: (context, index) {
            final snowId = _picked.ids.elementAt(index);
            final name = _nameOf(snowId) ?? snowId;
            return GestureDetector(
              onTap: () => _toggleMember(snowId),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    children: [
                      SnowAvatar(
                        snowId: snowId,
                        size: SnowSizes.avatarMd,
                        displayName: name,
                      ),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: const BoxDecoration(
                            color: SnowColors.error,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            size: 12,
                            color: SnowColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: SnowSizes.xs),
                  SizedBox(
                    width: 60,
                    child: Text(
                      name,
                      style: const TextStyle(
                        color: SnowColors.textSecondary,
                        fontSize: 11,
                      ),
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),

    if (_picked.ids.isNotEmpty)
      const Divider(color: SnowColors.divider, height: 1),

    // Member count hint
    Padding(
      padding: const EdgeInsets.all(SnowSizes.md),
      child: Text(
        _startOver
            ? 'Who comes along to the new ${_startOverKind == Gv2GroupKind.roster ? 'community' : 'group'}'
                  ' · ${_picked.ids.length} selected. Leave out whoever should not. '
                  'Everyone in this one is told it moved.'
            : widget.community
            ? 'Invite people now (optional) · ${_picked.ids.length} selected. '
                  'Everyone in a community sees who else is in it.'
            : '${_picked.ids.length} member${_picked.ids.length != 1 ? 's' : ''} selected'
                  '${_picked.ids.length < _minMembers ? ' (minimum $_minMembers)' : ''}'
                  '${_rosterMode ? ' · up to $_maxPicks' : ''}',
        style: const TextStyle(color: SnowColors.textTertiary, fontSize: 13),
      ),
    ),
  ];

  /// The roster or the contacts, as an AccountPickerList under [top]; the
  /// loading and error states keep [top] above them in the same scroll view.
  Widget _pickerList(List<Widget> top) {
    if (!_rosterMode) {
      return ref
          .watch(contactPickCandidatesProvider)
          .when(
            data: (c) => _list(
              top,
              c,
              'No one to add yet. Add friends first, or write to someone '
              'in a 1:1 chat.',
            ),
            loading: () => _loading(top),
            error: (_, _) => _message(top, "Couldn't load your friends."),
          );
    }
    if (_rosterFailed) {
      return _message(top, 'This community is not on this device.');
    }
    final roster = _roster;
    if (roster == null) return _loading(top);
    return _list(top, roster, 'Nobody else is in this community yet.');
  }

  /// Picture, name, description and category of a new community.
  Widget _communityForm() => Padding(
    padding: const EdgeInsets.fromLTRB(
      SnowSizes.md,
      SnowSizes.md,
      SnowSizes.md,
      0,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: GestureDetector(
            onTap: _isCreating ? null : _pickAvatar,
            child: SnowAvatar(
              snowId: 'new-community',
              size: 72,
              displayName: _name.text.trim().isEmpty ? '+' : _name.text.trim(),
              imageBytes: _avatar?.image,
            ),
          ),
        ),
        TextField(
          enableIMEPersonalizedLearning: false,
          controller: _name,
          onChanged: (_) => setState(() {}),
          style: const TextStyle(color: SnowColors.textPrimary),
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        TextField(
          enableIMEPersonalizedLearning: false,
          controller: _description,
          minLines: 1,
          maxLines: 3,
          style: const TextStyle(color: SnowColors.textPrimary),
          decoration: const InputDecoration(
            labelText: 'Description (optional)',
          ),
        ),
        CommunityCategoryField(
          value: _category,
          onChanged: (v) => setState(() => _category = v),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: () => context.pop(),
        ),
        title: Text(
          _startOver
              ? 'Start over${_communityName == null ? '' : ' · ${_communityName!}'}'
              : widget.community
              ? 'New Community'
              : _rosterMode && _communityName != null
              ? 'New group · ${_communityName!}'
              : 'New Group',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: _pickerList(_top()),
      floatingActionButton: _picked.ids.length >= _minMembers
          ? FloatingActionButton(
              onPressed: _isCreating
                  ? null
                  : (_startOver
                        ? _confirmStartOver
                        : widget.community
                        ? _createCommunity
                        : _showGroupNameDialog),
              backgroundColor: SnowColors.primary,
              child: _isCreating
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: SnowColors.background,
                      ),
                    )
                  : const Icon(
                      Icons.arrow_forward_rounded,
                      color: SnowColors.background,
                    ),
            )
          : null,
    );
  }
}
