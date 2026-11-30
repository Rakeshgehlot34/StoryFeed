import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../../core/errors/app_exception.dart';
import 'youtube_credentials_store.dart';

/// Pure Dart PKCE Google OAuth 2.0 loopback flow for YouTube Data API v3.
/// Uses an Android MethodChannel to launch the system browser without third-party plugins.
class YouTubeOAuthService {
  static const String uploadScope =
      'https://www.googleapis.com/auth/youtube.upload';
  static const String manageScope = 'https://www.googleapis.com/auth/youtube';

  static const MethodChannel _browserChannel = MethodChannel(
    'com.shortssplitter.shorts_splitter/browser',
  );

  final YouTubeCredentialsStore store;
  final String authEndpoint;
  final String tokenEndpoint;
  final String apiBaseUrl;
  final Future<void> Function(String url)? openUrlOverride;

  const YouTubeOAuthService({
    required this.store,
    this.authEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth',
    this.tokenEndpoint = 'https://oauth2.googleapis.com/token',
    this.apiBaseUrl = 'https://www.googleapis.com/youtube/v3',
    this.openUrlOverride,
  });

  /// Executes PKCE OAuth authorization over a temporary localhost HTTP callback.
  Future<YouTubeTokenRecord> connectChannel({
    required String clientId,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw const YouTubePublishException(
        'Enter your Google OAuth Android/Desktop Client ID before connecting.',
      );
    }
    await store.saveClientId(trimmedId);

    final verifier = _randomUrlSafe(48);
    final challenge = base64UrlEncode(
      sha256.convert(utf8.encode(verifier)).bytes,
    ).replaceAll('=', '');
    final stateToken = _randomUrlSafe(24);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/oauth2callback';

    final authUri = Uri.parse(authEndpoint).replace(
      queryParameters: {
        'client_id': trimmedId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': '$uploadScope $manageScope',
        'access_type': 'offline',
        'prompt': 'consent',
        'state': stateToken,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
      },
    );

    final codeCompleter = Completer<String>();
    final sub = server.listen((req) async {
      if (req.uri.path != '/oauth2callback') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final err = req.uri.queryParameters['error'];
      final code = req.uri.queryParameters['code'];
      final retState = req.uri.queryParameters['state'];
      req.response.headers.contentType = ContentType.html;

      if (err != null && err.isNotEmpty) {
        await _finishHttp(
          req,
          HttpStatus.badRequest,
          'Authorization Failed: $err',
        );
        if (!codeCompleter.isCompleted) {
          codeCompleter.completeError(
            YouTubePublishException('YouTube sign-in failed: $err'),
          );
        }
        return;
      }
      if (retState != stateToken || code == null || code.isEmpty) {
        await _finishHttp(req, HttpStatus.badRequest, 'Invalid OAuth State.');
        if (!codeCompleter.isCompleted) {
          codeCompleter.completeError(
            const YouTubePublishException('OAuth state verification failed.'),
          );
        }
        return;
      }
      await _finishHttp(
        req,
        HttpStatus.ok,
        'YouTube Connected! Return to ShortsSplitter to schedule your Shorts.',
      );
      if (!codeCompleter.isCompleted) codeCompleter.complete(code);
    });

    try {
      await _launchUrl(authUri.toString());
      final code = await codeCompleter.future.timeout(
        timeout,
        onTimeout: () => throw const YouTubePublishException(
          'Timed out waiting for Google sign-in approval.',
        ),
      );
      return await _exchangeCodeForTokens(
        clientId: trimmedId,
        code: code,
        redirectUri: redirectUri,
        codeVerifier: verifier,
      );
    } finally {
      await sub.cancel();
      await server.close(force: true);
    }
  }

