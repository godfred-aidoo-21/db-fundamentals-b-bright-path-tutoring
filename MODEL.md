# Bright Path Tutoring Centre: Draft Data Model

## Scope and confirmed requirements

The centre arranges tutoring sessions, tracks attendance and bills families. The database must:

- Record students, guardians, tutors, subjects and session participation.
- Prevent overlapping bookings for the same tutor in the database, including concurrent requests.
- Preserve session reschedules, historical rates, and who changed sessions or rates and when.
- Answer all five questions in BUSINESS_QUESTIONS.md, using February 2025 as the reporting period (2025-02-01 inclusive to 2025-03-01 exclusive).
- Include tutors with no completed sessions in the tutor delivery report.
- Support group sessions alongside one-to-one sessions without replacing the core model.
- Store individual progress notes and preserve explainable historical charges.

The database will use PostgreSQL. The Java JDBC layer will provide create, read, update and delete operations for students and guardians, using prepared statements and try-with-resources. A plain Java demo will exercise both repositories. These two entities allow the demo to show successful CRUD as well as rejected deletion when a record is still referenced.

## Conceptual ERD

```mermaid
erDiagram
    GUARDIAN }o--o{ STUDENT : supports
    STUDENT ||--o{ RATE_VERSION : has
    STUDENT ||--o{ PARTICIPATION : attends
    SESSION ||--o{ PARTICIPATION : includes
    TUTOR ||--o{ SESSION : delivers
    SUBJECT ||--o{ SESSION : covers
    TUTOR }o--o{ SUBJECT : teaches
    SESSION ||--o{ SESSION_EVENT : records
    PARTICIPATION ||--o{ PARTICIPATION_EVENT : records
    RATE_VERSION ||--o{ RATE_EVENT : records
    PARTICIPATION ||--o| CHARGE : incurs
    PARTICIPATION ||--o{ PROGRESS_NOTE : has
    ACTOR o|--o{ SESSION_EVENT : makes
    ACTOR o|--o{ PARTICIPATION_EVENT : makes
    ACTOR o|--o{ RATE_EVENT : makes
```

A session is one reservation of one tutor for one subject and time interval. Participation links students to that reservation. Multiple participants in a group are not multiple tutor bookings. A charge records the rate and duration used when billing one participant. Those values stay fixed so staff can explain a past bill.

## Logical ERD

Types are indicative; this is not executable DDL. PK = primary key, FK = foreign key. Composite uniqueness and additional constraints appear below.

