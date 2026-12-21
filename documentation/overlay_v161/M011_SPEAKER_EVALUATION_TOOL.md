# M011 Speaker Evaluation Utility

**Recovery-kit revision:** 1.3.4 (tool version 0.5.0)  
**Runtime:** Python 3.10+, standard library only  
**Security role:** research/personalization measurement only; never authentication or authorization.

## Purpose

The evaluator compares numeric speaker-similarity scores across Hindi, Marathi, English and Hinglish, and across clean close-mic, background-noise, far-field and playback probe conditions. Version 0.5.0 accepts both the legacy single-language schema and a paired enrollment/probe-language schema for explicit cross-language evaluation. It selects one threshold from development data, freezes it, and applies that threshold unchanged to every held-out group.

The evaluator does not read audio or generate embeddings. It does not select a model, authorize commands, authenticate the device owner, certify anti-spoofing, or establish deployment readiness.

## Version 0.3.0: stronger split verification

Version 0.2.0 accepted an operator assertion that the development and held-out speakers were disjoint. It could not independently check that assertion because no per-speaker linkage was present in the input.

Version 0.3.0 accepts only two opaque random study tokens per trial:

- `enrolled_speaker_token`
- `probe_speaker_token`

Both tokens must be exactly 32 lowercase hexadecimal characters, representing a 128-bit token. Create each token with a cryptographically secure random generator, for example `secrets.token_hex(16)`. Assign one stable token to each participant for the entire study, including all languages, sessions and conditions. Do not derive tokens from a person's name, phone number, email, date of birth, device identifier or any other identity attribute.

Trial consistency is checked:

- Genuine trial: enrolled and probe tokens must match.
- Impostor trial: enrolled and probe tokens must differ.
- No opaque token may occur in both development and held-out CSVs.
- Unique-token counts in the attestation must match the counts derived from the CSVs.

The tokens are held in memory for validation and are never emitted in JSON or Markdown reports. The report records only aggregate token counts and whether a token overlap was found. Direct identifiers, extra columns and arbitrary metadata remain rejected.

**Privacy caveat:** random tokens are pseudonymous data, not anonymous data. A dataset can remain linkable through a separate mapping or external context. Keep CSVs, audio, embeddings and any token-to-identity mapping local, encrypted, access-controlled and excluded from source/release archives. Delete them according to the approved study retention policy.

**Identity-integrity caveat:** the evaluator proves token-level disjointness and consistency only. It cannot prove that the study operator assigned one stable token per real person, did not issue multiple tokens to one person, or did not reuse a token across different people. The token-assignment SOP and controlled study ledger remain necessary.

## Input files

### Development and held-out CSV

Exact header; order is significant:

```csv
language,condition,trial_type,score,enrolled_speaker_token,probe_speaker_token
```

Allowlisted values:

- `language`: `hindi`, `marathi`, `english`, `hinglish`
- `condition`: `clean_close`, `background_noise`, `far_field`, `playback`
- `trial_type`: `genuine`, `impostor`
- `score`: finite numeric value; higher must mean more similar
- tokens: two 128-bit random lowercase-hex tokens following the rules above

No names, contact fields, raw file paths, demographics, free-form metadata, raw trial descriptions or other columns are accepted. CSV input is capped at 64 MiB and at 500,000 rows. The split attestation is capped at 1 MiB.

### CSV schema v2: explicit cross-language evaluation

Version 0.5.0 adds a second strict CSV schema. Its exact header and order are:

```csv
enrollment_language,probe_language,probe_condition,trial_type,score,enrolled_speaker_token,probe_speaker_token
```

The fields are:
- `enrollment_language`: allowlisted language of the utterance(s) used to create the fixed enrollment representation.
- `probe_language`: allowlisted language of the test utterance.
- `probe_condition`: allowlisted recording condition of the probe utterance.
- `trial_type`, `score`, and both opaque speaker tokens retain the v1 definitions.

For a genuine cross-language trial, the speaker tokens remain identical even when `enrollment_language` and `probe_language` differ. For an impostor trial, the tokens must differ. The enrollment audio must follow one fixed capture/aggregation protocol registered before study recording; v2 does not accept free-form enrollment-device or capture metadata. If enrollment capture conditions are intentionally varied, define and review a new fixed schema before collecting held-out data rather than putting them in a free-text column.

Version 0.5.0 reports aggregate coverage and all fixed language-pair groups (4 × 4), plus language-pair-by-probe-condition groups (4 × 4 × 4). Absent pairs remain explicitly `INSUFFICIENT`. The legacy `by_language` report is defined as probe language. Schema v1 maps its single `language` value to both enrollment and probe roles, so v1 cannot demonstrate cross-language robustness; the report says so and leaves off-diagonal language pairs empty.

Development and held-out CSVs must use the same schema version. Arbitrary columns, personal identifiers, path fields and free-form metadata remain rejected. No trial-level token or score is written to the output report.

## Split attestation JSON

Exact keys:

```json
{
  "schema_version": 1,
  "development_speaker_count": 20,
  "heldout_speaker_count": 10,
  "split_method": "predefined_speaker_disjoint",
  "token_scheme": "random_128_bit_hex"
}
```

`schema_version` must be an integer, not a Boolean or floating-point value. Counts must be integers >= 2. `split_method` must be one of `predefined_speaker_disjoint`, `grouped_random_by_speaker`, or `random_token_hash_split`. `token_scheme` must equal `random_128_bit_hex`. Duplicate JSON keys and extra keys are rejected. The attestation counts are checked against unique opaque tokens found in the two CSVs.

## Threshold and reporting semantics

Defaults are provisional study settings, not product acceptance criteria:

