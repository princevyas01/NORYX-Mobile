import 'dart:math';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/models/noryx_state.dart';
import '../../core/services/action_router.dart';
import '../../core/services/action_security_service.dart';
import '../../core/services/gemini_service.dart';
import '../../core/services/local_llm_service.dart';
import '../../core/services/local_runtime_preferences.dart';
import '../../core/theme/noryx_theme.dart';
import '../models/models_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, this.initialCommand = ''});
  final String initialCommand;
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _router = ActionRouter();
  final _gemini = GeminiService();
  final _localLlm = LocalLlmService.instance;
  final _messages = <({bool user, String text})>[
    (user: false, text: 'NORYX is ready. Deterministic local phone actions work immediately. Download & connect a local GGUF in Model Manager for private text reasoning.'),
  ];
  bool _busy = false;
  String? _selectedModelName;

  @override
  void initState() {
    super.initState();
    _input.text = widget.initialCommand;
    LocalRuntimePreferences.instance.selectedModelPathListenable.addListener(_onSelectedModelChanged);
    _refreshSelectedModel();
  }

  void _onSelectedModelChanged() {
    final selected = LocalRuntimePreferences.instance.selectedModelPathListenable.value;
    if (!mounted) return;
    setState(() => _selectedModelName = selected == null ? null : p.basename(selected));
  }

  Future<void> _refreshSelectedModel() async {
    try {
      final selected = await LocalRuntimePreferences.instance.readSelectedModelPath();
      if (!mounted) return;
      setState(() => _selectedModelName = selected == null ? null : p.basename(selected));
    } catch (_) {}
  }

  @override
  void dispose() {
    LocalRuntimePreferences.instance.selectedModelPathListenable.removeListener(_onSelectedModelChanged);
    _input.dispose();
    _gemini.close();
    super.dispose();
  }

  void _add(bool user, String text) {
    if (!mounted) return;
    setState(() => _messages.add((user: user, text: text)));
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    _add(true, text);
    setState(() => _busy = true);
    try {
      final result = await _router.execute(text, principal: ActionPrincipal.interactiveUi);
      if (result.requiresCallConfirmation && result.callConfirmation != null) {
        await _confirmCall(result.callConfirmation!);
      } else if (!result.handled) {
        try {
          final selectedPath = await LocalRuntimePreferences.instance.readSelectedModelPath();
          if (selectedPath == null) {
            _add(false, result.message);
          } else {
            if (_localLlm.activePath != selectedPath) {
              _add(false, 'Loading your selected local model on demand. No network request will be made.');
              await _localLlm.load(selectedPath);
            }
            _add(false, 'Running local reasoning. Device-control tools are not exposed to the language model.');
            final answer = await _localLlm.generate(text);
            _add(false, answer.isEmpty ? 'The local model returned no text.' : answer);
          }
        } catch (error) {
          _add(false, 'Local inference failed. No automatic cloud fallback was attempted. Details: $error');
        }
      } else {
        if (_localLlm.isLoaded) await _localLlm.unload();
        _add(false, result.message);
      }
    } catch (error) {
      _add(false, 'Action failed: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmCall(PendingCallConfirmation request) async {
    ContactMatch? selected;
    if (request.contacts.length == 1) {
      selected = request.contacts.first;
    } else {
      selected = await showDialog<ContactMatch>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Choose contact'),
          content: SizedBox(
            width: 360,
            child: ListView(
              shrinkWrap: true,
              children: request.contacts
                  .map((contact) => ListTile(
                        title: Text(contact.name),
                        subtitle: Text(contact.number),
                        onTap: () => Navigator.pop(context, contact),
                      ))
                  .toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    }

    final chosen = selected;
    if (chosen == null || !mounted) {
      await _router.cancelCall(request, principal: ActionPrincipal.interactiveUi);
      if (mounted) _add(false, 'Call cancelled. No dialer was opened.');
      return;
    }

    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirm call'),
        content: Text(
          'Resolved target: ${chosen.name}\nNumber: ${chosen.number}\n\n'
          'Open the Android dialer for this exact number? NORYX will not place the call. '
          'This approval expires in two minutes and can be used once.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Open dialer'),
          ),
        ],
      ),
    );
    if (!mounted) {
      await _router.cancelCall(request, principal: ActionPrincipal.interactiveUi);
      return;
    }

    final result = await _router.confirmCall(
      request: request,
      selected: chosen,
      principal: ActionPrincipal.interactiveUi,
      userConfirmed: approved == true,
    );
    _add(false, result.message);
  }

  Future<void> _askGemini() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);

    try {
      final enabled = await _gemini.isEnabled();
      if (!mounted) return;
      if (!enabled) {
        _add(false, 'Gemini integration is disabled. Enable it in More → Gemini settings first. No network request was made.');
        return;
      }

      final hasKey = await _gemini.hasKey();
      if (!mounted) return;
      if (!hasKey) {
        _add(false, 'Gemini is not configured. Add your API key in More → Gemini. No network request was made.');
        return;
      }

      final selectedModel = await _gemini.selectedModel();
      if (!mounted) return;
      if (selectedModel.isEmpty) {
        _add(false, 'No Gemini model is selected. Validate the API key and choose a supported model in More → Gemini. No task data was sent.');
        return;
      }

      final localReason = _localLlm.isLoaded
          ? 'You explicitly selected Ask Gemini. NORYX will bypass local inference for this request and will not use Gemini as an automatic fallback.'
          : 'You explicitly selected Ask Gemini. No local GGUF model is currently loaded, so local text reasoning is unavailable. This is still an explicit cloud request, not automatic fallback.';
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Gemini cloud consent'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Task: Ask the selected Gemini model to respond to the text below.\nDestination: Google Gemini / $selectedModel\nWhy cloud: $localReason\nData sent: only the exact text shown below.'),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(12)),
                  child: SelectableText(text),
                ),
                const SizedBox(height: 12),
                Text('Only this request is approved. No future task inherits this consent. Any personal information in the text will be sent.', style: TextStyle(color: Colors.orange.shade200)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Do not send')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Approve this task')),
          ],
        ),
      );
      if (!mounted) return;
      if (approved != true) {
        _add(false, 'Gemini request cancelled. Nothing was sent.');
        return;
      }

      _input.clear();
      _add(true, '[Gemini request] $text');
      final response = await _gemini.generate(
        consent: CloudConsentGrant(
          taskId: '${DateTime.now().millisecondsSinceEpoch}_${Random.secure().nextInt(999999)}',
          exactText: text,
          reason: 'User explicitly selected Gemini. $localReason',
          approvedAt: DateTime.now(),
        ),
      );
      _add(false, '[Gemini] $response');
    } catch (error) {
      _add(false, 'Gemini failed: $error. No automatic fallback or retry was attempted.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(children: [
    Padding(padding: const EdgeInsets.fromLTRB(20, 18, 20, 8), child: Row(children: [const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('COMMAND', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)), SizedBox(height: 3), Text('Local actions first. No silent cloud fallback.', style: TextStyle(color: NoryxTheme.muted, fontSize: 12))])), Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.shield_outlined, color: NoryxTheme.cyan))])),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen()));
          await _refreshSelectedModel();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: NoryxTheme.surfaceAlt,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _selectedModelName != null
                  ? Colors.greenAccent.withValues(alpha: 0.35)
                  : NoryxTheme.cyan.withValues(alpha: 0.25),
            ),
          ),
          child: Row(
            children: [
              Icon(
                _selectedModelName != null ? Icons.check_circle_outline : Icons.download_outlined,
                size: 16,
                color: _selectedModelName != null ? Colors.greenAccent : NoryxTheme.cyan,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _selectedModelName != null
                      ? 'Local LLM connected: $_selectedModelName (loads on demand)'
                      : 'No local LLM connected · Tap to download inside NORYX',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ),
              const Icon(Icons.chevron_right, size: 16, color: NoryxTheme.muted),
            ],
          ),
        ),
      ),
    ),
    const SizedBox(height: 6),
    Expanded(child: ListView.builder(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10), itemCount: _messages.length, itemBuilder: (context, index) {
      final message = _messages[index];
      return Align(alignment: message.user ? Alignment.centerRight : Alignment.centerLeft, child: Container(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .86), margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: message.user ? const Color(0xFF17384A) : NoryxTheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: message.user ? NoryxTheme.cyan.withValues(alpha: .2) : Colors.white.withValues(alpha: .05))), child: SelectableText(message.text, style: const TextStyle(height: 1.4))));
    })),
    if (_busy) const LinearProgressIndicator(minHeight: 2),
    Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 14), child: Column(children: [
      TextField(controller: _input, minLines: 1, maxLines: 4, textInputAction: TextInputAction.send, onSubmitted: (_) => _send(), decoration: const InputDecoration(hintText: 'Try “Open WhatsApp” or “Call Dad”…', prefixIcon: Icon(Icons.terminal),)),
      const SizedBox(height: 8),
      Row(children: [Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _askGemini, icon: const Icon(Icons.cloud_outlined), label: const Text('Ask Gemini'))), const SizedBox(width: 8), Expanded(child: FilledButton.icon(onPressed: _busy ? null : _send, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Run local')))]),
    ])),
  ]);
}