```mermaid
erDiagram
    STUDENT {
        bigint student_id PK
        text full_name
        boolean active
    }
    GUARDIAN {
        bigint guardian_id PK
        text full_name
        text phone
        text email
        boolean active
    }
    STUDENT_GUARDIAN {
        bigint student_id PK,FK
        bigint guardian_id PK,FK
        boolean billing_contact
    }
    TUTOR {
        bigint tutor_id PK
        text full_name
        boolean active
    }
    SUBJECT {
        bigint subject_id PK
        text name UK
    }
    TUTOR_SUBJECT {
        bigint tutor_id PK,FK
        bigint subject_id PK,FK
    }
    ACTOR {
        bigint actor_id PK
        text display_name
        text actor_kind
        boolean active
    }
    SESSION {
        bigint session_id PK
        bigint tutor_id FK
        bigint subject_id FK
        timestamptz starts_at
        timestamptz ends_at
        text session_kind
        text status
    }
    %% PARTICIPATION has UNIQUE(session_id, student_id).
    PARTICIPATION {
        bigint participation_id PK
        bigint session_id FK
        bigint student_id FK
        text attendance_status
    }
    %% RATE_VERSION has UNIQUE(student_id, effective_from).
    RATE_VERSION {
        bigint rate_version_id PK
        bigint student_id FK
        date effective_from
        numeric hourly_rate_ghs
    }
    RATE_EVENT {
        bigint rate_event_id PK
        bigint rate_version_id FK
        bigint actor_id FK
        timestamptz recorded_at
        text event_type
        date old_effective_from
        numeric old_hourly_rate_ghs
        date new_effective_from
        numeric new_hourly_rate_ghs
        text reason
    }
    SESSION_EVENT {
        bigint session_event_id PK
        bigint session_id FK
        bigint actor_id FK
        timestamptz recorded_at
        text event_type
        bigint old_tutor_id FK
        bigint new_tutor_id FK
        bigint old_subject_id FK
        bigint new_subject_id FK
        timestamptz old_starts_at
        timestamptz new_starts_at
        timestamptz old_ends_at
        timestamptz new_ends_at
        text old_session_kind
        text new_session_kind
        text old_status
        text new_status
        text reason
    }
    PARTICIPATION_EVENT {
        bigint participation_event_id PK
        bigint participation_id FK
        bigint actor_id FK
        timestamptz recorded_at
        text event_type
        text old_attendance_status
        text new_attendance_status
        text reason
    }
    CHARGE {
        bigint charge_id PK
        bigint participation_id FK,UK
        bigint rate_version_id FK
        bigint billed_guardian_id FK
        bigint issued_by FK
        numeric applied_hourly_rate_ghs
        integer billable_minutes
        text record_kind
        timestamptz issued_at
    }
    PROGRESS_NOTE {
        bigint note_id PK
        bigint participation_id FK
        bigint author_tutor_id FK
        text body
        timestamptz created_at
    }
    STUDENT ||--o{ STUDENT_GUARDIAN : has
    GUARDIAN ||--o{ STUDENT_GUARDIAN : supports
    TUTOR ||--o{ TUTOR_SUBJECT : has
    SUBJECT ||--o{ TUTOR_SUBJECT : has
    TUTOR ||--o{ SESSION : delivers
    SUBJECT ||--o{ SESSION : covers
    SESSION ||--o{ PARTICIPATION : includes
    STUDENT ||--o{ PARTICIPATION : attends
    STUDENT ||--o{ RATE_VERSION : has
    RATE_VERSION ||--o{ RATE_EVENT : has
    ACTOR o|--o{ RATE_EVENT : records
    SESSION ||--o{ SESSION_EVENT : has
    PARTICIPATION ||--o{ PARTICIPATION_EVENT : has
    ACTOR o|--o{ PARTICIPATION_EVENT : records
    ACTOR o|--o{ SESSION_EVENT : records
    PARTICIPATION ||--o| CHARGE : incurs
    RATE_VERSION ||--o{ CHARGE : informs
    GUARDIAN ||--o{ CHARGE : receives
    ACTOR o|--o{ CHARGE : issues
    PARTICIPATION ||--o{ PROGRESS_NOTE : has
    TUTOR ||--o{ PROGRESS_NOTE : writes
    TUTOR o|--o{ SESSION_EVENT : previous_tutor
    TUTOR o|--o{ SESSION_EVENT : revised_tutor
    SUBJECT o|--o{ SESSION_EVENT : previous_subject
    SUBJECT o|--o{ SESSION_EVENT : revised_subject
```

## Relationships and business rules

### People and subjects

Names are not unique identifiers. Two students or tutors can share a name. Matching names during import is an assumption for these particular files, not a general identity rule.

STUDENT_GUARDIAN and TUTOR_SUBJECT have composite primary keys. A guardian can support several students, and a student can have several guardians. Allow at most one designated billing contact per student, and require one before issuing a charge. Store phone numbers as text to preserve leading zeroes.

Tutor qualifications are recorded in TUTOR_SUBJECT. Until the source contradictions are resolved, a session references its tutor and subject separately. This avoids inventing qualifications or changing historical tutor assignments.

### Sessions and attendance

Each session has one tutor and one subject. PARTICIPATION is unique on (session_id, student_id), so a student cannot join the same session twice. A DRAFT session may have no participants. A scheduled or finished ONE_TO_ONE session must have exactly one participant; a GROUP must have at least one. Database logic must check these counts at transaction end so a session and its participants can be created together.

Session statuses are DRAFT, SCHEDULED, COMPLETED, NO_SHOW and CANCELLED. Participant attendance is EXPECTED, ATTENDED, CANCELLED or NO_SHOW. A session is COMPLETED when teaching took place, including a group where some students were absent. NO_SHOW means nobody attended and no teaching took place. A cancelled session marks its participants cancelled. A completed session requires at least one attended participant; a finished session cannot leave attendance as EXPECTED. These rules must be enforced together in the database.

