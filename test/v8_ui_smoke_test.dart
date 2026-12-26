import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/navigation/noryx_route_observer.dart';
import 'package:noryx_mobile/features/holo/noryx_holo_controller.dart';
import 'package:noryx_mobile/features/holo/noryx_holo_entity.dart';
import 'package:noryx_mobile/features/models/models_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('ModelsScreen renders immediately without spinning forever on bad base-64 storage', (tester) async {
    const secureChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    const nativeChannel = MethodChannel('com.noryx.mobile/native');

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(secureChannel, (call) async {
      if (call.method == 'read') {
        throw PlatformException(
          code: 'Exception encountered',
          message: 'java.lang.IllegalArgumentException: bad base-64',
        );
      }
      return null;
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'getDeviceInfo') {
        return <String, Object?>{
          'model': 'RMX3853',
          'manufacturer': 'realme',
          'androidVersion': '16',
          'socModel': 'SM7675',
          'cpuCores': 8,
          'apiLevel': 36,
          'supportedAbis': ['arm64-v8a'],
          'totalRamBytes': 7 * 1024 * 1024 * 1024,
          'availableRamBytes': 4 * 1024 * 1024 * 1024,
          'lowMemory': false,
          'memoryThresholdBytes': 512 * 1024 * 1024,
          'is64BitProcess': true,
          'freeStorageBytes': 50 * 1024 * 1024 * 1024,
          'batteryPercent': 80,
          'thermalStatus': 'none',
          'glEsVersion': '3.2',
          'vulkanHardwareLevel': 1,
          'vulkanCompute': true,
        };
      }
      if (call.method == 'getBundledModelsStatus' || call.method == 'installBundledModels') {
        return <String, Object?>{
          'bundleVersion': '2026-12-26.3',
          'installed': false,
          'installing': false,
          'progressBytes': 0,
          'totalBytes': 1039523128,
          'currentModel': '',
          'error': null,
          'modelCount': 7,
          'manifestPath': null,
        };
      }
      return null;
    });

    tester.view.physicalSize = const Size(412, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(secureChannel, null);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, null);
    });

    await tester.pumpWidget(const MaterialApp(home: ModelsScreen()));
    // First frame MUST already show the real Model manager content, not a blocking full-screen spinner.
    expect(find.text('CONNECTED MODELS'), findsOneWidget);
    expect(find.text('LOCAL LANGUAGE MODEL (LLM)'), findsOneWidget);
    expect(find.text('NORYX Qwen2.5 0.5B Finetuned (SFT+DPO, Q4_K_M)'), findsOneWidget);
    expect(find.textContaining('Download'), findsNothing);
    expect(find.textContaining('Hugging Face'), findsNothing);
    expect(find.textContaining('huggingface'), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Recovered unreadable local preference'), findsOneWidget);
  });

  testWidgets('GPU NoryxHoloEntity paints cleanly and pauses when TickerMode disabled', (tester) async {
    final state = ValueNotifier<AssistantHoloState>(AssistantHoloState.idle);
    final energy = ValueNotifier<double>(0.25);

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [noryxRouteObserver],
        home: Scaffold(
          body: TickerMode(
            enabled: true,
            child: NoryxHoloEntity(
              size: 220,
              stateListenable: state,
              energyListenable: energy,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 32));
    state.value = AssistantHoloState.speaking;
    energy.value = 0.8;
    await tester.pump(const Duration(milliseconds: 32));

    // Switch TickerMode off (simulating switching IndexedStack tab away from Home).
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [noryxRouteObserver],
        home: Scaffold(
          body: TickerMode(
            enabled: false,
            child: NoryxHoloEntity(
              size: 220,
              stateListenable: state,
              energyListenable: energy,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NoryxHoloEntity), findsOneWidget);
    state.dispose();
    energy.dispose();
  });
}
