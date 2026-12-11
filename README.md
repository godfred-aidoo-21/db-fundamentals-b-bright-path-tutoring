# Bright Path Tutoring Centre

A PostgreSQL data foundation for tutoring operations, built as part of the Database Fundamentals applied lab.

The database manages students, guardians, tutors, subjects and session attendance. It prevents conflicting bookings, preserves scheduling and rate history, and retains the information needed to explain past charges. The design supports both individual and group sessions.

## Features

- **Normalized data model:** 15 relational tables designed through 1NF, 2NF and 3NF.
- **Tutor booking protection:** database-enforced prevention of overlapping reservations, including concurrent requests.
- **Student booking protection:** an additional safeguard against students joining simultaneous sessions with different tutors.
- **Historical billing:** effective-dated rates and immutable charges that preserve the rate applied to each billed session.
- **Audit history:** typed records of session, participation and rate changes, with actor attribution, timestamps and reasons.
- **Group sessions:** multiple students share one session and one tutor reservation, with individual attendance and progress notes.
- **Controlled access:** separate application and trusted-import roles protect audit history and imported records.
- **Business reporting:** five annotated SQL queries cover tutor deliveries, subject revenue, attendance concerns, session history and date-based rates.
- **Java JDBC access:** complete student and guardian CRUD with prepared statements, safe resource handling and a runnable demo.

## Architecture

The database separates session scheduling from student participation. A session identifies a tutor, subject and time interval; participation records connect students to that session. Guardians are linked to students through a separate relationship table.

Student rates have effective dates. Charges retain their applied rate and billable duration, while the `charge_amount` view calculates the amount in GHS. Progress notes are stored as relational `TEXT` linked to each student's participation.

The [data model](MODEL.md) contains the conceptual and logical ERDs, candidate keys, normalization decisions and ambiguity log.

## Project structure

```text
bright-path-tutoring/
├── data/
│   ├── tutors.csv                 # Original tutor and subject records
│   ├── sessions.csv               # Original session records
│   └── rate_changes.csv           # Original rate-change log
├── sql/
│   ├── schema.sql                 # Operational tables and business rules
│   ├── import.sql                 # SQL-only CSV import and source provenance
│   ├── seed.sql                   # Normalized seed transformation
│   └── queries.sql                # Five annotated business reports
├── src/main/java/com/brightpath/
│   ├── config/
│   │   └── ConnectionFactory.java # Database connection configuration
│   ├── model/
│   │   ├── Student.java           # Student record
│   │   └── Guardian.java          # Guardian record
│   ├── repository/
│   │   ├── StudentRepository.java # Student CRUD
│   │   └── GuardianRepository.java # Guardian CRUD
│   └── demo/
│       └── Demo.java              # Plain Java entry point
├── pom.xml                        # Java build and PostgreSQL JDBC dependency
├── .gitignore
├── BUSINESS_QUESTIONS.md
├── MODEL.md
└── README.md
```

| Directory | Purpose |
| --- | --- |
| [data/](data/) | Preserves the original business exports. |
| [sql/](sql/) | Defines the database, transforms source data and answers the business questions. |
| [src/main/java/](src/main/java/) | Contains the JDBC repositories, entity records, connection factory and demo. |

The root documents contain the [data model](MODEL.md), [reporting requirements](BUSINESS_QUESTIONS.md) and this setup guide. Maven writes generated build files to `target/`, which is excluded from version control.

## Getting started

### Prerequisites

- Docker with a running Docker engine.
- JDK 17 or later and Maven for the Java JDBC demo.
- PowerShell for the commands below, run from the repository root.

The database targets PostgreSQL 17 and has been verified against PostgreSQL **17.12**. The schema uses the `btree_gist` extension.

### 1. Start PostgreSQL

Create a local development container:

```powershell
docker run --name labdb -e POSTGRES_PASSWORD=lab -p 5432:5432 -d postgres:17
```

For an existing container, use `docker start labdb` instead. If port 5432 is already in use, replace the mapping with `5433:5432` and use host port 5433 for external connections. The example password is for local development.

