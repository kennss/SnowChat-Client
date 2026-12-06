/// @file        channel_admin_screen.dart
/// @description Channel admin screen — Owner/Admin-only unified dashboard.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-04-06
/// @lastUpdated 2026-12-01 (comments translated to English). Earlier 2026-11-23 (no account, conversation or community id in a log line — logRef). Earlier 2026-11-22 (the avatar is fetched with POST /files/fetch through
///              communityAvatarBytesProvider — the file id is not in a URL). Earlier 2026-11-20 (delete confirmation no longer mentions rooms). Earlier 2026-11-12 (removed the owner-only "Community NFT Fee Share" section with the NFT marketplace feature). Earlier 2026-08-05 ("Channel"→"Community" UI strings; NFT "Community Fee Share" copy left as-is). Earlier 2026-04-26 (header + inline English translation; channel avatar upload/change UI added)
///
/// @functions
///  - ChannelAdminScreen: channel settings + member management + pending approval + invite link + delete
///  - _pickAvatar(): pick channel avatar image from gallery
///  - _uploadAvatar(): upload selected image to server and return fileId

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../app/providers.dart';
import '../../../core/diagnostics/log_ref.dart';
import '../../../shared/constants/colors.dart';
import '../../../shared/constants/sizes.dart';
import '../../../shared/widgets/snow_avatar.dart';
import '../../../shared/widgets/toast.dart';
import '../../../core/network/api_endpoints.dart';
import '../../chat/providers/conversation_list_provider.dart';
import '../providers/channel_provider.dart';

/// Channel detail provider for admin screen.
final _adminDetailProvider =
    FutureProvider.family<Map<String, dynamic>?, String>((ref, channelId) async {
  try {
    final apiClient = ref.read(apiClientProvider);
    final res = await apiClient.get(ApiEndpoints.channelDetail(channelId));
    return Map<String, dynamic>.from(res.data as Map);
  } catch (e) {
    debugPrint('[ChannelAdmin] Detail failed: $e');
    return null;
  }
});

class ChannelAdminScreen extends ConsumerStatefulWidget {
  final String channelId;
  final String channelName;

  const ChannelAdminScreen({
    super.key,
    required this.channelId,
    required this.channelName,
  });

  @override
  ConsumerState<ChannelAdminScreen> createState() => _ChannelAdminScreenState();
}

class _ChannelAdminScreenState extends ConsumerState<ChannelAdminScreen> {
  late TextEditingController _nameController;
  late TextEditingController _descController;
  String _selectedCategory = 'Other';
  String _joinPolicy = 'OPEN';
  bool _allowMemberInvite = false;
  bool _isSaving = false;
  bool _isUploadingAvatar = false;
  // The new avatar fileId received via upload-on-pick. Used as avatarUrl in the PUT body
  // in _saveSettings. It does not depend on keeping _avatarFile, so it is not lost even
  // if the OS reclaims the activity while the picker is up (only the fileId of a finished
  // upload is kept).
  String? _pendingAvatarUrl;
  // If _initFromDetail is called on every build, right after the user toggles, the setState
  // rebuild immediately overwrites it with detail's stale value (before the server sync) →
  // a bug where the toggle snaps back to OFF on its own (allowMemberInvite, joinPolicy,
  // category all the same). Init only the first time; after that reflect only user input.
  bool _detailInitialized = false;
  bool _isDeleting = false;
  File? _avatarFile;
  String? _currentAvatarUrl;

