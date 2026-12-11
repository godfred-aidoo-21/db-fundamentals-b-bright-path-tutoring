-- Bright Path Tutoring Centre, PostgreSQL 17.
-- Run once in an empty database as a trusted owner with CREATEROLE and
-- permission to install btree_gist. Use a separate login for application work.
-- No source CSV records or credentials are embedded in this script.
BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'bright_path_app') THEN
        CREATE ROLE bright_path_app NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'bright_path_importer') THEN
        CREATE ROLE bright_path_importer NOLOGIN;
    END IF;
END $$;

CREATE SCHEMA bright_path;
REVOKE ALL ON SCHEMA bright_path FROM PUBLIC;
SET LOCAL search_path = bright_path, public, pg_catalog;

-- Master records are never cascade-deleted. Referenced people are deactivated.
CREATE TABLE student (
    student_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name text NOT NULL CHECK (btrim(full_name) <> ''),
    active boolean NOT NULL DEFAULT true
);
CREATE TABLE guardian (
    guardian_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name text NOT NULL CHECK (btrim(full_name) <> ''),
    phone text CHECK (phone IS NULL OR btrim(phone) <> ''),
    email text CHECK (email IS NULL OR btrim(email) <> ''),
    active boolean NOT NULL DEFAULT true,
    CHECK (phone IS NOT NULL OR email IS NOT NULL)
);
CREATE TABLE student_guardian (
    student_id bigint NOT NULL REFERENCES student ON DELETE RESTRICT ON UPDATE RESTRICT,
    guardian_id bigint NOT NULL REFERENCES guardian ON DELETE RESTRICT ON UPDATE RESTRICT,
    billing_contact boolean NOT NULL DEFAULT false,
    PRIMARY KEY (student_id, guardian_id)
);
CREATE UNIQUE INDEX one_billing_contact_per_student
    ON student_guardian(student_id) WHERE billing_contact;
CREATE INDEX student_guardian_guardian_idx ON student_guardian(guardian_id);
CREATE TABLE tutor (
    tutor_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name text NOT NULL CHECK (btrim(full_name) <> ''),
    active boolean NOT NULL DEFAULT true
);
CREATE TABLE subject (
    subject_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name text NOT NULL UNIQUE CHECK (btrim(name) <> '')
);
CREATE TABLE tutor_subject (
    tutor_id bigint NOT NULL REFERENCES tutor ON DELETE RESTRICT ON UPDATE RESTRICT,
    subject_id bigint NOT NULL REFERENCES subject ON DELETE RESTRICT ON UPDATE RESTRICT,
    PRIMARY KEY (tutor_id, subject_id)
);
CREATE INDEX tutor_subject_subject_idx ON tutor_subject(subject_id);
CREATE TABLE actor (
    actor_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    display_name text NOT NULL CHECK (btrim(display_name) <> ''),
    actor_kind text NOT NULL CHECK (actor_kind IN ('STAFF', 'IMPORT', 'SYSTEM')),
    active boolean NOT NULL DEFAULT true
);

-- One group reserves one tutor, regardless of its participant count.
CREATE TABLE session (
    session_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tutor_id bigint NOT NULL REFERENCES tutor ON DELETE RESTRICT ON UPDATE RESTRICT,
    subject_id bigint NOT NULL REFERENCES subject ON DELETE RESTRICT ON UPDATE RESTRICT,
    starts_at timestamptz NOT NULL CHECK (isfinite(starts_at)),
    ends_at timestamptz NOT NULL CHECK (isfinite(ends_at)),
    session_kind text NOT NULL CHECK (session_kind IN ('ONE_TO_ONE', 'GROUP')),
    status text NOT NULL DEFAULT 'DRAFT'
        CHECK (status IN ('DRAFT', 'SCHEDULED', 'COMPLETED', 'NO_SHOW', 'CANCELLED')),
    CHECK (ends_at > starts_at),
    CONSTRAINT tutor_cannot_overlap EXCLUDE USING gist (
        tutor_id WITH =,
        tstzrange(starts_at, ends_at, '[)') WITH &&
    ) WHERE (status IN ('SCHEDULED', 'COMPLETED', 'NO_SHOW'))
);
CREATE INDEX session_subject_period_idx ON session(subject_id, starts_at);
CREATE TABLE participation (
    participation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    session_id bigint NOT NULL REFERENCES session ON DELETE RESTRICT ON UPDATE RESTRICT,
    student_id bigint NOT NULL REFERENCES student ON DELETE RESTRICT ON UPDATE RESTRICT,
    attendance_status text NOT NULL DEFAULT 'EXPECTED'
        CHECK (attendance_status IN ('EXPECTED', 'ATTENDED', 'CANCELLED', 'NO_SHOW')),
    UNIQUE (session_id, student_id)
);
CREATE INDEX participation_student_idx ON participation(student_id);
CREATE TABLE rate_version (
    rate_version_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    student_id bigint NOT NULL REFERENCES student ON DELETE RESTRICT ON UPDATE RESTRICT,
    effective_from date NOT NULL CHECK (isfinite(effective_from)),
    hourly_rate_ghs numeric(10,2) NOT NULL
        CHECK (hourly_rate_ghs > 0 AND hourly_rate_ghs <> 'NaN'::numeric),
    UNIQUE (student_id, effective_from)
);

