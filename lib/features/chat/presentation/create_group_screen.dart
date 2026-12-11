import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/errors/error_handler.dart';
import '../../profile/data/profile_repository.dart';
import '../../rbac/data/rbac_repository.dart';
import '../data/chat_repository.dart';

class CreateGroupScreen extends ConsumerStatefulWidget {
  const CreateGroupScreen({super.key});

  @override
  ConsumerState<CreateGroupScreen> createState() => _CreateGroupScreenState();
}

class _CreateGroupScreenState extends ConsumerState<CreateGroupScreen> {
  final _titleController = TextEditingController();
  final _descController = TextEditingController();
  final Set<String> _selectedMemberIds = {};
  XFile? _avatarFile;
  bool _isCommunity = false;
  bool _isAnnouncementOnly = false;
  bool _isLoading = false;

  @override
  void dispose() {
    _titleController.dispose();
    _descController.dispose();
    super.dispose();
  }

  Future<void> _handleCreate() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a group name.')),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final convId = await ref
          .read(chatRepositoryProvider)
          .createGroup(
            title: title,
            description: _descController.text.trim().isEmpty
                ? null
                : _descController.text.trim(),
            memberIds: _selectedMemberIds.toList(),
            avatarFile: _avatarFile,
            isCommunity: _isCommunity,
            isAnnouncementOnly: _isAnnouncementOnly,
          );
      ref.invalidate(conversationsListProvider);
      if (mounted) {
        context.pop();
        if (convId != null) {
          unawaited(context.push('/chat/$convId'));
        }
      }
    } catch (e) {
      if (mounted) ErrorHandler.showSnackBar(context, e);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canManageCommunity = ref.can('community.manage');
    final usersAsync = ref.watch(allUsersProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('New Group / Channel'),
        actions: [
          FilledButton(
            onPressed: _isLoading ? null : _handleCreate,
            child: _isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text('Create'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16.0),
        children: [
          Center(
            child: InkWell(
              onTap: () async {
                final picked = await ImagePicker().pickImage(
                  source: ImageSource.gallery,
                );
                if (picked != null) setState(() => _avatarFile = picked);
              },
              borderRadius: BorderRadius.circular(40),
              child: CircleAvatar(
                radius: 38,
                backgroundColor: theme.colorScheme.primaryContainer,
                child: Icon(
                  _avatarFile != null
                      ? Icons.check_circle_rounded
                      : Icons.add_a_photo_outlined,
                  size: 30,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Center(
            child: Text(
              _avatarFile != null
                  ? 'Selected photo: ${_avatarFile!.name}'
                  : 'Tap to set group photo (optional)',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _titleController,
            decoration: const InputDecoration(
              labelText: 'Group Name',
              prefixIcon: Icon(Icons.group_outlined),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _descController,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Group Description (optional)',
              prefixIcon: Icon(Icons.description_outlined),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            title: const Text('Admins-Only Announcements'),
            subtitle: const Text('Only group admins/owner can send messages'),
            value: _isAnnouncementOnly,
            onChanged: (val) => setState(() => _isAnnouncementOnly = val),
          ),
          if (canManageCommunity)
            SwitchListTile(
              title: const Text('Public Community Channel'),
              subtitle: const Text(
                'Open community channel discoverable by all members',
              ),
              value: _isCommunity,
              onChanged: (val) => setState(() => _isCommunity = val),
            ),
          const Divider(height: 24),
          Text(
            'Add Members (${_selectedMemberIds.length} selected)',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          usersAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Text('Error loading users: $e'),
            data: (users) {
              if (users.isEmpty) {
                return const Text('No other registered users available.');
              }
              return Column(
                children: users.map((u) {
                  final checked = _selectedMemberIds.contains(u.id);
                  return CheckboxListTile(
                    value: checked,
                    title: Text(u.displayName),
                    subtitle: Text(u.publicId),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _selectedMemberIds.add(u.id);
                      } else {
                        _selectedMemberIds.remove(u.id);
                      }
                    }),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}
