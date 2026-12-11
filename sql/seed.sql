-- Normalized seed transformation, included by sql/import.sql.
-- Run the import entry point with psql rather than this fragment on its own.
-- Import is deliberately limited to these initial business exports.
SET LOCAL search_path=bright_path,public,pg_catalog;
CREATE TEMP TABLE clean_session ON COMMIT DROP AS
SELECT source_row, session_id::integer AS source_id,
    btrim(student_name) AS student_name, btrim(guardian_name) AS guardian_name,
    btrim(guardian_phone) AS phone, lower(btrim(guardian_email)) AS email,
    btrim(tutor) AS tutor_name, btrim(subject) AS subject_name,
    scheduled_for::timestamp AT TIME ZONE 'Africa/Accra' AS starts_at,
    duration_min::integer AS minutes, btrim(status) AS status,
    nullif(rescheduled_from,'')::timestamp AT TIME ZONE 'Africa/Accra' AS previous_start,
    hourly_rate_ghs::numeric(10,2) AS current_rate, progress_notes,
    NULL::integer AS parent_id
FROM bright_path_import.source_session WHERE batch_id=:batch_id;
CREATE UNIQUE INDEX ON clean_session(source_id);
CREATE TEMP TABLE clean_rate ON COMMIT DROP AS
SELECT source_row,btrim(student_name) AS student_name,old_rate_ghs::numeric(10,2) AS old_rate,
    new_rate_ghs::numeric(10,2) AS new_rate,effective_from::date AS effective_from,
    btrim(changed_by) AS changed_by
FROM bright_path_import.source_rate WHERE batch_id=:batch_id;

DO $$
BEGIN
    IF EXISTS(SELECT FROM clean_session WHERE minutes<=0 OR current_rate<=0 OR current_rate='NaN'::numeric
        OR NOT isfinite(starts_at) OR starts_at<'2025-02-01 00:00+00'
        OR status NOT IN ('COMPLETED','CANCELLED','NO_SHOW','RESCHEDULED','SCHEDULED')) THEN
        RAISE EXCEPTION 'Invalid session dates, duration, status or rate';
    END IF;
    IF EXISTS(SELECT FROM clean_session GROUP BY student_name HAVING count(DISTINCT current_rate)<>1
        OR count(DISTINCT (guardian_name,phone,email))<>1) THEN
        RAISE EXCEPTION 'Student identity/contact or current-rate ambiguity requires review';
    END IF;
    IF EXISTS(SELECT FROM clean_rate r WHERE old_rate<=0 OR new_rate<=0
        OR old_rate='NaN'::numeric OR new_rate='NaN'::numeric OR changed_by=''
        OR effective_from<='2025-02-01' OR NOT isfinite(effective_from)
        OR NOT EXISTS(SELECT FROM clean_session s WHERE s.student_name=r.student_name))
       OR EXISTS(SELECT FROM clean_rate GROUP BY student_name,effective_from HAVING count(*)<>1) THEN
        RAISE EXCEPTION 'Rate log has an invalid or ambiguous effective-date transition';
    END IF;
    IF EXISTS(SELECT FROM (SELECT *,lag(new_rate) OVER(PARTITION BY student_name ORDER BY effective_from) AS prior FROM clean_rate) x
        WHERE prior IS NOT NULL AND old_rate<>prior)
       OR EXISTS(SELECT FROM (SELECT DISTINCT ON(student_name) student_name,new_rate FROM clean_rate ORDER BY student_name,effective_from DESC) r
        JOIN clean_session s USING(student_name) WHERE r.new_rate<>s.current_rate) THEN
        RAISE EXCEPTION 'Rate log does not form a consistent chain ending at the exported current rate';
    END IF;
    IF EXISTS(SELECT FROM clean_session s WHERE previous_start IS NOT NULL AND
        (SELECT count(*) FROM clean_session p WHERE p.student_name=s.student_name AND p.subject_name=s.subject_name
         AND p.starts_at=s.previous_start AND p.status='RESCHEDULED')<>1) THEN
        RAISE EXCEPTION 'Reschedule parent is missing or ambiguous';
    END IF;
END $$;
UPDATE clean_session s SET parent_id=p.source_id FROM clean_session p
WHERE s.previous_start=p.starts_at AND s.student_name=p.student_name
    AND s.subject_name=p.subject_name AND p.status='RESCHEDULED';