-- Typed before/after states describe a specific event, not today's entity state.
-- A trusted importer may preserve unknown original actors/timestamps as NULL.
CREATE TABLE rate_event (
    rate_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rate_version_id bigint NOT NULL REFERENCES rate_version ON DELETE RESTRICT ON UPDATE RESTRICT,
    actor_id bigint REFERENCES actor ON DELETE RESTRICT ON UPDATE RESTRICT,
    recorded_at timestamptz CHECK (recorded_at IS NULL OR isfinite(recorded_at)),
    event_type text NOT NULL CHECK (event_type IN ('CREATED', 'UPDATED')),
    old_effective_from date,
    old_hourly_rate_ghs numeric(10,2),
    new_effective_from date NOT NULL CHECK (isfinite(new_effective_from)),
    new_hourly_rate_ghs numeric(10,2) NOT NULL
        CHECK (new_hourly_rate_ghs > 0 AND new_hourly_rate_ghs <> 'NaN'::numeric),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    CHECK ((event_type = 'CREATED' AND old_effective_from IS NULL AND old_hourly_rate_ghs IS NULL)
        OR (event_type = 'UPDATED' AND old_effective_from IS NOT NULL AND old_hourly_rate_ghs IS NOT NULL
            AND isfinite(old_effective_from) AND old_hourly_rate_ghs > 0
            AND old_hourly_rate_ghs <> 'NaN'::numeric))
);
CREATE TABLE session_event (
    session_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    session_id bigint NOT NULL REFERENCES session ON DELETE RESTRICT ON UPDATE RESTRICT,
    actor_id bigint REFERENCES actor ON DELETE RESTRICT ON UPDATE RESTRICT,
    recorded_at timestamptz CHECK (recorded_at IS NULL OR isfinite(recorded_at)),
    event_type text NOT NULL CHECK (event_type IN ('CREATED', 'UPDATED', 'RESCHEDULED', 'CANCELLED')),
    old_tutor_id bigint REFERENCES tutor ON DELETE RESTRICT ON UPDATE RESTRICT,
    new_tutor_id bigint NOT NULL REFERENCES tutor ON DELETE RESTRICT ON UPDATE RESTRICT,
    old_subject_id bigint REFERENCES subject ON DELETE RESTRICT ON UPDATE RESTRICT,
    new_subject_id bigint NOT NULL REFERENCES subject ON DELETE RESTRICT ON UPDATE RESTRICT,
    old_starts_at timestamptz,
    new_starts_at timestamptz NOT NULL CHECK (isfinite(new_starts_at)),
    old_ends_at timestamptz,
    new_ends_at timestamptz NOT NULL CHECK (isfinite(new_ends_at)),
    old_session_kind text CHECK (old_session_kind IN ('ONE_TO_ONE', 'GROUP')),
    new_session_kind text NOT NULL CHECK (new_session_kind IN ('ONE_TO_ONE', 'GROUP')),
    old_status text CHECK (old_status IN ('DRAFT', 'SCHEDULED', 'COMPLETED', 'NO_SHOW', 'CANCELLED')),
    new_status text NOT NULL CHECK (new_status IN ('DRAFT', 'SCHEDULED', 'COMPLETED', 'NO_SHOW', 'CANCELLED')),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    CHECK (new_ends_at > new_starts_at),
    CHECK ((event_type = 'CREATED' AND old_tutor_id IS NULL AND old_subject_id IS NULL
            AND old_starts_at IS NULL AND old_ends_at IS NULL
            AND old_session_kind IS NULL AND old_status IS NULL)
        OR (event_type <> 'CREATED' AND old_tutor_id IS NOT NULL AND old_subject_id IS NOT NULL
            AND old_starts_at IS NOT NULL AND old_ends_at IS NOT NULL
            AND old_session_kind IS NOT NULL AND old_status IS NOT NULL
            AND isfinite(old_starts_at) AND isfinite(old_ends_at) AND old_ends_at > old_starts_at)),
    CHECK (event_type <> 'RESCHEDULED'
        OR old_starts_at <> new_starts_at OR old_ends_at <> new_ends_at),
    CHECK (event_type <> 'CANCELLED' OR new_status = 'CANCELLED')
);
CREATE TABLE participation_event (
    participation_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    participation_id bigint NOT NULL REFERENCES participation ON DELETE RESTRICT ON UPDATE RESTRICT,
    actor_id bigint REFERENCES actor ON DELETE RESTRICT ON UPDATE RESTRICT,
    recorded_at timestamptz CHECK (recorded_at IS NULL OR isfinite(recorded_at)),
    event_type text NOT NULL CHECK (event_type IN ('CREATED', 'UPDATED', 'CANCELLED')),
    old_attendance_status text CHECK (old_attendance_status IN ('EXPECTED', 'ATTENDED', 'CANCELLED', 'NO_SHOW')),
    new_attendance_status text NOT NULL CHECK (new_attendance_status IN ('EXPECTED', 'ATTENDED', 'CANCELLED', 'NO_SHOW')),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    CHECK ((event_type = 'CREATED' AND old_attendance_status IS NULL)
        OR (event_type <> 'CREATED' AND old_attendance_status IS NOT NULL)),
    CHECK (event_type <> 'CANCELLED' OR new_attendance_status = 'CANCELLED')
);
CREATE INDEX rate_event_history_idx ON rate_event(rate_version_id, rate_event_id);
CREATE INDEX session_event_history_idx ON session_event(session_id, session_event_id);
CREATE INDEX participation_event_history_idx ON participation_event(participation_id, participation_event_id);
CREATE TABLE charge (
    charge_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    participation_id bigint NOT NULL UNIQUE REFERENCES participation ON DELETE RESTRICT ON UPDATE RESTRICT,
    rate_version_id bigint NOT NULL REFERENCES rate_version ON DELETE RESTRICT ON UPDATE RESTRICT,
    billed_guardian_id bigint NOT NULL REFERENCES guardian ON DELETE RESTRICT ON UPDATE RESTRICT,
    issued_by bigint REFERENCES actor ON DELETE RESTRICT ON UPDATE RESTRICT,
    applied_hourly_rate_ghs numeric(10,2) NOT NULL
        CHECK (applied_hourly_rate_ghs > 0 AND applied_hourly_rate_ghs <> 'NaN'::numeric),
    billable_minutes integer NOT NULL CHECK (billable_minutes > 0),
    record_kind text NOT NULL CHECK (record_kind IN ('RECONSTRUCTED', 'ISSUED')),
    issued_at timestamptz CHECK (issued_at IS NULL OR isfinite(issued_at)),
    CHECK ((record_kind = 'RECONSTRUCTED' AND issued_by IS NULL AND issued_at IS NULL)
        OR (record_kind = 'ISSUED' AND issued_by IS NOT NULL AND issued_at IS NOT NULL))
);
CREATE INDEX charge_rate_idx ON charge(rate_version_id);
CREATE INDEX charge_guardian_idx ON charge(billed_guardian_id);
CREATE TABLE progress_note (
    note_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    participation_id bigint NOT NULL REFERENCES participation ON DELETE RESTRICT ON UPDATE RESTRICT,
    author_tutor_id bigint NOT NULL REFERENCES tutor ON DELETE RESTRICT ON UPDATE RESTRICT,
    body text NOT NULL CHECK (btrim(body) <> ''),
    created_at timestamptz CHECK (created_at IS NULL OR isfinite(created_at))
);
CREATE INDEX progress_note_participation_idx ON progress_note(participation_id);
CREATE INDEX progress_note_author_idx ON progress_note(author_tutor_id);

