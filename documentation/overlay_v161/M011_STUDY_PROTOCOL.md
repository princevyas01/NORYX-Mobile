# M011 Speaker Familiarity Study and Security Design

**Status:** Protocol preparation only. Not an Android implementation, model approval, or security certification.  
**Gate:** M010.2 must pass before M011 is integrated into the Flutter application.  
**Model decision:** None selected.  
**Data status:** No real speaker recordings or real model scores are present in this kit.

## 1. Product boundary

NORYX must not use voice biometrics to authenticate a person, prove that the speaker is the device owner, authorize a tool, or block/allow command execution. NIST SP 800-63B Revision 4 explicitly prohibits voice-biometric comparison for authentication within its digital-identity guidance. NORYX adopts this as a conservative product-security boundary.

A speaker-similarity result may be evaluated only as a low-trust, optional interaction/personalization hint. Examples include choosing a non-sensitive preferred response style or showing a tentative familiar-speaker label. It must never:

- Unlock NORYX or the phone.
- Authorize or deny a command or tool call.
- Replace Android permissions.
- Replace an explicit confirmation.
- Replace Android device/biometric authentication for consequential actions.
- Cause a security downgrade when the score is missing, low, ambiguous, or unavailable.

The old requirement “Owner voice not recognized, reject the command” is removed as a security rule. A microphone/wake-word pipeline may still have a user-controlled interaction state, but speaker similarity is not its authorization gate.

For consequential actions, use a fresh action-specific confirmation and the app's Android device-authentication flow where the risk warrants it. Prefer a Keystore key configured for authentication-per-use and a `BiometricPrompt.CryptoObject` rather than treating a successful voice score as proof of identity. Calls, sending messages/emails, payments, deleting data, account changes, and other high-impact operations must not execute solely from a voice command.

## 2. Candidate status and selection rule

No candidate is approved by this protocol. Candidate model-card claims are hypotheses to reproduce, not acceptance evidence.

| Candidate | Research signal | Blocking evidence |
|---|---|---|
| Pi-Indic Speaker Embed v1 | Indic-language model card; WavLM Large + ECAPA-TDNN; 512-D output; card lists a 96 MB fine-tuned checkpoint and separate WavLM Large base. | Base model adds substantial runtime/weight cost; its separate license must be checked; Android/ONNX conversion and Realme performance are unverified. |
| Indic WeSpeaker fine-tune | Model card reports 4.18% best EER and 91.4% best validation accuracy. | Gated weights/contact-sharing conditions; PyTorch example does not prove Android deployment; published values are unreplicated. |
| 3D-Speaker CAM++ via sherpa-onnx | sherpa-onnx documents Android speaker identification/embedding APIs and downloadable examples. | The documented examples' language coverage does not prove Hindi/Marathi performance; each exact model asset and license needs review. |

Do not rank models by parameter count, model-card EER, or ease of integration alone. The candidate must first pass the study protocol, access/license review, device runtime smoke test, and resource benchmark.

## 3. Study registration before recording

Before collecting any real audio, create a dated study record containing:

- Exact candidate model name, immutable model revision/commit, artifact filenames, SHA-256 digests, and license for every weight and runtime component.
- Exact embedding/scoring implementation, sample-rate handling, channel policy, crop policy, normalization, enrollment aggregation, distance/similarity function, score direction, and all preprocessing parameters.
- The development/held-out speaker split procedure and the random seed or deterministic split process.
- Predeclared FAR target, maximum development FRR, minimum counts, group definitions, and confidence-interval plan.
- Phone model, Android/API build, CPU/SoC, RAM, ABI, storage, app build, runtime version, and device power/thermal state.
- Consent procedure, access control, retention/deletion period, and incident-response contact/process.

Do not revise the protocol after inspecting held-out scores. Any protocol amendment must be dated, justified, and treated as a new study version; report earlier and amended results separately.

## 4. Consent and data minimization