Rescheduling updates the same session and adds a history event. It does not create another delivered session or count as a cancellation. The export's RESCHEDULED rows become events; its COMPLETED, CANCELLED and NO_SHOW rows map to the corresponding session and participant states.

End time must be after start time. Booking intervals use [start, end), so a session ending at 15:00 can be followed by one starting at 15:00. SCHEDULED, COMPLETED and NO_SHOW sessions reserve the tutor's interval. DRAFT and CANCELLED sessions do not. The planned PostgreSQL exclusion constraint must reject overlapping tutor reservations even when two requests arrive together.

### Rates and billing

RATE_VERSION is unique on (student_id, effective_from), with a positive hourly rate. The applicable rate is the latest version effective on or before the session's date in Africa/Accra. Each version ends when the next one begins. The effective date tells us when the price applies; it does not tell us when someone entered or corrected it.

Every rate creation or correction adds a RATE_EVENT with the old and new effective date and hourly rate, actor and recording time. A rate version cannot be reassigned to another student. Referenced rate versions cannot be deleted. Corrections to a rate timeline must never rewrite an existing charge.

CHARGE is unique on participation_id for this lab. A charge can be issued only for an attended participation in a completed session. Its rate must belong to that student, and its billing guardian must be linked to that student. Save the selected guardian on the charge so a later change of billing contact does not change the recipient of an old charge. Preserve guardian links used by billing history.

At issue time, copy the applicable rate and billable duration into the charge. Use fixed-point decimals and calculate amount_ghs as round(applied_hourly_rate_ghs * billable_minutes / 60, 2). Billable minutes must be positive and, for the supplied one-to-one records, equal the session duration. amount_ghs is a query result, not a stored CHARGE column. This avoids keeping a value that depends on the rate and minutes rather than directly on the charge key. rate_version_id records which rate entry was used; the copied rate preserves what was actually charged if that entry is later corrected.

The exports do not contain issued invoices or billing timestamps. Historical seed charges will therefore be labelled reconstructions in the seed documentation, not proof that a bill was issued. Use record_kind = RECONSTRUCTED for these seed records and ISSUED for new bills. Reconstructed records leave issued_at and issued_by null; issued records require both. Enforce those combinations in the schema. The logical ACTOR-to-CHARGE relationship is optional for this reason. Currency is GHS throughout this lab.

Group participation and attendance are supported now. Per-participant charges allow group billing later, but the pricing policy still needs agreement. Invoice numbers, payments, refunds and charge adjustments are outside the initial scope. Issued charges remain immutable until an explicit adjustment workflow is designed.

### History and deletion

Session creation, updates and cancellation add SESSION_EVENT records. Participant changes add PARTICIPATION_EVENT records. Each event is written in the same transaction as the change and stores typed old/new values and a reason. SESSION_EVENT captures the tutor, subject, time interval, kind and status before and after the change. RATE_EVENT captures the effective date and hourly rate. PARTICIPATION_EVENT captures attendance changes, including participant creation and cancellation. SESSION_EVENT references only its session; PARTICIPATION_EVENT references only its participation. This removes the redundant session_id that could otherwise be derived from participation_id. A participation cannot be reassigned to another student or session: cancel the old participation and create a new one so its history stays attached to the original relationship. Use event IDs to preserve the import sequence within each history where historical change timestamps are unknown. Event IDs identify entries; recorded_at is the time of the change when known, not a unique key. Creation events have null old fields and a complete new state; update events store complete old and new states. A reschedule event must preserve both time intervals, even when the tutor and subject stay the same. Old/new tutor and subject references use restrictive foreign keys so history cannot point at deleted records.

For new changes, the database records the time and requires a known actor. Application credentials must not be able to bypass auditing or edit historical events. Imported events may have an unknown actor or recording time, which explains the optional actor relationships in the diagrams. Store an explicit import explanation instead of presenting the import time as the time of the original change.

Use restrictive foreign-key deletion rules for sessions, participations, rates, charges, events and notes. Keep audited sessions and participations, including drafts, so their history remains accessible. People should normally be deactivated. Unused master records can be deleted when they have no dependent records. Do not cascade-delete business history. If a draft must be abandoned, cancel it and retain its events.

