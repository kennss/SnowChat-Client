/// @file        discover_communities_screen.dart
/// @description Public listings of communities (design 2026-12-08-enterprise-admin-hidden-communities §3.10, 2-4d):
///              search by text and category, newest listing first; open one to read what its admins say about it
///              and ask to join (the request link screen), report it, or hide it on this device. Every record is
///              checked on this device before it is shown (Gv2GroupListings.searchListings — signature, this
///              server, an unexpired link); the server's word is not taken.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-09
/// @lastUpdated 2026-12-10 (a listing with no category and no description shows no empty second line — the name
///              sat at the top, out of line with the icon). Earlier 2026-12-09
///
/// @functions
///  - DiscoverCommunitiesScreen: the screen
///  - _search(): the first page for the current text and category; _more(): the next page
///  - _ListingSheet: one listing — ask to join, report, hide
///
/// Notes:
///  - Searching needs no login and names no account: the server learns only that someone at this address
///    searched for this text.
///  - A listing is a claim; who is in the community shows only after joining (said on every listing).
///  - Nothing here logs: search text and listings name communities.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/providers.dart';
import '../../../core/group_v2/gv2_groups.dart';
import '../../../core/group_v2/gv2_listing.dart';
import '../../../core/group_v2/gv2_member_check.dart' show gv2SnowIdOfAccountId;
import '../../../core/group_v2/gv2_payloads_v2.dart' show gv2Categories, gv2CategoryName;
import '../../../core/group_v2/gv2_roster_link.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../group/providers/gv2_group_provider.dart';

class DiscoverCommunitiesScreen extends ConsumerStatefulWidget {
  const DiscoverCommunitiesScreen({super.key});

  @override
  ConsumerState<DiscoverCommunitiesScreen> createState() => _DiscoverCommunitiesScreenState();
}

class _DiscoverCommunitiesScreenState extends ConsumerState<DiscoverCommunitiesScreen> {
  final TextEditingController _query = TextEditingController();
  int? _category;
  final List<Gv2PublicListing> _listings = [];
  String? _next;
  bool _loading = false;
  Gv2ListingFailure? _failure;

  /// Bumped by every new search: a page that answers an older one is dropped.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    _generation++;
    setState(() {
      _listings.clear();
      _next = null;
      _failure = null;
    });
    await _load(cursor: null, generation: _generation);
  }

  Future<void> _more() => _load(cursor: _next, generation: _generation);

  Future<void> _load({required String? cursor, required int generation}) async {
    final groups = ref.read(gv2RuntimeProvider)?.groups;
    if (groups == null) {
      setState(() => _failure = Gv2ListingFailure.unavailable);
      return;
    }
    setState(() => _loading = true);
    try {
      final page = await groups.searchListings(query: _query.text.trim(), category: _category, cursor: cursor);
      if (!mounted || generation != _generation) return;
      setState(() {
        _listings.addAll(page.listings);
        _next = page.next;
      });
    } on Gv2ListingException catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() => _failure = e.reason);
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _open(Gv2PublicListing listing) async {
    final hidden = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: SnowColors.surface,
      isScrollControlled: true,
      builder: (_) => _ListingSheet(listing: listing),
    );
    if (hidden == true && mounted) {
      setState(() => _listings.removeWhere((l) => identical(l, listing)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(title: const Text('Discover communities')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(SnowSizes.md, SnowSizes.sm, SnowSizes.md, 0),
            child: TextField(
              controller: _query,
              enableIMEPersonalizedLearning: false,
              maxLength: 64,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              style: const TextStyle(color: SnowColors.textPrimary),
              decoration: InputDecoration(
                hintText: 'Search names and descriptions',
                hintStyle: const TextStyle(color: SnowColors.textTertiary),
                counterText: '',
                prefixIcon: const Icon(Icons.search_rounded, color: SnowColors.textSecondary),
                suffixIcon: IconButton(
                  tooltip: 'Search',
                  icon: const Icon(Icons.arrow_forward_rounded, color: SnowColors.primary),
                  onPressed: _search,
                ),
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: SnowSizes.md),
              children: [
                _chip('All', null),
                for (var i = 0; i < gv2Categories.length; i++) _chip(gv2Categories[i], i + 1),
              ],
            ),
          ),
          const Divider(color: SnowColors.divider, height: 1),
          Expanded(child: _results()),
        ],
      ),
    );
  }

  Widget _chip(String label, int? category) => Padding(
        padding: const EdgeInsets.only(right: SnowSizes.xs),
        child: ChoiceChip(
          label: Text(label),
          selected: _category == category,
          onSelected: (_) {
            setState(() => _category = category);
            _search();
          },
        ),
      );

  Widget _results() {
    final failure = _failure;
    if (failure != null && _listings.isEmpty) {
      return failure == Gv2ListingFailure.notOffered
          ? const _Note('This server does not list communities.')
          : _Note('The server could not be reached.', retry: _search);
    }
    if (_listings.isEmpty) {
      return _loading
          ? const Center(child: CircularProgressIndicator(color: SnowColors.primary))
          : const _Note('No listed communities match.');
    }
    return ListView.separated(
      itemCount: _listings.length + 1,
      separatorBuilder: (_, _) => const Divider(color: SnowColors.divider, height: 1),
      itemBuilder: (_, i) {
        if (i == _listings.length) {
          if (_next == null) return const SizedBox(height: SnowSizes.lg);
          return Padding(
            padding: const EdgeInsets.all(SnowSizes.md),
            child: Center(
              child: _loading
                  ? const CircularProgressIndicator(color: SnowColors.primary)
                  : TextButton(onPressed: _more, child: const Text('Show more')),
            ),
          );
        }
        final l = _listings[i];
        final category = gv2CategoryName(l.category);
        // No category and no description: no second line — an empty subtitle kept the row two lines tall with the
        // name pushed to the top, out of line with the icon.
        final details = [?category, if (l.description.isNotEmpty) l.description].join(' · ');
        return ListTile(
          leading: const Icon(Icons.groups_rounded, color: SnowColors.textSecondary),
          title: Text(l.name, style: const TextStyle(color: SnowColors.textPrimary)),
          subtitle: details.isEmpty
              ? null
              : Text(
                  details,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12),
                ),
          onTap: () => _open(l),
        );
      },
    );
  }
}

