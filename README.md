# Bright Path Tutoring Centre

A PostgreSQL database and Java JDBC data-access layer for managing tutoring sessions, attendance and historical billing.

The project includes a normalized model, database-enforced booking protection, a SQL-only CSV import, five business reports and CRUD operations for students and guardians.

## Project structure

```text
bright-path-tutoring/
|-- data/                         # Original CSV exports
|-- sql/
|   |-- schema.sql                # Tables, constraints and audit rules
|   |-- import.sql                # CSV import entry point
|   |-- seed.sql                  # Normalized data transformation
|   `-- queries.sql               # Five required business reports
|-- src/main/java/com/brightpath/
|   |-- config/
|   |   `-- ConnectionFactory.java
|   |-- model/
|   |   |-- Student.java
|   |   `-- Guardian.java
|   |-- repository/
|   |   |-- StudentRepository.java
|   |   `-- GuardianRepository.java
|   `-- demo/
|       `-- Demo.java
|-- src/test/java/com/brightpath/
|   |-- repository/
|   |   |-- StudentRepositoryTest.java
|   |   `-- GuardianRepositoryTest.java
|   `-- support/
|       `-- PostgresRepositoryTestSupport.java
|-- MODEL.md                      # ERDs, keys and ambiguity log
|-- BUSINESS_QUESTIONS.md          # Reporting requirements
|-- pom.xml                       # Java build and JDBC dependency
`-- README.md
```

See [MODEL.md](MODEL.md) for the conceptual and logical ERDs and the detailed modelling decisions.

## Setup

Requirements: Docker, a PostgreSQL `psql` client, JDK 17 or later, Maven and PowerShell. Run commands from the repository root. The database was verified on PostgreSQL 17.12.

### 1. Start PostgreSQL and create the database

```powershell
docker run --name labdb -e POSTGRES_PASSWORD=lab -p 5433:5432 -d postgres:17
docker exec labdb pg_isready -U postgres
docker exec labdb createdb -U postgres bright_path
Get-Content -Raw sql/schema.sql | docker exec -i labdb psql -U postgres -d bright_path -v ON_ERROR_STOP=1
```

Run each command separately and wait for `accepting connections` before creating the database. The password is for local development. If the container already exists, use `docker start labdb`. If the database is already initialized, skip creation and schema loading. The schema is a one-time installation, not a reset script.

The container is `labdb`, the database is `bright_path`, and the operational tables are in the `bright_path` schema. Port 5433 is the host port used here; adjust commands if your mapping differs.

### 2. Import the supplied data

```powershell
psql -h localhost -p 5433 -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/import.sql
```

Enter the PostgreSQL password when prompted. The import automatically includes `seed.sql`. It uses `psql` commands, so run it in the terminal rather than pgAdmin's Query Tool.

The initial import requires empty business tables and runs as the schema owner. It preserves the CSV fields in `bright_path_import`, validates the records and loads accepted data in one transaction. Failures roll back the import. Repeating the same source values does not duplicate records; changed data on a populated database requires an explicit migration.

### 3. Run the reports

```powershell
psql -h localhost -p 5433 -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/queries.sql
```

Alternatively, open `bright_path` in pgAdmin's Query Tool and run individual statements from [sql/queries.sql](sql/queries.sql). Tables are under **Schemas > bright_path > Tables**; calculated charges are under **Views > charge_amount**.

The reports use **February 2025**, as specified in [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md).

| Report | Result for accepted seed records |
| --- | --- |
| Completed sessions per tutor | Mr Adjei: 12; Mr Tetteh: 12; Ms Bonsu: 7; Ms Owusu: 0 |
| Revenue by subject | English: GHS 700; Science: GHS 620; French: GHS 440; Maths: GHS 260 |
| Attendance concerns | Selorm Agbeko: 2 cancellations and 2 no-shows |
| Abena's Science session history | Rescheduled from 12 to 13 to 19 February; reconstructed charge: GHS 60 |
| Kojo's rate on 10 February | GHS 60 per hour |

Q2 sums the preserved amounts in `charge_amount`, so later rate corrections do not change reported revenue. If an attended participation has no charge, `missing_charge_count` flags it and the subject total is returned as unknown. Reconstructed seed charges are included; held bookings remain excluded.

## Run the Java demo

The repositories provide `create`, `findById`, `findAll`, `update` and `delete`. The demo creates, reads, updates and deletes temporary records for both entities, leaving existing seed records unchanged.

First, create an application login using an administrator session:

```powershell
docker exec -it labdb psql -U postgres -d bright_path
```

Inside `psql`, run the following and enter a password when prompted:

```sql
CREATE ROLE bright_path_user LOGIN;
GRANT bright_path_app TO bright_path_user;
\password bright_path_user
\q
```

If the login already exists, reuse it. Then run from PowerShell:

```powershell
$credential = Get-Credential -UserName bright_path_user -Message 'Bright Path database login'
$env:DB_USER = $credential.UserName
$env:DB_PASSWORD = $credential.GetNetworkCredential().Password
$env:DB_URL = 'jdbc:postgresql://localhost:5433/bright_path'
mvn -q compile exec:java
```

Successful execution ends with:

```text
CRUD demo completed. Temporary student and guardian deleted; existing records preserved.
```

## JUnit tests

With Docker running, execute:

```powershell
mvn test
```

JUnit Jupiter runs the repository tests against disposable PostgreSQL 17 containers managed by Testcontainers. The actual schema is loaded once per test class, and each test runs in a transaction that is rolled back afterward. Containers are stopped when the class finishes. No existing database, seed records or `DB_*` environment settings are used.