PROGRESS_NOTE stores text for one student's participation, with the author and creation time. The author is a tutor identity in its own right, not an attribute derived from the session's assigned tutor; more than one tutor may contribute notes. For the source import, assume the listed tutor authored the note, but leave its unknown creation time null and document that assumption. New notes require a creation time. Keep notes append-only initially. If note editing is introduced, add revision history before allowing changes.

## Ambiguity log

| ID | Unclear point | Proposed decision | Reason / review needed |
| --- | --- | --- | --- |
| A01 | Does conflict mean the same start time or any overlap? | Reject overlapping SCHEDULED, COMPLETED or NO_SHOW reservations for the same tutor; drafts and cancellations do not reserve time. Allow adjacent sessions. | Different starts can still overlap; enforce in PostgreSQL, not only Java. |
| A02 | How do groups coexist with the booking rule? | One tutor reservation per session; students join via PARTICIPATION. | Multiple students in one intentional group are not conflicting reservations. |
| A03 | Sessions 39 and 40 conflict. Which is correct? | Preserve original rows in import staging; hold both conflicting rows outside the operational schedule until reviewed. Do not invent a replacement time or convert it into a group. | Both say completed with Mr Adjei at 2025-02-25 13:00; source truth is unresolved. Reports must disclose any quarantined records and resulting limitations. |
| A04 | Tutor subject lists contradict delivered sessions. | Flag discrepancies; treat the list as advisory pending clarification. Keep session tutor and subject foreign keys independent initially. | A composite qualification constraint would reject many supplied records without evidence of the correct assignment. |
| A05 | Rate to use after a reschedule? | Apply the rate effective on the date the session actually takes place when creating its charge. | Q2 uses the preserved charge amount, so later rate corrections do not change reported revenue. |
| A06 | Rate effective-date boundaries and timezone? | New rates apply from local midnight; assume Africa/Accra. | Makes date selection predictable. Confirm the centre's timezone. |
| A07 | When did original rates start? | For supplied February records use Kojo 60 and Abena 50 before 15 February, then 70 and 60 respectively. Seed a documented 2025-02-01 reporting baseline, not a claimed original effective date. Other students' current rates are assumed unchanged during this reporting month. | No original start dates or other rate logs are supplied. Earlier dates must return unknown rather than fabricated history. |
| A08 | Are cancellations/no-shows charged? | Required revenue counts completed, attended sessions only. Leave cancellation fees outside current billing scope. | Fee policy is absent; exclude them from the required completed-session revenue report. |
| A09 | Are rows 36-38 three sessions? | One logical session with scheduled times 12 Feb 18:00, 13 Feb 18:00 and 19 Feb 18:00. Preserve source row mappings. | The rescheduled_from chain indicates successive versions, not three deliveries. |
| A10 | When and by whom were historical reschedules made? | Unknown; retain the observed sequence without fabricated change times or actors. | Scheduled times are not timestamps of the editing action. |
| A11 | What does changed_by in rate_changes identify? | Map Centre manager to an imported ACTOR identity. The change timestamp remains unknown; effective_from is not recorded_at. | Separates business effect from audit recording time. |
| A12 | Can students have several guardians? | Allow many-to-many links with one designated billing contact before charging. | Supports siblings and family arrangements without duplicated contacts. |
| A13 | How are groups priced? | Store attendance and charges per participant; defer actual group pricing policy to review. | No group discount, shared rate or capacity policy is supplied. |
| A14 | What happens when master records are removed? | Restrict deletion when history depends on them; deactivate instead. | Disputed historical charges must remain explainable. |
| A15 | Should notes use a document store? | Start with PostgreSQL TEXT linked to participation. | Variable text length alone does not require another database; relational links and transactions are useful. Revisit if structured, independently queried documents emerge. |
| A16 | Is guardian email a reliable identity? | Preserve the source value, normalize email for comparison, and reconcile Fiifi's case-only variation using all available contact details. Do not make names or emails universal person identifiers. | Shared addresses and inconsistent capitalization are possible. |
| A17 | What counts as slipping attendance? | At least two participant cancellations/no-shows dated in February. A whole-session cancellation marks affected participations cancelled. Reschedules do not count as absences. | Matches question 3 while avoiding repeated counts for a reschedule chain. |
| A18 | How does revenue relate to billing? | Sum preserved charge amounts for completed, attended sessions. Include clearly labelled reconstructed seed charges without claiming the source proves a bill was issued. Flag missing charges and return an unknown subject total rather than silently dropping them. | Keeps revenue consistent with the applied billing facts after rate corrections. Held bookings remain excluded, so totals cover accepted records only. |
| A19 | May students overlap sessions? | Add prevention of student overlaps as the extra improvement, using a database-enforced reservation mechanism with transactional synchronization to session times/status. | Prevents impossible student schedules and reduces missed sessions. Detailed mechanism belongs in physical design. |
| A20 | Are invoices, payments and adjustments required? | Keep them outside this lab's initial scope; CHARGE records the billed service. Issued charge correction/refund workflow requires a later append-only adjustment design. | The required questions concern service revenue and historical rates, not collections or invoice settlement. |