- Obtain explicit informed consent from every recorded participant before recording, embedding generation, or evaluation.
- Participation must be voluntary; provide a non-voice alternative for normal NORYX operation.
- Do not collect names, phone numbers, email addresses, contact lists, government identifiers, exact location, or unrelated demographic data.
- Use random study-only speaker references stored separately from the audio and score files. Do not put participant identity in score CSVs.
- Keep audio and any mapping table local, encrypted at rest, access-controlled, and excluded from source ZIPs, logs, crash reports, and cloud synchronization.
- Do not upload samples or embeddings to Gemini, cloud APIs, model providers, or analytics services.
- Set a retention deadline before recording. Delete raw recordings and mappings when the approved study no longer needs them; preserve only approved aggregate results and non-identifying technical metadata.
- Provide a withdrawal/deletion route. A participant's withdrawal must remove their samples and derived records from future analysis, with the study report versioned to reflect the changed dataset.
- Do not re-purpose research audio to train or fine-tune a model without separate explicit consent and a new protocol.

## 5. Speaker-disjoint data split

Assign each participant to exactly one partition: development or held-out. All utterances, recording sessions, languages, devices, and conditions from a participant remain in that partition. Do not split recordings from one speaker across both partitions.

The held-out partition must remain sealed until:

1. Model artifact and preprocessing are fixed.
2. The trial-generation procedure is fixed.
3. The threshold-selection objective is registered.
4. The development threshold is calculated and frozen.

The v0.3.0 evaluator introduced opaque random 128-bit tokens in the score CSV; v0.4.0 retained token validation and v0.5.0 adds paired enrollment/probe language labels. It verifies genuine/impostor token consistency, verifies that no token occurs in both partitions, and checks that attested unique-speaker counts match the counts derived from both CSVs. Create tokens with a cryptographically secure generator such as Python `secrets.token_hex(16)`, and assign one stable token to each participant across every session, language, device and condition. Do not derive tokens from personal attributes. The evaluator does not output tokens. These are pseudonymous data, not anonymous data: store source CSVs and any token-to-identity mapping locally, encrypted and access-controlled, and exclude them from release archives. The evaluator can prove token-level disjointness only; it cannot prove that operators did not assign multiple tokens to one person or reuse one token for different people. A separate controlled study ledger and auditable token-assignment procedure remain required.

## 6. Trial construction

A trial is one comparison between a fixed enrollment representation and one probe utterance.

- Genuine: enrollment and probe come from the same participant, but use distinct utterances. Prefer different sessions and, where practical, different days.
- Impostor: enrollment and probe come from different participants.
- No audio file may be reused as both enrollment and probe within the same trial.
- Freeze the enrollment aggregation procedure before evaluation (for example, a fixed number of enrollment utterances and a fixed embedding aggregation method).
- Define the impostor-pair sampling plan before score generation. Avoid letting one participant dominate the impostor pool through an excessive number of repeated pairs.
- Record both the language of the enrollment utterance(s) and the language of the probe utterance. This is required to measure cross-language matching (for example, Hindi enrollment to Marathi probe). Record the probe capture condition separately. Mixed-language trials must use the predefined `hinglish` category only when the utterance meets the registered linguistic definition.
- Keep model and preprocessing identical across all groups. Do not calibrate or normalize held-out groups separately.

The legacy v1 score CSV contains exactly `language,condition,trial_type,score,enrolled_speaker_token,probe_speaker_token`; this maps the one language label to both enrollment and probe and cannot evaluate cross-language pairs. Use v2 for new studies: `enrollment_language,probe_language,probe_condition,trial_type,score,enrolled_speaker_token,probe_speaker_token`. `probe_condition` describes the test utterance; enrollment capture and aggregation must follow a fixed study protocol. Tokens are random 128-bit hexadecimal study pseudonyms; the evaluator uses them only to verify trial consistency and partition non-overlap, and omits them from reports. The evaluator must not receive names, contacts, raw file paths, or open-ended metadata. Both partitions must use the same schema version.

## 7. Required strata

Each held-out report must include all allowlisted groups, including absent ones:

- Languages: Hindi, Marathi, English, Hinglish.
- Conditions: clean close-mic, background noise, far-field, playback.
- Language pairs: all 16 enrollment-language × probe-language combinations, including cross-language genuine comparisons.
- Probe-condition cross-strata: every language-pair × probe-condition combination (64 groups).

