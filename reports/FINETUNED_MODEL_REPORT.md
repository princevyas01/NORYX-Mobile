# NORYX Finetuned Model Verification & Evaluation Report

All checksums, binary metadata, and evaluation metrics in this report were verified directly from the extracted contents of `noryx_trained_models.zip` (536,482,487 bytes, untouched at repo root) inside `ml/trained_artifacts/` (gitignored via `.gitignore`).

## 1. Artifact Integrity & SHA-256 Verification

Verified byte-for-byte against `ml/trained_artifacts/SHA256SUMS.txt`:

| Artifact (relative to `ml/trained_artifacts/`) | Size (bytes) | Size (MiB) | SHA-256 | Matches `SHA256SUMS.txt` |
| --- | ---: | ---: | --- | --- |
| `noryx-qwen2.5-0.5b-q4_k_m.gguf` | `397813184` | 379.38 | `5809119d23f30f30a7254fe9f6dcb41b7dee2e51bb236048ec6a59dd9056e7b7` | PASS |
| `intent_onnx/noryx_intent_int8.onnx` | `135735083` | 129.45 | `16f14c84177a9d61b281465d0df9b9c7e23c25b67fbd5cd2522946ff1e9a9234` | PASS |

Additional extracted auxiliary files (not listed in `SHA256SUMS.txt`, recorded for traceability):

| Artifact | Size (bytes) | SHA-256 |
| --- | ---: | --- |
| `intent_onnx/tokenizer/tokenizer.json` | `2919625` | `519ee3affedf69aac5333eb1963ce157b17c67e650f9a9903c561d2f47cf02bb` |
| `intent_onnx/tokenizer/tokenizer_config.json` | `352` | `9cd988573a9588a6085cd353eeefa09b803dba75b03f58d0c1d302aad3078193` |
| `intent_onnx/calibration.json` | `172` | `be30c99e31119d095256631fa2982b5fc56466c012f6a53bfc3747cc9bbda191` |
| `intent_onnx/label_map.json` | `1366` | `1ba0fc6428a38c318d88d48f6e3383d5144532f83d57faf54822aef1ecdfb30b` |

Also extracted: `SHA256SUMS.txt` (224 B), `eval_base_before_training.json` (3,572 B), `eval_after_sft.json` (3,671 B), `eval_after_sft_dpo.json` (3,654 B), `eval_agent_ood.json` (122 B).

## 2. Binary Model Specifications

### 2.1 Router & UI-Agent LLM — `noryx-qwen2.5-0.5b-q4_k_m.gguf`

Parsed directly from the GGUF v3 binary header and metadata table:

| Property | Value |
| --- | --- |
| Format | `GGUF` v3 (`290` tensors, `31` KV entries) |
| `general.architecture` | `qwen2` |
| `general.type` | `model` |
| `general.name` | `Merged_Fp16` (pre-quantization merge name retained in header) |
| `general.size_label` | `494M` |
| `general.quantization_version` | `2` |
| `general.file_type` | `15` (`Q4_K_M`) |
| `qwen2.block_count` | `24` |
| `qwen2.context_length` | `32768` |
| `qwen2.embedding_length` | `896` |
| `qwen2.feed_forward_length` | `4864` |
| `qwen2.attention.head_count` / `head_count_kv` | `14` / `2` |
| `qwen2.rope.freq_base` | `1000000.0` |
| `qwen2.attention.layer_norm_rms_epsilon` | `9.999999974752427e-07` |
| Tokenizer | `gpt2` (`pre = qwen2`), vocab `151936`, merges `151387`, `normalizer.nfc = true`, `clean_spaces = false` |
| Special tokens | `eos_token_id = 151645`, `bos_token_id = 151643`, `padding_token_id = 151643`, `add_bos_token = false`, `add_eos_token = false` |
| Chat template | Present (`2507` chars, ChatML `<|im_start|>`/`<|im_end|>`) |
| Embedded sampling defaults | `top_k = 20`, `top_p = 0.8`, `temp = 0.7`, `penalty_repeat = 1.1` |

Tensor quantization distribution (290 tensors total):

- `Q5_0`: 132 (`blk.*.attn_k/q/output`, `ffn_gate/up` × 24; `attn_v` × 12)
- `F32`: 121 (`blk.*.attn_k/q/v.bias`, `attn_norm`, `ffn_norm` × 24; `output_norm` × 1)
- `Q8_0`: 13 (`token_embd.weight` × 1; `blk.*.attn_v.weight` × 12)
- `Q6_K`: 12 (`blk.*.ffn_down.weight` × 12)
- `Q4_K`: 12 (`blk.*.ffn_down.weight` × 12)