## Source evidence and import treatment

- data/sessions.csv has 41 rows, including the reschedule chain and conflicting completed bookings. Preserve the exports unchanged.
- Sessions 39 and 40 reserve Mr Adjei for different students on 25 February 2025, 13:00-14:00. The overlap rule still applies to historical records. Keep both conflicting rows in staging until their disposition is agreed; a review cannot waive the constraint.
- Rows 36-38 become a single logical Abena Osei Science session, delivered on 19 February at 18:00. At GHS 60/hour for 60 minutes, the expected charge is GHS 60. The export does not confirm that a bill was issued. The preceding reschedules do not incur extra charges under the proposed policy.
- Kojo Mensah's rate on 10 February 2025 is GHS 60, despite the repeated GHS 70 in the session export.
- Ms Owusu has no source sessions and must still appear with zero completed sessions in the tutor report.
- Fiifi Tetteh's guardian email has a case-only variation. Several session subjects also contradict tutors.csv. Record these as import findings rather than silently changing tutors or subjects.
- Keep a source-row-to-session/participation/event mapping, import issues and their dispositions. Import provenance is separate from the operational business entities in the ERDs.

## Coverage of the five required questions

| Question | Model path and interpretation |
| --- | --- |
| Completed sessions per tutor, including none | TUTOR left joined to completed SESSION within February; count sessions, not participants. |
| Revenue by subject | SUBJECT -> completed SESSION -> attended PARTICIPATION -> CHARGE, using the charge_amount view. Sum amounts derived from each charge's preserved applied rate and billable minutes. Flag missing charges with missing_charge_count and return an unknown subject total. Include reconstructed seed charges and exclude held bookings. |
| Students with at least two cancellations/no-shows | STUDENT -> PARTICIPATION -> SESSION; filter February dates and cancelled/no-show attendance, then group by student. |
| Abena's disputed Science session | SESSION + SESSION_EVENT show original and revised times; PARTICIPATION_EVENT supplies any attendance changes; PARTICIPATION + CHARGE + RATE_VERSION explain its charge. Source mappings link rows 36-38. |
| Student rate on a given date | Latest RATE_VERSION effective on or before that local date; return unknown when no supported version exists. |

## Remaining deliverables

This document covers the modelling stage. It does not mean the implementation or submission is complete.

| Requirement | Covered here | Work still needed |
| --- | --- | --- |
| Conceptual and logical ERDs | Both diagrams above | Reviewer feedback and any agreed revisions |
| Ambiguity log | Decisions, reasons and source conflicts | Resolve open business questions with the reviewer |
| Modelling check-in before schema | Review sequence below | Commit this model when authorized and share it before schema work |
| PostgreSQL schema in third normal form | Relationships and proposed business rules | Executable DDL, keys, justified referential actions, constraints and indexes |
| Seed data | Source mappings, rate assumptions and conflict handling | Repeatable import/seed scripts and an import issue log |
| Five SQL answers | Query paths and reporting rules above | Runnable queries, each with a one-line explanation |
| JDBC for two entities | Students and guardians selected | Full CRUD, prepared statements, resource handling, connection configuration and a runnable demo |
| Design rationale | Initial normalization, history and notes decisions | Update the rationale to describe the implemented design and group support |
| Extra improvement | Prevent students being double-booked | Database enforcement and a demonstration of its business value |
| Repository submission | No changes committed yet | Setup instructions, agreed commits, a remote repository and its submission link |

