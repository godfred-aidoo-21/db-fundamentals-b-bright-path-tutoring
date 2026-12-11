-- Executed by scripts/import_data.py, which supplies CSV data and the fingerprint.
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT pg_advisory_xact_lock(720251228);
CREATE SCHEMA IF NOT EXISTS bright_path_import;
REVOKE ALL ON SCHEMA bright_path_import FROM PUBLIC;
CREATE TABLE IF NOT EXISTS bright_path_import.batch (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    fingerprint text NOT NULL UNIQUE CHECK (fingerprint ~ '^[a-f0-9]{64}$'),
    imported_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    reporting_baseline date NOT NULL DEFAULT DATE '2025-02-01'
);
CREATE TABLE IF NOT EXISTS bright_path_import.source_tutor (
    batch_id bigint NOT NULL REFERENCES bright_path_import.batch,
    source_row integer NOT NULL, tutor text NOT NULL, subjects text NOT NULL,
    PRIMARY KEY(batch_id, source_row)
);
CREATE TABLE IF NOT EXISTS bright_path_import.source_rate (
    batch_id bigint NOT NULL REFERENCES bright_path_import.batch,
    source_row integer NOT NULL, student_name text NOT NULL, old_rate_ghs text NOT NULL,
    new_rate_ghs text NOT NULL, effective_from text NOT NULL, changed_by text NOT NULL,
    PRIMARY KEY(batch_id, source_row)
);
CREATE TABLE IF NOT EXISTS bright_path_import.source_session (
    batch_id bigint NOT NULL REFERENCES bright_path_import.batch,
    source_row integer NOT NULL, session_id text NOT NULL, student_name text NOT NULL,
    guardian_name text NOT NULL, guardian_phone text NOT NULL, guardian_email text NOT NULL,
    tutor text NOT NULL, subject text NOT NULL, scheduled_for text NOT NULL,
    duration_min text NOT NULL, status text NOT NULL, rescheduled_from text NOT NULL,
    hourly_rate_ghs text NOT NULL, progress_notes text NOT NULL,
    PRIMARY KEY(batch_id, source_row), UNIQUE(batch_id, session_id)
);
CREATE TABLE IF NOT EXISTS bright_path_import.issue (
    issue_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id bigint NOT NULL REFERENCES bright_path_import.batch,
    source_file text NOT NULL, source_row integer,
    code text NOT NULL, severity text NOT NULL CHECK(severity IN ('REVIEW','WARNING','ASSUMPTION')),
    detail text NOT NULL
);
CREATE TABLE IF NOT EXISTS bright_path_import.session_map (
    batch_id bigint NOT NULL, source_row integer NOT NULL,
    disposition text NOT NULL CHECK(disposition IN ('IMPORTED','HISTORY','HELD')),
    session_event_id bigint REFERENCES bright_path.session_event ON DELETE RESTRICT,
    PRIMARY KEY(batch_id,source_row),
    FOREIGN KEY(batch_id,source_row) REFERENCES bright_path_import.source_session,
    CHECK ((disposition='HELD') = (session_event_id IS NULL))
);
CREATE TABLE IF NOT EXISTS bright_path_import.rate_map (
    rate_version_id bigint PRIMARY KEY REFERENCES bright_path.rate_version ON DELETE RESTRICT,
    batch_id bigint NOT NULL REFERENCES bright_path_import.batch,
    source_row integer,
    FOREIGN KEY(batch_id,source_row) REFERENCES bright_path_import.source_rate
);
CREATE TABLE IF NOT EXISTS bright_path_import.note_map (
    batch_id bigint NOT NULL, source_row integer NOT NULL,
    note_id bigint NOT NULL UNIQUE REFERENCES bright_path.progress_note ON DELETE RESTRICT,
    PRIMARY KEY(batch_id,source_row),
    FOREIGN KEY(batch_id,source_row) REFERENCES bright_path_import.source_session
);
-- Preserve raw source fields and mappings as import evidence.
DO $$
DECLARE t text;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='bright_path_import' LOOP
        IF NOT EXISTS(SELECT FROM pg_trigger WHERE tgrelid=format('bright_path_import.%I',t)::regclass AND tgname='retain_import') THEN
            EXECUTE format('CREATE TRIGGER retain_import BEFORE UPDATE OR DELETE ON bright_path_import.%I FOR EACH ROW EXECUTE FUNCTION bright_path.reject_mutation()',t);
            EXECUTE format('CREATE TRIGGER retain_import_all BEFORE TRUNCATE ON bright_path_import.%I FOR EACH STATEMENT EXECUTE FUNCTION bright_path.reject_mutation()',t);
        END IF;
    END LOOP;
END $$;
SELECT EXISTS(SELECT FROM bright_path_import.batch WHERE fingerprint='__SOURCE_FINGERPRINT__') AS already_loaded \gset
\if :already_loaded
    \echo Source files already imported; no changes made.
    COMMIT;
    \quit
\endif
    DO $$
    BEGIN
        IF NOT pg_has_role(session_user,'bright_path_importer','MEMBER') THEN
            RAISE EXCEPTION 'Import requires the schema owner or trusted importer' USING ERRCODE='42501';
        END IF;
        IF EXISTS(SELECT FROM bright_path.student) OR EXISTS(SELECT FROM bright_path.tutor)
           OR EXISTS(SELECT FROM bright_path.guardian) OR EXISTS(SELECT FROM bright_path.subject)
           OR EXISTS(SELECT FROM bright_path.session) OR EXISTS(SELECT FROM bright_path.actor) THEN
            RAISE EXCEPTION 'Initial seed requires empty business tables; changed files need an explicit migration';
        END IF;
    END $$;
    INSERT INTO bright_path_import.batch(fingerprint) VALUES ('__SOURCE_FINGERPRINT__') RETURNING batch_id \gset
    SET LOCAL bright_path.import_mode='on';
    SET LOCAL TIME ZONE 'Africa/Accra';
    -- LOAD_CSV_DATA
    -- NORMALIZE_DATA
    SET CONSTRAINTS ALL IMMEDIATE;
    \echo Import completed. Review bright_path_import.issue before using report totals.
COMMIT;