  /// Returns a valid OAuth bearer access token, automatically refreshing if expired.
  Future<String> ensureValidAccessToken() async {
    final current = await store.readTokens();
    if (current == null || current.accessToken.isEmpty) {
      throw const YouTubePublishException(
        'YouTube channel is not connected yet.',
      );
    }
    if (!current.isExpired) return current.accessToken;
    if (current.refreshToken.isEmpty) {
      throw const YouTubePublishException(
        'Session expired and no refresh token is stored. Reconnect YouTube.',
      );
    }

    final refreshed = await _postForm(tokenEndpoint, {
      'client_id': current.clientId,
      'refresh_token': current.refreshToken,
      'grant_type': 'refresh_token',
    });
    final newAccess = refreshed['access_token'] as String? ?? '';
    if (newAccess.isEmpty) {
      throw const YouTubePublishException(
        'Failed to refresh YouTube OAuth token. Reconnect YouTube.',
      );
    }
    final expiresIn = (refreshed['expires_in'] as num?)?.toInt() ?? 3600;
    final nextRec = YouTubeTokenRecord(
      clientId: current.clientId,
      accessToken: newAccess,
      refreshToken: current.refreshToken,
      expiresAtEpochSec:
          (DateTime.now().millisecondsSinceEpoch ~/ 1000) + expiresIn - 60,
      channelId: current.channelId,
      channelTitle: current.channelTitle,
      connectedAt: current.connectedAt,
    );
    await store.saveTokens(nextRec);
    return newAccess;
  }

  Future<YouTubeTokenRecord> _exchangeCodeForTokens({
    required String clientId,
    required String code,
    required String redirectUri,
    required String codeVerifier,
  }) async {
    final tok = await _postForm(tokenEndpoint, {
      'code': code,
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'grant_type': 'authorization_code',
      'code_verifier': codeVerifier,
    });
    final accessToken = tok['access_token'] as String? ?? '';
    if (accessToken.isEmpty) {
      throw const YouTubePublishException(
        'Google OAuth returned empty access token.',
      );
    }
    final expiresIn = (tok['expires_in'] as num?)?.toInt() ?? 3600;
    final channel = await _fetchMyChannel(accessToken);

    final record = YouTubeTokenRecord(
      clientId: clientId,
      accessToken: accessToken,
      refreshToken: tok['refresh_token'] as String? ?? '',
      expiresAtEpochSec:
          (DateTime.now().millisecondsSinceEpoch ~/ 1000) + expiresIn - 60,
      channelId: channel.channelId,
      channelTitle: channel.channelTitle,
      connectedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await store.saveTokens(record);
    return record;
  }

  Future<({String channelId, String channelTitle})> _fetchMyChannel(
    String accessToken,
  ) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(
        Uri.parse('$apiBaseUrl/channels?part=snippet&mine=true'),
      );
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(body);
        if (decoded is Map) {
          final items = decoded['items'];
          if (items is List && items.isNotEmpty && items.first is Map) {
            final first = Map<String, Object?>.from(items.first as Map);
            final snip = first['snippet'] is Map
                ? Map<String, Object?>.from(first['snippet'] as Map)
                : const <String, Object?>{};
            return (
              channelId: first['id'] as String? ?? '',
              channelTitle:
                  snip['title'] as String? ?? 'Connected YouTube Channel',
            );
          }
        }
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return (channelId: '', channelTitle: 'Connected YouTube Channel');
  }

  Future<void> _launchUrl(String url) async {
    if (openUrlOverride != null) {
      await openUrlOverride!(url);
      return;
    }
    await _browserChannel.invokeMethod<bool>('openExternalUrl', {'url': url});
  }

  Future<Map<String, Object?>> _postForm(
    String url,
    Map<String, String> fields,
  ) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      final encoded = Uri(queryParameters: fields).query;
      req.write(encoded);
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (res.statusCode >= 200 && res.statusCode < 300 && decoded is Map) {
        return Map<String, Object?>.from(decoded);
      }
      throw YouTubePublishException(
        'OAuth token request failed: $body',
        statusCode: res.statusCode,
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _finishHttp(
    HttpRequest req,
    int status,
    String msg,
  ) async {
    req.response.statusCode = status;
    req.response.write(
      '<html><body style="font-family:sans-serif;text-align:center;padding:32px">'
      '<h2>$msg</h2></body></html>',
    );
    await req.response.close();
  }

  static String _randomUrlSafe(int length) {
    final rng = Random.secure();
    final bytes = List<int>.generate(length, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }
}
