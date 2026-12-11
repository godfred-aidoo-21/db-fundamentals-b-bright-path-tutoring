-- Bright Path Tutoring Centre: five required business queries.
-- Reporting period: February 2025 in Africa/Accra, as specified in the brief.
-- These statements are read-only and can run individually in pgAdmin.
-- Scope: accepted operational records only. Conflicting source bookings 39
-- and 40 remain held in bright_path_import and are excluded from reports.

-- Q1: Count completed February sessions per tutor, including tutors with none.
SELECT t.tutor_id,
       t.full_name AS tutor,
       count(s.session_id) AS completed_sessions
FROM bright_path.tutor t
LEFT JOIN bright_path.session s
       ON s.tutor_id = t.tutor_id
      AND s.status = 'COMPLETED'
      AND s.starts_at >= TIMESTAMP '2025-02-01 00:00' AT TIME ZONE 'Africa/Accra'
      AND s.starts_at <  TIMESTAMP '2025-03-01 00:00' AT TIME ZONE 'Africa/Accra'
GROUP BY t.tutor_id, t.full_name
ORDER BY completed_sessions DESC, t.full_name, t.tutor_id;

-- Q2: Rank subjects by preserved charges for completed February sessions.
-- Charge amounts use the applied historical rate and minutes, not editable rate history.
-- Missing charges are counted per attended participant, including each student in a group.
-- A missing charge makes the subject total unknown instead of silently understating it.
-- Includes reconstructed seed charges, not evidence of invoices issued or payments collected.
SELECT sub.subject_id,
       sub.name AS subject,
       count(DISTINCT s.session_id) AS completed_sessions,
       count(*) FILTER (WHERE c.charge_id IS NULL) AS missing_charge_count,
       CASE WHEN count(*) FILTER (WHERE c.charge_id IS NULL) = 0
            THEN sum(c.amount_ghs)
       END AS revenue_ghs
FROM bright_path.session s
JOIN bright_path.subject sub ON sub.subject_id = s.subject_id
JOIN bright_path.participation p ON p.session_id = s.session_id
                                 AND p.attendance_status = 'ATTENDED'
LEFT JOIN bright_path.charge_amount c ON c.participation_id = p.participation_id
WHERE s.status = 'COMPLETED'
  AND s.starts_at >= TIMESTAMP '2025-02-01 00:00' AT TIME ZONE 'Africa/Accra'
  AND s.starts_at <  TIMESTAMP '2025-03-01 00:00' AT TIME ZONE 'Africa/Accra'
GROUP BY sub.subject_id, sub.name
ORDER BY revenue_ghs DESC NULLS LAST, sub.name;

-- Q3: Find students with at least two February cancellations or no-shows.
-- Attendance is per participant, so a group student's absence is counted individually.
SELECT st.student_id,
       st.full_name AS student,
       count(*) FILTER (WHERE p.attendance_status = 'CANCELLED') AS cancelled_sessions,
       count(*) FILTER (WHERE p.attendance_status = 'NO_SHOW') AS missed_sessions,
       count(*) AS attendance_concerns
FROM bright_path.student st
JOIN bright_path.participation p ON p.student_id = st.student_id
JOIN bright_path.session s ON s.session_id = p.session_id
WHERE p.attendance_status IN ('CANCELLED', 'NO_SHOW')
  AND s.starts_at >= TIMESTAMP '2025-02-01 00:00' AT TIME ZONE 'Africa/Accra'
  AND s.starts_at <  TIMESTAMP '2025-03-01 00:00' AT TIME ZONE 'Africa/Accra'
GROUP BY st.student_id, st.full_name
HAVING count(*) >= 2
ORDER BY attendance_concerns DESC, st.full_name, st.student_id;

-- Q4: Reconstruct Abena's Science session delivered on 19 February and its applied charge.
-- Event ID preserves the imported sequence when the original change time is unknown.
-- A charge is repeated on each event row for context, not charged once per reschedule.
-- Source record 38 identifies the requested delivered session without matching person names.
-- Resolve its operational ID through provenance because generated IDs can differ between loads.
WITH requested_session AS (
    SELECT DISTINCT history.session_id
    FROM bright_path_import.source_session source_record
    JOIN bright_path_import.session_map mapping USING (batch_id, source_row)
    JOIN bright_path.session_event history USING (session_event_id)
    WHERE source_record.session_id = '38'
)
SELECT st.student_id,
       st.full_name AS student,
       s.session_id,
       e.session_event_id,
       e.event_type,
       e.old_starts_at AT TIME ZONE 'Africa/Accra' AS previous_start,
       e.new_starts_at AT TIME ZONE 'Africa/Accra' AS scheduled_start,
       e.old_ends_at AT TIME ZONE 'Africa/Accra' AS previous_end,
       e.new_ends_at AT TIME ZONE 'Africa/Accra' AS scheduled_end,
       previous_tutor.full_name AS previous_tutor,
       event_tutor.full_name AS tutor,
       previous_subject.name AS previous_subject,
       event_subject.name AS subject,
       e.old_session_kind AS previous_kind,
       e.new_session_kind AS session_kind,
       e.old_status AS previous_status,
       e.new_status AS status,
       a.display_name AS changed_by,
       e.recorded_at AS changed_at,
       e.reason,
       c.applied_hourly_rate_ghs,
       c.billable_minutes,
       c.amount_ghs,
       c.record_kind
FROM bright_path.session s
JOIN requested_session requested ON requested.session_id = s.session_id
JOIN bright_path.participation p ON p.session_id = s.session_id
JOIN bright_path.student st ON st.student_id = p.student_id
JOIN bright_path.session_event e ON e.session_id = s.session_id
LEFT JOIN bright_path.tutor previous_tutor ON previous_tutor.tutor_id = e.old_tutor_id
JOIN bright_path.tutor event_tutor ON event_tutor.tutor_id = e.new_tutor_id
LEFT JOIN bright_path.subject previous_subject ON previous_subject.subject_id = e.old_subject_id
JOIN bright_path.subject event_subject ON event_subject.subject_id = e.new_subject_id
LEFT JOIN bright_path.actor a ON a.actor_id = e.actor_id
LEFT JOIN bright_path.charge_amount c ON c.participation_id = p.participation_id
WHERE s.status = 'COMPLETED'
  AND s.starts_at >= TIMESTAMP '2025-02-19 00:00' AT TIME ZONE 'Africa/Accra'
  AND s.starts_at <  TIMESTAMP '2025-02-20 00:00' AT TIME ZONE 'Africa/Accra'
ORDER BY s.session_id, e.session_event_id;

-- Q5: Look up Kojo's rate on 10 February, retaining an unknown result if no prior rate exists.
-- Edit the name and date below for another example. Dates before the imported baseline are unknown.
WITH requested AS (
    SELECT 'Kojo Mensah'::text AS student_name, DATE '2025-02-10' AS on_date
)
SELECT st.student_id,
       st.full_name AS student,
       requested.on_date,
       r.effective_from,
       r.hourly_rate_ghs,
       CASE WHEN r.rate_version_id IS NULL THEN 'UNKNOWN' ELSE 'KNOWN' END AS rate_status
FROM requested
JOIN bright_path.student st ON st.full_name = requested.student_name
LEFT JOIN LATERAL (
    SELECT rv.rate_version_id, rv.effective_from, rv.hourly_rate_ghs
    FROM bright_path.rate_version rv
    WHERE rv.student_id = st.student_id
      AND rv.effective_from <= requested.on_date
    ORDER BY rv.effective_from DESC
    LIMIT 1
) r ON true
ORDER BY st.student_id;
