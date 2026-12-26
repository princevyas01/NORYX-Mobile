import 'dart:math';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../../core/models/noryx_model_response.dart';
import '../../core/models/noryx_state.dart';
import '../../core/services/action_router.dart';
import '../../core/services/action_security_service.dart';
import '../../core/services/gemini_service.dart';
import '../../core/services/local_llm_service.dart';
import '../../core/services/local_runtime_preferences.dart';
import '../../core/services/noryx_intent_executor.dart';
import '../../core/services/noryx_tts_service.dart';
import '../../core/services/noryx_voice_assistant_service.dart';
import '../../core/theme/noryx_theme.dart';
import '../contacts/saved_contacts_screen.dart';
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
  late final _intentExecutor = NoryxIntentExecutor(router: _router);
  final _gemini = GeminiService();
  final _localLlm = LocalLlmService.instance;
  final _tts = NoryxTtsService.instance;
  final _voice = NoryxVoiceAssistantService.instance;
  final _messages = <({bool user, String text, String? badge})>[
    (
      user: false,
      text:
          'NORYX is ready. Tap the mic to speak, or type a command like "Open WhatsApp" or "Call Mummy" (add names in Quick Contacts first). Replies are spoken aloud offline.',
      badge: null,
    ),
  ];
  bool _busy = false;
  bool _listeningVoice = false;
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

  void _add(bool user, String text, {String? badge}) {
    if (!mounted) return;
    setState(() => _messages.add((user: user, text: text, badge: badge)));
  }

  static String? _formatIntentBadge(NoryxModelResponse parsed, NoryxExecutionResult executed) {
    if (!parsed.isStructured) return null;
    if (executed.isRefused) return 'Blocked safely';
    if (executed.intentOrAction == 'chat_local') return null;
    if (executed.requiresConfirmation) return 'Needs confirmation';
    return executed.intentOrAction.replaceAll('_', ' ');
  }

  Future<void> _speakReply(String text) async {
    if (!_tts.voiceRepliesEnabled.value) return;
    await _tts.speak(text);
  }

  Future<void> _talkTurn() async {
    if (_busy || _listeningVoice) return;
    var mic = await Permission.microphone.status;
    if (!mic.isGranted) mic = await Permission.microphone.request();
    var notif = await Permission.notification.status;
    if (!notif.isGranted) notif = await Permission.notification.request();
    if (!mic.isGranted || !notif.isGranted) {
      _add(false, 'Grant Microphone and Notification permissions first to speak commands.');
      return;
    }
    setState(() {
      _busy = true;
      _listeningVoice = true;
    });
    try {
      final outcome = await _voice.captureAndRunChatVoiceTurn();
      if (outcome.transcript.isNotEmpty) {
        _add(true, '🎤 ${outcome.transcript}');
      }
      _add(false, outcome.reply);
      final pending = outcome.callPrompt;
      if (pending != null && mounted) {
        await _confirmCall(
          pending.request,
          directCallEligible: pending.directCallEligible,
          preselected: pending.selected,
          confirmViaVoiceService: true,
        );
      }
    } catch (e) {
      _add(false, 'Voice command failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _listeningVoice = false;
        });
      }
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    _add(true, text);
    setState(() => _busy = true);
    try {
      final handsFreeQuickCall =
          await LocalRuntimePreferences.instance.readHandsFreeQuickCall();
      final result = await _router.execute(
        text,
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: handsFreeQuickCall,
      );
      if (result.requiresCallConfirmation && result.callConfirmation != null) {
        await _confirmCall(
          result.callConfirmation!,
          directCallEligible: result.directCallEligible,
        );
      } else if (!result.handled) {
        try {
          final selectedPath = await LocalRuntimePreferences.instance.readSelectedModelPath();
          if (selectedPath == null) {
            _add(false, result.message);
            await _speakReply(result.message);
          } else {
            if (_localLlm.activePath != selectedPath) {
              _add(false, 'Loading local model…');
              await _localLlm.load(selectedPath);
            }
            final assistantIndex = _messages.length;
            _add(false, 'Thinking…');
            if (_localLlm.isFinetunedStructuredModel) {
              // Structured finetuned model: never flash raw JSON or `thought`.
              final buffer = StringBuffer();
              final rawAnswer = await _localLlm.generate(
                text,
                maxTokensOverride: 160,
                onToken: (tok) {
                  buffer.write(tok);
                  final rawSoFar = buffer.toString();
                  if (!RegExp(r'"intent"\s*:\s*"chat_local"').hasMatch(rawSoFar)) {
                    return;
                  }
                  final partial = NoryxModelResponse.extractPartialReply(rawSoFar);
                  if (partial == null) return;
                  final cleanPartial = sanitizeSpokenReply(partial);
                  if (cleanPartial.isNotEmpty && mounted && assistantIndex < _messages.length) {
                    setState(() {
                      _messages[assistantIndex] = (
                        user: false,
                        text: cleanPartial,
                        badge: null,
                      );
                    });
                  }
                },
              );
              final parsed = NoryxModelResponse.parse(rawAnswer);
              final executed = await _intentExecutor.executeResponse(
                parsed,
                principal: ActionPrincipal.interactiveUi,
              );
              final badge = _formatIntentBadge(parsed, executed);
              final reply = executed.reply.isEmpty
                  ? 'The local model returned no text.'
                  : executed.reply;
              if (mounted && assistantIndex < _messages.length) {
                setState(() {
                  _messages[assistantIndex] = (
                    user: false,
                    text: reply,
                    badge: badge,
                  );
                });
              }
              if (executed.requiresCallConfirmation && executed.callConfirmation != null) {
                await _confirmCall(
                  executed.callConfirmation!,
                  directCallEligible: executed.directCallEligible,
                );
              } else {
                await _speakReply(reply);
              }
            } else {
              final buffer = StringBuffer();
              final spokenSoFar = StringBuffer();
              Future<void> ttsChain = Future<void>.value();
              void enqueueSpeech(String chunk, {bool force = false}) {
                if (!_tts.voiceRepliesEnabled.value) return;
                final clean = sanitizeSpokenReply(chunk);
                if (clean.isEmpty) return;
                if (!force && clean.length < 18) return;
                ttsChain = ttsChain.then((_) => _speakReply(clean)).catchError((_) {});
              }

              final answer = await _localLlm.generate(
                text,
                onToken: (tok) {
                  buffer.write(tok);
                  spokenSoFar.write(tok);
                  final currentText = sanitizeSpokenReply(buffer.toString());
                  if (mounted && assistantIndex < _messages.length) {
                    setState(() {
                      _messages[assistantIndex] = (
                        user: false,
                        text: currentText.isEmpty ? 'Thinking…' : currentText,
                        badge: null,
                      );
                    });
                  }
                  final pending = spokenSoFar.toString();
                  final match = RegExp(r'^(.+?[.!?\n])(?:\s+|$)', dotAll: true).firstMatch(pending);
                  if (match != null && match.group(1)!.trim().length >= 16) {
                    final sentence = match.group(1)!;
                    spokenSoFar
                      ..clear()
                      ..write(pending.substring(match.end));
                    enqueueSpeech(sentence);
                  }
                },
              );
              final cleanAnswer = sanitizeSpokenReply(answer);
              final reply = cleanAnswer.isEmpty ? 'The local model returned no text.' : cleanAnswer;
              if (mounted && assistantIndex < _messages.length) {
                setState(() => _messages[assistantIndex] = (user: false, text: reply, badge: null));
              }
              final tail = spokenSoFar.toString().trim();
              if (tail.isNotEmpty) enqueueSpeech(tail, force: true);
              await ttsChain;
            }
          }
        } catch (error) {
          final msg = 'Local inference failed. No automatic cloud fallback was attempted. Details: $error';
          _add(false, msg);
          await _speakReply('Local inference failed.');
        }
      } else {
        // Keep a warm LLM resident within its 90 s RAM-guarded idle TTL so
        // following an app launch or battery check with a question stays fast.
        _add(false, result.message);
        await _speakReply(result.message);
      }
    } catch (error) {
      _add(false, 'Action failed: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmCall(
    PendingCallConfirmation request, {
    bool directCallEligible = false,
    ContactMatch? preselected,
    bool confirmViaVoiceService = false,
  }) async {
    ContactMatch? selected = preselected;
    if (selected == null && request.contacts.length == 1) {
      selected = request.contacts.first;
    } else {
      selected ??= await showDialog<ContactMatch>(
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
      if (confirmViaVoiceService) {
        final msg = await _voice.resolvePendingCall(confirmed: false);
        if (mounted) _add(false, msg);
      } else {
        await _router.cancelCall(request, principal: ActionPrincipal.interactiveUi);
        if (mounted) _add(false, 'Call cancelled.');
      }
      return;
    }

    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(directCallEligible ? 'Call ${chosen.name}?' : 'Confirm call'),
        content: Text(
          directCallEligible
              ? 'Call ${chosen.name} (${chosen.number}) directly now?'
              : 'Target: ${chosen.name}\nNumber: ${chosen.number}\n\n'
                  'Grant Phone Calls permission in Quick Contacts to dial directly, '
                  'or tap below to open the Android dialer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.call, size: 18),
            label: Text(directCallEligible ? 'Call now' : 'Open dialer'),
          ),
        ],
      ),
    );
    if (!mounted) {
      if (confirmViaVoiceService) {
        await _voice.resolvePendingCall(confirmed: false);
      } else {
        await _router.cancelCall(request, principal: ActionPrincipal.interactiveUi);
      }
      return;
    }

    if (confirmViaVoiceService) {
      final msg = await _voice.resolvePendingCall(confirmed: approved == true);
      _add(false, msg);
      return;
    }

    final result = await _router.confirmCall(
      request: request,
      selected: chosen,
      principal: ActionPrincipal.interactiveUi,
      userConfirmed: approved == true,
      preferDirectCall: directCallEligible,
    );
    _voice.pendingCall.value = null;
    _add(false, result.message);
    await _speakReply(result.message);
  }

  Future<void> _askGemini() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);

    try {
      if (GeminiService.isPrivacyShutdownActive) {
        _add(
          false,
          'Gemini is completely shut down while continuous listening, calling, or app actions are active. Stop Hey NORYX listening first to send a manual text-only Gemini request.',
        );
        return;
      }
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
    Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 14, 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('COMMAND', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 3),
                ValueListenableBuilder<String>(
                  valueListenable: _tts.activeEngineLabel,
                  builder: (_, engine, _) => Text(
                    'Voice: $engine · Local first',
                    style: const TextStyle(color: NoryxTheme.muted, fontSize: 11),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Quick Contacts',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SavedContactsScreen()),
            ),
            icon: const Icon(Icons.contacts_outlined, color: NoryxTheme.ink),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: _tts.voiceRepliesEnabled,
            builder: (_, on, _) => IconButton(
              tooltip: on ? 'Voice replies ON' : 'Voice replies OFF',
              onPressed: () {
                _tts.voiceRepliesEnabled.value = !on;
                if (on) _tts.stop();
              },
              icon: Icon(
                on ? Icons.volume_up_outlined : Icons.volume_off_outlined,
                color: on ? NoryxTheme.success : NoryxTheme.inkTertiary,
              ),
            ),
          ),
        ],
      ),
    ),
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
            color: NoryxTheme.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _selectedModelName != null
                  ? NoryxTheme.success.withValues(alpha: 0.35)
                  : NoryxTheme.hairline,
            ),
          ),
          child: Row(
            children: [
              Icon(
                _selectedModelName != null ? Icons.check_circle_outline : Icons.download_outlined,
                size: 16,
                color: _selectedModelName != null ? NoryxTheme.success : NoryxTheme.ink,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _selectedModelName != null
                      ? (LocalLlmService.isFinetunedModelPath(_selectedModelName)
                          ? 'NORYX model connected: $_selectedModelName (structured · loads on demand)'
                          : 'Local LLM connected: $_selectedModelName (loads on demand)')
                      : 'No local LLM connected · Tap to download inside NORYX',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: NoryxTheme.inkSecondary),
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
      return Align(
        alignment: message.user ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .84),
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: message.user ? NoryxTheme.ink : NoryxTheme.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: message.user ? NoryxTheme.ink : NoryxTheme.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!message.user && message.badge != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  margin: const EdgeInsets.only(bottom: 6),
                  decoration: BoxDecoration(
                    color: message.badge == 'Blocked safely'
                        ? NoryxTheme.danger.withValues(alpha: 0.14)
                        : message.badge == 'Needs confirmation'
                            ? Colors.orange.withValues(alpha: 0.16)
                            : NoryxTheme.hairline,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    message.badge!,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: message.badge == 'Blocked safely'
                          ? NoryxTheme.danger
                          : message.badge == 'Needs confirmation'
                              ? Colors.orange.shade800
                              : NoryxTheme.inkSecondary,
                    ),
                  ),
                ),
              ],
              SelectableText(
                message.text,
                style: TextStyle(
                  height: 1.42,
                  color: message.user ? Colors.white : NoryxTheme.ink,
                ),
              ),
            ],
          ),
        ),
      );
    })),
    if (_busy) const LinearProgressIndicator(minHeight: 2),
    Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 14), child: Column(children: [
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              decoration: const InputDecoration(
                hintText: 'Try “Open WhatsApp” or “Call Mummy”…',
                prefixIcon: Icon(Icons.terminal),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            style: IconButton.styleFrom(
              backgroundColor: _listeningVoice ? NoryxTheme.danger : NoryxTheme.solarGold,
              foregroundColor: _listeningVoice ? Colors.white : NoryxTheme.ink,
              minimumSize: const Size(48, 48),
            ),
            tooltip: 'Speak command',
            onPressed: _busy ? null : _talkTurn,
            icon: Icon(_listeningVoice ? Icons.hearing : Icons.mic),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Row(children: [Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _askGemini, icon: const Icon(Icons.cloud_outlined), label: const Text('Ask Gemini'))), const SizedBox(width: 8), Expanded(child: FilledButton.icon(onPressed: _busy ? null : _send, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Run local')))]),
    ])),
  ]);
}
