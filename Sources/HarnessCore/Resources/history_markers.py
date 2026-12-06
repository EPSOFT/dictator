import json
import os
import re
import sqlite3
import sys
import tempfile
from contextlib import closing
from functools import wraps
from pathlib import Path

MARKER = re.compile(Path(__file__).with_name("history-marker.regex").read_text().strip())
MIGRATION = "dictator.folded-history.v1"


def clean_text(text):
    if not isinstance(text, str) or ("expand_history" not in text and "<folded-history" not in text):
        return text
    end = len(text.rstrip())
    original_end = end
    while end and text[end - 1] in "]>":
        opening = "[" if text[end - 1] == "]" else "<"
        start = text.rfind(opening, max(0, end - 512), end)
        if start < 0 or not MARKER.fullmatch(text, start, end):
            break
        end = start
        while end and text[end - 1].isspace():
            end -= 1
    return text[:end] if end != original_end else text


def clean_row(row):
    if not isinstance(row, dict) or row.get("role") != "assistant":
        return row
    changes = {}
    for field in ("content", "api_content"):
        text = row.get(field)
        clean = clean_text(text)
        if clean != text:
            changes[field] = clean or None
    if not changes:
        return row
    cleaned = dict(row, **changes)
    if not (cleaned.get("content") or cleaned.get("api_content") or cleaned.get("tool_calls")):
        return None
    return cleaned


def install_transcript_filter():
    from agent import session_persistence
    from gateway.session_transcript import SessionTranscriptMixin

    ephemeral = session_persistence._is_ephemeral_scaffolding
    if getattr(ephemeral, "_dictator_history", False):
        return

    @wraps(ephemeral)
    def skip_row(row):
        if ephemeral(row):
            return True
        clean = clean_row(row)
        if clean is None:
            row.update(content=None, api_content=None, _empty_terminal_sentinel=True)
            return True
        if clean is not row:
            row.update(clean)
        return False

    append = SessionTranscriptMixin.append_to_transcript
    rewrite = SessionTranscriptMixin.rewrite_transcript

    @wraps(append)
    def append_clean(self, session_id, message, *args, **kwargs):
        clean = clean_row(message)
        if clean is not None:
            return append(self, session_id, clean, *args, **kwargs)

    @wraps(rewrite)
    def rewrite_clean(self, session_id, messages, *args, **kwargs):
        return rewrite(self, session_id, [clean for row in messages if (clean := clean_row(row)) is not None],
                       *args, **kwargs)

    skip_row._dictator_history = True
    session_persistence._is_ephemeral_scaffolding = skip_row
    SessionTranscriptMixin.append_to_transcript = append_clean
    SessionTranscriptMixin.rewrite_transcript = rewrite_clean


def scrub_database(path):
    if not path.is_file():
        return
    with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True, timeout=30)) as db, db:
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("BEGIN IMMEDIATE")
        columns = {column[1] for column in db.execute("PRAGMA table_info(messages)")}
        if not columns:
            return
        db.execute("CREATE TABLE IF NOT EXISTS state_meta(key TEXT PRIMARY KEY, value TEXT)")
        if db.execute("SELECT 1 FROM state_meta WHERE key=?", (MIGRATION,)).fetchone():
            return
        db.row_factory = sqlite3.Row
        changed = 0
        affected = set()
        sidecar = "api_content" if "api_content" in columns else "NULL"
        query = f"""SELECT id, session_id, role, content, {sidecar} AS api_content, tool_calls
            FROM messages WHERE id>? AND role='assistant' AND (instr(content,'expand_history') OR instr(content,'<folded-history')
            OR instr({sidecar},'expand_history') OR instr({sidecar},'<folded-history')) ORDER BY id LIMIT 128"""
        last_id = 0
        while records := db.execute(query, (last_id,)).fetchall():
            last_id = records[-1]["id"]
            for record in records:
                row = dict(record)
                if row["tool_calls"] in ("[]", "null"):
                    row["tool_calls"] = None
                clean = clean_row(row)
                if clean is row:
                    continue
                if clean is None:
                    db.execute("DELETE FROM messages WHERE id=?", (row["id"],))
                    affected.add(row["session_id"])
                elif "api_content" not in columns:
                    db.execute("UPDATE messages SET content=? WHERE id=?", (clean["content"], row["id"]))
                else:
                    db.execute("UPDATE messages SET content=?, api_content=? WHERE id=?",
                               (clean["content"], clean["api_content"], row["id"]))
                changed += 1
        session_columns = {column[1] for column in db.execute("PRAGMA table_info(sessions)")}
        revision = "transcript_revision=transcript_revision+1," if "transcript_revision" in session_columns else ""
        active = " AND active=1" if "active" in columns else ""
        for session in affected:
            db.execute(f"""UPDATE sessions SET {revision} message_count=(
                SELECT count(*) FROM messages WHERE session_id=?{active}) WHERE id=?""", (session, session))
        db.execute("INSERT INTO state_meta(key,value) VALUES(?,?)", (MIGRATION, str(changed)))
    print("history: cleaned %d session transcript rows" % changed)


def scrub_rescue_file(path):
    changed = 0
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as target:
        temporary = Path(target.name)
        try:
            with path.open("rb") as source:
                for line in source:
                    if b"expand_history" in line or b"folded-history" in line:
                        try:
                            row = json.loads(line)
                        except (ValueError, UnicodeDecodeError):
                            row = None
                        if isinstance(row, dict):
                            clean = clean_row(row)
                            if clean is not row:
                                changed += 1
                                if clean is None:
                                    continue
                                line = (json.dumps(clean, ensure_ascii=False) + "\n").encode()
                    target.write(line)
            if changed:
                target.flush()
                os.fsync(target.fileno())
                os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)
    return changed


def scrub(home):
    scrub_database(home / "state.db")
    sessions = home / "sessions"
    stamp = sessions / MIGRATION
    if sessions.is_dir() and not stamp.exists():
        changed = sum(scrub_rescue_file(path) for path in sorted(sessions.glob("*.jsonl")) if not path.is_symlink())
        stamp.touch()
        print("history: cleaned %d rescue transcript rows" % changed)


if __name__ == "__main__":
    scrub(Path(sys.argv[1]))