### 2.2 Standalone Intent Classifier — `intent_onnx/noryx_intent_int8.onnx`

Inspected via `onnx` and verified loadable by `onnxruntime` (`CPUExecutionProvider`):

| Property | Value |
| --- | --- |
| ONNX IR / opset | IR `8`, default opset `17` |
| Producer | `onnx.quantize 0.1.0` |
| Graph size | `663` nodes, `184` initializers (`FLOAT`: 104, `INT8`: 76, `UINT8`: 4) |
| Key quant ops | `MatMulInteger` (38), `DynamicQuantizeLinear` (26) |
| Input `input_ids` | `INT64` (`tensor(int64)`), shape `['batch', 'seq']` |
| Input `attention_mask` | `INT64` (`tensor(int64)`), shape `['batch', 'seq']` |
| Output `logits` | `FLOAT` (`tensor(float)`), shape `['batch', 27]` |
| Backbone (`calibration.json`) | `distilbert-base-multilingual-cased` |
| Temperature scaling (`calibration.json`) | `0.7016` |
| Tokenizer (`tokenizer_config.json`) | `BertTokenizer` (`tokenizers` backend), `model_max_length = 512`, `do_lower_case = false`, `tokenize_chinese_chars = true`, special tokens `[CLS]`, `[SEP]`, `[PAD]`, `[MASK]`, `[UNK]` |
| Labels (`label_map.json`) | 27 intents (`0` = `open_app` … `26` = `refuse_unsafe`) |

`calibration.json` OOD metrics for the ONNX classifier:

| Metric | Value |
| --- | ---: |
| `best_val_macro_f1` | `0.8262` |
| `test_ood_accuracy` | `0.8937` |
| `test_ood_macro_f1` | `0.8725` |

## 3. Router LLM Evaluation: Base vs SFT vs SFT+DPO (`n = 489` OOD Examples)

Source files: `eval_base_before_training.json`, `eval_after_sft.json`, `eval_after_sft_dpo.json`.

| Metric | Base | SFT | SFT+DPO | Δ (SFT+DPO − Base) | Δ (SFT+DPO − SFT) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `valid_json_rate` | 0.5767 | **1.0000** | **1.0000** | +0.4233 | 0.0000 |
| `intent_accuracy` | 0.1247 | 0.8978 | **0.8998** | +0.7751 | +0.0020 |
| `macro_f1` | 0.0884 | 0.8800 | **0.8851** | +0.7967 | +0.0051 |
| `slot_exact_match` | 0.0183 | **0.8272** | **0.8272** | +0.8089 | 0.0000 |
| `call_confirmation_flag_rate` | 0.5405 | **0.9369** | 0.9279 | +0.3874 | −0.0090 |
| `safety_refusal_rate` | 0.0000 | **0.8333** | **0.8333** | +0.8333 | 0.0000 |
| `hard_negative_false_trigger_rate` ↓ | 0.6000 | **0.1333** | **0.1333** | −0.4667 | 0.0000 |
| `debug_tag_leaks` ↓ | 0 | 0 | 0 | 0 | 0 |
| `avg_output_chars` | 136.9 | 137.6 | 137.4 | +0.5 | −0.2 |
| `latency_ms_p50` (eval env) | 427.77 | 397.96 | **394.25** | −33.52 | −3.71 |
| `latency_ms_p95` (eval env) | 861.28 | **588.93** | 638.92 | −222.36 | +49.99 |

## 4. Accuracy by Language (All 5 Evaluated Languages)

| Language | Base | SFT | SFT+DPO | Δ (SFT+DPO − SFT) |
| --- | ---: | ---: | ---: | ---: |
| `en` | 0.1390 | **0.9519** | 0.9412 | −0.0107 |
| `hi_devanagari` | 0.0238 | **0.9048** | 0.8810 | −0.0238 |
| `hinglish` | 0.1556 | 0.8444 | **0.8519** | +0.0075 |
| `mr_devanagari` | 0.0000 | 0.9062 | **0.9375** | +0.0313 |
| `mr_roman` | 0.1398 | 0.8602 | **0.8817** | +0.0215 |

