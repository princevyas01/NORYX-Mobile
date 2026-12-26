import 'dart:async';

import 'package:flutter/material.dart';

import '../core/navigation/noryx_route_observer.dart';
import '../core/services/local_llm_service.dart';
import '../core/services/model_store.dart';
import '../core/services/noryx_voice_assistant_service.dart';
import '../core/services/runtime_journal.dart';
import '../core/storage/noryx_database.dart';
import '../core/theme/noryx_theme.dart';
import '../features/chat/chat_screen.dart';
import '../features/diagnostics/diagnostics_screen.dart';
import '../features/holo/wake_overlay_screen.dart';
import '../features/home/home_screen.dart';
import '../features/more/more_screen.dart';
import '../features/notes/notes_screen.dart';

final GlobalKey<NavigatorState> noryxNavigatorKey = GlobalKey<NavigatorState>();

class NoryxApp extends StatefulWidget {
  const NoryxApp({super.key});

  @override
  State<NoryxApp> createState() => _NoryxAppState();
}

class _NoryxAppState extends State<NoryxApp> {
  bool _initializing = true;
  String? _startupError;

  @override
  void initState() {
    super.initState();
    _initialize();
    // Single wake_events subscription lives inside NoryxVoiceAssistantService
    // so overlay_cancel & VoiceInteractionService triggers keep working even
    // when the Activity is detached or rebuilt.
    NoryxVoiceAssistantService.instance.ensureWakeEventListener(
      onOpenWakeOverlay: () {
        final voice = NoryxVoiceAssistantService.instance;
        final nav = noryxNavigatorKey.currentState;
        if (nav != null && !voice.overlayOpen.value) {
          voice.overlayOpen.value = true;
          nav.push(MaterialPageRoute(builder: (_) => const WakeOverlayScreen()));
        }
      },
    );
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _initialize() async {
    if (mounted) setState(() { _initializing = true; _startupError = null; });
    try {
      await RuntimeJournal.instance.initialize();
      await NoryxDatabase.instance.database;
    } catch (error) {
      _startupError = error.toString();
    }
    if (mounted) setState(() => _initializing = false);
    if (_startupError == null) {
      // Non-blocking first-launch copy & manifest registration of APK-bundled offline models.
      unawaited(BundledModelBootstrapper.ensureInstalledInBackground());
      unawaited(NoryxVoiceAssistantService.instance.loadKwsSensitivity());
      unawaited(NoryxVoiceAssistantService.instance.refreshDefaultAssistant());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: noryxNavigatorKey,
      title: 'NORYX',
      debugShowCheckedModeBanner: false,
      theme: NoryxTheme.light,
      navigatorObservers: [noryxRouteObserver],
      home: _initializing
          ? const _StartupScreen()
          : _startupError == null
              ? const NoryxShell()
              : _StartupFailureScreen(error: _startupError!, onRetry: _initialize),
    );
  }
}

class _StartupScreen extends StatelessWidget {
  const _StartupScreen();

  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.hub_rounded, size: 52, color: NoryxTheme.cyan),
              SizedBox(height: 18),
              Text('INITIALIZING NORYX', style: TextStyle(letterSpacing: 2, fontWeight: FontWeight.w700)),
              SizedBox(height: 18),
              SizedBox(width: 140, child: LinearProgressIndicator()),
            ],
          ),
        ),
      );
}

class _StartupFailureScreen extends StatelessWidget {
  const _StartupFailureScreen({required this.error, required this.onRetry});
  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.warning_amber_rounded, size: 48, color: Colors.orange),
                const SizedBox(height: 16),
                const Text('NORYX could not initialize local storage', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700), textAlign: TextAlign.center),
                const SizedBox(height: 10),
                SelectableText(error, textAlign: TextAlign.center),
                const SizedBox(height: 18),
                FilledButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Retry initialization')),
              ],
            ),
          ),
        ),
      );
}

class NoryxShell extends StatefulWidget {
  const NoryxShell({super.key});

  @override
  State<NoryxShell> createState() => _NoryxShellState();
}

class _NoryxShellState extends State<NoryxShell> with WidgetsBindingObserver {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (LocalLlmService.instance.hasActiveWork) {
      unawaited(LocalLlmService.instance.unload());
    }
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    unawaited(LocalLlmService.instance.unload());
    unawaited(NoryxVoiceAssistantService.instance.releaseIdleModels());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final inBg = state != AppLifecycleState.resumed;
    final voice = NoryxVoiceAssistantService.instance;
    voice.appInBackground = inBg;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Drop image caches to trim RSS under ColorOS Athena o-kill(40).
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      // Never kill ASR/LLM/TTS isolates mid-turn; the turn's finally block
      // sequentially sheds every heavy model immediately after replying.
      if (!voice.isBusyWithTurn) {
        if (LocalLlmService.instance.hasActiveWork) {
          unawaited(LocalLlmService.instance.unload());
        }
        unawaited(voice.releaseIdleModels());
      }
    }
  }
  final _pages = const [
    HomeScreen(),
    ChatScreen(),
    NotesScreen(),
    MoreScreen(),
    DiagnosticsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    const items = [
      (icon: Icons.hub_outlined, active: Icons.hub_rounded, label: 'Home'),
      (icon: Icons.graphic_eq_outlined, active: Icons.graphic_eq, label: 'Assistant'),
      (icon: Icons.sticky_note_2_outlined, active: Icons.sticky_note_2, label: 'Notes'),
      (icon: Icons.grid_view_outlined, active: Icons.grid_view_rounded, label: 'More'),
      (icon: Icons.monitor_heart_outlined, active: Icons.monitor_heart, label: 'Status'),
    ];
    return Scaffold(
      extendBody: true,
      body: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 78),
          child: Column(
            children: [
              ValueListenableBuilder<BundledModelSetupState>(
                valueListenable: BundledModelBootstrapper.state,
                builder: (_, setup, _) {
                  if (!setup.installing) return const SizedBox.shrink();
                  final pct = setup.progressFraction != null
                      ? ' ${(setup.progressFraction! * 100).toStringAsFixed(0)}%'
                      : '';
                  return Container(
                    width: double.infinity,
                    color: NoryxTheme.solarSoft,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Setting up offline models$pct${setup.currentModel.isNotEmpty ? " · ${setup.currentModel}" : ""}…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: NoryxTheme.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          value: setup.progressFraction,
                          minHeight: 2,
                        ),
                      ],
                    ),
                  );
                },
              ),
              Expanded(
                child: IndexedStack(
                  index: _index,
                  children: List<Widget>.generate(
                    _pages.length,
                    (i) => TickerMode(enabled: i == _index, child: _pages[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Container(
            height: 62,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.94),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: NoryxTheme.hairline),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.08),
                  blurRadius: 22,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: List.generate(items.length, (i) {
                final item = items[i];
                final selected = i == _index;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      setState(() => _index = i);
                      NoryxVoiceAssistantService.instance.homeTabSelected = (i == 0);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                      decoration: BoxDecoration(
                        color: selected ? NoryxTheme.solarSoft : Colors.transparent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            selected ? item.active : item.icon,
                            size: 20,
                            color: selected ? NoryxTheme.ink : NoryxTheme.inkTertiary,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            item.label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                              color: selected ? NoryxTheme.ink : NoryxTheme.inkTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}