## Notes storage recommendation

Keep progress notes in PostgreSQL TEXT for the initial system. They are attached to a particular student's session, and staff will usually retrieve them through that relationship. TEXT handles notes of different lengths without requiring a separate database.

A document store would be worth considering if notes developed complex structures that needed independent querying or a different scaling and retention policy. It would also introduce another connection, backup process and consistency problem when linking notes to sessions. The brief does not currently justify that extra work. JSONB is an option within PostgreSQL if structured note fields become useful later.

## Normalization applied to the model

The logical ERD above and the final relations below describe the same normalized model. The source exports remain unchanged; import scripts will split their rows into these relations.

| Stage | Applied in the model |
| --- | --- |
| 1NF | SUBJECT and TUTOR_SUBJECT replace the semicolon-separated subject list. PARTICIPATION stores one student-session link per row, and STUDENT_GUARDIAN stores one guardian relationship per row. No repeating student columns or lists of IDs are used. Names and notes remain single text values. |
| 2NF | SESSION holds tutor, subject and scheduling details; STUDENT holds student details; PARTICIPATION holds attendance for the complete (session_id, student_id) key. Tutor and subject names stay outside TUTOR_SUBJECT. Guardian contact details stay outside STUDENT_GUARDIAN. |
| 3NF | GUARDIAN holds guardian contact details, TUTOR and SUBJECT hold their names, and RATE_VERSION holds each student's dated rates. CHARGE does not repeat student or session details or store a calculated amount. Separate session and participation event tables avoid storing both participation_id and its indirectly determined session_id on one event. |

### Final relations and keys

PK means primary key, FK means foreign key, and UNIQUE marks an additional candidate key. Each list below matches the logical ERD.

```text
STUDENT(student_id PK, full_name, active)
GUARDIAN(guardian_id PK, full_name, phone, email, active)
STUDENT_GUARDIAN(student_id PK/FK, guardian_id PK/FK, billing_contact)
TUTOR(tutor_id PK, full_name, active)
SUBJECT(subject_id PK, name UNIQUE)
TUTOR_SUBJECT(tutor_id PK/FK, subject_id PK/FK)
ACTOR(actor_id PK, display_name, actor_kind, active)
SESSION(session_id PK, tutor_id FK, subject_id FK,
        starts_at, ends_at, session_kind, status)
PARTICIPATION(participation_id PK, session_id FK, student_id FK,
              attendance_status, UNIQUE(session_id, student_id))
RATE_VERSION(rate_version_id PK, student_id FK, effective_from,
             hourly_rate_ghs, UNIQUE(student_id, effective_from))
RATE_EVENT(rate_event_id PK, rate_version_id FK, actor_id FK,
           recorded_at, event_type, old_effective_from,
           old_hourly_rate_ghs, new_effective_from, new_hourly_rate_ghs, reason)
SESSION_EVENT(session_event_id PK, session_id FK, actor_id FK,
              recorded_at, event_type, old_tutor_id FK, new_tutor_id FK,
              old_subject_id FK, new_subject_id FK,
              old_starts_at, new_starts_at, old_ends_at, new_ends_at,
              old_session_kind, new_session_kind, old_status, new_status, reason)
PARTICIPATION_EVENT(participation_event_id PK, participation_id FK,
                    actor_id FK, recorded_at, event_type,
                    old_attendance_status, new_attendance_status, reason)
CHARGE(charge_id PK, participation_id FK UNIQUE, rate_version_id FK,
       billed_guardian_id FK, issued_by FK, applied_hourly_rate_ghs,
       billable_minutes, record_kind, issued_at)
PROGRESS_NOTE(note_id PK, participation_id FK, author_tutor_id FK,
              body, created_at)
```

The composite primary keys in the two junction tables cover both listed key columns. Candidate-key columns must be non-null. All core entity fields are required except guardian phone/email, which may be unavailable (at least one contact method is required). Audit old fields are null on creation, historical actor/time may be unknown, and reconstructed charges have no issue actor/time. Imported notes may lack a creation time. Names other than SUBJECT.name are not unique. The optional actor and timestamp fields for imported history follow the rules above; new changes require both.

### Dependency check for all tables

