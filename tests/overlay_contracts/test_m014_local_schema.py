"""SQLite contract tests for the detached M014 local-data schema reference."""
from __future__ import annotations

import sqlite3
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = ROOT / "reference" / "m014" / "sql" / "local_data_schema_v1.sql"
FTS = ROOT / "reference" / "m014" / "sql" / "local_data_fts5_optional_v1.sql"


class M014LocalSchemaTests(unittest.TestCase):
    def setUp(self) -> None:
        self.db = sqlite3.connect(":memory:")
        self.db.row_factory = sqlite3.Row
        self.db.executescript(SCHEMA.read_text(encoding="utf-8"))

    def tearDown(self) -> None:
        self.db.close()

    def insert_note(self, note_id: str = "n1", title: str = "Project", body: str = "private note") -> None:
        self.db.execute(
            "INSERT INTO noryx_notes(id,title,body,created_at_ms,updated_at_ms) VALUES(?,?,?,?,?)",
            (note_id, title, body, 1000, 1000),
        )

    def test_schema_creates_expected_local_tables(self) -> None:
        names = {r[0] for r in self.db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        self.assertTrue({"noryx_local_schema", "noryx_notes", "noryx_reminders", "noryx_document_grants"}.issubset(names))

    def test_schema_is_idempotent(self) -> None:
        self.db.executescript(SCHEMA.read_text(encoding="utf-8"))
        self.assertEqual(1, self.db.execute("SELECT count(*) FROM noryx_local_schema").fetchone()[0])

    def test_note_insert_update_and_soft_delete(self) -> None:
        self.insert_note()
        self.db.execute("UPDATE noryx_notes SET title=?, updated_at_ms=? WHERE id=?", ("Updated", 1100, "n1"))
        self.db.execute("UPDATE noryx_notes SET deleted_at_ms=?, updated_at_ms=? WHERE id=?", (1200, 1200, "n1"))
        row = self.db.execute("SELECT title, revision, deleted_at_ms FROM noryx_notes WHERE id='n1'").fetchone()
        self.assertEqual(("Updated", 3, 1200), tuple(row))

    def test_empty_note_is_rejected(self) -> None:
        with self.assertRaises(sqlite3.IntegrityError):
            self.insert_note(title="  ", body="\n ")

    def test_note_revision_is_incremented_by_content_or_deletion_changes(self) -> None:
        self.insert_note()
        self.db.execute("UPDATE noryx_notes SET body='changed', updated_at_ms=1100 WHERE id='n1'")
        self.assertEqual(2, self.db.execute("SELECT revision FROM noryx_notes WHERE id='n1'").fetchone()[0])
        self.db.execute("UPDATE noryx_notes SET deleted_at_ms=1200, updated_at_ms=1200 WHERE id='n1'")
        self.assertEqual(3, self.db.execute("SELECT revision FROM noryx_notes WHERE id='n1'").fetchone()[0])

    def test_note_timestamps_and_revision_are_constrained(self) -> None:
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_notes VALUES('bad','','x',100,99,NULL,1)")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_notes VALUES('bad2','','x',100,100,NULL,0)")

    def test_reminder_requires_valid_title_timezone_and_state(self) -> None:
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,created_at_ms,updated_at_ms) VALUES('r1',' ',10,'Asia/Kolkata',1,1)")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,state,created_at_ms,updated_at_ms) VALUES('r2','Exam',10,'Asia/Kolkata','unknown',1,1)")

    def test_reminder_schedule_revision_and_notification_id_are_unique(self) -> None:
        args = ("r1", "Exam", 2000, "Asia/Kolkata", "scheduled", 2, 17, 1000, 1000)
        self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,state,schedule_revision,notification_id,created_at_ms,updated_at_ms) VALUES(?,?,?,?,?,?,?,?,?)", args)
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,state,schedule_revision,notification_id,created_at_ms,updated_at_ms) VALUES(?,?,?,?,?,?,?,?,?)", ("r2", "Other", 3000, "Asia/Kolkata", "pending", 1, 17, 1000, 1000))
        self.db.execute("UPDATE noryx_reminders SET due_at_ms=4000, state='pending', updated_at_ms=1100 WHERE id='r1'")
        self.assertEqual((3, "pending", None), tuple(self.db.execute("SELECT schedule_revision,state,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))

    def test_reminder_note_reference_is_set_null_when_note_removed(self) -> None:
        self.insert_note()
        self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,created_at_ms,updated_at_ms,source_note_id) VALUES('r1','Review',2000,'Asia/Kolkata',1000,1000,'n1')")
        self.db.execute("DELETE FROM noryx_notes WHERE id='n1'")
        self.assertIsNone(self.db.execute("SELECT source_note_id FROM noryx_reminders WHERE id='r1'").fetchone()[0])


    def test_pending_to_scheduled_preserves_new_alarm_but_cancellation_invalidates_it(self) -> None:
        self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,state,schedule_revision,created_at_ms,updated_at_ms) VALUES('r1','Exam',2000,'Asia/Kolkata','pending',3,1000,1000)")
        # Scheduler installs the alarm for revision 3, then persists the ID and
        # marks the row scheduled. This must not invalidate its own new alarm.
        self.db.execute("UPDATE noryx_reminders SET state='scheduled', notification_id=81, updated_at_ms=1100 WHERE id='r1'")
        self.assertEqual((3, 'scheduled', 81), tuple(self.db.execute("SELECT schedule_revision,state,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))
        # Cancellation invalidates the already-installed notification ID.
        self.db.execute("UPDATE noryx_reminders SET state='cancelled', updated_at_ms=1200 WHERE id='r1'")
        self.assertEqual((4, 'cancelled', None), tuple(self.db.execute("SELECT schedule_revision,state,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))

    def test_completed_reminder_reactivation_requires_new_revision_before_schedule(self) -> None:
        self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,state,schedule_revision,notification_id,created_at_ms,updated_at_ms) VALUES('r1','Exam',2000,'Asia/Kolkata','scheduled',8,91,1000,1000)")
        self.db.execute("UPDATE noryx_reminders SET state='completed', updated_at_ms=1100 WHERE id='r1'")
        self.assertEqual((9, None), tuple(self.db.execute("SELECT schedule_revision,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))
        self.db.execute("UPDATE noryx_reminders SET state='pending', due_at_ms=3000, updated_at_ms=1200 WHERE id='r1'")
        self.assertEqual((10, None), tuple(self.db.execute("SELECT schedule_revision,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))
        self.db.execute("UPDATE noryx_reminders SET state='scheduled', notification_id=92, updated_at_ms=1300 WHERE id='r1'")
        self.assertEqual((10, 92), tuple(self.db.execute("SELECT schedule_revision,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))

    def test_document_uri_grant_flags_are_boolean(self) -> None:
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_document_grants(content_uri,display_name,persisted_read,persisted_write,granted_at_ms) VALUES('content://provider/document/1','doc.pdf',2,0,10)")

    def test_document_grant_requires_content_uri_and_a_real_capability(self) -> None:
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_document_grants(content_uri,display_name,persisted_read,persisted_write,granted_at_ms) VALUES('/storage/emulated/0/Downloads/a.pdf','a.pdf',1,0,10)")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("INSERT INTO noryx_document_grants(content_uri,display_name,persisted_read,persisted_write,granted_at_ms) VALUES('content://provider/document/2','a.pdf',0,0,10)")

    def test_reminder_schedule_change_auto_increments_revision_and_invalidates_old_alarm(self) -> None:
        self.db.execute("INSERT INTO noryx_reminders(id,title,due_at_ms,timezone_id,state,schedule_revision,notification_id,created_at_ms,updated_at_ms) VALUES('r1','Exam',2000,'Asia/Kolkata','scheduled',4,71,1000,1000)")
        self.db.execute("UPDATE noryx_reminders SET due_at_ms=3000, state='pending', updated_at_ms=1100 WHERE id='r1'")
        self.assertEqual((5, None), tuple(self.db.execute("SELECT schedule_revision,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))
        self.db.execute("UPDATE noryx_reminders SET notification_id=72, state='scheduled', updated_at_ms=1200 WHERE id='r1'")
        self.assertEqual((5, 72), tuple(self.db.execute("SELECT schedule_revision,notification_id FROM noryx_reminders WHERE id='r1'").fetchone()))


    def test_document_grant_permission_change_increments_revision(self) -> None:
        self.db.execute("INSERT INTO noryx_document_grants(content_uri,display_name,persisted_read,persisted_write,granted_at_ms) VALUES('content://provider/document/1','doc.pdf',1,0,10)")
        self.db.execute("UPDATE noryx_document_grants SET persisted_write=1 WHERE content_uri='content://provider/document/1'")
        self.assertEqual((1, 1, 2), tuple(self.db.execute("SELECT persisted_read,persisted_write,revision FROM noryx_document_grants").fetchone()))
        self.db.execute("UPDATE noryx_document_grants SET persisted_read=0 WHERE content_uri='content://provider/document/1'")
        self.assertEqual((0, 1, 3), tuple(self.db.execute("SELECT persisted_read,persisted_write,revision FROM noryx_document_grants").fetchone()))

    def test_document_uri_grant_can_be_marked_revoked(self) -> None:
        self.db.execute("INSERT INTO noryx_document_grants(content_uri,display_name,persisted_read,persisted_write,granted_at_ms) VALUES('content://provider/document/1','doc.pdf',1,0,10)")
        self.db.execute("UPDATE noryx_document_grants SET revoked_at_ms=20 WHERE content_uri='content://provider/document/1'")
        self.assertEqual((20, 2), tuple(self.db.execute("SELECT revoked_at_ms,revision FROM noryx_document_grants").fetchone()))

    def test_fts5_optional_schema_indexes_and_updates_notes_when_available(self) -> None:
        try:
            self.db.executescript(FTS.read_text(encoding="utf-8"))
        except sqlite3.OperationalError as exc:
            self.skipTest(f"SQLite build does not include FTS5: {exc}")
        self.insert_note(title="Japanese study", body="Marathi and Hindi language notes")
        hits = self.db.execute("SELECT n.id FROM noryx_notes_fts f JOIN noryx_notes n ON n.rowid=f.rowid WHERE noryx_notes_fts MATCH 'Japanese'").fetchall()
        self.assertEqual(["n1"], [r[0] for r in hits])
        self.db.execute("UPDATE noryx_notes SET title='Mathematics', body='linear algebra', updated_at_ms=1100 WHERE id='n1'")
        old_hits = self.db.execute("SELECT rowid FROM noryx_notes_fts WHERE noryx_notes_fts MATCH 'Japanese'").fetchall()
        new_hits = self.db.execute("SELECT rowid FROM noryx_notes_fts WHERE noryx_notes_fts MATCH 'algebra'").fetchall()
        self.assertEqual([], old_hits)
        self.assertEqual(1, len(new_hits))

    def test_fts5_optional_schema_rebuilds_preexisting_notes(self) -> None:
        self.insert_note(title="Existing record", body="legacy material")
        try:
            self.db.executescript(FTS.read_text(encoding="utf-8"))
        except sqlite3.OperationalError as exc:
            self.skipTest(f"SQLite build does not include FTS5: {exc}")
        rows = self.db.execute("SELECT rowid FROM noryx_notes_fts WHERE noryx_notes_fts MATCH 'legacy'").fetchall()
        self.assertEqual(1, len(rows))

    def test_fts5_soft_deleted_records_are_excluded_by_required_join_filter(self) -> None:
        try:
            self.db.executescript(FTS.read_text(encoding="utf-8"))
        except sqlite3.OperationalError as exc:
            self.skipTest(f"SQLite build does not include FTS5: {exc}")
        self.insert_note(title="Secret", body="meeting notes")
        self.db.execute("UPDATE noryx_notes SET deleted_at_ms=1100, updated_at_ms=1100 WHERE id='n1'")
        active = self.db.execute("SELECT n.id FROM noryx_notes_fts f JOIN noryx_notes n ON n.rowid=f.rowid WHERE noryx_notes_fts MATCH 'meeting' AND n.deleted_at_ms IS NULL").fetchall()
        self.assertEqual([], active)


if __name__ == "__main__":
    unittest.main()