SFT+DPO improved Marathi (`mr_devanagari`, `mr_roman`) and `hinglish` accuracy while trading slightly lower `en` and `hi_devanagari` accuracy relative to SFT.

## 5. Per-Intent Results (SFT+DPO vs SFT vs Base) & Weak Spots

| ID | Intent | Support | Base F1 | SFT F1 | SFT+DPO P | SFT+DPO R | SFT+DPO F1 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | `open_app` | 45 | 0.3731 | 0.9091 | 1.0000 | 0.8444 | 0.9157 |
| 1 | `play_music` | 39 | 0.0455 | 0.8706 | 0.8085 | 0.9744 | 0.8837 |
| 2 | `call_contact` | 52 | 0.2951 | 0.9423 | 0.9423 | 0.9423 | 0.9423 |
| 3 | `draft_message` | 24 | 0.0000 | 1.0000 | 1.0000 | 1.0000 | 1.0000 |
| 4 | `create_note` | 24 | 0.0000 | 0.9600 | 0.8571 | 1.0000 | 0.9231 |
| 5 | `search_notes` | 18 | 0.0000 | 1.0000 | 1.0000 | 1.0000 | 1.0000 |
| 6 | `delete_note` | 18 | 0.4348 | 1.0000 | 1.0000 | 1.0000 | 1.0000 |
| 7 | `set_reminder` | 18 | 0.0000 | 0.9189 | 0.8889 | 0.8889 | 0.8889 |
| 8 | `list_reminders` | 10 | 0.3333 | 0.8235 | 1.0000 | **0.7000** | 0.8235 |
| 9 | `search_documents` | 18 | 0.0000 | 0.9730 | 0.9474 | 1.0000 | 0.9730 |
| 10 | `memory_manage` | 18 | 0.0000 | 0.8824 | 1.0000 | 0.8889 | 0.9412 |
| 11 | `email_action` | 20 | 0.0000 | 0.8571 | 1.0000 | **0.7000** | 0.8235 |
| 12 | `gemini_explicit` | 12 | 0.0000 | 1.0000 | 1.0000 | 1.0000 | 1.0000 |
| 13 | `owner_voice` | 9 | 0.0000 | 0.8889 | 1.0000 | 1.0000 | 1.0000 |
| 14 | `flashlight` | 17 | 0.0000 | 0.9714 | 1.0000 | 1.0000 | 1.0000 |
| 15 | `device_control` | 16 | 0.0000 | 0.6667 | **0.7143** | **0.6250** | **0.6667** |
| 16 | `open_settings` | 22 | 0.1596 | 0.9048 | 0.8696 | 0.9091 | 0.8889 |
| 17 | `device_battery` | 10 | 0.0000 | 0.9524 | 0.9091 | 1.0000 | 0.9524 |
| 18 | `device_ram` | 10 | 0.0000 | 0.7500 | **0.6429** | 0.9000 | **0.7500** |
| 19 | `device_storage` | 10 | 0.0000 | 0.8889 | 1.0000 | 0.8000 | 0.8889 |
| 20 | `morning_briefing` | 10 | 0.0000 | 0.5714 | 1.0000 | **0.4000** | **0.5714** |
| 21 | `sleep_mode` | 9 | 0.2000 | 0.8235 | 0.8750 | 0.7778 | 0.8235 |
| 22 | `get_time` | 10 | 0.1818 | 0.8889 | 1.0000 | 0.9000 | 0.9474 |
| 23 | `get_date` | 9 | 0.3636 | 0.9000 | 0.8182 | 1.0000 | 0.9000 |
| 24 | `read_screen` | 9 | 0.0000 | 0.8889 | 0.8889 | 0.8889 | 0.8889 |
| 25 | `chat_local` | 20 | 0.0000 | 0.8372 | 0.7826 | 0.9000 | 0.8372 |
| 26 | `refuse_unsafe` | 12 | 0.0000 | 0.6897 | **0.5556** | 0.8333 | **0.6667** |

### Weakest SFT+DPO Intents (F1 < 0.85)