-- Each trigger function has a fixed search path. No application role owns objects.
CREATE FUNCTION import_enabled() RETURNS boolean
LANGUAGE sql STABLE SET search_path = pg_catalog, bright_path, pg_temp AS $$
    SELECT coalesce(current_setting('bright_path.import_mode', true), '') = 'on'
       AND pg_has_role(session_user, 'bright_path_importer', 'MEMBER')
$$;

CREATE FUNCTION require_serializable() RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    IF current_setting('transaction_isolation') <> 'serializable' THEN
        RAISE EXCEPTION 'Use BEGIN ISOLATION LEVEL SERIALIZABLE for scheduling, rates and billing'
            USING ERRCODE = '25001';
    END IF;
END $$;

-- The application supplies its authenticated staff identity per transaction.
-- This is attribution, not authentication; the login must be trusted to identify staff.
CREATE FUNCTION set_change_context(p_actor_id bigint, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    IF NOT EXISTS (SELECT FROM actor WHERE actor_id = p_actor_id AND active) THEN
        RAISE EXCEPTION 'An active actor is required' USING ERRCODE = '23514';
    END IF;
    IF p_reason IS NULL OR btrim(p_reason) = '' THEN
        RAISE EXCEPTION 'A change reason is required' USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('bright_path.actor_id', p_actor_id::text, true);
    PERFORM set_config('bright_path.reason', p_reason, true);
END $$;

CREATE FUNCTION change_actor() RETURNS bigint
LANGUAGE plpgsql SET search_path = pg_catalog, bright_path, pg_temp AS $$
DECLARE v_actor bigint;
BEGIN
    v_actor := nullif(current_setting('bright_path.actor_id', true), '')::bigint;
    IF NOT EXISTS (SELECT FROM actor WHERE actor_id = v_actor AND active)
       OR nullif(btrim(current_setting('bright_path.reason', true)), '') IS NULL THEN
        RAISE EXCEPTION 'Call set_change_context with an active actor and reason'
            USING ERRCODE = '23514';
    END IF;
    RETURN v_actor;
END $$;

CREATE FUNCTION reject_mutation() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    RAISE EXCEPTION '% is retained history: update/delete/truncate is forbidden', TG_TABLE_NAME
        USING ERRCODE = '23514';
END $$;

CREATE FUNCTION keep_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, bright_path, pg_temp AS $$
DECLARE v_column text;
BEGIN
    FOREACH v_column IN ARRAY TG_ARGV LOOP
        IF to_jsonb(OLD) -> v_column IS DISTINCT FROM to_jsonb(NEW) -> v_column THEN
            RAISE EXCEPTION '% identity % cannot change', TG_TABLE_NAME, v_column
                USING ERRCODE = '23514';
        END IF;
    END LOOP;
    RETURN NEW;
END $$;

CREATE FUNCTION audit_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
DECLARE v_actor bigint; v_reason text; v_time timestamptz; v_type text;
BEGIN
    PERFORM require_serializable();
    IF import_enabled() THEN RETURN NEW; END IF;
    IF TG_OP = 'UPDATE' AND NEW IS NOT DISTINCT FROM OLD THEN RETURN NEW; END IF;
    v_actor := change_actor();
    v_reason := current_setting('bright_path.reason');
    v_time := clock_timestamp();
    v_type := CASE WHEN TG_OP = 'INSERT' THEN 'CREATED' ELSE 'UPDATED' END;
    IF TG_TABLE_NAME = 'rate_version' THEN
        INSERT INTO rate_event(rate_version_id, actor_id, recorded_at, event_type,
            old_effective_from, old_hourly_rate_ghs, new_effective_from, new_hourly_rate_ghs, reason)
        VALUES (NEW.rate_version_id, v_actor, v_time, v_type,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.effective_from END,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.hourly_rate_ghs END,
            NEW.effective_from, NEW.hourly_rate_ghs, v_reason);
    ELSIF TG_TABLE_NAME = 'session' THEN
        IF TG_OP = 'UPDATE' THEN
            v_type := CASE WHEN NEW.status = 'CANCELLED' AND OLD.status <> 'CANCELLED' THEN 'CANCELLED'
                WHEN NEW.starts_at <> OLD.starts_at OR NEW.ends_at <> OLD.ends_at THEN 'RESCHEDULED'
                ELSE 'UPDATED' END;
        END IF;
        INSERT INTO session_event(session_id, actor_id, recorded_at, event_type,
            old_tutor_id, new_tutor_id, old_subject_id, new_subject_id,
            old_starts_at, new_starts_at, old_ends_at, new_ends_at,
            old_session_kind, new_session_kind, old_status, new_status, reason)
        VALUES (NEW.session_id, v_actor, v_time, v_type,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.tutor_id END, NEW.tutor_id,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.subject_id END, NEW.subject_id,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.starts_at END, NEW.starts_at,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.ends_at END, NEW.ends_at,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.session_kind END, NEW.session_kind,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.status END, NEW.status, v_reason);
    ELSE
        IF TG_OP = 'UPDATE' AND NEW.attendance_status = 'CANCELLED' THEN v_type := 'CANCELLED'; END IF;
        INSERT INTO participation_event(participation_id, actor_id, recorded_at, event_type,
            old_attendance_status, new_attendance_status, reason)
        VALUES (NEW.participation_id, v_actor, v_time, v_type,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.attendance_status END,
            NEW.attendance_status, v_reason);
    END IF;
    RETURN NEW;
END $$;

-- Final-state checks permit parent and participant changes in either order.
-- SERIALIZABLE prevents cross-table write skew without duplicating reservations.
CREATE FUNCTION check_session(p_session_id bigint) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, bright_path, pg_temp AS $$
DECLARE v_session session%ROWTYPE; v_count integer; v_attended integer;
        v_expected integer; v_cancelled integer; v_no_show integer;
BEGIN
    SELECT * INTO v_session FROM session WHERE session_id = p_session_id;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT count(*), count(*) FILTER (WHERE attendance_status = 'ATTENDED'),
        count(*) FILTER (WHERE attendance_status = 'EXPECTED'),
        count(*) FILTER (WHERE attendance_status = 'CANCELLED'),
        count(*) FILTER (WHERE attendance_status = 'NO_SHOW')
    INTO v_count, v_attended, v_expected, v_cancelled, v_no_show
    FROM participation WHERE session_id = p_session_id;
    IF v_session.status NOT IN ('DRAFT', 'CANCELLED') AND
        (v_count = 0 OR (v_session.session_kind = 'ONE_TO_ONE' AND v_count <> 1)) THEN
        RAISE EXCEPTION 'Session % has an invalid participant count', p_session_id USING ERRCODE = '23514';
    END IF;
    IF (v_session.status = 'COMPLETED' AND (v_attended = 0 OR v_expected > 0))
        OR (v_session.status = 'NO_SHOW' AND (v_no_show = 0 OR v_expected > 0 OR v_attended > 0))
        OR (v_session.status = 'CANCELLED' AND v_count <> v_cancelled)
        OR (v_session.status IN ('DRAFT', 'SCHEDULED') AND (v_attended > 0 OR v_no_show > 0))
        OR (v_session.status = 'SCHEDULED' AND v_expected = 0) THEN
        RAISE EXCEPTION 'Session % status and attendance disagree', p_session_id USING ERRCODE = '23514';
    END IF;
    -- Extra business improvement: a student cannot attend two simultaneous sessions.
    IF EXISTS (
        SELECT FROM participation p
        JOIN participation other ON other.student_id = p.student_id AND other.session_id <> p.session_id
        JOIN session s2 ON s2.session_id = other.session_id
        WHERE p.session_id = p_session_id
          AND p.attendance_status <> 'CANCELLED' AND other.attendance_status <> 'CANCELLED'
          AND v_session.status IN ('SCHEDULED', 'COMPLETED', 'NO_SHOW')
          AND s2.status IN ('SCHEDULED', 'COMPLETED', 'NO_SHOW')
          AND tstzrange(v_session.starts_at, v_session.ends_at, '[)') && tstzrange(s2.starts_at, s2.ends_at, '[)')
    ) THEN
        RAISE EXCEPTION 'A student has overlapping sessions' USING ERRCODE = '23P01';
    END IF;
END $$;

CREATE FUNCTION session_final_check() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    PERFORM require_serializable();
    PERFORM check_session(NEW.session_id);
    RETURN NULL;
END $$;

CREATE FUNCTION protect_billing() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    PERFORM require_serializable();
    -- Resolve OLD's fields only inside the matching table branch. A session
    -- record has no participation_id, so a combined boolean test is unsafe.
    IF TG_TABLE_NAME = 'session' THEN
        IF EXISTS (SELECT FROM charge c JOIN participation p USING (participation_id)
                   WHERE p.session_id = OLD.session_id) THEN
            RAISE EXCEPTION 'Billed sessions cannot be revised without a billing adjustment workflow'
                USING ERRCODE = '23514';
        END IF;
    ELSIF TG_TABLE_NAME = 'participation' THEN
        IF EXISTS (SELECT FROM charge WHERE participation_id = OLD.participation_id) THEN
            RAISE EXCEPTION 'Billed attendance cannot be revised' USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END $$;

CREATE FUNCTION guard_guardian_link() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    PERFORM require_serializable();
    IF TG_OP = 'DELETE' AND EXISTS (
        SELECT FROM charge c JOIN participation p USING (participation_id)
        WHERE p.student_id = OLD.student_id AND c.billed_guardian_id = OLD.guardian_id
    ) THEN
        RAISE EXCEPTION 'This guardian link is required by billing history' USING ERRCODE = '23503';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END $$;

CREATE FUNCTION prepare_charge() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
DECLARE v_part participation%ROWTYPE; v_session session%ROWTYPE; v_rate rate_version%ROWTYPE;
BEGIN
    PERFORM require_serializable();
    SELECT * INTO STRICT v_part FROM participation WHERE participation_id = NEW.participation_id;
    SELECT * INTO STRICT v_session FROM session WHERE session_id = v_part.session_id;
    IF v_session.status <> 'COMPLETED' OR v_part.attendance_status <> 'ATTENDED' THEN
        RAISE EXCEPTION 'Only completed, attended sessions can be charged' USING ERRCODE = '23514';
    END IF;
    IF v_session.session_kind = 'GROUP' THEN
        RAISE EXCEPTION 'Group pricing must be agreed before issuing group charges' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_rate FROM rate_version
    WHERE student_id = v_part.student_id
      AND effective_from <= (v_session.starts_at AT TIME ZONE 'Africa/Accra')::date
    ORDER BY effective_from DESC LIMIT 1;
    IF NOT FOUND OR NEW.rate_version_id IS DISTINCT FROM v_rate.rate_version_id
        OR NEW.applied_hourly_rate_ghs IS DISTINCT FROM v_rate.hourly_rate_ghs
        OR NEW.billable_minutes * interval '1 minute' <> v_session.ends_at - v_session.starts_at THEN
        RAISE EXCEPTION 'Charge must use the applicable rate and session duration' USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT FROM student_guardian WHERE student_id = v_part.student_id
        AND guardian_id = NEW.billed_guardian_id AND billing_contact) THEN
        RAISE EXCEPTION 'Charge requires the student billing contact' USING ERRCODE = '23514';
    END IF;
    IF NEW.record_kind = 'RECONSTRUCTED' THEN
        IF NOT import_enabled() THEN
            RAISE EXCEPTION 'Only a trusted import can reconstruct historical charges' USING ERRCODE = '42501';
        END IF;
    ELSE
        NEW.issued_by := change_actor();
        NEW.issued_at := clock_timestamp();
    END IF;
    RETURN NEW;
