// Minimal use of crossly_connect. Your server creates the ConnectSession
// (POST /v1/partner/sellers/:id/connect-sessions with your partner key) and hands its JSON to the app.
import 'dart:convert';

import 'package:crossly_connect/crossly_connect.dart';
import 'package:flutter/material.dart';

void main() => runApp(
      const MaterialApp(
        home: Scaffold(body: Center(child: Text('Push ConnectScreen(sessionJson: ...) with your server's session.'))),
      ),
    );

class ConnectScreen extends StatelessWidget {
  const ConnectScreen({super.key, required this.sessionJson});

  /// The ConnectSession JSON your server returned (bare or wrapped in `{ "data": ... }`).
  final String sessionJson;

  @override
  Widget build(BuildContext context) {
    final session = ConnectSession.fromJson(jsonDecode(sessionJson) as Map<String, dynamic>);
    return Scaffold(
      appBar: AppBar(title: const Text('Connect a marketplace')),
      body: CrosslyConnectView(
        session: session,
        onResult: (result) {
          switch (result) {
            case ConnectResultConnected():
              debugPrint('Connected');
            case ConnectResultBlocked(:final reason):
              debugPrint('Blocked: ${reason.wireName}');
            case ConnectResultOAuth():
              debugPrint('OAuth started');
          }
        },
        loadingBuilder: (context) => const Center(child: CircularProgressIndicator()),
        blockedBuilder: (context, reason) => Center(child: Text('Connect from your computer instead (${reason.wireName})')),
        controlsBuilder: (context, state) => TextButton(
          onPressed: state.confirmLoggedIn,
          child: const Text("I'm signed in"),
        ),
      ),
    );
  }
}