DO $$
BEGIN
    IF EXISTS(SELECT FROM clean_session s WHERE s.status='RESCHEDULED'
        AND (SELECT count(*) FROM clean_session c WHERE c.parent_id=s.source_id)<>1) THEN
        RAISE EXCEPTION 'Reschedule must have exactly one successor';
    END IF;
END $$;
CREATE TEMP TABLE lineage ON COMMIT DROP AS
WITH RECURSIVE chain AS (
    SELECT source_id,source_id AS root_id,1 AS step,ARRAY[source_id] AS path FROM clean_session WHERE parent_id IS NULL
    UNION ALL
    SELECT c.source_id,p.root_id,p.step+1,p.path||c.source_id FROM chain p JOIN clean_session c ON c.parent_id=p.source_id
    WHERE NOT c.source_id=ANY(p.path)
) SELECT source_id,root_id,step FROM chain;
DO $$ BEGIN
    IF (SELECT count(*) FROM lineage)<>(SELECT count(*) FROM clean_session) THEN
        RAISE EXCEPTION 'Reschedule chain is cyclic or incomplete';
    END IF;
END $$;
CREATE TEMP TABLE final_session ON COMMIT DROP AS
SELECT s.*,l.root_id FROM clean_session s JOIN lineage l USING(source_id) WHERE s.status<>'RESCHEDULED';
CREATE TEMP TABLE held ON COMMIT DROP AS
SELECT DISTINCT a.source_id
FROM final_session a JOIN final_session b ON a.source_id<>b.source_id
    AND (a.tutor_name=b.tutor_name OR a.student_name=b.student_name)
    AND a.status IN ('COMPLETED','NO_SHOW','SCHEDULED') AND b.status IN ('COMPLETED','NO_SHOW','SCHEDULED')
    AND tstzrange(a.starts_at,a.starts_at+a.minutes*interval '1 minute','[)')
     && tstzrange(b.starts_at,b.starts_at+b.minutes*interval '1 minute','[)');

INSERT INTO student(full_name) SELECT DISTINCT student_name FROM clean_session ORDER BY student_name;
INSERT INTO guardian(full_name,phone,email)
SELECT DISTINCT guardian_name,nullif(phone,''),nullif(email,'') FROM clean_session ORDER BY guardian_name;
INSERT INTO student_guardian(student_id,guardian_id,billing_contact)
SELECT DISTINCT st.student_id,g.guardian_id,true FROM clean_session s
JOIN student st ON st.full_name=s.student_name JOIN guardian g ON g.full_name=s.guardian_name
    AND g.phone IS NOT DISTINCT FROM nullif(s.phone,'') AND g.email IS NOT DISTINCT FROM nullif(s.email,'');
INSERT INTO tutor(full_name)
SELECT DISTINCT btrim(tutor) FROM bright_path_import.source_tutor WHERE batch_id=:batch_id ORDER BY 1;
DO $$ BEGIN
    IF EXISTS(SELECT FROM clean_session s WHERE NOT EXISTS(SELECT FROM tutor t WHERE t.full_name=s.tutor_name)) THEN
        RAISE EXCEPTION 'Session references a tutor absent from the tutor export';
    END IF;
END $$;
INSERT INTO subject(name)
SELECT subject_name FROM clean_session UNION
SELECT btrim(x) FROM bright_path_import.source_tutor s CROSS JOIN LATERAL regexp_split_to_table(s.subjects,';') x WHERE batch_id=:batch_id;
INSERT INTO tutor_subject(tutor_id,subject_id)
SELECT DISTINCT t.tutor_id,sub.subject_id FROM bright_path_import.source_tutor s
CROSS JOIN LATERAL regexp_split_to_table(s.subjects,';') x
JOIN tutor t ON t.full_name=btrim(s.tutor) JOIN subject sub ON sub.name=btrim(x) WHERE batch_id=:batch_id;
INSERT INTO actor(display_name,actor_kind) SELECT DISTINCT changed_by,'STAFF' FROM clean_rate;

INSERT INTO bright_path_import.issue(batch_id,source_file,source_row,code,severity,detail)
SELECT :batch_id,'sessions.csv',s.source_row,'BOOKING_CONFLICT','REVIEW',
    'Held the entire logical session because its tutor or student overlaps another source booking; no correction inferred.'
