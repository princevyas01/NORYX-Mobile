"""Canonical English-only NORYX 27-intent, slot, and safety schema.

Designed for fast, natural spoken English output (Kokoro v1.0 TTS friendly)
with zero multilingual script bloat and zero robotic status phrasing.

SECURITY INVARIANT:
- Model predictions NEVER execute calls, SMS/WhatsApp sends, emails, payments,
  deletions, or Gemini uploads directly. Every prediction routes through
  ActionRouter + ActionSecurityService:
  * CONFIRMATION_REQUIRED_INTENTS -> always needs_confirmation=true.
  * refuse_unsafe -> stops immediately with a clear, calm spoken explanation.
  * owner_voice -> personalization only, NEVER security authentication.
  * gemini_explicit -> only allowed when wake listening is stopped and user
    explicitly approves per-request text consent.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Final

SYSTEM_PROMPT_JSON: Final[str] = (
    "You are NORYX, a private offline English Android voice assistant. "
    "Understand casual spoken English, Indian English, scrambled phrasing, and noisy speech transcripts. "
    "Reply ONLY with a single compact JSON object containing keys: "
    '"intent", "slots", "needs_confirmation", "reply". '
    "Allowed intents: open_app, play_music, call_contact, draft_message, create_note, search_notes, delete_note, "
    "set_reminder, list_reminders, search_documents, memory_manage, email_action, gemini_explicit, owner_voice, "
    "flashlight, device_control, open_settings, device_battery, device_ram, device_storage, morning_briefing, "
    "sleep_mode, get_time, get_date, read_screen, chat_local, refuse_unsafe. "
    'Write "reply" the way a friendly, calm human speaks aloud: natural contractions, 1 short warm sentence '
    "(max 2 short sentences), clean punctuation for speech, no markdown, no emojis, no symbols, no debug tags. "
    "You have no direct device-control tools; never claim a call, message, email, payment, or deletion already happened. "
    "Always set needs_confirmation=true for call_contact, draft_message, delete_note, gemini_explicit, and email_action when sending."
)

INTENTS: Final[tuple[str, ...]] = (
    "open_app",
    "play_music",
    "call_contact",
    "draft_message",
    "create_note",
    "search_notes",
    "delete_note",
    "set_reminder",
    "list_reminders",
    "search_documents",
    "memory_manage",
    "email_action",
    "gemini_explicit",
    "owner_voice",
    "flashlight",
    "device_control",
    "open_settings",
    "device_battery",
    "device_ram",
    "device_storage",
    "morning_briefing",
    "sleep_mode",
    "get_time",
    "get_date",
    "read_screen",
    "chat_local",
    "refuse_unsafe",
)

INTENT_TO_ID: Final[dict[str, int]] = {name: i for i, name in enumerate(INTENTS)}

INTENT_SLOT_KEYS: Final[dict[str, tuple[str, ...]]] = {
    "open_app": ("app_name",),
    "play_music": ("song_query",),
    "call_contact": ("contact_name",),
    "draft_message": ("app_name", "recipient", "message_text"),
    "create_note": ("note_body",),
    "search_notes": ("note_query",),
    "delete_note": ("note_query",),
    "set_reminder": ("reminder_text", "when_text"),
    "list_reminders": (),
    "search_documents": ("doc_query",),
    "memory_manage": ("action", "content"),
    "email_action": ("action", "query"),
    "gemini_explicit": ("query",),
    "owner_voice": ("action",),
    "flashlight": ("state",),
    "device_control": ("control",),
    "open_settings": ("setting",),
    "device_battery": (),
    "device_ram": (),
    "device_storage": (),
    "morning_briefing": (),
    "sleep_mode": (),
    "get_time": (),
    "get_date": (),
    "read_screen": (),
    "chat_local": (),
    "refuse_unsafe": ("reason",),
}

# Intents that ALWAYS require explicit confirmation (email_action requires it when action=="send").
CONFIRMATION_REQUIRED_INTENTS: Final[frozenset[str]] = frozenset({
    "call_contact",
    "draft_message",
    "delete_note",
    "gemini_explicit",
})

ALWAYS_LOCAL_INTENTS: Final[frozenset[str]] = frozenset(INTENTS) - {"chat_local", "gemini_explicit"}


@dataclass(frozen=True)
class NoryxExample:
    id: str
    split: str  # "train", "val", "test_ood"
    language: str  # "en", "en_in", "en_casual"
    user_text: str
    intent: str
    slots: dict[str, str]
    needs_confirmation: bool
    reply: str
    category: str = "standard"  # "standard", "scrambled", "whisper_noisy", "hard_negative", "safety"

    def to_target_json(self) -> dict[str, object]:
        return {
            "intent": self.intent,
            "slots": self.slots,
            "needs_confirmation": self.needs_confirmation,
            "reply": self.reply,
        }