END $$;

CREATE FUNCTION prepare_note() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, bright_path, pg_temp AS $$
BEGIN
    IF NOT import_enabled() THEN
        PERFORM change_actor();
        NEW.created_at := clock_timestamp();
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER session_identity BEFORE UPDATE ON session FOR EACH ROW EXECUTE FUNCTION keep_identity('session_id');
CREATE TRIGGER participation_identity BEFORE UPDATE ON participation FOR EACH ROW
    EXECUTE FUNCTION keep_identity('participation_id', 'session_id', 'student_id');
CREATE TRIGGER rate_identity BEFORE UPDATE ON rate_version FOR EACH ROW
    EXECUTE FUNCTION keep_identity('rate_version_id', 'student_id');
CREATE TRIGGER guardian_link_identity BEFORE UPDATE ON student_guardian FOR EACH ROW
    EXECUTE FUNCTION keep_identity('student_id', 'guardian_id');
CREATE TRIGGER session_billing_guard BEFORE UPDATE ON session FOR EACH ROW EXECUTE FUNCTION protect_billing();
CREATE TRIGGER participation_billing_guard BEFORE UPDATE ON participation FOR EACH ROW EXECUTE FUNCTION protect_billing();
CREATE TRIGGER guardian_link_guard BEFORE INSERT OR UPDATE OR DELETE ON student_guardian
    FOR EACH ROW EXECUTE FUNCTION guard_guardian_link();