FROM clean_session s JOIN lineage l USING(source_id) JOIN final_session f USING(root_id) JOIN held h ON h.source_id=f.source_id;
INSERT INTO bright_path_import.issue(batch_id,source_file,source_row,code,severity,detail)
SELECT :batch_id,'sessions.csv',s.source_row,'TUTOR_SUBJECT_MISMATCH','WARNING',s.tutor_name||' delivered '||s.subject_name||' outside the listed qualifications.'
FROM clean_session s JOIN tutor t ON t.full_name=s.tutor_name JOIN subject sub ON sub.name=s.subject_name
WHERE NOT EXISTS(SELECT FROM tutor_subject ts WHERE ts.tutor_id=t.tutor_id AND ts.subject_id=sub.subject_id);
INSERT INTO bright_path_import.issue(batch_id,source_file,source_row,code,severity,detail)
SELECT :batch_id,'sessions.csv',source_row,'EMAIL_NORMALIZED','WARNING','Normalized guardian email for matching; original source value is retained.'
FROM bright_path_import.source_session WHERE batch_id=:batch_id AND guardian_email<>lower(btrim(guardian_email));
INSERT INTO bright_path_import.issue(batch_id,source_file,code,severity,detail) VALUES
(:batch_id,'rate_changes.csv','RATE_BASELINE','ASSUMPTION','2025-02-01 is the reporting baseline, not the original rate start. Students without changes are assumed unchanged in February.'),
(:batch_id,'sessions.csv','UNKNOWN_HISTORY','ASSUMPTION','Original change times are unknown. Source states and reschedule order are retained with null recorded_at; no import time is substituted.'),
(:batch_id,'sessions.csv','NOTE_AUTHOR','ASSUMPTION','Assume the listed tutor authored each note. Note creation time is unknown.'),
(:batch_id,'sessions.csv','RECONSTRUCTED_CHARGES','ASSUMPTION','Charges are reconstructed calculations, not proof of issued invoices. Held sessions are excluded from operational reports.');

-- Each baseline and dated change has its own provenance record and creation event.
DO $$
DECLARE s record; r record; v_rate bigint; v_actor bigint;
BEGIN
    FOR s IN SELECT st.student_id,st.full_name,
        coalesce((SELECT old_rate FROM clean_rate WHERE student_name=st.full_name ORDER BY effective_from LIMIT 1),
                 (SELECT current_rate FROM clean_session WHERE student_name=st.full_name LIMIT 1)) AS baseline
        FROM student st LOOP
        INSERT INTO rate_version(student_id,effective_from,hourly_rate_ghs)
            VALUES(s.student_id,'2025-02-01',s.baseline) RETURNING rate_version_id INTO v_rate;
        INSERT INTO rate_event(rate_version_id,event_type,new_effective_from,new_hourly_rate_ghs,reason)
            VALUES(v_rate,'CREATED','2025-02-01',s.baseline,'Inferred February reporting baseline; original actor and timestamp unknown.');
        INSERT INTO bright_path_import.rate_map(rate_version_id,batch_id)
            VALUES(v_rate,(SELECT max(batch_id) FROM bright_path_import.batch));
        FOR r IN SELECT * FROM clean_rate WHERE student_name=s.full_name ORDER BY effective_from LOOP
            SELECT actor_id INTO v_actor FROM actor WHERE display_name=r.changed_by;
            INSERT INTO rate_version(student_id,effective_from,hourly_rate_ghs)
                VALUES(s.student_id,r.effective_from,r.new_rate) RETURNING rate_version_id INTO v_rate;
            INSERT INTO rate_event(rate_version_id,actor_id,event_type,new_effective_from,new_hourly_rate_ghs,reason)
                VALUES(v_rate,v_actor,'CREATED',r.effective_from,r.new_rate,
                    'Source rate log: '||r.old_rate||' to '||r.new_rate||' GHS/hour. Effective date known; recording time unknown.');
            INSERT INTO bright_path_import.rate_map VALUES(v_rate,(SELECT max(batch_id) FROM bright_path_import.batch),r.source_row);
        END LOOP;
    END LOOP;
END $$;

DO $$
DECLARE f record; h record; prev clean_session%ROWTYPE;
    v_session bigint; v_part bigint; v_event bigint; v_tutor bigint; v_subject bigint;
    v_prev_tutor bigint; v_prev_subject bigint; v_note bigint; v_status text; v_attendance text;
    v_batch bigint := (SELECT max(batch_id) FROM bright_path_import.batch);