Check readiness:

```powershell
docker exec labdb pg_isready -U postgres
```

Continue when PostgreSQL reports that it is accepting connections.

### 2. Initialize the project database

Run these commands separately against a new database, stopping if a command fails:

```powershell
docker exec labdb createdb -U postgres bright_path
Get-Content -Raw sql/schema.sql | docker exec -i labdb psql -U postgres -d bright_path -v ON_ERROR_STOP=1
```

The schema installs in one transaction under the `bright_path` namespace. It requires an owner with role-creation and extension-installation privileges. It is a one-time initialization script and does not replace existing objects. An existing `btree_gist` extension must be installed in `public`.

A new project database initially contains no business data. Load the supplied exports using the import command below rather than copying the CSVs directly into operational tables. If `bright_path` is already initialized and seeded, proceed directly to the reporting queries.

| Name | Purpose |
| --- | --- |
| `labdb` | Docker container running PostgreSQL |
| `bright_path` | Main project database |
| `bright_path` schema | The 15 normalized operational tables and charge view |
| `bright_path_import` schema | Preserved source records, import issues and source mappings |

### Native PostgreSQL alternative

With PostgreSQL running locally and its command-line tools on PATH:

```powershell
createdb -h localhost -p 5432 -U postgres bright_path
psql -h localhost -p 5432 -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/schema.sql
```

## Import and seed data

The import is SQL-only and uses `psql` client commands to load the CSV files. Run it from the repository root so the relative `data/` paths resolve correctly. `sql/import.sql` is the entry point and includes `sql/seed.sql` automatically.

With the installed PostgreSQL client connecting to the current Docker server:

```powershell
psql -h localhost -p 5433 -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/import.sql
```

Use the actual mapped host port reported by `docker port labdb 5432`. For a native server on port 5432, change `-p 5433` to `-p 5432`.

Alternatively, use the container's client without installing a local `psql`:

```powershell
docker exec labdb mkdir -p /tmp/bright_path_import
docker cp data labdb:/tmp/bright_path_import/
docker cp sql labdb:/tmp/bright_path_import/
docker exec -w /tmp/bright_path_import labdb psql -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/import.sql
```

Run these commands separately and stop on failure. Copy the files again after changing the source data or SQL. The import uses `\copy`, `\gset` and `\ir`, which are `psql` commands; it cannot be pasted directly into pgAdmin's Query Tool. The five reporting queries are ordinary SQL and can run there.

The importer validates CSV headers and loads every source field into staging, then transforms it into the normalized tables in one SERIALIZABLE transaction. Any validation or constraint failure rolls back the complete import. This initial seed requires an initialized schema with empty business tables, including the actor table. It creates the manager identity from the rate log, so no actor bootstrap is needed beforehand. Run it as the schema owner.

A SHA-256 fingerprint of the parsed source fields and row order protects repeat imports. Equivalent CSV quoting or line endings do not create a different dataset. Repeating the same source values exits without adding records or changing the import timestamp. Databases populated by the previous Python loader are also recognised by comparing their preserved source fields. Different input on a populated database requires an explicit migration instead of a second initial seed. No Python importer is required.

The SQL-only workflow was run successfully on PostgreSQL 17.12. It produced the expected counts below, safely skipped a repeat import, and recognised the existing `bright_path` data without duplicating it.

### Import decisions

- Preserve all source field values, including email capitalization and quoted progress notes, in protected staging tables. Store the actual import time separately from unknown historical change times.
- Normalize guardian email for operational matching while retaining the original values. This seed assumes names identify people within these exports and rejects inconsistent student contact details; it does not use names as general database keys.
- Split tutor subject lists into relationships without inventing qualifications for contradictory delivered sessions. Record 18 subject discrepancies for review.
- Hold both source sessions 39 and 40 because they overlap. Do not infer a new tutor, time or group session. Every source row receives an imported, history or held disposition.
- Combine rows 36-38 into one session with its original schedule and two reschedule events. Keep the source-row mappings and unknown original actors/timestamps.
- Establish 1 February 2025 as an explicitly inferred reporting baseline for rates. Apply the two logged changes from 15 February and retain the known manager attribution. The baseline does not establish prices before February.
- Reconstruct charges for accepted completed sessions using historical rates. Mark them RECONSTRUCTED with no issue timestamp or issuer. Preserve note text, assume the listed tutor authored it and leave its unknown creation time null.