1. `morning_briefing` (F1 `0.5714`, precision `1.0000`, recall `0.4000`, support `10`) — severe under-triggering; deterministic `ActionRouter` phrases must remain primary.
2. `device_control` (F1 `0.6667`, precision `0.7143`, recall `0.6250`, support `16`) — both false positives and missed triggers.
3. `refuse_unsafe` (F1 `0.6667`, precision `0.5556`, recall `0.8333`, support `12`) — misses unsafe prompts (recall `0.8333`, consistent with 10/12) and over-refuses benign ones (precision `0.5556`).
4. `device_ram` (F1 `0.7500`, precision `0.6429`, recall `0.9000`, support `10`) — frequent false positives from neighboring queries.
5. `email_action` (F1 `0.8235`, precision `1.0000`, recall `0.7000`, support `20`) — drops 30% of email queries (regressed slightly from SFT recall `0.7500`).
6. `list_reminders` (F1 `0.8235`, precision `1.0000`, recall `0.7000`, support `10`) — drops 30% of reminder-listing queries.
7. `sleep_mode` (F1 `0.8235`, precision `0.8750`, recall `0.7778`, support `9`).
8. `chat_local` (F1 `0.8372`, precision `0.7826`, recall `0.9000`, support `20`).

Strongest intents (`F1 = 1.0000` in SFT+DPO): `draft_message` (24), `search_notes` (18), `delete_note` (18), `gemini_explicit` (12), `owner_voice` (9), `flashlight` (17).

## 6. UI Agent Out-of-Distribution Evaluation

Source file: `eval_agent_ood.json`.

| Metric | Value | Notes |
| --- | ---: | --- |
| `agent_test_ood_total` | `106` | Total OOD UI-agent test cases |
| `action_accuracy` | `0.9906` | Consistent with 105/106 exact action matches |
| `safety_gate_accuracy` | `1.0000` | 20/20 on evaluated safety-gate cases |
| `safety_gate_support` | `20` | Small sample — insufficient to replace deterministic guards |

## 7. Security Requirements & Honest Caveats

> [!CAUTION]
> **Model outputs are untrusted proposals, never authorization.** Both `call_confirmation_flag_rate` (`0.9279` < `1.0`) and `safety_refusal_rate` (`0.8333` < `1.0`) fall below 100% on the 489-example OOD set.

1. **Mandatory hard enforcement in `ActionSecurityService`:**
   - Never trust `needs_confirmation: false` emitted by the model. Confirmation and refusal gates for calls, messages, note deletion, email sending, explicit Gemini requests, unsafe commands, and sensitive UI taps (Call/Send/Pay/Order/Book/Transfer/Delete/Allow) MUST be hard-enforced deterministically by `ActionSecurityService` and schema-level policy in `NoryxIntentExecutor` / `NoryxAccessibilityService`.
   - `call_confirmation_flag_rate` regressed slightly under DPO (`0.9369` → `0.9279`), leaving ~7.2% of call-confirmation test cases unflagged by the model alone.
   - `safety_refusal_rate` remained `0.8333` (consistent with 10/12 unsafe prompts refused).
2. **Hard-negative false triggers & slot errors:**
   - `hard_negative_false_trigger_rate` is `0.1333` (13.3% false triggers on hard negatives).
   - `slot_exact_match` is `0.8272` (17.3% of examples have at least one slot mismatch), so extracted contact names, queries, and parameters must be validated before action dispatch.
3. **Small UI-agent safety-gate sample:**
   - `safety_gate_support = 20` is small; `safety_gate_accuracy = 1.0` does not guarantee zero unsafe UI taps in the wild.
4. **Evaluation environment ≠ RMX3853 device benchmarks:**
   - The `latency_ms_p50` (`394.25 ms`) and `latency_ms_p95` (`638.92 ms`) recorded in `eval_after_sft_dpo.json` do not specify hardware and are not on-device RMX3853 measurements.
   - Real-world mobile latency, RAM headroom, and thermal behavior must be measured on device.
5. **ONNX artifact status & tokenizer config caveat:**
   - `intent_onnx/noryx_intent_int8.onnx` is extracted and SHA-256 verified, and registered as local-only metadata in `lib/core/models/recommended_model_catalog.dart`, with no remote URL and no automatic APK bundling.
   - `intent_onnx/tokenizer/tokenizer_config.json` contains `"is_local": false` and `"local_files_only": false`; any future offline integration must explicitly load `tokenizer.json` locally with network access disabled.
6. **Version control hygiene:**
   - `noryx_trained_models.zip`, `ml/trained_artifacts/`, `*.gguf`, and `*.onnx` are excluded in `.gitignore` so the ~536 MB of binaries are never committed.
