#!/usr/bin/env python3
"""Privacy-minimizing, development-threshold-frozen speaker-score evaluator.

This is an M011 research/evaluation utility, not an Android authenticator.
It consumes scores plus opaque random participant tokens to verify that the
same token never appears in development and held-out data. Tokens are never
written to reports. The tool never reads audio or direct personal identifiers.
Python 3.10+, standard library only.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import math
import os
import re
import random
import sys
import tempfile
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable

TOOL_VERSION = "0.5.0"
MAX_ATTESTATION_BYTES = 1 * 1024 * 1024
MAX_TRIALS_CSV_BYTES = 64 * 1024 * 1024
# Schema v1 stores one language label and cannot distinguish enrollment from probe.
CSV_COLUMNS_V1 = [
    "language", "condition", "trial_type", "score",
    "enrolled_speaker_token", "probe_speaker_token",
]
# Schema v2 makes cross-language enrollment/probe comparisons explicit.
# `condition` describes the probe recording; enrollment capture is fixed by protocol.
CSV_COLUMNS_V2 = [
    "enrollment_language", "probe_language", "probe_condition", "trial_type",
    "score", "enrolled_speaker_token", "probe_speaker_token",
]
# Backward-compatible public alias used by v1 callers and tests.
CSV_COLUMNS = CSV_COLUMNS_V1
TOKEN_PATTERN = re.compile(r"^[0-9a-f]{32}$")
TOKEN_SCHEME = "random_128_bit_hex"
LANGUAGES = {"hindi", "marathi", "english", "hinglish"}
CONDITIONS = {"clean_close", "background_noise", "far_field", "playback"}
TRIAL_TYPES = {"genuine", "impostor"}
SPLIT_METHODS = {
    "predefined_speaker_disjoint",
    "grouped_random_by_speaker",
    "random_token_hash_split",
}
ATTESTATION_KEYS = {
    "schema_version",
    "development_speaker_count",
    "heldout_speaker_count",
    "split_method",
    "token_scheme",
}


class EvaluationError(ValueError):
    """Invalid or unsafe evaluation input."""


def atomic_write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temp_name, path)
    except Exception:
        try:
            os.unlink(temp_name)
        except OSError:
            pass
        raise


def _reject_duplicate_json_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise EvaluationError(f"Duplicate attestation key is rejected: {key}")
        result[key] = value
    return result


def _read_bounded_bytes(path: Path, limit: int, description: str) -> bytes:
    try:
        with path.open("rb") as stream:
            payload = stream.read(limit + 1)
    except OSError:
        raise
    if len(payload) > limit:
        raise EvaluationError(f"{description} exceeds its configured safety limit")
    return payload


def load_attestation_with_digest(path: Path) -> tuple[dict[str, Any], str]:
    try:
        payload = _read_bounded_bytes(path, MAX_ATTESTATION_BYTES, "Split attestation (1 MiB)")
        digest = hashlib.sha256(payload).hexdigest()
        raw = json.loads(payload.decode("utf-8"), object_pairs_hook=_reject_duplicate_json_keys)
    except EvaluationError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError, RecursionError) as exc:
        raise EvaluationError(f"Cannot read split attestation: {type(exc).__name__}") from exc
    if not isinstance(raw, dict) or set(raw) != ATTESTATION_KEYS:
        raise EvaluationError(
            "Attestation must contain exactly: " + ", ".join(sorted(ATTESTATION_KEYS))
        )
    if type(raw["schema_version"]) is not int or raw["schema_version"] != 1:
        raise EvaluationError("Unsupported attestation schema_version; expected integer 1")
    for key in ("development_speaker_count", "heldout_speaker_count"):
        value = raw[key]
        if isinstance(value, bool) or not isinstance(value, int) or value < 2:
            raise EvaluationError(f"{key} must be an integer >= 2")
    if not isinstance(raw["split_method"], str) or raw["split_method"] not in SPLIT_METHODS:
        raise EvaluationError("split_method is not in the fixed allowlist")
    if raw["token_scheme"] != TOKEN_SCHEME:
        raise EvaluationError(f"token_scheme must be exactly {TOKEN_SCHEME}")
    # Counts and split method are operator-attested; actual token non-overlap
    # and count agreement are checked against both CSVs later.
    return {key: raw[key] for key in sorted(ATTESTATION_KEYS)}, digest


def load_attestation(path: Path) -> dict[str, Any]:
    return load_attestation_with_digest(path)[0]


def load_trials_with_digest(path: Path, partition: str) -> tuple[list[dict[str, Any]], str]:
    rows: list[dict[str, Any]] = []
    try:
        payload = _read_bounded_bytes(path, MAX_TRIALS_CSV_BYTES, f"{partition} CSV (64 MiB)")
        digest = hashlib.sha256(payload).hexdigest()
        text = payload.decode("utf-8-sig")
        reader = csv.DictReader(io.StringIO(text, newline=""), strict=True)
        if reader.fieldnames == CSV_COLUMNS_V1:
            schema_version = 1
        elif reader.fieldnames == CSV_COLUMNS_V2:
            schema_version = 2
        else:
            raise EvaluationError(
                f"{partition} CSV header must be exactly one approved schema: "
                f"v1 ({','.join(CSV_COLUMNS_V1)}) or v2 ({','.join(CSV_COLUMNS_V2)}); "
                "extra columns and identifiers are rejected"
            )
        for line_number, row in enumerate(reader, start=2):
            if None in row or any(value is None for value in row.values()):
                raise EvaluationError(f"{partition} CSV line {line_number}: malformed row")
            if schema_version == 1:
                legacy_language = row["language"].strip().lower()
                enrollment_language = legacy_language
                probe_language = legacy_language
            else:
                enrollment_language = row["enrollment_language"].strip().lower()
                probe_language = row["probe_language"].strip().lower()
            condition_column = "condition" if schema_version == 1 else "probe_condition"
            condition = row[condition_column].strip().lower()
            trial_type = row["trial_type"].strip().lower()
            if enrollment_language not in LANGUAGES:
                raise EvaluationError(
                    f"{partition} CSV line {line_number}: unsupported enrollment_language label"
                )
            if probe_language not in LANGUAGES:
                raise EvaluationError(
                    f"{partition} CSV line {line_number}: unsupported probe_language label"
                )
            if condition not in CONDITIONS:
                raise EvaluationError(f"{partition} CSV line {line_number}: unsupported condition label")
            if trial_type not in TRIAL_TYPES:
                raise EvaluationError(f"{partition} CSV line {line_number}: trial_type must be genuine or impostor")
            enrolled_token = row["enrolled_speaker_token"].strip()
            probe_token = row["probe_speaker_token"].strip()
            if not TOKEN_PATTERN.fullmatch(enrolled_token) or not TOKEN_PATTERN.fullmatch(probe_token):
                raise EvaluationError(
                    f"{partition} CSV line {line_number}: speaker tokens must be random 128-bit lowercase hexadecimal values"
                )
            if trial_type == "genuine" and enrolled_token != probe_token:
                raise EvaluationError(f"{partition} CSV line {line_number}: genuine trial tokens must match")
            if trial_type == "impostor" and enrolled_token == probe_token:
                raise EvaluationError(f"{partition} CSV line {line_number}: impostor trial tokens must differ")
            try:
                score = float(row["score"])
            except (TypeError, ValueError) as exc:
                raise EvaluationError(f"{partition} CSV line {line_number}: score must be numeric") from exc
            if not math.isfinite(score):
                raise EvaluationError(f"{partition} CSV line {line_number}: score must be finite")
            rows.append({
                # `language` remains a compatibility alias for probe language.
                "language": probe_language,
                "enrollment_language": enrollment_language,
                "probe_language": probe_language,
                "input_schema_version": schema_version,
                "condition": condition,
                "trial_type": trial_type,
                "score": score,
                # Opaque participant tokens are used only for split checks and
                # remain in memory; report builders never serialize row data.
                "enrolled_speaker_token": enrolled_token,
                "probe_speaker_token": probe_token,
            })
            if len(rows) > 500_000:
                raise EvaluationError(f"{partition} CSV exceeds the 500,000-row safety limit")
    except EvaluationError:
        raise
    except (OSError, UnicodeError, csv.Error) as exc:
        raise EvaluationError(f"Cannot parse {partition} CSV: {type(exc).__name__}") from exc
    if not rows:
        raise EvaluationError(f"{partition} CSV contains no trial rows")
    return rows, digest


def load_trials(path: Path, partition: str) -> list[dict[str, Any]]:
    return load_trials_with_digest(path, partition)[0]


def validate_speaker_token_split(
    development: list[dict[str, Any]],
    heldout: list[dict[str, Any]],
    attestation: dict[str, Any],
) -> dict[str, Any]:
    """Verify token-level split disjointness and operator-attested counts.

    Tokens are random 128-bit study pseudonyms, not direct identity fields.
    This proves token non-overlap only; it cannot prove that operators did not
    assign multiple tokens to one person or assign one token to multiple people.
    """
    def collect(rows: list[dict[str, Any]]) -> set[str]:
        return {
            token
            for row in rows
            for token in (row["enrolled_speaker_token"], row["probe_speaker_token"])
        }

    dev_tokens = collect(development)
    held_tokens = collect(heldout)
    if len(dev_tokens) < 2 or len(held_tokens) < 2:
        raise EvaluationError("Each partition must contain at least two distinct opaque speaker tokens")
    overlap = dev_tokens.intersection(held_tokens)
    if overlap:
        raise EvaluationError(
            f"Speaker-token split is not disjoint: {len(overlap)} token(s) occur in both partitions"
        )
    if len(dev_tokens) != attestation["development_speaker_count"]:
        raise EvaluationError(
            "development_speaker_count attestation does not match the unique token count derived from CSV"
        )
    if len(held_tokens) != attestation["heldout_speaker_count"]:
        raise EvaluationError(
            "heldout_speaker_count attestation does not match the unique token count derived from CSV"
        )
    return {
        "development_unique_speaker_tokens": len(dev_tokens),
        "heldout_unique_speaker_tokens": len(held_tokens),
        "overlap_token_count": 0,
        "token_overlap_checked": True,
        "attested_counts_match_derived_counts": True,
        "actual_person_identity_independently_verified": False,
    }


def wilson_interval(successes: int, total: int, z: float = 1.959963984540054) -> list[float] | None:
    if total <= 0:
        return None
    p = successes / total
    denom = 1.0 + z * z / total
    center = (p + z * z / (2.0 * total)) / denom
    margin = (z * math.sqrt((p * (1.0 - p) + z * z / (4.0 * total)) / total)) / denom
    return [max(0.0, center - margin), min(1.0, center + margin)]


def minimum_zero_event_trials(target_rate: float, z: float = 1.959963984540054) -> int:
    """Minimum n where a two-sided Wilson upper bound for zero events <= target_rate."""
    if not (0.0 < target_rate < 1.0) or not math.isfinite(target_rate):
        raise EvaluationError("target_rate must be finite and between 0 and 1")
    # For x=0, Wilson upper = z² / (n + z²); solve that inequality directly.
    required = (z * z * (1.0 - target_rate)) / target_rate
    if not math.isfinite(required):
        raise EvaluationError("target_rate is too small for a finite sample-size reference")
    return math.ceil(required)


def auc_rank(genuine_scores: list[float], impostor_scores: list[float]) -> float | None:
    """Mann-Whitney AUC with average ranks for tied scores; higher means genuine."""
    if not genuine_scores or not impostor_scores:
        return None
    combined = [(value, 1) for value in genuine_scores] + [(value, 0) for value in impostor_scores]
    combined.sort(key=lambda item: item[0])
    rank_sum_positive = 0.0
    index = 0
    while index < len(combined):
        end = index + 1
        while end < len(combined) and combined[end][0] == combined[index][0]:
            end += 1
        average_rank = ((index + 1) + end) / 2.0  # ranks are 1-based
        rank_sum_positive += average_rank * sum(label for _, label in combined[index:end])
        index = end
    n_pos = len(genuine_scores)
    n_neg = len(impostor_scores)
    return (rank_sum_positive - n_pos * (n_pos + 1) / 2.0) / (n_pos * n_neg)


def rates(rows: Iterable[dict[str, Any]], threshold: float) -> dict[str, Any]:
    genuine_scores = [row["score"] for row in rows if row["trial_type"] == "genuine"]
    impostor_scores = [row["score"] for row in rows if row["trial_type"] == "impostor"]
    false_accepts = sum(score >= threshold for score in impostor_scores)
    false_rejects = sum(score < threshold for score in genuine_scores)
    n_genuine, n_impostor = len(genuine_scores), len(impostor_scores)
    far = false_accepts / n_impostor if n_impostor else None
    frr = false_rejects / n_genuine if n_genuine else None
    return {
        "genuine_trials": n_genuine,
        "impostor_trials": n_impostor,
        "false_accepts": false_accepts,
        "false_rejects": false_rejects,
        "far": far,
        "far_wilson_95": wilson_interval(false_accepts, n_impostor),
        "frr": frr,
        "frr_wilson_95": wilson_interval(false_rejects, n_genuine),
        "auc": auc_rank(genuine_scores, impostor_scores),
    }


def _linear_quantile(values: list[float], probability: float) -> float | None:
    """Return a linearly interpolated empirical quantile."""
    if not values:
        return None
    ordered = sorted(values)
    position = (len(ordered) - 1) * probability
    lower = math.floor(position)
    upper = math.ceil(position)
    if lower == upper:
        return ordered[lower]
    fraction = position - lower
    return ordered[lower] + (ordered[upper] - ordered[lower]) * fraction


def speaker_cluster_bootstrap(
    rows: list[dict[str, Any]],
    threshold: float,
    replicates: int = 1000,
    seed: int = 20261220,
) -> dict[str, Any]:
    """Estimate held-out FAR/FRR uncertainty while resampling speaker sets.

    FRR uses one-layer participant-cluster resampling: sample genuine speaker
    clusters with replacement and retain all observed trials in each selected
    cluster. FAR uses crossed enrollment/probe speaker-cluster (pigeonhole)
    resampling: independently resample the two speaker roles and weight each
    observed ordered pair by the product of its role multiplicities. All scores
    within an observed pair are retained. This preserves the fixed threshold
    and avoids pretending repeated trials are independent observations.

    It is a practical cluster-aware sensitivity interval, not a universal
    variance estimator. Sparse pair graphs, small cluster counts, and a small
    number of participants can make percentile intervals unstable.
    """
    if isinstance(replicates, bool) or not isinstance(replicates, int) or not 200 <= replicates <= 10000:
        raise EvaluationError("bootstrap replicates must be an integer from 200 through 10000")
    if isinstance(seed, bool) or not isinstance(seed, int) or not 0 <= seed <= 0xFFFFFFFF:
        raise EvaluationError("bootstrap seed must be an integer from 0 through 4294967295")

    genuine_by_speaker: dict[str, list[bool]] = defaultdict(list)
    impostor_by_pair: dict[tuple[str, str], list[bool]] = defaultdict(list)
    for row in rows:
        if row["trial_type"] == "genuine":
            genuine_by_speaker[row["enrolled_speaker_token"]].append(row["score"] < threshold)
        else:
            pair = (row["enrolled_speaker_token"], row["probe_speaker_token"])
            impostor_by_pair[pair].append(row["score"] >= threshold)

    genuine_tokens = sorted(genuine_by_speaker)
    enrolled_tokens = sorted({pair[0] for pair in impostor_by_pair})
    probe_tokens = sorted({pair[1] for pair in impostor_by_pair})
    far_samples: list[float] = []
    frr_samples: list[float] = []
    frr_rng = random.Random(seed ^ 0x46525231)
    far_rng = random.Random(seed ^ 0x46415231)

    if len(genuine_tokens) >= 2:
        for _ in range(replicates):
            sampled = frr_rng.choices(genuine_tokens, k=len(genuine_tokens))
            cluster_weights = Counter(sampled)
            numerator = 0
            denominator = 0
            for token, weight in cluster_weights.items():
                outcomes = genuine_by_speaker[token]
                numerator += weight * sum(outcomes)
                denominator += weight * len(outcomes)
            if denominator:
                frr_samples.append(numerator / denominator)

    if len(enrolled_tokens) >= 2 and len(probe_tokens) >= 2 and len(impostor_by_pair) >= 2:
        pair_counts = {
            pair: (sum(outcomes), len(outcomes))
            for pair, outcomes in impostor_by_pair.items()
        }
        for _ in range(replicates):
            sampled_enrolled = Counter(far_rng.choices(enrolled_tokens, k=len(enrolled_tokens)))
            sampled_probe = Counter(far_rng.choices(probe_tokens, k=len(probe_tokens)))
            false_accepts = 0
            total_trials = 0
            for (enrolled_token, probe_token), (pair_false_accepts, pair_trials) in pair_counts.items():
                multiplicity = sampled_enrolled[enrolled_token] * sampled_probe[probe_token]
                if multiplicity:
                    false_accepts += multiplicity * pair_false_accepts
                    total_trials += multiplicity * pair_trials
            if total_trials:
                far_samples.append(false_accepts / total_trials)

    min_successful = math.ceil(replicates * 0.80)
    far_available = len(far_samples) >= min_successful
    frr_available = len(frr_samples) >= min_successful
    overlapping_role_tokens = set(enrolled_tokens).intersection(probe_tokens)
    possible_ordered_pairs = (
        len(enrolled_tokens) * len(probe_tokens) - len(overlapping_role_tokens)
    )
    pair_coverage = (
        len(impostor_by_pair) / possible_ordered_pairs if possible_ordered_pairs > 0 else None
    )
    return {
        "method": "one-layer speaker-set bootstrap for genuine trials and crossed enrollment/probe speaker-cluster pigeonhole bootstrap for impostor trials; all observed scores within sampled clusters/pairs retained",
        "replicates_requested": replicates,
        "minimum_successful_replicates": min_successful,
        "seed": seed,
        "far": {
            "status": "AVAILABLE" if far_available else "UNAVAILABLE_INSUFFICIENT_CLUSTERS_OR_SPARSE_PAIR_GRAPH",
            "percentile_95": [
                _linear_quantile(far_samples, 0.025),
                _linear_quantile(far_samples, 0.975),
            ] if far_available else None,
            "successful_replicates": len(far_samples),
            "enrollment_speaker_clusters": len(enrolled_tokens),
            "probe_speaker_clusters": len(probe_tokens),
            "observed_ordered_speaker_pairs": len(impostor_by_pair),
            "possible_ordered_speaker_pairs_excluding_self": possible_ordered_pairs,
            "observed_pair_coverage": pair_coverage,
            "tokens_present_in_both_trial_roles": len(overlapping_role_tokens),
        },
        "frr": {
            "status": "AVAILABLE" if frr_available else "UNAVAILABLE_INSUFFICIENT_GENUINE_SPEAKER_CLUSTERS",
            "percentile_95": [
                _linear_quantile(frr_samples, 0.025),
                _linear_quantile(frr_samples, 0.975),
            ] if frr_available else None,
            "successful_replicates": len(frr_samples),
            "genuine_speaker_clusters": len(genuine_tokens),
        },
        "interpretation": "Percentile intervals describe resampling variability under this observed speaker-cluster design; they are not a security guarantee, model certification, or proof of population representativeness.",
    }


def _derived_group_seed(base_seed: int, label: str) -> int:
    digest = hashlib.sha256(f"{base_seed}:{label}".encode("utf-8")).digest()
    return int.from_bytes(digest[:4], "big")


def select_threshold(
    development: list[dict[str, Any]],
    target_far: float,
    max_dev_frr: float,
    min_dev_per_class: int,
) -> dict[str, Any]:
    genuine = [row["score"] for row in development if row["trial_type"] == "genuine"]
    impostor = [row["score"] for row in development if row["trial_type"] == "impostor"]
    if len(genuine) < min_dev_per_class or len(impostor) < min_dev_per_class:
        raise EvaluationError(
            f"Development partition needs at least {min_dev_per_class} genuine and "
            f"{min_dev_per_class} impostor trials; got {len(genuine)} and {len(impostor)}"
        )
    candidates = sorted(set(genuine + impostor))
    # Scores >= threshold are classified as genuine. Candidate observed scores
    # cover every distinct decision boundary without touching held-out scores.
    for threshold in candidates:
        measured = rates(development, threshold)
        far_interval = measured["far_wilson_95"]
        measured["far_95_upper_within_target"] = bool(far_interval and far_interval[1] <= target_far)
        if measured["far"] <= target_far and measured["frr"] <= max_dev_frr:
            return {
                "threshold": threshold,
                "selection_rule": "lowest observed development score threshold meeting both predeclared constraints",
                "target_far": target_far,
                "max_development_frr": max_dev_frr,
                "development_metrics_at_threshold": measured,
            }
    raise EvaluationError(
        "NO_FEASIBLE_THRESHOLD: development data cannot satisfy both the declared FAR and FRR constraints"
    )


def evaluate_group(
    rows: list[dict[str, Any]],
    threshold: float,
    min_group_per_class: int,
    target_far: float,
    bootstrap_replicates: int = 1000,
    bootstrap_seed: int = 20261220,
) -> dict[str, Any]:
    base_counts = Counter(row["trial_type"] for row in rows)
    genuine_count = base_counts.get("genuine", 0)
    impostor_count = base_counts.get("impostor", 0)
    zero_fa_required = minimum_zero_event_trials(target_far)
    result: dict[str, Any] = {
        "genuine_trials": genuine_count,
        "impostor_trials": impostor_count,
        "minimum_per_class": min_group_per_class,
        "impostor_trials_needed_for_zero_FA_Wilson_upper_within_target": zero_fa_required,
        "zero_FA_sample_size_shortfall": max(0, zero_fa_required - impostor_count),
    }
    if genuine_count < min_group_per_class or impostor_count < min_group_per_class:
        result["status"] = "INSUFFICIENT"
        result["reason"] = "group does not meet the predeclared minimum in both trial classes"
        result["metrics"] = None
    else:
        result["status"] = "EVALUATED"
        result["metrics"] = rates(rows, threshold)
        result["metrics"]["speaker_cluster_bootstrap_95"] = speaker_cluster_bootstrap(
            rows, threshold, replicates=bootstrap_replicates, seed=bootstrap_seed
        )
        far_interval = result["metrics"]["far_wilson_95"]
        result["metrics"]["far_95_upper_within_target"] = bool(far_interval and far_interval[1] <= target_far)
    return result


def build_group_reports(
    rows: list[dict[str, Any]],
    threshold: float,
    min_group_per_class: int,
    target_far: float,
    bootstrap_replicates: int = 1000,
    bootstrap_seed: int = 20261220,
) -> dict[str, list[dict[str, Any]]]:
    """Emit predeclared language-role and probe-condition groups.

    `by_language` and `by_language_and_condition` remain compatibility views
    of probe language. New reports expose enrollment, probe, and paired-language
    strata. Every configured group is emitted, including absent groups.
    """
    reports: dict[str, list[dict[str, Any]]] = {}
    enrollment_groups: dict[str, list[dict[str, Any]]] = defaultdict(list)
    probe_groups: dict[str, list[dict[str, Any]]] = defaultdict(list)
    language_pair_groups: dict[tuple[str, str], list[dict[str, Any]]] = defaultdict(list)
    condition_groups: dict[str, list[dict[str, Any]]] = defaultdict(list)
    probe_condition_groups: dict[tuple[str, str], list[dict[str, Any]]] = defaultdict(list)
    pair_condition_groups: dict[tuple[str, str, str], list[dict[str, Any]]] = defaultdict(list)
    for row in rows:
        enrollment_language = row["enrollment_language"]
        probe_language = row["probe_language"]
        condition = row["condition"]
        enrollment_groups[enrollment_language].append(row)
        probe_groups[probe_language].append(row)
        language_pair_groups[(enrollment_language, probe_language)].append(row)
        condition_groups[condition].append(row)
        probe_condition_groups[(probe_language, condition)].append(row)
        pair_condition_groups[(enrollment_language, probe_language, condition)].append(row)

    def evaluate(label: dict[str, str], group_rows: list[dict[str, Any]], seed_label: str) -> dict[str, Any]:
        entry = dict(label)
        entry.update(evaluate_group(
            group_rows, threshold, min_group_per_class, target_far,
            bootstrap_replicates, _derived_group_seed(bootstrap_seed, seed_label),
        ))
        return entry

    # Legacy-compatible view: language means the language of the probe sample.
    reports["by_language"] = [
        evaluate({"language": language}, probe_groups[language], f"probe-language:{language}")
        for language in sorted(LANGUAGES)
    ]
    reports["by_enrollment_language"] = [
        evaluate(
            {"enrollment_language": language},
            enrollment_groups[language],
            f"enrollment-language:{language}",
        )
        for language in sorted(LANGUAGES)
    ]
    reports["by_probe_language"] = [
        evaluate({"probe_language": language}, probe_groups[language], f"probe-language:{language}")
        for language in sorted(LANGUAGES)
    ]
    reports["by_enrollment_probe_language"] = [
        evaluate(
            {"enrollment_language": enrollment_language, "probe_language": probe_language},
            language_pair_groups[(enrollment_language, probe_language)],
            f"language-pair:{enrollment_language}:{probe_language}",
        )
        for enrollment_language in sorted(LANGUAGES)
        for probe_language in sorted(LANGUAGES)
    ]
    reports["by_condition"] = [
        evaluate({"condition": condition}, condition_groups[condition], f"condition:{condition}")
        for condition in sorted(CONDITIONS)
    ]
    reports["by_language_and_condition"] = [
        evaluate(
            {"language": language, "condition": condition},
            probe_condition_groups[(language, condition)],
            f"probe-language-condition:{language}:{condition}",
        )
        for language in sorted(LANGUAGES)
        for condition in sorted(CONDITIONS)
    ]
    reports["by_language_pair_and_condition"] = [
        evaluate(
            {
                "enrollment_language": enrollment_language,
                "probe_language": probe_language,
                "condition": condition,
            },
            pair_condition_groups[(enrollment_language, probe_language, condition)],
            f"language-pair-condition:{enrollment_language}:{probe_language}:{condition}",
        )
        for enrollment_language in sorted(LANGUAGES)
        for probe_language in sorted(LANGUAGES)
        for condition in sorted(CONDITIONS)
    ]
    return reports


def language_pair_coverage(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Return aggregate language-pair counts without emitting participant tokens."""
    counts = Counter(
        (
            row["enrollment_language"],
            row["probe_language"],
            row["trial_type"],
        )
        for row in rows
    )
    result = []
    for enrollment_language in sorted(LANGUAGES):
        for probe_language in sorted(LANGUAGES):
            result.append({
                "enrollment_language": enrollment_language,
                "probe_language": probe_language,
                "cross_language": enrollment_language != probe_language,
                "genuine_trials": counts[(enrollment_language, probe_language, "genuine")],
                "impostor_trials": counts[(enrollment_language, probe_language, "impostor")],
            })
    return result


