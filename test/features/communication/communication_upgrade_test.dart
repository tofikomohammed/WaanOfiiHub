import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waan_ofii_hub/core/errors/app_exception.dart';
import 'package:waan_ofii_hub/features/about/presentation/about_screen.dart';
import 'package:waan_ofii_hub/features/calls/models/call_session.dart';
import 'package:waan_ofii_hub/features/chat/data/chat_storage_service.dart';
import 'package:waan_ofii_hub/features/chat/models/chat_message.dart';
import 'package:waan_ofii_hub/features/chat/models/conversation.dart';
import 'package:waan_ofii_hub/features/chat/models/user_presence.dart';
import 'package:waan_ofii_hub/features/notifications/models/app_notification.dart';
import 'package:waan_ofii_hub/features/notifications/models/notification_preferences.dart';
import 'package:waan_ofii_hub/features/notifications/presentation/notifications_screen.dart';

void main() {
  group('Communication Upgrade Models & Services', () {
    test('ChatMessage parses reactions, receipts, pinned, and attachments', () {
      final msg = ChatMessage.fromJson({
        'id': 'm1',
        'conversation_id': 'c1',
        'sender_id': 'u1',
        'type': 'file',
        'body': 'report.pdf',
        'media_path': 'c1/u1/report.pdf',
        'media_mime': 'application/pdf',
        'media_size': 20480,
        'attachment_name': 'report.pdf',
        'pinned_at': '2026-12-09T12:00:00Z',
        'forwarded_from_id': 'm0',
        'created_at': '2026-12-09T11:55:00Z',
        'profiles': {'display_name': 'Amina'},
        'message_reactions': [
          {'message_id': 'm1', 'user_id': 'u2', 'emoji': '👍'},
        ],
        'message_receipts': [
          {
            'message_id': 'm1',
            'user_id': 'u2',
            'delivered_at': '2026-12-09T11:55:01Z',
            'read_at': '2026-12-09T11:56:00Z',
          },
        ],
      }, currentUserId: 'u1');

      expect(msg.senderName, equals('Amina'));
      expect(msg.isPinned, isTrue);
      expect(msg.isForwarded, isTrue);
      expect(msg.isRead, isTrue);
      expect(msg.reactions.length, equals(1));
      expect(msg.reactions.first.emoji, equals('👍'));
      expect(msg.attachmentName, equals('report.pdf'));
    });

    test('Conversation parses direct other_user, unreadCount, and role', () {
      final conv = Conversation.fromJson({
        'id': 'c1',
        'type': 'direct',
        'direct_user1': 'u1',
        'direct_user2': 'u2',
        'my_role': 'member',
        'unread_count': 4,
        'created_at': '2026-12-09T10:00:00Z',
        'other_user': {
          'display_name': 'Bilal Ahmed',
          'public_id': 'WOH-123456',
          'show_last_seen': true,
        },
      }, currentUserId: 'u1');

      expect(conv.title, equals('Bilal Ahmed'));
      expect(conv.otherUserId, equals('u2'));
      expect(conv.otherUserPublicId, equals('WOH-123456'));
      expect(conv.unreadCount, equals(4));
      expect(conv.isGroup, isFalse);
    });

    test('UserPresence and TypingUser honor server status and 6s expiry', () {
      final presence = UserPresence.fromJson({
        'user_id': 'u2',
        'is_online': true,
        'status': 'online',
        'show_last_seen': true,
      });
      expect(presence.isOnline, isTrue);

      final freshTyping = TypingUser(
        conversationId: 'c1',
        userId: 'u2',
        displayName: 'Hana',
        updatedAt: DateTime.now().toUtc(),
      );
      expect(freshTyping.isActive, isTrue);

      final staleTyping = TypingUser(
        conversationId: 'c1',
        userId: 'u2',
        displayName: 'Hana',
        updatedAt: DateTime.now().toUtc().subtract(const Duration(seconds: 15)),
      );
      expect(staleTyping.isActive, isFalse);
    });

    test('AppNotification & NotificationPreferences serialize cleanly', () {
      final notif = AppNotification.fromJson({
        'id': 'n1',
        'user_id': 'u1',
        'type': 'voice_call',
        'title': 'Incoming Voice Call',
        'body': 'Bilal is calling',
        'is_read': false,
        'created_at': '2026-12-09T12:00:00Z',
      });
      expect(notif.type, equals('voice_call'));
      expect(notif.isRead, isFalse);

      const prefs = NotificationPreferences(
        userId: 'u1',
        notifyContactOnline: true,
      );
      final json = prefs.toJson();
      expect(json['notify_contact_online'], isTrue);
      expect(json['notify_private_messages'], isTrue);
    });

    test('CallSession parses participants and sfuRoomId', () {
      final call = CallSession.fromJson({
        'id': 'call-1',
        'initiator_id': 'u1',
        'call_type': 'group',
        'title': 'Community Sync',
        'status': 'active',
        'sfu_room_id': 'woh-room-123',
        'started_at': '2026-12-09T12:00:00Z',
        'call_participants': [
          {
            'call_id': 'call-1',
            'user_id': 'u1',
            'role': 'host',
            'status': 'joined',
            'is_muted': false,
            'is_camera_on': true,
            'profiles': {'display_name': 'Tofiko'},
          },
        ],
      });

      expect(call.callType, equals('group'));
      expect(call.sfuRoomId, equals('woh-room-123'));
      expect(call.participants.length, equals(1));
      expect(call.participants.first.displayName, equals('Tofiko'));
    });

    test(
      'ChatStorageService rejects uninitialized client and classifies types',
      () async {
        final storage = ChatStorageService(null);
        expect(storage.classifyMessageType('application/pdf'), equals('file'));
        expect(storage.classifyMessageType('video/mp4'), equals('video'));
        expect(storage.classifyMessageType('image/png'), equals('image'));
        expect(storage.classifyMessageType('audio/mp4'), equals('audio'));

        expect(
          () => storage.uploadBytes(
            conversationId: 'c1',
            bytes: Uint8List(10),
            fileName: 'test.pdf',
          ),
          throwsA(isA<ConfigurationException>()),
        );
      },
    );

    testWidgets('AboutScreen renders platform capabilities', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
      expect(find.text('WAAN-OFIIHUB'), findsOneWidget);
      expect(find.text('Platform Capabilities'), findsOneWidget);
      expect(find.text('Voice, Video & Group Calls'), findsOneWidget);
    });

    testWidgets('NotificationsScreen renders filter chips and empty state', (
      tester,
    ) async {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: NotificationsScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Notifications Center'), findsOneWidget);
      expect(find.text('No Notifications'), findsOneWidget);
    });
  });
}