Coverage includes CRUD for both entities, missing IDs, quoted names and SQL-like input, nullable guardian contacts, leading zeroes in phone numbers, invalid data, referenced-record deletion protection and rollback across repositories. Maven downloads the dependencies and Docker images on the first run. Results are written to `target/surefire-reports/`.

## Final design rationale

### Modelling and normalization

A session represents one tutor teaching one subject during a time interval. Participation connects students to that session and stores individual attendance. Students and guardians have a separate relationship table, allowing siblings to share a guardian and a student to have multiple guardians. Generated IDs identify records because names and email addresses are not reliable unique identifiers.

The operational tables follow these normalization decisions:

| Form | Applied decision |
| --- | --- |
| 1NF | Split tutor subject lists into individual relationships. Store one student-session participation per row, with no repeating student columns. |
| 2NF | Keep session details in `session`, student details in `student`, and attendance on the complete student-session relationship. Junction tables do not repeat names or contact details. |
| 3NF | Store guardian contacts, tutor names, subject names and dated rates in their own tables. Do not copy these current values into session records or store a calculated charge total. |

Charges retain the rate and minutes applied to a specific billing event. These are historical facts, not copies kept in sync with today's price. Typed audit fields similarly describe the state observed at a particular event. The repeated source fields in import staging are retained as evidence and are separate from the 15 normalized operational tables.

### Booking and data integrity

PostgreSQL was chosen for relational constraints, transactions and range-based booking protection. A GiST exclusion constraint rejects overlapping reservations for the same tutor, including concurrent requests. Half-open time intervals allow one session to start when another ends. Scheduled, completed and no-show sessions reserve time; drafts and cancellations do not.

Deferred checks validate participant counts and attendance at transaction completion, allowing a session and its participants to change together. Foreign keys use restrictive update and deletion actions to prevent broken links or lost history. Unused students and guardians can be deleted; referenced people are deactivated instead. Audit events, charges and progress notes are append-only.

### Historical rates, billing and auditing

Rates have effective dates, so the database selects the rate applicable on the actual session date. A later price change does not erase the earlier rate. Charges preserve their applied rate and duration, and a view calculates the amount using fixed-point decimal arithmetic in GHS. Q2 sums those preserved charge amounts, keeping reported revenue consistent with billing history even if a historical rate is corrected.

Session, participation and rate triggers record typed old/new values, the actor, database time and a reason in the same transaction as the change. Effective dates describe when a price applies; audit timestamps describe when an action was recorded. New audited changes require an active actor and reason through `set_change_context`. The application supplies staff identity, while restricted database roles protect the history. Imported events leave unavailable original actors or timestamps null rather than inventing them.

### Supporting group sessions

A group uses the same session table with several participation records. The tutor is booked once, while each student has separate attendance and progress notes. This accommodates the planned change without rebuilding the core relationships. Tutor delivery reports count sessions rather than participants. Group scheduling is implemented; group pricing still needs agreement before charging is enabled. That policy will require billing logic and reporting changes, not replacement of the core tables.

### Progress notes: relational database or document store?

Progress notes belong in PostgreSQL `TEXT` for this system. Their length and writing style vary, but they remain text attached to a student's participation. Relational storage keeps notes linked to valid records and within the same transaction and backup process.

A document store could become useful if notes developed complex structures with independent querying or scaling needs. It would also introduce another service and consistency work between notes and sessions. The current requirements do not justify that cost. Notes remain append-only; an editing feature would need revision history.

### Java data access

The JDBC layer uses prepared statements for all queries and binds user values as parameters. Repositories close statements and result sets with try-with-resources, while the caller owns the connection and transaction. The demo closes the connection and rolls back on failure. Configuration comes from environment variables, with no stored database password. Separate model, repository, configuration and demo packages keep responsibilities clear without adding an application framework.

### Improvement beyond the brief

Student overlap protection prevents a student from joining simultaneous sessions with different tutors. It reduces scheduling mistakes and avoidable absences. A deferred check reads the normalized session and participation tables, and the database requires SERIALIZABLE transactions for scheduling and related writes to prevent concurrent changes bypassing the check. Clients must retry complete transactions after serialization failures. Tutor overlap protection remains enforced by its exclusion constraint.

## Source decisions and limitations

- Source bookings **39 and 40** conflict. Both remain held for review, with their originals preserved. No replacement time, tutor or group session was invented.
- Abena's source rows **36-38** become one session with two reschedules. Source mappings preserve the connection to each exported row.
- **1 February 2025** is an inferred reporting baseline for rates, not their original start date. Earlier rates return unknown. The logged changes take effect on 15 February.
- Guardian emails are normalized for matching, and tutor-subject discrepancies are recorded for review. Names are used to match these supplied exports only.
- The seed contains **7 students, 4 tutors, 37 sessions and 31 reconstructed charges**, totalling **GHS 2,020 for accepted records only**. These are not proof of issued invoices or payment, and held bookings are excluded from report totals.
- Group pricing, cancellation fees, invoices, payments and refunds are outside the current billing implementation. Billed sessions cannot be revised until an adjustment workflow is defined.

The schema, SQL import, reporting queries and JDBC demo have been executed successfully against PostgreSQL 17.12. The demo ran using application-role permissions. Before submission, complete any outstanding modelling review, resolve or disclose the held records, and submit the repository link. The original ambiguity log remains in [MODEL.md](MODEL.md).