def run_evaluation(args: argparse.Namespace) -> dict[str, Any]:
    dev_path = Path(args.development).resolve(strict=True)
    heldout_path = Path(args.heldout).resolve(strict=True)
    attestation_path = Path(args.attestation).resolve(strict=True)
    out_dir = Path(args.output_dir)
    for input_path in (dev_path, heldout_path, attestation_path):
        if not input_path.is_file():
            raise EvaluationError(f"Input is not a regular file: {input_path.name}")
    if dev_path == heldout_path:
        raise EvaluationError("Development and held-out input files must be different files")
    if not (0.0 < args.target_far < 1.0):
        raise EvaluationError("--target-far must be between 0 and 1 (exclusive)")
    if not (0.0 < args.max_dev_frr < 1.0):
        raise EvaluationError("--max-dev-frr must be between 0 and 1 (exclusive)")
    if args.min_dev_per_class < 2 or args.min_group_per_class < 2:
        raise EvaluationError("Minimum counts must be >= 2")
    bootstrap_replicates = getattr(args, "bootstrap_replicates", 1000)
    bootstrap_seed = getattr(args, "bootstrap_seed", 20261220)
    if isinstance(bootstrap_replicates, bool) or not isinstance(bootstrap_replicates, int) or not 200 <= bootstrap_replicates <= 10000:
        raise EvaluationError("--bootstrap-replicates must be an integer from 200 through 10000")
    if isinstance(bootstrap_seed, bool) or not isinstance(bootstrap_seed, int) or not 0 <= bootstrap_seed <= 0xFFFFFFFF:
        raise EvaluationError("--bootstrap-seed must be an integer from 0 through 4294967295")

    out_json_candidate = (out_dir / "speaker-evaluation-report.json").resolve()
    out_md_candidate = (out_dir / "speaker-evaluation-report.md").resolve()
    input_paths = {dev_path, heldout_path, attestation_path}
    if out_json_candidate in input_paths or out_md_candidate in input_paths:
        raise EvaluationError("Output report path would overwrite an input file; choose a separate output directory")

    attestation, attestation_digest = load_attestation_with_digest(attestation_path)
    development, development_digest = load_trials_with_digest(dev_path, "development")
    heldout, heldout_digest = load_trials_with_digest(heldout_path, "held-out")
    development_schema = development[0]["input_schema_version"]
    heldout_schema = heldout[0]["input_schema_version"]
    if development_schema != heldout_schema:
        raise EvaluationError(
            "Development and held-out CSVs must use the same approved schema version"
        )
    input_columns = CSV_COLUMNS_V1 if development_schema == 1 else CSV_COLUMNS_V2
    token_split = validate_speaker_token_split(development, heldout, attestation)
    selected = select_threshold(development, args.target_far, args.max_dev_frr, args.min_dev_per_class)
    threshold = selected["threshold"]

    report = {
        "report_schema_version": 1,
        "tool": "NORYX speaker stratified evaluator",
        "tool_version": TOOL_VERSION,
        "created_utc": datetime.now(timezone.utc).isoformat(),
        "input_sha256": {
            "development_csv": development_digest,
            "heldout_csv": heldout_digest,
            "split_attestation_json": attestation_digest,
        },
        "privacy": {
            "raw_audio_read": False,
            "direct_personal_identifiers_read": False,
            "opaque_random_speaker_tokens_read": True,
            "opaque_speaker_tokens_emitted": False,
            "free_form_metadata_accepted": False,
            "input_schema_version": development_schema,
            "input_columns": input_columns,
            "report_contains_trial_rows": False,
            "token_handling": "128-bit random study pseudonyms are held in memory for split checks and are never emitted in reports",
        },
        "protocol": {
            "score_direction": "higher_score_means_more_similar",
            "decision_rule": "genuine_if_score_greater_than_or_equal_to_threshold",
            "minimum_development_trials_per_class": args.min_dev_per_class,
            "minimum_heldout_group_trials_per_class": args.min_group_per_class,
            "confidence_interval": "Wilson 95% trial-level binomial intervals are retained for transparent reference only; speaker-cluster bootstrap percentile intervals are also reported for held-out FAR and FRR.",
            "confidence_interval_caveat": "Wilson intervals assume independent Bernoulli trials and may be too narrow under repeated-speaker dependence. The additional cluster bootstrap resamples genuine speaker sets and crossed impostor enrollment/probe speaker clusters; sparse pair graphs or few speakers can make bootstrap intervals unavailable or unstable.",
            "bootstrap_conditioning_caveat": "Held-out bootstrap intervals condition on the single development-selected frozen threshold. They do not propagate uncertainty from threshold estimation, participant recruitment, token assignment, sessions, microphones, or device cohorts.",
            "speaker_cluster_bootstrap": {
                "method": "one-layer resampling of genuine speaker sets; crossed enrollment/probe speaker-cluster pigeonhole resampling for impostor pairs; all observed trials within sampled clusters/pairs retained",
                "replicates": bootstrap_replicates,
                "base_seed": bootstrap_seed,
                "heldout_threshold_only": True,
                "threshold_reestimated_in_bootstrap": False,
            },
            "minimum_count_interpretation": "The minimum count is an evaluation floor, not evidence that the target FAR is established; inspect the FAR confidence interval upper bound.",
            "impostor_trials_needed_for_zero_false_accept_Wilson_upper_within_target": minimum_zero_event_trials(args.target_far),
            "threshold_selection": "development partition only; one global threshold frozen for every held-out group",
            "target_far": args.target_far,
            "maximum_development_frr": args.max_dev_frr,
            "language_pair_semantics": (
                "Schema v2 records enrollment_language and probe_language independently; "
                "probe_condition describes the probe recording. Enrollment recordings must use "
                "the fixed enrollment-capture protocol defined before data collection."
                if development_schema == 2 else
                "Legacy schema v1 has one language field, mapped to both enrollment and "
                "probe. It cannot identify or evaluate cross-language enrollment/probe pairs."
            ),
            "cross_language_evaluation_supported_by_input_schema": development_schema == 2,
            "development_language_pair_coverage": language_pair_coverage(development),
            "heldout_language_pair_coverage": language_pair_coverage(heldout),
        },
        "split_attestation": {
            **attestation,
            "token_split_validation": token_split,
            "actual_person_identity_independently_verified": False,
            "note": "The evaluator mechanically verifies that opaque tokens do not overlap across partitions and that attested counts match. It cannot prove that token assignment faithfully represents distinct real people.",
        },
        "threshold_selection": selected,
        "heldout": {
            "overall": evaluate_group(
                heldout, threshold, args.min_group_per_class, args.target_far,
                bootstrap_replicates, _derived_group_seed(bootstrap_seed, "overall"),
            ),
            "groups": build_group_reports(
                heldout, threshold, args.min_group_per_class, args.target_far,
                bootstrap_replicates, bootstrap_seed,
            ),
            "threshold_reused_unchanged_for_every_group": True,
        },
        "interpretation_limits": [
            "EVALUATED is not a product security pass or authentication approval.",
            "INSUFFICIENT groups are not passes and must not be merged or hidden to improve results.",
            "Playback trials measure score behavior on the supplied playback trials; this is not presentation-attack detection certification.",
            "A score threshold does not make voice similarity an authenticator or command-authorization factor.",
            "The evaluator verifies token-level disjointness only. It cannot prove that the data owner assigned one stable token per real participant across all sessions or did not create duplicate tokens for one person.",
            "Opaque participant tokens are pseudonymous data, not anonymous data; keep source CSVs and any token-to-identity mapping encrypted and local, and never include the mapping in the release ZIP.",
            "Wilson intervals are trial-level and assume independent trials; they are reference intervals, not cluster-adjusted uncertainty estimates.",
            "Speaker-cluster bootstrap intervals are conditional on the observed participants and pair-sampling design; they cannot fix biased participant recruitment, false token assignment, or a sparse/unrepresentative impostor pair graph.",
            "A zero-false-accept Wilson upper bound at 1% requires at least 381 independent impostor trials; repeated speaker comparisons are not independent and require cluster-aware interpretation.",
            "No audio, speaker identity, demographic, phone, contact, file-path, or arbitrary metadata is read or emitted.",
        ],
    }
    out_dir.mkdir(parents=True, exist_ok=True)
    json_path = out_dir / "speaker-evaluation-report.json"
    md_path = out_dir / "speaker-evaluation-report.md"
    atomic_write(json_path, json.dumps(report, indent=2, sort_keys=True, allow_nan=False) + "\n")
    atomic_write(md_path, render_markdown(report))
    return {"report": report, "json_path": str(json_path), "markdown_path": str(md_path)}