The following are the business dependencies used for the 3NF review. Every non-key fact belongs to a whole candidate key; no non-key name, contact detail or calculated amount is copied from another relation.

| Relation | Candidate keys | Non-key facts and dependency check |
| --- | --- | --- |
| STUDENT | student_id | Full name and active status depend on the student ID. |
| GUARDIAN | guardian_id | Name, phone, email and active status depend on the guardian ID. Contact values are not assumed unique. |
| STUDENT_GUARDIAN | (student_id, guardian_id) | billing_contact describes the whole relationship. A guardian's contact details are not stored here. |
| TUTOR | tutor_id | Name and active status depend on the tutor ID. |
| SUBJECT | subject_id; name | Each key identifies one subject. |
| TUTOR_SUBJECT | (tutor_id, subject_id) | There are no non-key attributes. |
| ACTOR | actor_id | Display name, kind and active status depend on the actor ID. |
| SESSION | session_id | Tutor, subject, times, kind and status depend on this session. No participant or contact details are repeated. |
| PARTICIPATION | participation_id; (session_id, student_id) | Attendance depends on this participation. Student and session identities are fixed after creation. |
| RATE_VERSION | rate_version_id; (student_id, effective_from) | The rate depends on the complete dated student key. The student identity is fixed. |
| RATE_EVENT | rate_event_id | Actor, recording time, type, reason and observed old/new rate state belong to this event. Neither the rate reference nor actor reference determines the other event attributes. |
| SESSION_EVENT | session_event_id | Each old/new scheduling state belongs to this event. No participation reference or derived session details from a participation are stored here. |
| PARTICIPATION_EVENT | participation_event_id | Old/new attendance, actor, time, type and reason belong to this event. The session is reached through PARTICIPATION. |
| CHARGE | charge_id; participation_id | Billing recipient, issue facts, applied rate and billable minutes describe this charge. The applied rate is a frozen billing fact, not a copy kept in sync with a mutable rate version. |
| PROGRESS_NOTE | note_id | Participation, actual author, body and creation time describe this note. Its author is not determined by participation_id. |

Old/new field pairs in events represent two specific states of one change, not a variable repeating list. Additional reschedules create more event rows. Under these stated dependencies the relations meet 1NF, 2NF and 3NF. Constraints and foreign-key actions must preserve these assumptions when the schema is implemented.

### Historical facts retained deliberately

CHARGE keeps the rate agreed for that billing event, which is a different fact from the current or corrected value in RATE_VERSION. Its rate reference is provenance; its applied rate remains fixed. Calculate the amount from applied_hourly_rate_ghs and billable_minutes when reading it. Do not add a stored amount_ghs column.

The three event tables store typed historical values, not JSON copies of whole rows. Each old/new value describes the state observed at that particular event. It depends on the event key, not on the current value in the referenced entity. For example, session_id does not determine old_starts_at across SESSION_EVENT rows because a session may have several reschedules. Actor names, tutor names and subject names remain in their own tables. Session reports use the operational tables; dispute investigations use their events as well.

Normalization establishes the table structure. Booking, attendance, historical charge and audit rules still need database constraints and transactional enforcement in the physical schema.

## Checks to run after implementation

- Try overlapping tutor bookings, including two concurrent requests. With two otherwise valid conflicting requests, one must succeed and the other must fail. Also test adjacent bookings and cancelled or draft sessions.
- Repeat the booking checks for the student overlap improvement. One group should reserve the tutor once while preventing each participant from joining another simultaneous session.
- Confirm that rescheduling retains the original and revised times, and that a failed change leaves neither a partial update nor a misleading audit event.
- Change a rate and correct an old rate. Confirm actor/time capture, an unchanged applied charge, and unchanged Q2 revenue. Also confirm that an attended participation without a charge is flagged and makes its subject total unknown.
- Verify Kojo's GHS 60 rate on 10 February and Abena's two reschedules and expected GHS 60 charge on 19 February.
- Confirm Ms Owusu appears with zero deliveries. Keep period filters inside the outer join or aggregate so zero-activity tutors are retained.
- Check invalid attendance, duplicate participation, missing billing contacts and deletion of referenced records are rejected.
- Run all five SQL answers and both JDBC repositories against a fresh seed. Explain excluded conflict rows before presenting report totals as complete.