  StreamSubscription<Map<String, dynamic>>? _applicationSub;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.channelName);
    _descController = TextEditingController();
    // Always fetch latest data on screen enter
    Future.microtask(() {
      ref.invalidate(_adminDetailProvider(widget.channelId));
    });
    // Listen for new applications while admin screen is open
    Future.microtask(() {
      final sm = ref.read(socketManagerProvider);
      _applicationSub = sm.onChannelApplicationReceived.listen((data) {
        ref.invalidate(_adminDetailProvider(widget.channelId));
        if (mounted) {
          final name = data['displayName'] as String? ?? 'Someone';
          SnowToast.show(
            context,
            message: '$name applied to join',
            type: ToastType.info,
          );
        }
      });
    });
  }

  @override
  void dispose() {
    _applicationSub?.cancel();
    _nameController.dispose();
    _descController.dispose();
    super.dispose();
  }

  void _initFromDetail(Map<String, dynamic> detail) {
    // Guard: initialize the stateful fields only the first time. If called on every setState rebuild,
    // user input (toggle ON, dropdown change, etc.) is immediately overwritten with stale server values
    // and the UI looks like it does not accept input.
    if (_detailInitialized) return;
    _detailInitialized = true;

    if (_nameController.text == widget.channelName) {
      _nameController.text = detail['name'] as String? ?? widget.channelName;
    }
    if (_descController.text.isEmpty) {
      _descController.text = detail['description'] as String? ?? '';
    }
    _selectedCategory = detail['category'] as String? ?? 'Other';
    _joinPolicy = detail['joinPolicy'] as String? ?? 'OPEN';
    _allowMemberInvite = detail['allowMemberInvite'] as bool? ?? false;
    _currentAvatarUrl ??= detail['avatarUrl'] as String?;
  }

  Future<void> _pickAvatar() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 80,
    );
    if (image == null || !mounted) return;

    // Show the preview at once (before the network round trip).
    setState(() {
      _avatarFile = File(image.path);
      _isUploadingAvatar = true;
    });

    // upload-on-pick — if the OS reclaims the main activity's memory while the gallery picker
    // is up, _avatarFile is lost, so at _saveSettings time it is
    // null → 0 uploads → only the PUT succeeds with the avatar not applied (the real cause of
    // the "save doesn't work" the user saw). Upload right after the pick and keep only the fileId.
    final fileId = await _uploadAvatarBytes(_avatarFile!);
    if (!mounted) return;
    setState(() {
      _isUploadingAvatar = false;
      if (fileId != null) {
        _pendingAvatarUrl = fileId;
      } else {
        // Roll back the preview when the upload fails
        _avatarFile = null;
      }
    });
    if (fileId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Avatar upload failed. Try again.'),
          backgroundColor: SnowColors.error,
        ),
      );
    }
  }

  Future<String?> _uploadAvatarBytes(File file) async {
    try {
      final bytes = await file.readAsBytes();
      final hash = sha256.convert(bytes).toString();
      final apiClient = ref.read(apiClientProvider);
      final res = await apiClient.postRaw(
        ApiEndpoints.uploadFile,
        bytes: bytes,
        headers: {
          'Content-Type': 'application/octet-stream',
          'x-content-hash': hash,
        },
      );
      final data = Map<String, dynamic>.from(res.data as Map);
      return data['fileId'] as String?;
    } catch (e) {
      debugPrint('[ChannelAdmin] Avatar upload failed: $e');
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(_adminDetailProvider(widget.channelId));

    return Scaffold(
      backgroundColor: SnowColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.pop(),
        ),
        title: Text(widget.channelName),
      ),
      body: detailAsync.when(
        data: (detail) {
          if (detail == null) {
            return const Center(
              child: Text('Failed to load community',
                  style: TextStyle(color: SnowColors.textTertiary)),
            );
          }
          _initFromDetail(detail);
          return _buildBody(detail);
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => const Center(
          child: Text('Error loading community',
              style: TextStyle(color: SnowColors.textTertiary)),
        ),
      ),
    );
  }

  Widget _buildBody(Map<String, dynamic> detail) {
    final members = (detail['members'] as List?) ?? [];
    final pendingMembers = (detail['pendingMembers'] as List?) ?? [];
    final creatorId = detail['creatorId'] as String?;
    final mySnowId = ref.read(currentSnowIdProvider);

    // Determine my role
    final myMember = members.firstWhere(
      (m) => (m['user']?['snowchatId'] as String?) == mySnowId,
      orElse: () => null,
    );
    final isOwner = myMember != null &&
        (myMember['role'] == 'OWNER' || myMember['userId'] == creatorId);

    // Sort members: Owner → Admin → Member
    final sortedMembers = [...members]..sort((a, b) {
        int roleOrder(dynamic m) {
          if (m['userId'] == creatorId) return 0;
          if (m['role'] == 'ADMIN') return 1;
          return 2;
        }
        return roleOrder(a).compareTo(roleOrder(b));
      });

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(_adminDetailProvider(widget.channelId));
      },
      color: SnowColors.primary,
      child: SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(SnowSizes.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Settings ──
          _buildSectionHeader('Settings'),
          const SizedBox(height: SnowSizes.sm),
          _buildSettingsSection(detail),

          const SizedBox(height: SnowSizes.xl),

          // ── Pending Members ──
          if (pendingMembers.isNotEmpty) ...[
            _buildSectionHeader('Pending (${pendingMembers.length})'),
            const SizedBox(height: SnowSizes.sm),
            ...pendingMembers.map((m) => _buildPendingTile(m)),
            const SizedBox(height: SnowSizes.xl),
          ],

          // ── Members ──
          _buildSectionHeader('Members (${members.length})'),
          const SizedBox(height: SnowSizes.sm),
          ...sortedMembers.map((m) =>
              _buildMemberTile(m, creatorId: creatorId, isOwner: isOwner)),

          const SizedBox(height: SnowSizes.xl),

          // ── Invite Link ──
          _buildSectionHeader('Invite Link'),
          const SizedBox(height: SnowSizes.sm),
          OutlinedButton.icon(
            onPressed: () => context.push(
              '/invite-link/${widget.channelId}?name=${Uri.encodeComponent(widget.channelName)}',
            ),
            icon: const Icon(Icons.link_rounded),
            label: const Text('Manage Invite Links'),
          ),

          const SizedBox(height: SnowSizes.xl),

          // ── Danger Zone ──
          if (isOwner) ...[
            _buildSectionHeader('Danger Zone'),
            const SizedBox(height: SnowSizes.sm),
            // Transfer Ownership
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _showTransferOwnershipPicker(sortedMembers, creatorId),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.amber,
                  side: const BorderSide(color: Colors.amber),
                ),
                icon: const Icon(Icons.swap_horiz_rounded),
                label: const Text('Transfer Ownership'),
              ),
            ),
            const SizedBox(height: SnowSizes.sm),
            // Delete Channel
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isDeleting ? null : () => _confirmDelete(),
                style: OutlinedButton.styleFrom(
                  foregroundColor: SnowColors.error,
                  side: const BorderSide(color: SnowColors.error),
                ),
                icon: _isDeleting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: SnowColors.error))
                    : const Icon(Icons.delete_forever_rounded),
                label: const Text('Delete Community'),
              ),
            ),
          ],

          const SizedBox(height: SnowSizes.xl),
        ],
      ),
    ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Text(
      title,
      style: const TextStyle(
        color: SnowColors.textTertiary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Settings Section
  // ---------------------------------------------------------------------------

  Widget _buildSettingsSection(Map<String, dynamic> detail) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Channel avatar
        Center(
          child: GestureDetector(
            onTap: _pickAvatar,
            child: Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: SnowColors.surface,
                shape: BoxShape.circle,
                border: Border.all(color: SnowColors.divider),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_avatarFile != null)
                    Image.file(
                      _avatarFile!,
                      width: 80,
                      height: 80,
                      fit: BoxFit.cover,
                    )
                  else if (_currentAvatarUrl != null)
                    // The avatar file is fetched with the account's login
                    // (POST /files/fetch — no file id in a URL).
                    () {
                      const failed = Icon(
                        Icons.groups_rounded,
                        color: SnowColors.textTertiary,
                        size: 32,
                      );
                      final bytes = ref
                          .watch(communityAvatarBytesProvider(_currentAvatarUrl!))
                          .valueOrNull;
                      if (bytes == null) return failed;
                      return Image.memory(
                        bytes,
                        width: 80,
                        height: 80,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => failed,
                      );
                    }()
                  else
                    const Icon(
                      Icons.camera_alt_rounded,
                      color: SnowColors.textTertiary,
                      size: 32,
                    ),
                  // upload-on-pick in progress — spinner overlay on top of the preview.
                  // Pressing Save before it finishes is caught by the race guard, but this
                  // shows it explicitly as visual feedback.
                  if (_isUploadingAvatar)
                    Container(
                      color: Colors.black.withValues(alpha: 0.4),
                      child: const Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: SnowColors.primary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Text(
            _avatarFile != null
                ? 'Tap to change'
                : _currentAvatarUrl != null
                    ? 'Tap to change icon'
                    : 'Upload Community Icon',
            style: const TextStyle(
                color: SnowColors.textTertiary, fontSize: 12),
          ),
        ),
        const SizedBox(height: SnowSizes.md),

        // Channel name
        TextField(
          controller: _nameController,
          maxLength: 50,
          decoration: const InputDecoration(
            labelText: 'Community Name',
            counterText: '',
          ),
        ),
        const SizedBox(height: SnowSizes.sm),

        // Description
        TextField(
          controller: _descController,
          maxLines: 2,
          maxLength: 500,
          decoration: const InputDecoration(
            labelText: 'Description',
            counterText: '',
          ),
        ),
        const SizedBox(height: SnowSizes.md),

        // Category
        DropdownButtonFormField<String>(
          value: channelCategories.contains(_selectedCategory)
              ? _selectedCategory
              : 'Other',
          dropdownColor: SnowColors.surface,
          style: const TextStyle(color: SnowColors.textPrimary),
          decoration: const InputDecoration(labelText: 'Category'),
          items: channelCategories
              .map((c) => DropdownMenuItem(value: c, child: Text(c)))
              .toList(),
          onChanged: (v) => setState(() => _selectedCategory = v ?? 'Other'),
        ),
        const SizedBox(height: SnowSizes.md),

        // Join policy
        DropdownButtonFormField<String>(
          value: _joinPolicy,
          dropdownColor: SnowColors.surface,
          style: const TextStyle(color: SnowColors.textPrimary),
          decoration: const InputDecoration(labelText: 'Join Policy'),
          items: const [
            DropdownMenuItem(value: 'OPEN', child: Text('Open')),
            DropdownMenuItem(value: 'APPROVAL', child: Text('Approval')),
            DropdownMenuItem(value: 'INVITE_ONLY', child: Text('Invite Only')),
          ],
          onChanged: (v) {
            setState(() {
              _joinPolicy = v ?? 'OPEN';
              // INVITE_ONLY forces member invite off (in sync with the server's enforcement).
              if (_joinPolicy == 'INVITE_ONLY') {
                _allowMemberInvite = false;
              }
            });
          },
        ),
        const SizedBox(height: SnowSizes.md),

        // Allow members to invite (Telegram pattern). Disabled on INVITE_ONLY
        // channels — it's private, so if anyone can invite, the gatekeeping is defeated.
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Allow members to invite',
              style: TextStyle(color: SnowColors.textPrimary)),
          subtitle: Text(
            _joinPolicy == 'INVITE_ONLY'
                ? 'Disabled — Invite Only communities require admin approval.'
                : 'Members can create invite links to bring in friends.',
            style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12),
          ),
          value: _allowMemberInvite,
          activeThumbColor: SnowColors.primary,
          onChanged: _joinPolicy == 'INVITE_ONLY'
              ? null
              : (v) => setState(() => _allowMemberInvite = v),
        ),
        const SizedBox(height: SnowSizes.md),

        // Save button
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: _isSaving ? null : _saveSettings,
            child: _isSaving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Save Changes'),
          ),
        ),
      ],
    );
  }

  Future<void> _saveSettings() async {
    // Block the race of Save while upload-on-pick has not finished yet.
    if (_isUploadingAvatar) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Avatar still uploading… please wait')),
      );
      return;
    }
    setState(() => _isSaving = true);

    // The avatar was already uploaded in _pickAvatar → use only the fileId.
    final newAvatarUrl = _pendingAvatarUrl;

    final updateData = <String, dynamic>{
      'name': _nameController.text.trim(),
      'description': _descController.text.trim(),
      'category': _selectedCategory,
      'joinPolicy': _joinPolicy,
      'isPublic': _joinPolicy != 'INVITE_ONLY',
      'allowMemberInvite':
          _joinPolicy == 'INVITE_ONLY' ? false : _allowMemberInvite,
      if (newAvatarUrl != null) 'avatarUrl': newAvatarUrl,
    };

    final success = await ref
        .read(channelActionsProvider)
        .updateSettings(widget.channelId, updateData);
    if (newAvatarUrl != null && success) {
      _currentAvatarUrl = newAvatarUrl;
      _avatarFile = null;
      _pendingAvatarUrl = null;
      // Re-fetch the other screens' caches too — syncs the avatarUrl in the channel list.
      ref.invalidate(myChannelsProvider);
      ref.invalidate(_adminDetailProvider(widget.channelId));
    }
    setState(() => _isSaving = false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(success ? 'Settings saved' : 'Failed to save'),
          backgroundColor: success ? SnowColors.primary : SnowColors.error,
        ),
      );
      if (success) {
        ref.invalidate(myChannelsProvider);
        ref.invalidate(_adminDetailProvider(widget.channelId));
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Pending Members
  // ---------------------------------------------------------------------------

  Widget _buildPendingTile(dynamic member) {
    final user = member['user'] as Map<String, dynamic>? ?? {};
    final displayName = user['displayName'] as String? ?? '';
    final snowchatId = user['snowchatId'] as String? ?? '';
    final userId = member['userId'] as String? ?? '';

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: SnowColors.surface,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Text('  ', style: TextStyle(fontSize: 14)),
          SnowAvatar(
            snowId: snowchatId,
            size: 32,
            displayName: displayName,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              displayName.isNotEmpty ? displayName : snowchatId.substring(0, 12),
              style: const TextStyle(
                color: SnowColors.textPrimary,
                fontSize: 14,
              ),
            ),
          ),
          // Approve
          IconButton(
            onPressed: () => _handleApprove(userId),
            icon: const Icon(Icons.check_circle_rounded,
                color: SnowColors.primary, size: 28),
            tooltip: 'Approve',
          ),
          // Reject
          IconButton(
            onPressed: () => _handleReject(userId),
            icon: const Icon(Icons.cancel_rounded,
                color: SnowColors.error, size: 28),
            tooltip: 'Reject',
          ),
        ],
      ),
    );
  }

  Future<void> _handleApprove(String userId) async {
    debugPrint('[ChannelAdmin] Approving user=${logRef(userId)} '
        'channel=${logRef(widget.channelId)}');
    final success = await ref
        .read(channelActionsProvider)
        .approveApplication(widget.channelId, userId);
    debugPrint('[ChannelAdmin] Approve result: $success');
    if (success) {
      ref.invalidate(_adminDetailProvider(widget.channelId));
      ref.invalidate(myChannelsProvider);
    }
  }

  Future<void> _handleReject(String userId) async {
    final success = await ref
        .read(channelActionsProvider)
        .rejectApplication(widget.channelId, userId);
    if (success) {
      ref.invalidate(_adminDetailProvider(widget.channelId));
    }
  }

  // ---------------------------------------------------------------------------
  // Member Tiles
  // ---------------------------------------------------------------------------

  Widget _buildMemberTile(
    dynamic member, {
    String? creatorId,
    required bool isOwner,
  }) {
    final user = member['user'] as Map<String, dynamic>? ?? {};
    final displayName = user['displayName'] as String? ?? '';
    final snowchatId = user['snowchatId'] as String? ?? '';
    final userId = member['userId'] as String? ?? '';
    final role = member['role'] as String? ?? 'MEMBER';
    final isMemberOwner = userId == creatorId;
    final isMemberAdmin = role == 'ADMIN';
    final mySnowId = ref.read(currentSnowIdProvider);
    final isMe = snowchatId == mySnowId;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          // Role badge
          if (isMemberOwner)
            const Text('  ', style: TextStyle(fontSize: 14))
          else if (isMemberAdmin)
            const Text('  ', style: TextStyle(fontSize: 14))
          else
            const SizedBox(width: 22),
          SnowAvatar(
            snowId: snowchatId,
            size: 32,
            displayName: displayName,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayName.isNotEmpty
                      ? displayName
                      : snowchatId.substring(0, 12),
                  style: TextStyle(
                    color: SnowColors.textPrimary,
                    fontSize: 14,
                    fontWeight: isMemberOwner || isMemberAdmin
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
                Text(
                  isMemberOwner
                      ? 'Owner'
                      : isMemberAdmin
                          ? 'Admin'
                          : 'Member',
                  style: TextStyle(
                    color: isMemberOwner
                        ? Colors.amber
                        : isMemberAdmin
                            ? SnowColors.primary
                            : SnowColors.textTertiary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          // Action menu (not for self, not for owner)
          if (!isMe && !isMemberOwner)
            IconButton(
              onPressed: () => _showMemberActions(
                userId: userId,
                displayName: displayName,
                role: role,
                isOwner: isOwner,
              ),
              icon: const Icon(Icons.more_vert_rounded,
                  color: SnowColors.textTertiary, size: 20),
            ),
        ],
      ),
    );
  }

  void _showMemberActions({
    required String userId,
    required String displayName,
    required String role,
    required bool isOwner,
  }) {
    showModalBottomSheet(
      context: context,
      backgroundColor: SnowColors.surfaceVariant,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: SnowColors.textTertiary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(displayName,
                  style: const TextStyle(
                      color: SnowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 16)),
            ),
            const SizedBox(height: 8),
            const Divider(color: SnowColors.divider),

            // Make Admin / Remove Admin (Owner only)
            if (isOwner && role == 'MEMBER')
              ListTile(
                leading: const Icon(Icons.shield_rounded,
                    color: SnowColors.primary),
                title: const Text('Make Admin',
                    style: TextStyle(color: SnowColors.textPrimary)),
                onTap: () {
                  Navigator.pop(context);
                  _handleSetRole(userId, 'ADMIN');
                },
              ),
            if (isOwner && role == 'ADMIN')
              ListTile(
                leading: const Icon(Icons.shield_outlined,
                    color: SnowColors.textTertiary),
                title: const Text('Remove Admin',
                    style: TextStyle(color: SnowColors.textPrimary)),
                onTap: () {
                  Navigator.pop(context);
                  _handleSetRole(userId, 'MEMBER');
                },
              ),

            // Kick
            ListTile(
              leading:
                  const Icon(Icons.person_remove_rounded, color: Colors.orange),
              title: const Text('Kick',
                  style: TextStyle(color: SnowColors.textPrimary)),
              onTap: () {
                Navigator.pop(context);
                _handleKick(userId, displayName);
              },
            ),

            // Ban (Owner only)
            if (isOwner)
              ListTile(
                leading: const Icon(Icons.block_rounded,
                    color: SnowColors.error),
                title: const Text('Ban',
                    style: TextStyle(color: SnowColors.error)),
                onTap: () {
                  Navigator.pop(context);
                  _handleBan(userId, displayName);
                },
              ),

            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _handleSetRole(String userId, String role) async {
    final success = await ref
        .read(channelActionsProvider)
        .setRole(widget.channelId, userId, role);
    if (success) {
      ref.invalidate(_adminDetailProvider(widget.channelId));
      ref.invalidate(myChannelsProvider);
    }
  }

  Future<void> _handleKick(String userId, String displayName) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Kick Member',
            style: TextStyle(color: SnowColors.textPrimary)),
        content: Text('Remove $displayName from the community?',
            style: const TextStyle(color: SnowColors.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Kick', style: TextStyle(color: Colors.orange)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final success = await ref
          .read(channelActionsProvider)
          .kickMember(widget.channelId, userId);
      if (success) {
        ref.invalidate(_adminDetailProvider(widget.channelId));
        ref.invalidate(myChannelsProvider);
      }
    }
  }

  Future<void> _handleBan(String userId, String displayName) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Ban Member',
            style: TextStyle(color: SnowColors.textPrimary)),
        content: Text(
            'Ban $displayName from the community? They will not be able to rejoin.',
            style: const TextStyle(color: SnowColors.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Ban', style: TextStyle(color: SnowColors.error)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final success = await ref
          .read(channelActionsProvider)
          .banMember(widget.channelId, userId);
      if (success) {
        ref.invalidate(_adminDetailProvider(widget.channelId));
        ref.invalidate(myChannelsProvider);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Transfer Ownership
  // ---------------------------------------------------------------------------

  void _showTransferOwnershipPicker(List<dynamic> members, String? creatorId) {
    // Filter: non-owner accepted members only, ADMINs first
    final candidates = members.where((m) {
      final role = m['role'] as String?;
      return role != 'OWNER' && m['userId'] != creatorId;
    }).toList();

    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No members to transfer ownership to')),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: SnowColors.surface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Transfer Ownership',
                style: TextStyle(
                  color: SnowColors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Select a member to become the new owner. You will become an Admin.',
                style: TextStyle(color: SnowColors.textSecondary, fontSize: 14),
              ),
            ),
            const SizedBox(height: 8),
            ...candidates.map((m) {
              final displayName = m['user']?['displayName'] ??
                  m['user']?['snowchatId'] ??
                  'Unknown';
              final role = m['role'] as String? ?? 'MEMBER';
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: SnowColors.primary.withValues(alpha: 0.2),
                  child: Text(
                    (displayName as String).substring(0, 1).toUpperCase(),
                    style: const TextStyle(color: SnowColors.primary),
                  ),
                ),
                title: Text(displayName,
                    style: const TextStyle(color: SnowColors.textPrimary)),
                subtitle: Text(role,
                    style: const TextStyle(color: SnowColors.textTertiary, fontSize: 12)),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmTransferOwnership(
                    m['userId'] as String,
                    displayName,
                  );
                },
              );
            }),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmTransferOwnership(String userId, String displayName) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Transfer Ownership',
            style: TextStyle(color: SnowColors.textPrimary)),
        content: Text(
          'Transfer community ownership to $displayName? You will become an Admin.',
          style: const TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Transfer',
                style: TextStyle(color: Colors.amber)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      debugPrint('[ChannelAdmin] Transferring ownership to ${logRef(userId)} '
          'for channel ${logRef(widget.channelId)}');
      final success = await ref
          .read(channelActionsProvider)
          .transferOwnership(widget.channelId, userId);
      debugPrint('[ChannelAdmin] Transfer result: $success');
      if (mounted) {
        if (success) {
          ref.invalidate(_adminDetailProvider(widget.channelId));
          ref.invalidate(myChannelsProvider);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ownership transferred to $displayName')),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Transfer failed')),
          );
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Delete Channel
  // ---------------------------------------------------------------------------

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SnowColors.surface,
        title: const Text('Delete Community',
            style: TextStyle(color: SnowColors.textPrimary)),
        content: const Text(
          'This will permanently delete the community. This action cannot be undone.',
          style: TextStyle(color: SnowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete',
                style: TextStyle(color: SnowColors.error)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      setState(() => _isDeleting = true);
      final success = await ref
          .read(channelActionsProvider)
          .deleteChannel(widget.channelId);
      setState(() => _isDeleting = false);
      if (success && mounted) {
        ref.invalidate(myChannelsProvider);
        ref.read(conversationListProvider.notifier).refresh();
        context.pop();
      }
    }
  }
}