def render_markdown(report: dict[str, Any]) -> str:
    threshold = report["threshold_selection"]["threshold"]
    out = [
        "# NORYX Speaker Evaluation Report",
        "",
        f"- Tool version: `{report['tool_version']}`",
        f"- Generated (UTC): `{report['created_utc']}`",
        f"- Frozen global threshold: `{threshold:.12g}`",
        f"- Held-out overall status: **{report['heldout']['overall']['status']}**",
        "",
        "## Frozen threshold selection (development only)",
        "",
        f"- Target FAR: `{report['protocol']['target_far']:.4%}`",
        f"- Maximum development FRR: `{report['protocol']['maximum_development_frr']:.4%}`",
        f"- Development FAR at selected threshold: `{report['threshold_selection']['development_metrics_at_threshold']['far']:.4%}`",
        f"- Development FRR at selected threshold: `{report['threshold_selection']['development_metrics_at_threshold']['frr']:.4%}`",
        "",
        "## Held-out overall",
        "",
        _metrics_markdown(report["heldout"]["overall"]),
        "",
        "## Held-out groups",
        "",
    ]
    for group_type, entries in report["heldout"]["groups"].items():
        out.extend([f"### {group_type.replace('_', ' ').title()}", ""])
        if not entries:
            out.extend(["No rows for this grouping.", ""])
            continue
        for entry in entries:
            label = ", ".join(
                f"{key}={entry[key]}"
                for key in entry
                if key not in {
                    "status", "reason", "metrics", "genuine_trials", "impostor_trials",
                    "minimum_per_class", "impostor_trials_needed_for_zero_FA_Wilson_upper_within_target",
                    "zero_FA_sample_size_shortfall",
                }
            )
            out.append(f"- **{label}**: {entry['status']} (genuine={entry['genuine_trials']}, impostor={entry['impostor_trials']})")
            out.append(
                "  Zero-false-accept Wilson sample-size reference="
                f"{entry['impostor_trials_needed_for_zero_FA_Wilson_upper_within_target']}; "
                f"shortfall={entry['zero_FA_sample_size_shortfall']}"
            )
            if entry.get("metrics"):
                metrics = entry["metrics"]
                out.append(f"  FAR={metrics['far']:.4%}, FRR={metrics['frr']:.4%}, AUC={metrics['auc']:.4f}, FAR Wilson upper within target={metrics['far_95_upper_within_target']}")
                cluster = metrics["speaker_cluster_bootstrap_95"]
                out.append(
                    "  Speaker-cluster bootstrap: "
                    f"FAR={cluster['far']['status']} {cluster['far']['percentile_95']}; "
                    f"FRR={cluster['frr']['status']} {cluster['frr']['percentile_95']}; "
                    f"replicates requested={cluster['replicates_requested']}"
                )
            elif entry.get("reason"):
                out.append(f"  {entry['reason']}")
        out.append("")
    out.extend(["## Caveats", ""])
    out.extend(f"- {item}" for item in report["interpretation_limits"])
    out.extend(["", "## Input hashes", ""])
    out.extend(f"- `{name}`: `{digest}`" for name, digest in report["input_sha256"].items())
    return "\n".join(out) + "\n"