### Expected seed results

| Record type | Count |
| --- | ---: |
| Preserved source session rows | 41 |
| Students / guardians / tutors / subjects | 7 / 7 / 4 / 4 |
| Operational sessions and participations | 37 each |
| Completed / no-show / cancelled sessions | 31 / 4 / 2 |
| Session history events | 39 |
| Rate versions | 9 |
| Progress notes | 20 |
| Reconstructed charges | 31 |
| Held conflicting source sessions | 2 |

Reconstructed charges total **GHS 2,020.00 for accepted records only**. Both conflicting bookings remain excluded. This is a partial calculation, not a complete revenue total or evidence of issued invoices. Ms Owusu is retained with zero activity.

Review import decisions and source dispositions in PostgreSQL:

```sql
SELECT severity, code, source_file, source_row, detail
FROM bright_path_import.issue
ORDER BY issue_id;

SELECT s.session_id AS source_session_id, m.disposition, e.session_id AS operational_session_id
FROM bright_path_import.source_session s
JOIN bright_path_import.session_map m USING (batch_id, source_row)
LEFT JOIN bright_path.session_event e USING (session_event_id)
ORDER BY s.session_id::integer;
```

Staging, issues and mappings are import evidence, separate from the 15 normalized operational tables. They retain source repetitions deliberately, have restricted access and cannot be rewritten by the application.

## Business reporting queries

[sql/queries.sql](sql/queries.sql) contains the five required SELECT statements, each with a one-line explanation. Run an individual statement in pgAdmin's Query Tool, or execute the full file from PowerShell:

```powershell
Get-Content -Raw sql/queries.sql | docker exec -i labdb psql -U postgres -d bright_path -v ON_ERROR_STOP=1
```

For a native PostgreSQL connection:

```powershell
psql -h localhost -p 5432 -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/queries.sql
```

The statements use February 2025 boundaries in `Africa/Accra`, not the current month or the connection's timezone. Each can run independently. In pgAdmin, select one statement when you want to inspect its result separately.

| Query | Purpose | Expected result for the accepted seed data |
| --- | --- | --- |
| Q1 | Completed sessions per tutor, including zero activity | Mr Adjei: 12; Mr Tetteh: 12; Ms Bonsu: 7; Ms Owusu: 0 |
| Q2 | Revenue by subject using each student's session-date rate | English: GHS 700; Science: GHS 620; French: GHS 440; Maths: GHS 260 |
| Q3 | Students with at least two cancellations or no-shows | Selorm Agbeko: 2 cancellations and 2 no-shows |
| Q4 | Abena Osei's Science session history and applied charge | 12 February to 13 February to 19 February, each at 18:00; reconstructed charge: GHS 60 |
| Q5 | Kojo Mensah's rate on 10 February | GHS 60 per hour, effective from the inferred 1 February baseline |

All reports exclude held source bookings 39 and 40. Combined subject revenue is GHS 2,020 for accepted records only. Q2 calculates revenue from the historical rate timeline and session duration; Q4 uses the immutable applied charge to explain billing. A later correction to a historical rate may change recalculated service revenue while leaving an existing charge unchanged. Neither calculation proves that payment was collected.

Q1 keeps date and status filters inside its LEFT JOIN so tutors with no completed sessions remain visible. Q2 flags missing rates and returns an unknown total for the affected subject rather than silently dropping those participations. Q4 repeats the same charge alongside each history event for context; it is one charge, not a charge for each reschedule. Unknown historical change actors and timestamps remain null. Q5 returns an UNKNOWN rate for an existing student when the requested date precedes available rate history.

The queries were executed successfully using application-role access. Results were checked against the original CSVs, including zero-activity reporting, the 15 February rate boundary, dates before the baseline, and a different connection timezone.

