-- Run as the schema owner after schema.sql in a disposable database.
-- psql -v ON_ERROR_STOP=1 -f sql/verify.sql
-- Test data rolls back; identity sequences may advance.
BEGIN ISOLATION LEVEL SERIALIZABLE;
SET LOCAL search_path = bright_path, public, pg_catalog;
SET LOCAL bright_path.import_mode = 'off';
SET LOCAL statement_timeout = '20s';

CREATE FUNCTION pg_temp.assert_true(p_ok boolean, p_message text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAILED: %', p_message; END IF;
    RAISE NOTICE 'PASS: %', p_message;
END $$;

-- Each expected failure uses a subtransaction to undo that test's writes.
CREATE FUNCTION pg_temp.expect_error(p_state text, p_sql text, p_message text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE = p_state THEN RAISE NOTICE 'PASS: %', p_message; RETURN; END IF;
        RAISE EXCEPTION 'FAILED: %, expected %, got %: %', p_message, p_state, SQLSTATE, SQLERRM;
    END;
    RAISE EXCEPTION 'FAILED: % unexpectedly succeeded', p_message;
END $$;

DO $$
DECLARE
    a bigint; st bigint; st2 bigint; g bigint; t bigint; t2 bigint; sub bigint;
    s bigint; p bigint; adj bigint; grp bigint; r bigint; r2 bigint; c bigint;
BEGIN
    PERFORM pg_temp.assert_true((SELECT count(*)=15 FROM information_schema.tables
        WHERE table_schema='bright_path' AND table_type='BASE TABLE'), '15 model tables exist');
    INSERT INTO actor(display_name,actor_kind) VALUES ('Verification actor','STAFF') RETURNING actor_id INTO a;
    PERFORM set_change_context(a,'Rollback-only schema verification');
    INSERT INTO student(full_name) VALUES ('Verification student A') RETURNING student_id INTO st;
    INSERT INTO student(full_name) VALUES ('Verification student B') RETURNING student_id INTO st2;
    INSERT INTO guardian(full_name,phone) VALUES ('Verification guardian','0200000000') RETURNING guardian_id INTO g;
    INSERT INTO student_guardian VALUES (st,g,true),(st2,g,true);
    INSERT INTO tutor(full_name) VALUES ('Verification tutor A') RETURNING tutor_id INTO t;
    INSERT INTO tutor(full_name) VALUES ('Verification tutor B') RETURNING tutor_id INTO t2;
    INSERT INTO subject(name) VALUES ('Verification subject') RETURNING subject_id INTO sub;
    INSERT INTO rate_version(student_id,effective_from,hourly_rate_ghs) VALUES (st,'2099-02-01',60) RETURNING rate_version_id INTO r;
    INSERT INTO rate_version(student_id,effective_from,hourly_rate_ghs) VALUES (st,'2099-02-15',70) RETURNING rate_version_id INTO r2;
    PERFORM pg_temp.assert_true((SELECT hourly_rate_ghs=60 FROM rate_version WHERE student_id=st
        AND effective_from<='2099-02-10' ORDER BY effective_from DESC LIMIT 1), 'earlier historical rate retained');
    PERFORM pg_temp.assert_true((SELECT hourly_rate_ghs=70 FROM rate_version WHERE student_id=st
        AND effective_from<='2099-02-15' ORDER BY effective_from DESC LIMIT 1), 'new rate applies on its effective date');

    INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
        VALUES (t,sub,'2099-02-10 10:00+00','2099-02-10 11:00+00','ONE_TO_ONE','SCHEDULED') RETURNING session_id INTO s;
    INSERT INTO participation(session_id,student_id) VALUES (s,st) RETURNING participation_id INTO p;
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    PERFORM pg_temp.assert_true(EXISTS (SELECT FROM session_event WHERE session_id=s
        AND event_type='CREATED' AND actor_id=a AND recorded_at IS NOT NULL), 'session creation audited');
    PERFORM pg_temp.expect_error('23P01',format(
        'INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status) VALUES (%s,%s,%L,%L,%L,%L)',
        t,sub,'2099-02-10 10:00+00','2099-02-10 11:00+00','ONE_TO_ONE','SCHEDULED'), 'identical tutor booking rejected');
    PERFORM pg_temp.expect_error('23P01',format(
        'INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status) VALUES (%s,%s,%L,%L,%L,%L)',
        t,sub,'2099-02-10 10:30+00','2099-02-10 11:30+00','ONE_TO_ONE','SCHEDULED'), 'partial tutor overlap rejected');
    PERFORM pg_temp.expect_error('23P01',format(
        'INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status) VALUES (%s,%s,%L,%L,%L,%L)',
        t,sub,'2099-02-10 09:00+00','2099-02-10 12:00+00','ONE_TO_ONE','SCHEDULED'), 'enclosing tutor overlap rejected');
    PERFORM pg_temp.expect_error('23514',format(
        'INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind) VALUES (%s,%s,%L,%L,%L)',
        t,sub,'2099-02-12 10:00+00','2099-02-12 10:00+00','ONE_TO_ONE'), 'zero duration rejected');
    PERFORM pg_temp.expect_error('23514',format(
        'INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status) VALUES (%s,%s,%L,%L,%L,%L); SET CONSTRAINTS ALL IMMEDIATE',
        t2,sub,'2099-02-12 10:00+00','2099-02-12 11:00+00','ONE_TO_ONE','SCHEDULED'), 'scheduled session requires a participant');
    PERFORM pg_temp.expect_error('23514',format(
        'INSERT INTO participation(session_id,student_id) VALUES (%s,%s); SET CONSTRAINTS ALL IMMEDIATE',s,st2), 'one-to-one cannot have two participants');
    PERFORM pg_temp.expect_error('23505',format('INSERT INTO participation(session_id,student_id) VALUES (%s,%s)',s,st), 'duplicate participation rejected');
    PERFORM pg_temp.expect_error('23514',format(
        'UPDATE session SET status=%L WHERE session_id=%s; SET CONSTRAINTS ALL IMMEDIATE','COMPLETED',s), 'attendance must agree with completion');
    PERFORM pg_temp.expect_error('23514',format('UPDATE participation SET student_id=%s WHERE participation_id=%s',st2,p), 'participation identity fixed');
    PERFORM pg_temp.expect_error('23514',format('UPDATE rate_version SET student_id=%s WHERE rate_version_id=%s',st2,r), 'rate student identity fixed');

    INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
        VALUES (t,sub,'2099-02-10 11:00+00','2099-02-10 12:00+00','ONE_TO_ONE','SCHEDULED') RETURNING session_id INTO adj;
    INSERT INTO participation(session_id,student_id) VALUES (adj,st2);
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    RAISE NOTICE 'PASS: adjacent bookings allowed';
    PERFORM pg_temp.expect_error('23P01',format(
        'WITH made AS (INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status) VALUES (%s,%s,%L,%L,%L,%L) RETURNING session_id) INSERT INTO participation(session_id,student_id) SELECT session_id,%s FROM made; SET CONSTRAINTS ALL IMMEDIATE',
        t2,sub,'2099-02-10 10:30+00','2099-02-10 11:30+00','ONE_TO_ONE','SCHEDULED',st), 'student overlap with another tutor rejected');
    INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
        VALUES (t2,sub,'2099-02-11 10:00+00','2099-02-11 11:00+00','GROUP','SCHEDULED') RETURNING session_id INTO grp;
    INSERT INTO participation(session_id,student_id) VALUES (grp,st),(grp,st2);
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    RAISE NOTICE 'PASS: several group participants share one tutor reservation';

    UPDATE session SET starts_at='2099-02-10 12:00+00',ends_at='2099-02-10 13:00+00' WHERE session_id=s;
    PERFORM pg_temp.assert_true(EXISTS (SELECT FROM session_event WHERE session_id=s AND event_type='RESCHEDULED'
        AND old_starts_at='2099-02-10 10:00+00' AND new_starts_at='2099-02-10 12:00+00'
        AND actor_id=a AND recorded_at IS NOT NULL), 'reschedule retains old/new times and actor');
    UPDATE session SET status='COMPLETED' WHERE session_id=s;
    UPDATE participation SET attendance_status='ATTENDED' WHERE participation_id=p;
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    PERFORM pg_temp.expect_error('23514',format(
        'INSERT INTO charge(participation_id,rate_version_id,billed_guardian_id,applied_hourly_rate_ghs,billable_minutes,record_kind) VALUES (%s,%s,%s,70,60,%L)',
        p,r2,g,'ISSUED'), 'current rate cannot replace applicable historical rate');
    PERFORM pg_temp.expect_error('23514',format(
        'INSERT INTO charge(participation_id,rate_version_id,billed_guardian_id,applied_hourly_rate_ghs,billable_minutes,record_kind) VALUES (%s,%s,%s,60,30,%L)',
        p,r,g,'ISSUED'), 'incorrect duration rejected');
    INSERT INTO charge(participation_id,rate_version_id,billed_guardian_id,applied_hourly_rate_ghs,billable_minutes,record_kind)
        VALUES (p,r,g,60,60,'ISSUED') RETURNING charge_id INTO c;
    PERFORM pg_temp.assert_true((SELECT amount_ghs=60 AND issued_by=a AND issued_at IS NOT NULL
        FROM charge_amount WHERE charge_id=c), 'charge amount calculated and issue identity/time recorded');
    UPDATE rate_version SET hourly_rate_ghs=65 WHERE rate_version_id=r;
    PERFORM pg_temp.assert_true((SELECT amount_ghs=60 FROM charge_amount WHERE charge_id=c), 'rate correction preserves past charge');
    PERFORM pg_temp.assert_true(EXISTS (SELECT FROM rate_event WHERE rate_version_id=r
        AND old_hourly_rate_ghs=60 AND new_hourly_rate_ghs=65 AND actor_id=a), 'rate correction audited');
    PERFORM pg_temp.expect_error('23514',format('UPDATE charge SET billable_minutes=30 WHERE charge_id=%s',c), 'charge modification rejected');
    PERFORM pg_temp.expect_error('23514',format('UPDATE session SET status=%L WHERE session_id=%s','CANCELLED',s), 'billed session changes rejected');
    PERFORM pg_temp.expect_error('23514',format('UPDATE participation SET attendance_status=%L WHERE participation_id=%s','NO_SHOW',p), 'billed attendance changes rejected');
    PERFORM pg_temp.expect_error('23514',format('DELETE FROM session WHERE session_id=%s',s), 'session deletion rejected');
    PERFORM pg_temp.expect_error('23514','UPDATE session_event SET reason=''tampered''', 'audit rewriting rejected');
    PERFORM pg_temp.expect_error('23514','TRUNCATE charge', 'charge truncation rejected');
    PERFORM pg_temp.expect_error('23503',format('DELETE FROM student_guardian WHERE student_id=%s AND guardian_id=%s',st,g), 'billed guardian link retained');
    PERFORM pg_temp.expect_error('23503',format('DELETE FROM student WHERE student_id=%s',st), 'referenced student retained');
    PERFORM pg_temp.expect_error('23514','INSERT INTO guardian(full_name) VALUES (''No contact'')', 'guardian requires contact details');
    INSERT INTO progress_note(participation_id,author_tutor_id,body) VALUES (p,t,'Verification note.');
    PERFORM pg_temp.assert_true(EXISTS (SELECT FROM progress_note WHERE participation_id=p AND created_at IS NOT NULL), 'new note timestamp generated');
    PERFORM pg_temp.expect_error('23514','DELETE FROM progress_note', 'notes retained');

    UPDATE participation SET attendance_status='CANCELLED' WHERE session_id=adj;
    UPDATE session SET status='CANCELLED' WHERE session_id=adj;
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
        VALUES (t,sub,'2099-02-10 11:00+00','2099-02-10 12:00+00','ONE_TO_ONE','SCHEDULED') RETURNING session_id INTO adj;
    INSERT INTO participation(session_id,student_id) VALUES (adj,st2);
    INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
        VALUES (t,sub,'2099-02-10 11:00+00','2099-02-10 12:00+00','ONE_TO_ONE','DRAFT');
    RAISE NOTICE 'PASS: cancellation releases a slot and empty drafts may overlap';
    PERFORM pg_temp.expect_error('23514',format(
        'SELECT set_config(%L,%L,true); INSERT INTO rate_version(student_id,effective_from,hourly_rate_ghs) VALUES (%s,%L,80)',
        'bright_path.actor_id','',st,'2099-03-01'), 'audited writes require an actor');
    PERFORM pg_temp.assert_true(NOT has_table_privilege('bright_path_app','bright_path.session_event','INSERT')
        AND NOT has_table_privilege('bright_path_app','bright_path.session_event','UPDATE')
        AND NOT has_table_privilege('bright_path_app','bright_path.session_event','DELETE'), 'application cannot forge or rewrite audit events');
    PERFORM pg_temp.assert_true(NOT has_table_privilege('bright_path_app','bright_path.session','TRUNCATE'), 'application cannot truncate sessions');
    PERFORM pg_temp.assert_true(NOT has_function_privilege('bright_path_app','bright_path.import_enabled()','EXECUTE'), 'internal helper not application-callable');
    SET CONSTRAINTS ALL IMMEDIATE;
END $$;
ROLLBACK;
-- Separate connections are still needed for concurrency and login-level checks.