Playback trials are a score-robustness slice only. They are not presentation-attack detection (PAD), liveness, replay-resistance, or injection-attack certification. Do not call them an anti-spoofing test.

Record capture-device model and microphone path in the private study ledger. Do not mix materially different microphone paths without reporting them as separate study cohorts. If a cohort is not represented in the current fixed schema, amend the schema before the held-out evaluation rather than hiding it in free text.

## 8. Threshold protocol

The evaluator's defaults are provisional engineering defaults, not product acceptance criteria:

- Development target FAR: 1%.
- Maximum development FRR: 20%.
- Development minimum: 50 genuine and 50 impostor trials.
- Held-out group reporting floor: 50 genuine and 50 impostor trials.

One threshold is selected on development data only and applied unchanged to every held-out group. No per-language, per-condition, or per-device threshold tuning is allowed.

At a 1% FAR target, 381 independent impostor trials with zero false accepts are needed for the upper endpoint of a two-sided 95% Wilson interval to be at or below 1%. This number assumes independent Bernoulli trials. It is not sufficient evidence when comparisons share speakers or are otherwise correlated.

The utility retains trial-level Wilson intervals as transparent reference values, and version 0.4.0 reports deterministic one-layer speaker-cluster bootstrap percentile intervals for held-out FAR and FRR. Version 0.5.0 adds explicit enrollment/probe language-pair coverage using CSV schema v2. Genuine trials are resampled by participant cluster. Impostor trials use crossed enrollment/probe speaker-cluster resampling, with each observed ordered speaker-pair set weighted by the product of the two role multiplicities; all observed trials within a sampled pair are retained. This is a one-layer cluster-set bootstrap, not the full two-layer score-within-set procedure described in NISTIR 7810. Sparse pair graphs or few unique speakers can make an interval unavailable or unstable. The report exposes cluster counts and successful replicate counts. The bootstrap does not fix unrepresentative sampling, incorrect token assignment, session/microphone clustering, or dependence not captured by speaker identities. The utility labels a group `EVALUATED`, not `PASS`; any `INSUFFICIENT` group is not a pass and must not be omitted or merged to improve the result.

The fixed threshold in this study is only a non-security familiarity/personalization decision point. It must never be re-used as an authorization threshold.

## 9. Device benchmark after M010.2

Only after M010.2 has passed on the genuine Realme phone:

- Verify model files against pinned SHA-256 digests before loading.
- Run offline inference with network access disabled.
- Measure cold-load time, warm inference latency (p50/p95), embedding extraction latency, peak memory, storage footprint, CPU utilization, sustained thermal behavior, and battery impact.
- Run repeated trials after screen-off/background transitions relevant to the product, subject to Android background-execution policy.
- Confirm model unload releases native/runtime references and that re-load remains correct.
- Compare CPU-only performance first. Test accelerators only if the runtime explicitly supports the phone's exact SoC and the result is reproducible.
- Do not infer hardware support from Android ABI, virtual RAM, or another phone's benchmarks.

No candidate is selected until both representative evaluation and the real handset benchmark are available.

## 10. M011 application acceptance checklist

M011 may be marked complete only when all applicable items are evidenced:

- [ ] M010.2 is accepted and the genuine app tree/lockfile is preserved.
- [ ] Exact speaker model, model revision, dependencies, and licenses are reviewed.
- [ ] Consent, deletion, local storage, and retention flows are implemented and tested.
- [ ] Speaker similarity is explicitly non-security and cannot authorize, reject, or gate tools.
- [ ] Android sensitive-action confirmation/device-authentication flow is implemented for the correct action classes.
- [ ] Enrollment data are encrypted at rest using an appropriate Android Keystore-backed design and can be deleted/reset.
- [ ] Offline embedding extraction is integrated and verified on the physical Realme device.
- [ ] Model lifecycle, error states, low-quality audio, no-speech input, and memory pressure are tested.
- [ ] Development threshold and study protocol are frozen before held-out evaluation.
- [ ] All language, condition, and cross-strata are reported; insufficient groups remain explicit.
- [ ] Trial dependence is addressed in the uncertainty analysis; playback is not represented as PAD.
- [ ] No model is called selected without real handset latency/RAM/thermal evidence.
- [ ] Regression tests pass and the M010.2 baseline remains intact.

