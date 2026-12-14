import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/config/backend_config.dart';

class AppMedia {
  AppMedia._();
  static final instance = AppMedia._();

  final _client = http.Client();
  SupabaseClient get _authClient => Supabase.instance.client;
  static const _contentTypes = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'pdf': 'application/pdf',
    'mp4': 'video/mp4',
  };

  Uri _url(String action, String bucket, String path) =>
      BackendConfig.endpoint(['media', 'v1', action, bucket, ...path.split('/')]);

  Map<String, String> _sessionHeaders() {
    final session = _authClient.auth.currentSession;
    if (session == null) throw StateError('Silakan masuk terlebih dahulu.');
    return {'authorization': 'Bearer ${session.accessToken}'};
  }

  Future<void> upload(String bucket, String path, Uint8List bytes) async {
    final type = _contentTypes[path.split('.').last.toLowerCase()];
    if (type == null) throw StateError('Format berkas tidak didukung.');
    final response = await _client.put(
      _url('object', bucket, path),
      headers: {..._sessionHeaders(), 'content-type': type},
      body: bytes,
    ).timeout(const Duration(seconds: 25));
    if (response.statusCode != 201) throw StateError('Berkas gagal diunggah.');
  }

  String publicUrl(String bucket, String path) => _url('public', bucket, path).toString();

  Future<String> signedUrl(String bucket, String path) async {
    final response = await _client
        .get(_url('sign', bucket, path), headers: _sessionHeaders())
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 200 || response.statusCode == 404) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) {
        final url = Uri.tryParse(data['url']?.toString() ?? '');
        if (url != null && url.scheme == 'https' && url.host.isNotEmpty) {
          return url.toString();
        }
      } else if (data['code'] == 'LEGACY_MEDIA') {
        return _authClient.storage.from(bucket).createSignedUrl(path, 900);
      }
    }
    throw StateError('Berkas tidak dapat dibuka.');
  }

  Future<void> deleteProductImage(String path) async {
    final response = await _client
        .delete(_url('object', 'product-images', path), headers: _sessionHeaders())
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 204) throw StateError('Berkas belum dapat dihapus.');
  }
}
