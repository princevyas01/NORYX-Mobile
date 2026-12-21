import 'package:flutter/material.dart';

class RoutinesScreen extends StatelessWidget {
  const RoutinesScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Routines')), body: const Padding(padding: EdgeInsets.all(20), child: Text('Routine execution is not implemented in this milestone. No routine actions are saved or executed. This screen remains informational until a reviewed action graph, permissions model and confirmation policy are added.', style: TextStyle(height: 1.5))));
}
