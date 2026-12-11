import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthException;

import '../../../core/config/supabase_config.dart';
import '../../../core/errors/app_exception.dart';

class UploadedChatMedia {
  final String storagePath;
  final String mimeType;
  final int sizeBytes;
  final String fileName;
  final String signedUrl;

  const UploadedChatMedia({
    required this.storagePath,
    required this.mimeType,
    required this.sizeBytes,
    required this.fileName,
    required this.signedUrl,
  });
}

/// Handles uploading, validating, and generating authorized URLs for chat media
/// inside the private `chat-media` Supabase Storage bucket.
class ChatStorageService {
  final SupabaseClient? _client;

  ChatStorageService(this._client);

  static const int maxFileSizeBytes = 25 * 1024 * 1024; // 25 MB
  static const int maxImageSizeBytes = 10 * 1024 * 1024; // 10 MB

  static const Map<String, String> allowedExtensions = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'gif': 'image/gif',
    'm4a': 'audio/mp4',
    'aac': 'audio/aac',
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'ogg': 'audio/ogg',
    'webm': 'audio/webm',
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'pdf': 'application/pdf',
    'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'txt': 'text/plain',
    'csv': 'text/csv',
    'zip': 'application/zip',
  };

  final Map<String, String> _signedUrlCache = {};

  String inferMimeType(
    String fileName, {
    String fallback = 'application/octet-stream',
  }) {
    final ext = fileName.contains('.')
        ? fileName.split('.').last.toLowerCase()
        : '';
    return allowedExtensions[ext] ?? fallback;
  }

  String classifyMessageType(String mimeType) {
    if (mimeType.startsWith('image/')) return 'image';
    if (mimeType.startsWith('audio/')) return 'audio';
    if (mimeType.startsWith('video/')) return 'video';
    return 'file';
  }

  String _sanitizeFilename(String name) {
    return name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  }

  Future<Uint8List> _maybeCompressImage(Uint8List bytes, String ext) async {
    if (kIsWeb) return bytes;
    if (!['jpg', 'jpeg', 'png', 'webp'].contains(ext)) return bytes;
    try {
      final compressed = await FlutterImageCompress.compressWithList(
        bytes,
        minWidth: 1280,
        minHeight: 1280,
        quality: 80,
      );
      return compressed.isNotEmpty && compressed.length < bytes.length
          ? compressed
          : bytes;
    } catch (_) {
      return bytes;
    }
  }

  Future<UploadedChatMedia> uploadBytes({
    required String conversationId,
    required Uint8List bytes,
    required String fileName,
    String? mimeType,
    void Function(double progress)? onProgress,
  }) async {
    if (_client == null) {
      throw const ConfigurationException('Supabase is not initialized.');
    }
    final uid = _client.auth.currentUser?.id;
    if (uid == null) {
      throw const AuthException('Please sign in to share files.');
    }

    final cleanName = _sanitizeFilename(fileName);
    final ext = cleanName.contains('.')
        ? cleanName.split('.').last.toLowerCase()
        : '';
    final resolvedMime = mimeType ?? inferMimeType(cleanName);

    if (!allowedExtensions.containsKey(ext) &&
        !allowedExtensions.containsValue(resolvedMime)) {
      throw ValidationException(
        'File type ".$ext" is not permitted. Allowed: images, audio, video, PDF, Office docs, TXT/CSV/ZIP.',
      );
    }

    onProgress?.call(0.15);
    final processedBytes = await _maybeCompressImage(bytes, ext);

    final limit = resolvedMime.startsWith('image/')
        ? maxImageSizeBytes
        : maxFileSizeBytes;
    if (processedBytes.length > limit) {
      final mb = (limit / (1024 * 1024)).toStringAsFixed(0);
      throw ValidationException('File exceeds maximum allowed size of $mb MB.');
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final storagePath = '$conversationId/$uid/${timestamp}_$cleanName';

    onProgress?.call(0.5);
    await _client.storage
        .from('chat-media')
        .uploadBinary(
          storagePath,
          processedBytes,
          fileOptions: FileOptions(contentType: resolvedMime, upsert: false),
        );

    onProgress?.call(0.85);
    final signedUrl = await getSignedUrl(storagePath);
    onProgress?.call(1.0);

    return UploadedChatMedia(
      storagePath: storagePath,
      mimeType: resolvedMime,
      sizeBytes: processedBytes.length,
      fileName: fileName,
      signedUrl: signedUrl,
    );
  }

  Future<UploadedChatMedia> uploadXFile({
    required String conversationId,
    required XFile file,
    void Function(double progress)? onProgress,
  }) async {
    final bytes = await file.readAsBytes();
    final name = file.name.isNotEmpty
        ? file.name
        : 'upload_${DateTime.now().millisecondsSinceEpoch}.jpg';
    return uploadBytes(
      conversationId: conversationId,
      bytes: bytes,
      fileName: name,
      mimeType: file.mimeType,
      onProgress: onProgress,
    );
  }

  /// Reads recorded audio from either a native file path or a Web `blob:` URL.
  Future<UploadedChatMedia> uploadRecordedVoice({
    required String conversationId,
    required String recordedPathOrBlob,
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.1);
    late Uint8List bytes;
    String fileName = 'voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
    String mime = 'audio/mp4';

    if (kIsWeb ||
        recordedPathOrBlob.startsWith('blob:') ||
        recordedPathOrBlob.startsWith('http')) {
      final resp = await http.get(Uri.parse(recordedPathOrBlob));
      if (resp.statusCode != 200) {
        throw const UnknownException('Unable to read recorded audio data.');
      }
      bytes = resp.bodyBytes;
      final headerMime = resp.headers['content-type'];
      if (headerMime != null && headerMime.contains('webm')) {
        mime = 'audio/webm';
        fileName = 'voice_${DateTime.now().millisecondsSinceEpoch}.webm';
      } else if (headerMime != null && headerMime.contains('ogg')) {
        mime = 'audio/ogg';
        fileName = 'voice_${DateTime.now().millisecondsSinceEpoch}.ogg';
      }
    } else {
      bytes = await XFile(recordedPathOrBlob).readAsBytes();
      if (recordedPathOrBlob.toLowerCase().endsWith('.wav')) {
        mime = 'audio/wav';
        fileName = 'voice_${DateTime.now().millisecondsSinceEpoch}.wav';
      }
    }

    return uploadBytes(
      conversationId: conversationId,
      bytes: bytes,
      fileName: fileName,
      mimeType: mime,
      onProgress: onProgress,
    );
  }

  Future<String> uploadGroupAvatar({
    required String conversationId,
    required XFile file,
  }) async {
    if (_client == null) throw const ConfigurationException('Not configured');
    final bytes = await file.readAsBytes();
    final ext = file.name.contains('.')
        ? file.name.split('.').last.toLowerCase()
        : 'jpg';
    final processed = await _maybeCompressImage(bytes, ext);
    final path =
        'group-avatars/$conversationId/avatar_${DateTime.now().millisecondsSinceEpoch}.$ext';

    await _client.storage
        .from('chat-media')
        .uploadBinary(
          path,
          processed,
          fileOptions: FileOptions(
            contentType: inferMimeType(file.name),
            upsert: true,
          ),
        );
    return await getSignedUrl(path);
  }

  Future<String> getSignedUrl(String pathOrUrl) async {
    if (pathOrUrl.startsWith('http://') || pathOrUrl.startsWith('https://')) {
      return pathOrUrl;
    }
    if (_signedUrlCache.containsKey(pathOrUrl)) {
      return _signedUrlCache[pathOrUrl]!;
    }
    if (_client == null) return pathOrUrl;
    try {
      final url = await _client.storage
          .from('chat-media')
          .createSignedUrl(pathOrUrl, 60 * 60 * 12);
      _signedUrlCache[pathOrUrl] = url;
      return url;
    } catch (_) {
      return pathOrUrl;
    }
  }
}

final chatStorageServiceProvider = Provider<ChatStorageService>((ref) {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  return ChatStorageService(client);
});