- Development FAR target: 1%.
- Maximum development FRR: 20%.
- Development minimum: 50 genuine and 50 impostor trials.
- Held-out group reporting floor: 50 genuine and 50 impostor trials per group.

The threshold is selected from development data only and is frozen before held-out scoring. The same threshold is applied to the overall held-out set, each language, each condition and all configured combinations. With v2, this includes 16 enrollment/probe language pairs and 64 language-pair/probe-condition groups. No held-out threshold tuning is permitted.

Status values are intentionally limited to:

- `EVALUATED`: metrics were calculated. This is not a pass.
- `INSUFFICIENT`: at least one trial class is below its predeclared floor. This is not a pass.

If the development set cannot meet both the FAR and FRR constraints, evaluation stops with `NO_FEASIBLE_THRESHOLD` rather than silently relaxing a target.

The report contains aggregate counts, FAR, FRR, AUC, trial-level Wilson confidence intervals, token-level split-validation status, and SHA-256 hashes of the exact input byte snapshots parsed. It does not contain individual trial rows or tokens.

## Version 0.4.0: speaker-cluster bootstrap

Wilson 95% intervals remain visible as trial-level reference summaries. They assume independent Bernoulli trials and can be too narrow when participants contribute repeated scores. Version 0.4.0 adds held-out cluster-aware percentile intervals:

- Genuine/FRR: one-layer participant-cluster resampling. Unique genuine speaker clusters are sampled with replacement; all observed trials belonging to each selected cluster are retained.
- Impostor/FAR: crossed enrollment/probe speaker-cluster resampling. The two role-specific speaker lists are sampled independently; each observed ordered pair is weighted by the product of the two multiplicities, retaining all scores within that observed pair.
- Default: 1,000 replicates. `--bootstrap-replicates` accepts 200-10,000. `--bootstrap-seed` accepts a deterministic 32-bit seed. Group seeds are derived from the base seed and a fixed group label.
- An interval is emitted only when at least 80% of replicates produce usable resamples. Insufficient cluster counts or a sparse pair graph produce an explicit `UNAVAILABLE_*` state, not a fallback to the Wilson interval.
- Reports contain role-specific speaker-cluster counts, observed ordered-pair coverage and successful replicate counts. Tokens are never written to reports.

The threshold is selected using development data only. It is held unchanged in every held-out group and bootstrap replicate. Therefore the bootstrap intervals condition on the frozen threshold and do not propagate uncertainty from threshold estimation. They also do not correct for session, microphone, site or device clustering, participant-selection bias, or erroneous one-token-per-person assignment. The algorithm is a one-layer cluster-set bootstrap adapted to this CSV schema; it does not implement the full two-layer score-within-set resampling described in NISTIR 7810. Treat intervals as a sensitivity analysis, not product acceptance or security evidence.

A synthetic regression fixture concentrates every false accept in one probe-speaker cluster. Under that fixture, the speaker-cluster bootstrap upper bound is wider than the trial-level Wilson upper bound. This validates the intended sensitivity to speaker concentration for the fixture only; it is not a model performance result.

At a 1% target FAR, 381 independent impostor trials with zero false accepts are required for a two-sided 95% Wilson upper bound at or below 1%. That reference assumes independent trials and does not solve within-speaker clustering.

Primary research: Wu et al., NISTIR 7810, *Data Dependency on Measurement Uncertainties in Speaker Recognition Evaluation* (2011), https://doi.org/10.6028/NIST.IR.7810. NIST discusses one-layer and two-layer resampling over target/non-target score sets and finds that accounting for dependence increases uncertainty estimates. The v0.4.0 implementation is a one-layer adaptation and is not claimed to reproduce the full NIST procedure.

## CLI

```powershell
py -3 tools\speaker_eval_stratified.py `
  --development data\development-scores.csv `
  --heldout data\heldout-scores.csv `
  --attestation data\split-attestation.json `
  --output-dir reports\speaker-evaluation `
  --target-far 0.01 `
  --max-dev-frr 0.20 `
  --min-dev-per-class 50 `
  --min-group-per-class 50 `
  --bootstrap-replicates 1000 `
  --bootstrap-seed 20261220
```

Exit code 0 means the report was generated. It does not mean the model passed or has been approved. Exit code 2 indicates invalid or unsafe input or no feasible development threshold.

## Security boundary

Speaker similarity may be considered only as a low-trust, optional personalization hint. It must never authenticate an owner, reject an otherwise valid command, unlock the app, select privileged tools, or authorize an action. Calls, messages, emails, payments, data deletion and other consequential operations require action-specific confirmation and Android device/biometric authentication as required by the app's risk policy.

Playback scores are not presentation-attack-detection certification. This utility does not establish replay resistance, liveness detection, microphone injection resistance or adversarial robustness.


## Version 0.5.0: enrollment/probe language separation

The old v1 schema had a single `language` field. This meant that it could report performance for trials whose labeled utterance had a given language, but could not distinguish the language spoken during enrollment from the language spoken during probing. It therefore could not answer the important product question: does a profile enrolled using Hindi continue to match the same participant speaking Marathi, English or Hinglish?

Schema v2 makes the two roles explicit. The evaluator reports the complete allowlisted enrollment-language × probe-language grid and each pair crossed with the probe recording condition. The same development-selected threshold is reused across every group. It does not create per-language thresholds. Legacy v1 remains accepted for reproducibility, but its off-diagonal language pairs are empty and `cross_language_evaluation_supported_by_input_schema` is false.

This is a schema and analysis-tool improvement only. It does not add model inference, speaker enrollment/profile storage, Android integration, Realme testing or model selection. It has no real speaker dataset to evaluate yet.
