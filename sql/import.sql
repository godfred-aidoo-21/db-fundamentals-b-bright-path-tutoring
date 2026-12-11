-- SQL-only import entry point. Run from the repository root with psql -f sql/import.sql.
-- Client-side COPY reads local CSV files. Relative include resolves seed.sql beside this file.
BEGIN ISOLATION LEVEL SERIALIZABLE;
-- Stable import lock key: serialize initial CSV imports within this database.
-- Keep this key shared by every import entry point. It is released at transaction end.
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
CREATE TEMP TABLE incoming_tutor ON COMMIT DROP AS SELECT tutor,subjects FROM bright_path_import.source_tutor WITH NO DATA;
ALTER TABLE incoming_tutor ADD COLUMN source_row integer GENERATED ALWAYS AS IDENTITY;
\copy incoming_tutor (tutor,subjects) FROM 'data/tutors.csv' WITH (FORMAT csv, HEADER MATCH, FORCE_NOT_NULL (tutor,subjects))
CREATE TEMP TABLE incoming_rate ON COMMIT DROP AS SELECT student_name,old_rate_ghs,new_rate_ghs,effective_from,changed_by FROM bright_path_import.source_rate WITH NO DATA;
ALTER TABLE incoming_rate ADD COLUMN source_row integer GENERATED ALWAYS AS IDENTITY;
\copy incoming_rate (student_name,old_rate_ghs,new_rate_ghs,effective_from,changed_by) FROM 'data/rate_changes.csv' WITH (FORMAT csv, HEADER MATCH, FORCE_NOT_NULL (student_name,old_rate_ghs,new_rate_ghs,effective_from,changed_by))
CREATE TEMP TABLE incoming_session ON COMMIT DROP AS SELECT session_id,student_name,guardian_name,guardian_phone,guardian_email,tutor,subject,scheduled_for,duration_min,status,rescheduled_from,hourly_rate_ghs,progress_notes FROM bright_path_import.source_session WITH NO DATA;
ALTER TABLE incoming_session ADD COLUMN source_row integer GENERATED ALWAYS AS IDENTITY;
\copy incoming_session (session_id,student_name,guardian_name,guardian_phone,guardian_email,tutor,subject,scheduled_for,duration_min,status,rescheduled_from,hourly_rate_ghs,progress_notes) FROM 'data/sessions.csv' WITH (FORMAT csv, HEADER MATCH, FORCE_NOT_NULL (session_id,student_name,guardian_name,guardian_phone,guardian_email,tutor,subject,scheduled_for,duration_min,status,rescheduled_from,hourly_rate_ghs,progress_notes))
DO $$ BEGIN
    IF NOT EXISTS(SELECT FROM incoming_tutor)
       OR NOT EXISTS(SELECT FROM incoming_rate)
       OR NOT EXISTS(SELECT FROM incoming_session) THEN
        RAISE EXCEPTION 'All three CSV files must contain source records';
    END IF;
END $$;
CREATE TEMP VIEW incoming_fingerprint AS
SELECT encode(sha256(convert_to(jsonb_build_object(
    'tutors',(SELECT jsonb_agg(to_jsonb(t) ORDER BY source_row) FROM incoming_tutor t),
    'rates',(SELECT jsonb_agg(to_jsonb(r) ORDER BY source_row) FROM incoming_rate r),
    'sessions',(SELECT jsonb_agg(to_jsonb(s) ORDER BY source_row) FROM incoming_session s)
)::text,'UTF8')),'hex') AS fingerprint;
-- Compare preserved fields as well as new fingerprints so databases populated
-- by the previous loader remain safely rerunnable without changing their data.
SELECT EXISTS (
    SELECT FROM bright_path_import.batch b
    WHERE b.fingerprint=(SELECT fingerprint FROM incoming_fingerprint)
       OR encode(sha256(convert_to(jsonb_build_object(
           'tutors',(SELECT jsonb_agg(to_jsonb(t)-'batch_id' ORDER BY source_row) FROM bright_path_import.source_tutor t WHERE t.batch_id=b.batch_id),
           'rates',(SELECT jsonb_agg(to_jsonb(r)-'batch_id' ORDER BY source_row) FROM bright_path_import.source_rate r WHERE r.batch_id=b.batch_id),
           'sessions',(SELECT jsonb_agg(to_jsonb(s)-'batch_id' ORDER BY source_row) FROM bright_path_import.source_session s WHERE s.batch_id=b.batch_id)
       )::text,'UTF8')),'hex')=(SELECT fingerprint FROM incoming_fingerprint)
) AS already_loaded \gset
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
    INSERT INTO bright_path_import.batch(fingerprint) SELECT fingerprint FROM incoming_fingerprint RETURNING batch_id \gset
    SET LOCAL bright_path.import_mode='on';
    SET LOCAL TIME ZONE 'Africa/Accra';
    INSERT INTO bright_path_import.source_tutor(batch_id,source_row,tutor,subjects) SELECT :batch_id,source_row,tutor,subjects FROM incoming_tutor;
    INSERT INTO bright_path_import.source_rate(batch_id,source_row,student_name,old_rate_ghs,new_rate_ghs,effective_from,changed_by) SELECT :batch_id,source_row,student_name,old_rate_ghs,new_rate_ghs,effective_from,changed_by FROM incoming_rate;
    INSERT INTO bright_path_import.source_session(batch_id,source_row,session_id,student_name,guardian_name,guardian_phone,guardian_email,tutor,subject,scheduled_for,duration_min,status,rescheduled_from,hourly_rate_ghs,progress_notes) SELECT :batch_id,source_row,session_id,student_name,guardian_name,guardian_phone,guardian_email,tutor,subject,scheduled_for,duration_min,status,rescheduled_from,hourly_rate_ghs,progress_notes FROM incoming_session;
    \ir seed.sql
    SET CONSTRAINTS ALL IMMEDIATE;
    \echo Import completed. Review bright_path_import.issue before using report totals.
COMMIT;