def _metrics_markdown(group: dict[str, Any]) -> str:
    if group["status"] == "INSUFFICIENT":
        return f"**INSUFFICIENT**: genuine={group['genuine_trials']}, impostor={group['impostor_trials']}."
    metrics = group["metrics"]
    cluster = metrics["speaker_cluster_bootstrap_95"]
    return (
        f"**EVALUATED**: genuine={metrics['genuine_trials']}, impostor={metrics['impostor_trials']}; "
        f"FAR={metrics['far']:.4%}, FRR={metrics['frr']:.4%}, AUC={metrics['auc']:.4f}. "
        f"FAR Wilson 95% CI={metrics['far_wilson_95']}; FRR Wilson 95% CI={metrics['frr_wilson_95']}; "
        f"speaker-cluster FAR 95%={cluster['far']['status']} {cluster['far']['percentile_95']}; "
        f"speaker-cluster FRR 95%={cluster['frr']['status']} {cluster['frr']['percentile_95']}. "
        f"FAR Wilson upper within target={metrics['far_95_upper_within_target']}."
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", action="version", version=f"NORYX speaker evaluator {TOOL_VERSION}")
    parser.add_argument("--development", required=True, help="Development trials CSV")
    parser.add_argument("--heldout", required=True, help="Speaker-disjoint held-out trials CSV")
    parser.add_argument("--attestation", required=True, help="Split method/count/token-scheme attestation JSON; token overlap is checked from CSVs")
    parser.add_argument("--output-dir", required=True, help="Output directory for aggregate reports")
    parser.add_argument("--target-far", type=float, default=0.01, help="Predeclared maximum development FAR (default 0.01)")
    parser.add_argument("--max-dev-frr", type=float, default=0.20, help="Predeclared maximum development FRR (default 0.20)")
    parser.add_argument("--min-dev-per-class", type=int, default=50, help="Minimum development trials per class (default 50)")
    parser.add_argument("--min-group-per-class", type=int, default=50, help="Minimum held-out group trials per class (default 50; evaluation floor only)")
    parser.add_argument("--bootstrap-replicates", type=int, default=1000, help="Speaker-cluster bootstrap replicates (200-10000; default 1000)")
    parser.add_argument("--bootstrap-seed", type=int, default=20261220, help="Deterministic bootstrap base seed (0-4294967295)")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        result = run_evaluation(args)
    except (EvaluationError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    report = result["report"]
    print(f"Frozen development-only threshold: {report['threshold_selection']['threshold']:.12g}")
    print(f"Held-out overall: {report['heldout']['overall']['status']}")
    print(f"JSON report: {result['json_path']}")
    print(f"Markdown report: {result['markdown_path']}")
    print("Reminder: this score evaluator is not an authenticator and does not authorize actions.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
