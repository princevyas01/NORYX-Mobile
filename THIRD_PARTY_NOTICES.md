# Third-party notices and license review

This file records the direct dependencies declared in `pubspec.yaml` and the AndroidX dependency declared in Gradle. The resolved transitive dependency graph is not available yet because `flutter pub get` could not be run. Before distribution, generate and inspect `pubspec.lock`, review every transitive package license, and include the full required notices/licenses.

| Dependency | Declared version constraint | License metadata reviewed | Notes |
|---|---:|---|---|
| Flutter SDK | SDK | Flutter SDK license | Supplied by the installed Flutter SDK |
| `sqflite` | `^2.4.8` | BSD-2-Clause | SQLite persistence |
| `path` | `^1.9.1` | BSD-3-Clause | Path handling |
| `path_provider` | `^2.1.5` | BSD-3-Clause | App-private directories |
| `flutter_secure_storage` | `^11.2.0` | BSD-3-Clause | Secure key storage; Android crypto configuration is plugin-managed |
| `http` | `^1.6.0` | BSD-3-Clause | HTTPS Gemini requests |
| `crypto` | `^3.0.7` | BSD-3-Clause | SHA-256 model integrity |
| `file_picker` | `^10.3.10` | MIT | User-selected file import |
| `permission_handler` | `^13.1.1` | MIT | Runtime permission status/request |
| `llama_flutter_android` | `0.2.6` (exact pin) | MIT | Provisional Android GGUF bridge; pub.dev marks uploader unverified. Its 0.2.6 changelog states `GGML_VULKAN` is compiled into the native `.so` and adds `detectGpu()`. This is not independent artifact or handset verification; keep CPU-only until the exact resolved `.aar`/`.so` is inspected and device-tested |
| `sherpa_onnx` | `2.0.4` (exact pin) | Apache-2.0 | Offline speech/KWS native runtime. Pub.dev lists Android ARM64 and ARM32 support, but uploader is marked unverified; inspect exact resolved source, AAR and ABI native libraries after Pub resolution. This source only wires CPU KWS diagnostic; it does not bundle models. |
| `flutter_lints` | `^6.0.0` | Verify after dependency resolution | Development-only analysis rules |
| AndroidX Core KTX | `1.15.0` | Apache-2.0 | Native Android compatibility helpers |

No KWS, ASR, VAD, speaker model, TTS or LLM weights are redistributed in this milestone. Any future weights must have a model-specific license review, model card, checksum and attribution record. Do not assume that a model being downloadable means its weights can be redistributed.

## Licensing sources

- Pub.dev package pages: `https://pub.dev/packages/sqflite`, `https://pub.dev/packages/path`, `https://pub.dev/packages/path_provider`, `https://pub.dev/packages/flutter_secure_storage`, `https://pub.dev/packages/http`, `https://pub.dev/packages/crypto`, `https://pub.dev/packages/file_picker`, `https://pub.dev/packages/permission_handler`, `https://pub.dev/packages/llama_flutter_android`.
- AndroidX Core KTX: `https://developer.android.com/jetpack/androidx`.

The metadata above is a preliminary direct-dependency review, not a final redistributed binary notice set.


## Milestone 005 runtime note

`llama_flutter_android` is pinned exactly to `0.2.6` and is MIT-licensed according to its package metadata. Pub.dev marks its publisher as unverified. The feature page advertises Vulkan support, while the visible changelog records Vulkan disabled in 0.2.3 and does not resolve whether later published native artifacts re-enable it. NORYX therefore forces CPU-only mode. Before release, inspect the exact resolved source/archive and Android `.aar`/`.so` artifacts, review transitive notices after `flutter pub get`, and perform a physical-device audit/benchmark. Sources: https://pub.dev/packages/llama_flutter_android, https://pub.dev/packages/llama_flutter_android/versions, https://pub.dev/packages/llama_flutter_android/license.


## Milestone 006 KWS model licensing

NORYX does not bundle sherpa-onnx model weights. The upstream KWS model release has its own model card and licensing terms, separate from the Flutter plugin's Apache-2.0 package license. Before importing a pack, inspect and retain the exact model release's license, source URL, version/release tag and checksums. The app manifest currently records that the model license has not been checked; it does not infer permission to redistribute model weights. The upstream model page currently lists the `sherpa-onnx-kws-zipformer-zh-en-3M-2025-12-20` release; this is a candidate reference, not a NORYX-approved included model.