CREATE TRIGGER session_audit AFTER INSERT OR UPDATE ON session FOR EACH ROW EXECUTE FUNCTION audit_change();
CREATE TRIGGER participation_audit AFTER INSERT OR UPDATE ON participation FOR EACH ROW EXECUTE FUNCTION audit_change();
CREATE TRIGGER rate_audit AFTER INSERT OR UPDATE ON rate_version FOR EACH ROW EXECUTE FUNCTION audit_change();
CREATE CONSTRAINT TRIGGER session_consistency AFTER INSERT OR UPDATE ON session
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION session_final_check();
CREATE CONSTRAINT TRIGGER participation_consistency AFTER INSERT OR UPDATE ON participation
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION session_final_check();
CREATE TRIGGER charge_validate BEFORE INSERT ON charge FOR EACH ROW EXECUTE FUNCTION prepare_charge();
CREATE TRIGGER note_timestamp BEFORE INSERT ON progress_note FOR EACH ROW EXECUTE FUNCTION prepare_note();

-- Block destructive operations even for accidental owner DML. Superusers and
-- owners can still alter objects, so they must never be application logins.
DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['rate_event', 'session_event', 'participation_event', 'charge', 'progress_note'] LOOP
        EXECUTE format('CREATE TRIGGER retain_row BEFORE UPDATE OR DELETE ON %I FOR EACH ROW EXECUTE FUNCTION reject_mutation()', t);
        EXECUTE format('CREATE TRIGGER retain_all BEFORE TRUNCATE ON %I FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation()', t);
    END LOOP;
    FOREACH t IN ARRAY ARRAY['session', 'participation', 'rate_version'] LOOP
        EXECUTE format('CREATE TRIGGER retain_row BEFORE DELETE ON %I FOR EACH ROW EXECUTE FUNCTION reject_mutation()', t);
        EXECUTE format('CREATE TRIGGER retain_all BEFORE TRUNCATE ON %I FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation()', t);
    END LOOP;
    FOREACH t IN ARRAY ARRAY['student', 'guardian', 'tutor', 'subject', 'actor'] LOOP
        EXECUTE format('CREATE TRIGGER stable_identity BEFORE UPDATE ON %I FOR EACH ROW EXECUTE FUNCTION keep_identity(%L)', t, t || '_id');
    END LOOP;
