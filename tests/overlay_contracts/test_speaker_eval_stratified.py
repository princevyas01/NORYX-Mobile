import csv
import json
import random
import tempfile
import unittest
from pathlib import Path
from argparse import Namespace

from tools import speaker_eval_stratified as evaluator
from tools.speaker_eval_stratified import (
    EvaluationError,
    auc_rank,
    build_parser,
    load_attestation,
    load_attestation_with_digest,
    minimum_zero_event_trials,
    load_trials,
    load_trials_with_digest,
    run_evaluation,
    select_threshold,
)


class SpeakerEvaluationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.dev = self.root / "dev.csv"
        self.held = self.root / "held.csv"
        self.att = self.root / "att.json"
        self.out = self.root / "out"
        self.att.write_text(json.dumps({
            "schema_version": 1,
            "development_speaker_count": 20,
            "heldout_speaker_count": 10,
            "split_method": "predefined_speaker_disjoint",
            "token_scheme": "random_128_bit_hex",
        }), encoding="utf-8")
        self._write(self.dev, self._rows(70, 70, "hindi", "clean_close", 20, 1))
        self._write(
            self.held,
            self._rows(60, 60, "hindi", "clean_close", 10, 2)
            + self._rows(4, 4, "marathi", "playback", 10, 2),
        )

    def tearDown(self):
        self.temp.cleanup()

    @staticmethod
    def _rows(genuine_count, impostor_count, language, condition, speaker_count=20, token_seed=1):
        tokens = [f"{token_seed:016x}{i:016x}" for i in range(speaker_count)]
        result = []
        for i in range(genuine_count):
            token = tokens[i % speaker_count]
            result.append({
                "language": language, "condition": condition, "trial_type": "genuine",
                "score": 0.75 + (i % 10) / 100,
                "enrolled_speaker_token": token, "probe_speaker_token": token,
            })
        for i in range(impostor_count):
            enrolled = tokens[i % speaker_count]
            probe = tokens[(i + 1) % speaker_count]
            result.append({
                "language": language, "condition": condition, "trial_type": "impostor",
                "score": 0.20 + (i % 10) / 100,
                "enrolled_speaker_token": enrolled, "probe_speaker_token": probe,
            })
        return result

    @staticmethod
    def _rows_v2(
        genuine_count, impostor_count, enrollment_language, probe_language,
        condition, speaker_count=20, token_seed=1,
    ):
        tokens = [f"{token_seed:016x}{i:016x}" for i in range(speaker_count)]
        result = []
        for i in range(genuine_count):
            token = tokens[i % speaker_count]
            result.append({
                "enrollment_language": enrollment_language,
                "probe_language": probe_language,
                "probe_condition": condition,
                "trial_type": "genuine",
                "score": 0.75 + (i % 10) / 100,
                "enrolled_speaker_token": token,
                "probe_speaker_token": token,
            })
        for i in range(impostor_count):
            enrolled = tokens[i % speaker_count]
            probe = tokens[(i + 1) % speaker_count]
            result.append({
                "enrollment_language": enrollment_language,
                "probe_language": probe_language,
                "probe_condition": condition,
                "trial_type": "impostor",
                "score": 0.20 + (i % 10) / 100,
                "enrolled_speaker_token": enrolled,
                "probe_speaker_token": probe,
            })
        return result

    @staticmethod
    def _write(path, rows, columns=None):
        cols = columns or evaluator.CSV_COLUMNS
        with path.open("w", encoding="utf-8", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=cols)
            writer.writeheader()
            writer.writerows(
                {key: value for key, value in row.items() if key in cols}
                for row in rows
            )

    def test_evaluation_uses_one_dev_threshold_for_every_heldout_group(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        result = run_evaluation(args)["report"]
        self.assertTrue(result["heldout"]["threshold_reused_unchanged_for_every_group"])
        self.assertEqual(len(result["heldout"]["groups"]["by_language"]), 4)
        self.assertEqual(len(result["heldout"]["groups"]["by_condition"]), 4)
        self.assertEqual(len(result["heldout"]["groups"]["by_language_and_condition"]), 16)
        marathi = next(x for x in result["heldout"]["groups"]["by_language"] if x["language"] == "marathi")
        self.assertEqual(marathi["status"], "INSUFFICIENT")
        absent_english = next(x for x in result["heldout"]["groups"]["by_language"] if x["language"] == "english")
        self.assertEqual(absent_english["genuine_trials"], 0)
        self.assertEqual(absent_english["status"], "INSUFFICIENT")
        self.assertEqual(result["heldout"]["overall"]["status"], "EVALUATED")
        self.assertFalse(result["heldout"]["overall"]["metrics"]["far_95_upper_within_target"])
        self.assertTrue((self.out / "speaker-evaluation-report.json").is_file())
        self.assertTrue((self.out / "speaker-evaluation-report.md").is_file())

    def test_threshold_is_independent_of_heldout_scores(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        threshold_1 = run_evaluation(args)["report"]["threshold_selection"]["threshold"]
        self._write(self.held, self._rows(60, 60, "english", "far_field", 10, 2))
        args.output_dir = str(self.root / "out2")
        threshold_2 = run_evaluation(args)["report"]["threshold_selection"]["threshold"]
        self.assertEqual(threshold_1, threshold_2)

    def test_rejects_extra_personal_identifier_column(self):
        self._write(
            self.dev,
            self._rows(70, 70, "hindi", "clean_close", 20, 1),
            evaluator.CSV_COLUMNS + ["speaker_id"],
        )
        with self.assertRaises(EvaluationError):
            load_trials(self.dev, "development")

    def test_rejects_arbitrary_language_or_condition(self):
        self._write(self.dev, [{"language": "Prince", "condition": "clean_close", "trial_type": "genuine", "score": 0.9}])
        with self.assertRaises(EvaluationError):
            load_trials(self.dev, "development")

    def test_rejects_attestation_with_identifiers_or_extra_metadata(self):
        data = json.loads(self.att.read_text(encoding="utf-8"))
        data["speaker_names"] = ["not-accepted"]
        self.att.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(EvaluationError):
            load_attestation(self.att)

    def test_rejects_boolean_schema_version(self):
        data = json.loads(self.att.read_text(encoding="utf-8"))
        data["schema_version"] = True
        self.att.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(EvaluationError):
            load_attestation(self.att)

    def test_rejects_duplicate_attestation_keys(self):
        self.att.write_text(
            '{"schema_version":1,"speaker_disjoint":false,"speaker_disjoint":true,'
            '"development_speaker_count":20,"heldout_speaker_count":10,'
            '"split_method":"predefined_speaker_disjoint"}',
            encoding="utf-8",
        )
        with self.assertRaisesRegex(EvaluationError, "Duplicate attestation key"):
            load_attestation(self.att)

    def test_report_contains_only_aggregate_metrics_not_trial_rows(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        report = run_evaluation(args)["report"]
        self.assertFalse(report["privacy"]["report_contains_trial_rows"])
        self.assertNotIn("score_rows", report)
        self.assertIn("enrolled_speaker_token", report["privacy"]["input_columns"])
        self.assertTrue(report["privacy"]["opaque_speaker_tokens_emitted"] is False)
        self.assertNotIn("speaker_id", report["split_attestation"])
        self.assertTrue(report["split_attestation"]["token_split_validation"]["token_overlap_checked"])
        serialized = json.dumps(report)
        rendered_markdown = (self.out / "speaker-evaluation-report.md").read_text(encoding="utf-8")
        for row in load_trials(self.dev, "development") + load_trials(self.held, "held-out"):
            for token in (row["enrolled_speaker_token"], row["probe_speaker_token"]):
                self.assertNotIn(token, serialized)
                self.assertNotIn(token, rendered_markdown)

    def test_rejects_overlapping_speaker_tokens_across_partitions(self):
        dev_rows = load_trials(self.dev, "development")
        held_rows = load_trials(self.held, "held-out")
        shared = dev_rows[0]["enrolled_speaker_token"]
        held_rows[0]["enrolled_speaker_token"] = shared
        held_rows[0]["probe_speaker_token"] = shared
        self._write(self.held, held_rows)
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        with self.assertRaisesRegex(EvaluationError, "not disjoint"):
            run_evaluation(args)

    def test_attested_speaker_counts_must_match_derived_token_counts(self):
        data = json.loads(self.att.read_text(encoding="utf-8"))
        data["development_speaker_count"] = 999
        self.att.write_text(json.dumps(data), encoding="utf-8")
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        with self.assertRaisesRegex(EvaluationError, "does not match"):
            run_evaluation(args)

    def test_rejects_malformed_opaque_speaker_token(self):
        rows = self._rows(70, 70, "hindi", "clean_close", 20, 1)
        rows[0]["enrolled_speaker_token"] = "person_123"
        self._write(self.dev, rows)
        with self.assertRaisesRegex(EvaluationError, "random 128-bit"):
            load_trials(self.dev, "development")

    def test_genuine_trial_requires_same_enrollment_and_probe_token(self):
        rows = self._rows(70, 70, "hindi", "clean_close", 20, 1)
        rows[0]["probe_speaker_token"] = f"{9:016x}{9:016x}"
        self._write(self.dev, rows)
        with self.assertRaisesRegex(EvaluationError, "genuine trial tokens must match"):
            load_trials(self.dev, "development")

    def test_impostor_trial_requires_different_tokens(self):
        rows = self._rows(70, 70, "hindi", "clean_close", 20, 1)
        rows[70]["probe_speaker_token"] = rows[70]["enrolled_speaker_token"]
        self._write(self.dev, rows)
        with self.assertRaisesRegex(EvaluationError, "impostor trial tokens must differ"):
            load_trials(self.dev, "development")

    def test_no_feasible_threshold_is_hard_error(self):
        rows = self._rows(60, 60, "hindi", "clean_close")
        for row in rows:
            row["score"] = 0.5  # tied scores force FAR=1 or FRR=1
        with self.assertRaisesRegex(EvaluationError, "NO_FEASIBLE_THRESHOLD"):
            select_threshold(rows, 0.01, 0.20, 50)

    def test_cli_version_is_available_without_required_input_files(self):
        import contextlib
        import io
        output = io.StringIO()
        with contextlib.redirect_stdout(output), self.assertRaises(SystemExit) as caught:
            build_parser().parse_args(["--version"])
        self.assertEqual(caught.exception.code, 0)
        self.assertIn(evaluator.TOOL_VERSION, output.getvalue())

    def test_auc_ties_are_half_credit(self):
        self.assertAlmostEqual(auc_rank([0.5], [0.5]), 0.5)

    def test_rejects_nan_score(self):
        self._write(self.dev, [{"language": "hindi", "condition": "clean_close", "trial_type": "genuine", "score": "NaN"}])
        with self.assertRaises(EvaluationError):
            load_trials(self.dev, "development")

    def test_rejects_float_schema_version_even_when_numerically_one(self):
        data = json.loads(self.att.read_text(encoding="utf-8"))
        data["schema_version"] = 1.0
        self.att.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaisesRegex(EvaluationError, "expected integer 1"):
            load_attestation(self.att)

    def test_zero_false_accept_sample_size_for_one_percent_target(self):
        self.assertEqual(minimum_zero_event_trials(0.01), 381)

    def test_zero_false_accept_sample_size_rejects_invalid_target(self):
        for target in (0.0, 1.0, float("nan"), float("inf"), 5e-324):
            with self.subTest(target=target):
                with self.assertRaises(EvaluationError):
                    minimum_zero_event_trials(target)

    def test_report_discloses_trial_independence_assumption(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        report = run_evaluation(args)["report"]
        caveat = report["protocol"]["confidence_interval_caveat"]
        self.assertIn("repeated-speaker dependence", caveat)
        cluster_protocol = report["protocol"]["speaker_cluster_bootstrap"]
        self.assertEqual(cluster_protocol["replicates"], 1000)
        self.assertFalse(cluster_protocol["threshold_reestimated_in_bootstrap"])
        overall_cluster = report["heldout"]["overall"]["metrics"]["speaker_cluster_bootstrap_95"]
        self.assertEqual(overall_cluster["far"]["status"], "AVAILABLE")
        self.assertEqual(overall_cluster["frr"]["status"], "AVAILABLE")
        self.assertIn(
            "far_95_upper_within_target",
            report["threshold_selection"]["development_metrics_at_threshold"],
        )
        self.assertEqual(
            report["protocol"]["impostor_trials_needed_for_zero_false_accept_Wilson_upper_within_target"],
            381,
        )

    def test_output_cannot_overwrite_input_even_when_output_dir_is_input_parent(self):
        # Place an input at the exact report output path to exercise overwrite protection.
        collision_dir = self.root / "collision"
        collision_dir.mkdir()
        collision_input = collision_dir / "speaker-evaluation-report.json"
        collision_input.write_text(self.dev.read_text(encoding="utf-8"), encoding="utf-8")
        args = Namespace(
            development=str(collision_input), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(collision_dir), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        before = collision_input.read_bytes()
        with self.assertRaisesRegex(EvaluationError, "overwrite an input file"):
            run_evaluation(args)
        self.assertEqual(collision_input.read_bytes(), before)

    def test_strict_csv_parser_rejects_unterminated_quoted_field(self):
        self.dev.write_text(
            'language,condition,trial_type,score,enrolled_speaker_token,probe_speaker_token\n'
            '"hindi,clean_close,genuine,0.9,00000000000000010000000000000001,00000000000000010000000000000001\n',
            encoding="utf-8",
        )
        with self.assertRaisesRegex(EvaluationError, "Cannot parse development CSV"):
            load_trials(self.dev, "development")

    def test_rejects_csv_exceeding_input_byte_limit(self):
        original = evaluator.MAX_TRIALS_CSV_BYTES
        try:
            evaluator.MAX_TRIALS_CSV_BYTES = 8
            with self.assertRaisesRegex(EvaluationError, "exceeds its configured safety limit"):
                load_trials(self.dev, "development")
        finally:
            evaluator.MAX_TRIALS_CSV_BYTES = original

    def test_report_input_hashes_match_exact_bytes_parsed(self):
        import hashlib
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        report = run_evaluation(args)["report"]
        self.assertEqual(report["input_sha256"]["development_csv"], hashlib.sha256(self.dev.read_bytes()).hexdigest())
        self.assertEqual(report["input_sha256"]["heldout_csv"], hashlib.sha256(self.held.read_bytes()).hexdigest())
        self.assertEqual(report["input_sha256"]["split_attestation_json"], hashlib.sha256(self.att.read_bytes()).hexdigest())

    def test_perfect_ordering_auc_is_one_and_reverse_ordering_is_zero(self):
        self.assertAlmostEqual(auc_rank([0.8, 0.9], [0.1, 0.2]), 1.0)
        self.assertAlmostEqual(auc_rank([0.1, 0.2], [0.8, 0.9]), 0.0)

    def test_zero_false_accept_wilson_upper_is_below_one_percent_at_381_trials(self):
        from tools.speaker_eval_stratified import wilson_interval
        self.assertLessEqual(wilson_interval(0, 381)[1], 0.01)
        self.assertGreater(wilson_interval(0, 380)[1], 0.01)

    def test_attestation_input_size_is_bounded(self):
        original = evaluator.MAX_ATTESTATION_BYTES
        try:
            evaluator.MAX_ATTESTATION_BYTES = 8
            with self.assertRaisesRegex(EvaluationError, "exceeds its configured safety limit"):
                load_attestation(self.att)
        finally:
            evaluator.MAX_ATTESTATION_BYTES = original

    def test_invalid_utf8_csv_is_reported_without_echoing_contents(self):
        self.dev.write_bytes(b"language,condition,trial_type,score\n\xff\xfe")
        with self.assertRaisesRegex(EvaluationError, "Cannot parse development CSV: UnicodeDecodeError"):
            load_trials(self.dev, "development")

    def test_trial_loader_digest_is_for_loaded_bytes(self):
        import hashlib
        rows, digest = load_trials_with_digest(self.dev, "development")
        self.assertEqual(len(rows), 140)
        self.assertEqual(digest, hashlib.sha256(self.dev.read_bytes()).hexdigest())
        attestation, attestation_digest = load_attestation_with_digest(self.att)
        self.assertEqual(attestation["token_scheme"], "random_128_bit_hex")
        self.assertEqual(attestation_digest, hashlib.sha256(self.att.read_bytes()).hexdigest())

    def test_auc_matches_pairwise_reference_across_seeded_random_scores(self):
        rng = random.Random(20261220)
        for _ in range(100):
            genuine = [rng.choice([0.1, 0.2, 0.3, 0.4, 0.5]) for _ in range(rng.randint(2, 12))]
            impostor = [rng.choice([0.1, 0.2, 0.3, 0.4, 0.5]) for _ in range(rng.randint(2, 12))]
            expected = sum(
                1.0 if g > i else 0.5 if g == i else 0.0
                for g in genuine for i in impostor
            ) / (len(genuine) * len(impostor))
            self.assertAlmostEqual(auc_rank(genuine, impostor), expected)

    def test_threshold_equality_is_classified_as_genuine(self):
        from tools.speaker_eval_stratified import rates
        metrics = rates([
            {"trial_type": "genuine", "score": 0.5},
            {"trial_type": "genuine", "score": 0.49},
            {"trial_type": "impostor", "score": 0.5},
            {"trial_type": "impostor", "score": 0.4},
        ], threshold=0.5)
        self.assertEqual(metrics["false_accepts"], 1)
        self.assertEqual(metrics["false_rejects"], 1)

    def test_group_status_vocabulary_never_contains_pass(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        report = run_evaluation(args)["report"]
        statuses = [report["heldout"]["overall"]["status"]]
        for key in ("by_language", "by_condition", "by_language_and_condition"):
            statuses.extend(x["status"] for x in report["heldout"]["groups"][key])
        self.assertTrue(statuses)
        self.assertTrue(set(statuses).issubset({"EVALUATED", "INSUFFICIENT"}))

    def test_speaker_cluster_bootstrap_is_deterministic_and_bounded(self):
        from tools.speaker_eval_stratified import speaker_cluster_bootstrap
        rows = self._rows(120, 180, "hindi", "clean_close", speaker_count=12, token_seed=33)
        first = speaker_cluster_bootstrap(rows, threshold=0.70, replicates=300, seed=1234)
        second = speaker_cluster_bootstrap(rows, threshold=0.70, replicates=300, seed=1234)
        self.assertEqual(first, second)
        self.assertEqual(first["far"]["status"], "AVAILABLE")
        self.assertEqual(first["frr"]["status"], "AVAILABLE")
        for metric in (first["far"], first["frr"]):
            low, high = metric["percentile_95"]
            self.assertGreaterEqual(low, 0.0)
            self.assertLessEqual(high, 1.0)
            self.assertLessEqual(low, high)

    def test_cluster_bootstrap_exposes_speaker_level_concentration_hidden_by_trial_wilson(self):
        from tools.speaker_eval_stratified import rates, speaker_cluster_bootstrap
        speakers = [f"{index + 1:032x}" for index in range(10)]
        rows = []
        # One probe speaker is responsible for every false accept. There are
        # many repeated scores, but only one problematic probe-speaker cluster.
        for enrolled in speakers:
            for probe in speakers:
                if enrolled == probe:
                    continue
                for _ in range(5):
                    rows.append({
                        "trial_type": "impostor",
                        "score": 0.9 if probe == speakers[0] else 0.1,
                        "enrolled_speaker_token": enrolled,
                        "probe_speaker_token": probe,
                    })
        for token in speakers:
            for _ in range(10):
                rows.append({
                    "trial_type": "genuine", "score": 0.8,
                    "enrolled_speaker_token": token, "probe_speaker_token": token,
                })
        independent = rates(rows, 0.5)["far_wilson_95"]
        clustered = speaker_cluster_bootstrap(rows, 0.5, replicates=2000, seed=4)["far"]["percentile_95"]
        self.assertEqual(rates(rows, 0.5)["far"], 0.10)
        self.assertGreater(clustered[1], independent[1])
        self.assertEqual(clustered[0], 0.0)

    def test_speaker_cluster_bootstrap_marks_single_cluster_metrics_unavailable(self):
        from tools.speaker_eval_stratified import speaker_cluster_bootstrap
        token_a = "a" * 32
        token_b = "b" * 32
        rows = [
            {"trial_type": "genuine", "score": 0.9, "enrolled_speaker_token": token_a, "probe_speaker_token": token_a},
            {"trial_type": "impostor", "score": 0.2, "enrolled_speaker_token": token_a, "probe_speaker_token": token_b},
        ]
        result = speaker_cluster_bootstrap(rows, threshold=0.5, replicates=200, seed=8)
        self.assertEqual(result["frr"]["status"], "UNAVAILABLE_INSUFFICIENT_GENUINE_SPEAKER_CLUSTERS")
        self.assertEqual(result["far"]["status"], "UNAVAILABLE_INSUFFICIENT_CLUSTERS_OR_SPARSE_PAIR_GRAPH")
        self.assertIsNone(result["frr"]["percentile_95"])
        self.assertIsNone(result["far"]["percentile_95"])

    def test_speaker_cluster_bootstrap_rejects_unsafe_replicate_and_seed_values(self):
        from tools.speaker_eval_stratified import speaker_cluster_bootstrap
        rows = self._rows(4, 4, "hindi", "clean_close", speaker_count=4, token_seed=44)
        for reps, seed in ((199, 1), (10001, 1), (True, 1), (200, -1), (200, 2**32), (200, True)):
            with self.subTest(reps=reps, seed=seed):
                with self.assertRaises(EvaluationError):
                    speaker_cluster_bootstrap(rows, threshold=0.5, replicates=reps, seed=seed)

    def test_report_does_not_emit_any_speaker_tokens_after_cluster_bootstrap(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50, bootstrap_replicates=250, bootstrap_seed=77,
        )
        report = run_evaluation(args)["report"]
        serialized = json.dumps(report)
        for row in load_trials(self.dev, "development") + load_trials(self.held, "held-out"):
            self.assertNotIn(row["enrolled_speaker_token"], serialized)
            self.assertNotIn(row["probe_speaker_token"], serialized)
        self.assertEqual(report["protocol"]["speaker_cluster_bootstrap"]["replicates"], 250)
        self.assertEqual(report["protocol"]["speaker_cluster_bootstrap"]["base_seed"], 77)

    def test_cluster_bootstrap_does_not_change_frozen_threshold_when_heldout_changes(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50, bootstrap_replicates=200, bootstrap_seed=91,
        )
        first = run_evaluation(args)["report"]["threshold_selection"]["threshold"]
        changed = self._rows(80, 80, "hindi", "background_noise", 10, 2)
        self._write(self.held, changed)
        args.output_dir = str(self.root / "cluster-threshold-check")
        second = run_evaluation(args)["report"]["threshold_selection"]["threshold"]
        self.assertEqual(first, second)


    def test_v2_evaluates_enrollment_to_probe_language_pairs(self):
        self._write(
            self.dev,
            self._rows_v2(70, 70, "hindi", "hindi", "clean_close", 20, 1),
            evaluator.CSV_COLUMNS_V2,
        )
        self._write(
            self.held,
            self._rows_v2(60, 60, "hindi", "marathi", "background_noise", 10, 2),
            evaluator.CSV_COLUMNS_V2,
        )
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
            bootstrap_replicates=200, bootstrap_seed=23,
        )
        report = run_evaluation(args)["report"]
        self.assertEqual(report["privacy"]["input_schema_version"], 2)
        self.assertEqual(report["privacy"]["input_columns"], evaluator.CSV_COLUMNS_V2)
        self.assertTrue(report["protocol"]["cross_language_evaluation_supported_by_input_schema"])
        pair = next(
            item for item in report["heldout"]["groups"]["by_enrollment_probe_language"]
            if item["enrollment_language"] == "hindi" and item["probe_language"] == "marathi"
        )
        self.assertEqual(pair["genuine_trials"], 60)
        self.assertEqual(pair["impostor_trials"], 60)
        self.assertEqual(pair["status"], "EVALUATED")
        pair_condition = next(
            item for item in report["heldout"]["groups"]["by_language_pair_and_condition"]
            if item["enrollment_language"] == "hindi"
            and item["probe_language"] == "marathi"
            and item["condition"] == "background_noise"
        )
        self.assertEqual(pair_condition["status"], "EVALUATED")
        coverage = next(
            item for item in report["protocol"]["heldout_language_pair_coverage"]
            if item["enrollment_language"] == "hindi" and item["probe_language"] == "marathi"
        )
        self.assertTrue(coverage["cross_language"])
        self.assertEqual(coverage["genuine_trials"], 60)
        self.assertEqual(coverage["impostor_trials"], 60)
        # The compatibility language view is explicitly the probe language.
        marathi = next(
            item for item in report["heldout"]["groups"]["by_language"]
            if item["language"] == "marathi"
        )
        self.assertEqual(marathi["genuine_trials"], 60)

    def test_legacy_v1_cannot_claim_cross_language_coverage(self):
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
            bootstrap_replicates=200, bootstrap_seed=24,
        )
        report = run_evaluation(args)["report"]
        self.assertEqual(report["privacy"]["input_schema_version"], 1)
        self.assertFalse(report["protocol"]["cross_language_evaluation_supported_by_input_schema"])
        self.assertIn("cannot identify or evaluate cross-language", report["protocol"]["language_pair_semantics"])
        off_diagonal = next(
            item for item in report["heldout"]["groups"]["by_enrollment_probe_language"]
            if item["enrollment_language"] == "hindi" and item["probe_language"] == "marathi"
        )
        self.assertEqual(off_diagonal["status"], "INSUFFICIENT")
        self.assertEqual(off_diagonal["genuine_trials"], 0)

    def test_development_and_heldout_must_use_same_csv_schema(self):
        self._write(
            self.held,
            self._rows_v2(60, 60, "hindi", "marathi", "background_noise", 10, 2),
            evaluator.CSV_COLUMNS_V2,
        )
        args = Namespace(
            development=str(self.dev), heldout=str(self.held), attestation=str(self.att),
            output_dir=str(self.out), target_far=0.01, max_dev_frr=0.20,
            min_dev_per_class=50, min_group_per_class=50,
        )
        with self.assertRaisesRegex(EvaluationError, "same approved schema"):
            run_evaluation(args)

    def test_v2_rejects_unsupported_probe_language(self):
        rows = self._rows_v2(70, 70, "hindi", "marathi", "clean_close", 20, 1)
        rows[0]["probe_language"] = "Prince"
        self._write(self.dev, rows, evaluator.CSV_COLUMNS_V2)
        with self.assertRaisesRegex(EvaluationError, "unsupported probe_language"):
            load_trials(self.dev, "development")

    def test_v2_rejects_personal_identifier_columns(self):
        rows = self._rows_v2(70, 70, "hindi", "marathi", "clean_close", 20, 1)
        self._write(
            self.dev,
            rows,
            evaluator.CSV_COLUMNS_V2 + ["speaker_name"],
        )
        with self.assertRaisesRegex(EvaluationError, "approved schema"):
            load_trials(self.dev, "development")



if __name__ == "__main__":
    unittest.main()