## Working in pgAdmin

Connect pgAdmin to the Docker server using host `localhost`, the mapped host port, and the local development credentials. Refresh the database list, select **bright_path**, and open **Query Tool**.

Operational tables are under **Schemas > bright_path > Tables**. Source records and import issues are under **Schemas > bright_path_import > Tables**. The calculated charge amounts are under **Schemas > bright_path > Views > charge_amount**.

To inspect the seeded records:

```sql
SELECT * FROM bright_path.student ORDER BY student_id;
SELECT * FROM bright_path.session ORDER BY session_id;
SELECT * FROM bright_path.charge_amount ORDER BY charge_id;
```

Expected row counts are 7, 37 and 31 respectively. For the required reports, open `sql/queries.sql` and execute the selected query. These are read-only statements and do not require audit context.

## Java JDBC data access

The Java layer provides full CRUD for students and guardians. It uses the PostgreSQL JDBC driver and plain Java, with no application framework. Maven compiles for Java 17.

| Package | Responsibility |
| --- | --- |
| `com.brightpath.config` | Creates database connections from environment settings |
| `com.brightpath.model` | Defines student and guardian records |
| `com.brightpath.repository` | Performs parameterized JDBC CRUD operations |
| `com.brightpath.demo` | Runs the CRUD demonstration and manages its transaction |

The Maven entry point is `com.brightpath.demo.Demo`.

Both repositories expose `create`, `findById`, `findAll`, `update` and `delete`. Missing IDs return `Optional.empty()` when read and `false` when updated or deleted. SQL values are bound through `PreparedStatement`; names and other values are never concatenated into SQL. Nullable phone/email fields are supported, subject to the database's requirement for at least one guardian contact method.

Statements and result sets use try-with-resources. The caller owns the connection, allowing several repository operations to share one transaction. The demo owns and closes its connection and rolls back on failure. Referenced students or guardians cannot be deleted because the database retains their history; deactivate them with `update` instead.

### Configure an application login

Use a non-owner login with the existing `bright_path_app` group role. For a new local development login, open an administrator session:

```powershell
docker exec -it labdb psql -U postgres -d bright_path
```

Then run in `psql`:

```sql
CREATE ROLE bright_path_user LOGIN;
GRANT bright_path_app TO bright_path_user;
\password bright_path_user
```

Enter a password at the prompt. For an existing application login, grant the group role rather than creating it again. Exit `psql` with `\q`.

### Run the demo

The connection factory reads these environment variables:

| Variable | Purpose |
| --- | --- |
| `DB_URL` | JDBC URL, including the actual host port and database name |
| `DB_USER` | Application login with `bright_path_app` membership |
| `DB_PASSWORD` | Password for that login |

In PowerShell, from the repository root:

```powershell
$credential = Get-Credential -UserName bright_path_user -Message 'Bright Path database login'
$env:DB_USER = $credential.UserName
$env:DB_PASSWORD = $credential.GetNetworkCredential().Password
$env:DB_URL = 'jdbc:postgresql://localhost:5433/bright_path'
mvn -q compile exec:java
```

Port 5433 matches the Docker mapping used for the current project. If your container maps to another host port, adjust `DB_URL`. Check it with `docker port labdb 5432`. A native PostgreSQL server commonly uses port 5432. Connection settings are not stored in the source code.

The demo creates a temporary student and guardian, reads them, updates and reads them again, then deletes them. It also demonstrates missing-ID results and listing records. Names containing an apostrophe and nullable contact fields exercise parameter binding. Existing seed rows are preserved; identity sequences advance normally.

Successful execution ends with:

```text
CRUD demo completed. Temporary student and guardian deleted; existing records preserved.
```

The implementation compiled with JDK 25 targeting Java 17 and ran successfully against PostgreSQL 17.12 using a temporary restricted login. Student and guardian contents were compared before and after the run and were unchanged. The validation login was removed afterward. No separate test files were added.

## Database usage

### Scheduling and attendance