## 11. Current blockers

- Genuine Flutter source and exact revision 0.2.13 evaluator artifact are unavailable in this workspace. The detached v0.3.0 evaluator is a separately versioned tool and is not claimed to be byte-equivalent to the reported revision 0.2.13 artifact.
- M010.2 physical-device acceptance remains open.
- No Realme hardware fingerprint has been collected here.
- No consented dataset, model weights, or model scores are available.
- No Android model-runtime integration has started.

Do not fabricate missing evidence or use synthetic test fixtures as model-performance data.

## 12. Primary references

- NIST SP 800-63B Revision 4: https://pages.nist.gov/800-63-4/sp800-63b.html
- Android biometric authentication and auth-per-use keys: https://developer.android.com/identity/sign-in/biometric-auth
- sherpa-onnx speaker identification: https://k2-fsa.github.io/sherpa/onnx/speaker-identification/
- Pi-Indic model card: https://huggingface.co/Paytmlabs/Pi-indic-speaker-embed-v1
- Indic speaker embedding fine-tune card: https://huggingface.co/smam/indic-speaker-embedding-finetuned


## 10. Speaker-cluster uncertainty implementation (tool v0.4.0)

The held-out evaluator adds two cluster-aware resampling paths:

1. Genuine trials: resample unique participant clusters with replacement. Each selected participant contributes all genuine trials observed for that participant. FRR is recomputed from the weighted false-reject and trial totals.
2. Impostor trials: independently resample unique enrollment-role and probe-role speaker clusters with replacement. Each observed ordered pair is weighted by the product of the two role multiplicities. All observed scores within that pair remain together. FAR is recomputed from the weighted false-accept and trial totals.

The default is 1,000 deterministic replicates. A 95% percentile interval is emitted only when at least 80% of requested replicates contain usable trials. Otherwise the metric is explicitly `UNAVAILABLE`; it is never silently replaced by a Wilson interval. Group-specific seeds are derived from the declared base seed and fixed group labels. The held-out threshold is not refitted in bootstrap replicates. The JSON/Markdown output contains aggregate intervals and cluster counts only; participant tokens are not emitted.

This is a one-layer cluster-set bootstrap tailored to the current trial schema. NISTIR 7810 describes one-layer and two-layer bootstrap procedures for target/non-target score sets and reports increased estimated uncertainty when data dependency is accounted for. NORYX v0.4.0 does not implement the complete two-layer within-set score resampling procedure. The approach must be treated as a sensitivity interval and reviewed by a statistician before any high-stakes or model-selection conclusion.

Reference: Wu, J. C., Martin, A. F., Greenberg, C. S., and Kacker, R. NISTIR 7810, *Data Dependency on Measurement Uncertainties in Speaker Recognition Evaluation* (2011), https://doi.org/10.6028/NIST.IR.7810.


## 11. Cross-language evaluation schema (tool v0.5.0)

A single trial-level `language` label cannot establish that an enrolled speaker remains matchable when the probe utterance uses another language. Version 0.5.0 therefore accepts a paired-language schema with separate `enrollment_language` and `probe_language` fields, plus `probe_condition`. It reports all 16 language pairs and all 64 pair-by-probe-condition groups. The global development threshold is frozen and reused unchanged in every group.

For v1 legacy data, the single language label is mapped to both roles. Such data remain valid for within-language stratification but do not contain cross-language evidence. The report marks this explicitly; off-diagonal pairs are reported as `INSUFFICIENT`, not inferred from other groups.

Before collection, register the exact Hinglish annotation rule, enrollment utterance count/aggregation, and probe recording conditions. Keep speaker identity linkage in the separate encrypted study ledger, never in the score CSV or reports. Schema v2 still only checks token-level consistency; it cannot verify that an operator attached the correct language label or stable participant token to the real recording.