BEGIN
    FOR f IN SELECT * FROM final_session ORDER BY source_id LOOP
        IF EXISTS(SELECT FROM held WHERE source_id=f.source_id) THEN
            INSERT INTO bright_path_import.session_map(batch_id,source_row,disposition)
                SELECT v_batch,c.source_row,'HELD' FROM clean_session c JOIN lineage l USING(source_id) WHERE root_id=f.root_id;
            CONTINUE;
        END IF;
        SELECT tutor_id INTO v_tutor FROM tutor WHERE full_name=f.tutor_name;
        SELECT subject_id INTO v_subject FROM subject WHERE name=f.subject_name;
        INSERT INTO session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
            VALUES(v_tutor,v_subject,f.starts_at,f.starts_at+f.minutes*interval '1 minute','ONE_TO_ONE',f.status)
            RETURNING session_id INTO v_session;
        v_attendance:=CASE f.status WHEN 'COMPLETED' THEN 'ATTENDED' WHEN 'SCHEDULED' THEN 'EXPECTED' ELSE f.status END;
        INSERT INTO participation(session_id,student_id,attendance_status)
            SELECT v_session,student_id,v_attendance FROM student WHERE full_name=f.student_name RETURNING participation_id INTO v_part;
        INSERT INTO participation_event(participation_id,event_type,new_attendance_status,reason)
            VALUES(v_part,'CREATED',v_attendance,'Imported observed attendance; original change actor/time unknown.');
        FOR h IN SELECT c.*,l.step FROM clean_session c JOIN lineage l USING(source_id) WHERE root_id=f.root_id ORDER BY step LOOP
            SELECT tutor_id INTO v_tutor FROM tutor WHERE full_name=h.tutor_name;
            SELECT subject_id INTO v_subject FROM subject WHERE name=h.subject_name;
            v_status:=CASE h.status WHEN 'RESCHEDULED' THEN 'SCHEDULED' ELSE h.status END;
            INSERT INTO session_event(session_id,event_type,old_tutor_id,new_tutor_id,old_subject_id,new_subject_id,
                old_starts_at,new_starts_at,old_ends_at,new_ends_at,old_session_kind,new_session_kind,old_status,new_status,reason)
            VALUES(v_session,CASE WHEN h.step=1 THEN 'CREATED' ELSE 'RESCHEDULED' END,
                CASE WHEN h.step>1 THEN v_prev_tutor END,v_tutor,CASE WHEN h.step>1 THEN v_prev_subject END,v_subject,
                CASE WHEN h.step>1 THEN prev.starts_at END,h.starts_at,
                CASE WHEN h.step>1 THEN prev.starts_at+prev.minutes*interval '1 minute' END,h.starts_at+h.minutes*interval '1 minute',
                CASE WHEN h.step>1 THEN 'ONE_TO_ONE' END,'ONE_TO_ONE',
                CASE WHEN h.step>1 THEN 'SCHEDULED' END,v_status,
                'Imported observed source state; scheduled times are not change timestamps. First state does not establish its original creation time.') RETURNING session_event_id INTO v_event;
            INSERT INTO bright_path_import.session_map VALUES(v_batch,h.source_row,
                CASE WHEN h.status='RESCHEDULED' THEN 'HISTORY' ELSE 'IMPORTED' END,v_event);
            IF nullif(btrim(h.progress_notes),'') IS NOT NULL THEN
                INSERT INTO progress_note(participation_id,author_tutor_id,body) VALUES(v_part,v_tutor,h.progress_notes) RETURNING note_id INTO v_note;
                INSERT INTO bright_path_import.note_map VALUES(v_batch,h.source_row,v_note);
            END IF;
            SELECT * INTO prev FROM clean_session WHERE source_id=h.source_id;
            v_prev_tutor:=v_tutor; v_prev_subject:=v_subject;
        END LOOP;
        IF f.status='COMPLETED' THEN
            INSERT INTO charge(participation_id,rate_version_id,billed_guardian_id,applied_hourly_rate_ghs,billable_minutes,record_kind)
            SELECT v_part,r.rate_version_id,sg.guardian_id,r.hourly_rate_ghs,f.minutes,'RECONSTRUCTED'
            FROM participation p JOIN student_guardian sg ON sg.student_id=p.student_id AND sg.billing_contact
            JOIN LATERAL (SELECT * FROM rate_version WHERE student_id=p.student_id AND effective_from<=f.starts_at::date ORDER BY effective_from DESC LIMIT 1) r ON true
            WHERE p.participation_id=v_part;
        END IF;
    END LOOP;
END $$;
GRANT USAGE ON SCHEMA bright_path_import TO bright_path_app,bright_path_importer;
GRANT SELECT ON ALL TABLES IN SCHEMA bright_path_import TO bright_path_app,bright_path_importer;
