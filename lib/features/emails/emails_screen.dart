import 'package:flutter/material.dart';

class EmailsScreen extends StatelessWidget {
  const EmailsScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Email integration')), body: const Padding(padding: EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(Icons.mail_lock_outlined, size: 38), SizedBox(height: 16), Text('Gmail is not connected', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)), SizedBox(height: 8), Text('Gemini API access does not grant inbox access. Gmail requires a separate Google OAuth flow and Gmail API scopes. That connector has not been implemented, so NORYX does not claim to read or send email.', style: TextStyle(height: 1.5))])));
}