SCHEDULED, COMPLETED and NO_SHOW sessions reserve tutor time. DRAFT and CANCELLED sessions do not. Intervals include their start and exclude their end, allowing back-to-back bookings.

Deferred constraints check participant counts and attendance at transaction completion. Session and participation changes must therefore be made together. Cancelling a session requires cancelling its participants; completing a session requires attended participation and no unresolved EXPECTED attendance.

### Transactions and auditing

Scheduling, rate, guardian-link and billing writes require `SERIALIZABLE` isolation. Before making audited changes, supply an active actor ID and a reason within the same transaction.

The seed import already creates the `Centre manager` actor. Reuse that identity rather than inserting another manager record. For a seeded database, this example can run directly in pgAdmin:

```sql
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT bright_path.set_change_context(
    (SELECT actor_id
     FROM bright_path.actor
     WHERE display_name = 'Centre manager'
       AND actor_kind = 'STAFF'
       AND active),
    'Staff scheduling update'
);
-- Execute the required changes in this transaction.
COMMIT;
```

For application use, supply the authenticated staff member's actor ID. The name lookup above identifies the single manager in the supplied seed data; names are not general identity keys. The database records the supplied identity and the actual changes.

| SQLSTATE | Meaning | Expected handling |
| --- | --- | --- |
| `23P01` | Booking conflict | Report the conflict and choose another slot |
| `40001` | Serialization failure | Retry the complete transaction |
| `40P01` | Deadlock | Retry the complete transaction |

### Billing and retention

A charge requires an attended participation in a completed session, the rate effective on the session date in `Africa/Accra`, the session duration in whole minutes, and the designated billing guardian. Charges are immutable, so later rate corrections cannot change an existing charge.

Billed sessions and attendance are protected from revision until an adjustment workflow is introduced. Group scheduling is available; group billing awaits an agreed pricing policy. Invoices, payments and refunds are outside the current scope.

Audit events and progress notes are append-only. Session, participation and rate records are retained, and foreign keys prevent deletion of referenced history. Unused student and guardian records may be deleted; referenced people can be deactivated.

### Access roles

| Role | Responsibility |
| --- | --- |
| `bright_path_app` | Application operations with protected audit history |
| `bright_path_importer` | Trusted imports, reconstructed charges and original historical events |

The schema creates group roles, not login accounts or passwords. An administrator should grant the appropriate role to a separate login. Application connections should use a non-owner account.

Trusted import sessions may enable `bright_path.import_mode` to load known history without inventing original actors or timestamps. Automatic audit events are suppressed in this mode, and the importer must supply the historical events explicitly. Application sessions cannot authorize this bypass by setting the configuration value alone.

## Data quality and reporting

The supplied exports contain conflicting tutor bookings, a multi-row rescheduling chain, repeated current rates, inconsistent email capitalization and tutor-subject discrepancies. Import processing must preserve the originals, record its decisions and keep unresolved conflicts out of the operational schedule.

Required reporting uses **February 2025**, including tutors with no completed sessions. Revenue must use historical rates rather than the current rate repeated in the source exports. Full details are documented in [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md) and [MODEL.md](MODEL.md).

## Implementation status

| Required deliverable | Status |
| --- | --- |
| Conceptual and logical ERDs, ambiguity log and normalization | Documented in MODEL.md and committed before schema implementation |
| Physical schema, keys, referential actions, booking constraints and auditing | Implemented and verified |
| Seed/import scripts using the supplied records | Implemented and verified, with conflicting bookings held for review |
| Five annotated business reporting queries | Implemented and verified on the seeded database |
| Extra business improvement | Student overlap protection implemented and verified |
| Java JDBC CRUD for two entities | Implemented and demonstrated for students and guardians |
| Runnable plain Java demonstration | Implemented and run successfully with application privileges |
| Final design rationale | Initial decisions in MODEL.md; final write-up pending |
| Complete submission | Pending final rationale, outstanding review decisions and repository submission |

The remaining work is to finalize the design rationale, complete any outstanding modelling review decisions, and submit the repository. Resolve or clearly disclose the held source conflicts before treating the reports as complete business totals.
