import 'package:flutter/material.dart';

import '../integrated/noryx_gmail_access_screen.dart';

class EmailsScreen extends StatelessWidget {
  const EmailsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Email integration')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.mail_lock_outlined, size: 38),
              const SizedBox(height: 16),
              const Text(
                'Gmail OAuth (M015)',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'Gemini API access does not grant inbox access. Gmail uses a '
                'separate Google Identity AuthorizationClient OAuth flow with '
                'minimal scopes (gmail.readonly / gmail.compose). Access tokens '
                'never cross into Dart and sending is only permitted through '
                'the M016 native confirmation route.',
                style: TextStyle(height: 1.5),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const NoryxGmailAccessScreen()),
                ),
                icon: const Icon(Icons.login),
                label: const Text('Open Gmail access manager'),
              ),
            ],
          ),
        ),
      );
}