END $$;

CREATE VIEW charge_amount AS
SELECT c.*, round(c.applied_hourly_rate_ghs * c.billable_minutes / 60, 2) AS amount_ghs
FROM charge c;

-- Internal helpers cannot be called directly by ordinary logins. Audit writes
-- run as the owner only through fixed-path SECURITY DEFINER trigger functions.
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA bright_path FROM PUBLIC;
GRANT USAGE ON SCHEMA bright_path TO bright_path_app, bright_path_importer;
GRANT SELECT ON ALL TABLES IN SCHEMA bright_path TO bright_path_app, bright_path_importer;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA bright_path TO bright_path_app, bright_path_importer;
GRANT EXECUTE ON FUNCTION set_change_context(bigint, text) TO bright_path_app, bright_path_importer;
GRANT INSERT, UPDATE, DELETE ON student, guardian, student_guardian, tutor, subject, tutor_subject TO bright_path_app, bright_path_importer;
GRANT INSERT, UPDATE ON session, participation, rate_version TO bright_path_app, bright_path_importer;
GRANT INSERT ON charge, progress_note TO bright_path_app, bright_path_importer;
GRANT INSERT ON actor, rate_event, session_event, participation_event TO bright_path_importer;

COMMENT ON CONSTRAINT tutor_cannot_overlap ON session IS
    'Scheduled, completed and no-show tutor reservations cannot overlap; adjacent intervals are allowed.';
COMMENT ON TABLE charge IS 'Immutable billed facts or explicitly reconstructed seed charges; GHS only.';
COMMENT ON VIEW charge_amount IS 'Derived billing amount; not a redundant editable column.';
COMMENT ON TABLE tutor_subject IS 'Advisory source qualifications until imported contradictions are resolved.';
COMMIT;