/// One listing: what its admins say, how a request is answered, who it goes to — ask to join, report, hide.
/// Pops true when the listing was hidden.
class _ListingSheet extends ConsumerStatefulWidget {
  final Gv2PublicListing listing;

  const _ListingSheet({required this.listing});

  @override
  ConsumerState<_ListingSheet> createState() => _ListingSheetState();
}

class _ListingSheetState extends ConsumerState<_ListingSheet> {
  bool _busy = false;

  void _say(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _report() async {
    final reason = await showDialog<Gv2ListingReport>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Report this listing', style: TextStyle(color: SnowColors.textPrimary)),
        children: [
          for (final (reason, label) in const [
            (Gv2ListingReport.spam, 'Spam'),
            (Gv2ListingReport.scam, 'Scam or impersonation'),
            (Gv2ListingReport.illegal, 'Illegal or harmful'),
            (Gv2ListingReport.other, 'Something else'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(reason),
              child: Text(label, style: const TextStyle(color: SnowColors.textPrimary)),
            ),
        ],
      ),
    );
    if (reason == null || !mounted) return;
    final groups = ref.read(gv2RuntimeProvider)?.groups;
    if (groups == null) return;
    setState(() => _busy = true);
    try {
      await groups.reportListing(widget.listing.listingPub, reason);
      if (!mounted) return;
      // Said on the screen under the sheet: a snack bar under a sheet that stays would not be seen.
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(
        const SnackBar(content: Text('Reported. The server operator reviews reports; yours does not name you.')),
      );
    } on Gv2ListingException catch (e) {
      if (mounted) _say(gv2ListingFailureText(e.reason));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _hide() async {
    final groups = ref.read(gv2RuntimeProvider)?.groups;
    if (groups == null) return;
    await groups.hideListing(widget.listing.listingPub);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.listing;
    final known = ref.watch(gv2KnownNamesProvider);
    final me = ref.watch(currentSnowIdProvider);
    final category = gv2CategoryName(l.category);
    final admins = [
      for (final snowId in [for (final id in l.linkHeader.adminAccountIds) gv2SnowIdOfAccountId(id)])
        snowId == me ? 'you' : known[snowId] ?? shortSnowId(snowId),
    ].join(', ');
    const small = TextStyle(color: SnowColors.textTertiary, fontSize: 12);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(SnowSizes.md),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.name,
                  style: const TextStyle(color: SnowColors.textPrimary, fontSize: 20, fontWeight: FontWeight.w700)),
              if (category != null) ...[
                const SizedBox(height: SnowSizes.xs),
                Text(category, style: const TextStyle(color: SnowColors.primary, fontSize: 13)),
              ],
              if (l.description.isNotEmpty) ...[
                const SizedBox(height: SnowSizes.sm),
                Text(l.description, style: const TextStyle(color: SnowColors.textSecondary, fontSize: 14)),
              ],
              const SizedBox(height: SnowSizes.md),
              Text(
                l.linkHeader.mode == Gv2LinkMode.automatic
                    ? 'A request is invited at once.'
                    : 'An admin approves each request.',
                style: const TextStyle(color: SnowColors.textPrimary, fontSize: 13),
              ),
              const SizedBox(height: SnowSizes.xs),
              Text('Requests go to $admins.', style: small),
              const SizedBox(height: SnowSizes.sm),
              const Text(
                'A listing is what its admins say about the community. Who is in it shows once you join.',
                style: small,
              ),
              const SizedBox(height: SnowSizes.md),
              FilledButton(
                onPressed: _busy
                    ? null
                    : () {
                        final text = gv2RosterLinkText(l.link);
                        Navigator.of(context).pop();
                        context.push('/join?l=$text');
                      },
                child: const Text('Ask to join'),
              ),
              const SizedBox(height: SnowSizes.xs),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: SnowSizes.sm,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _report,
                    child: const Text('Report', style: TextStyle(color: SnowColors.error)),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _hide,
                    child: const Text('Hide', style: TextStyle(color: SnowColors.textSecondary)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  final VoidCallback? retry;

  const _Note(this.text, {this.retry});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(SnowSizes.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(text, textAlign: TextAlign.center, style: const TextStyle(color: SnowColors.textSecondary)),
              if (retry != null) TextButton(onPressed: retry, child: const Text('Try again')),
            ],
          ),
        ),
      );
}
