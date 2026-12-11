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

## Architecture

The database separates session scheduling from student participation. A session identifies a tutor, subject and time interval; participation records connect students to that session. Guardians are linked to students through a separate relationship table.

Student rates have effective dates. Charges retain their applied rate and billable duration, while the `charge_amount` view calculates the amount in GHS. Progress notes are stored as relational `TEXT` linked to each student's participation.

The [data model](MODEL.md) contains the conceptual and logical ERDs, candidate keys, normalization decisions and ambiguity log.

## Project structure

```text
bright-path-tutoring/
├── data/
│   ├── tutors.csv               # Tutors and their listed subjects
│   ├── sessions.csv             # Original session records
│   └── rate_changes.csv         # Historical rate-change log
├── sql/
│   ├── schema.sql               # Tables, constraints, auditing and permissions
│   └── verify.sql               # Rollback-only database checks
├── tests/
│   └── check_schema.py          # Integration and concurrent-booking tests
├── .gitignore                   # Files excluded from version control
├── BUSINESS_QUESTIONS.md         # Required reports and reporting period
├── MODEL.md                      # ERDs, normalized relations and design decisions
└── README.md                     # Project overview, setup and usage
```

| Directory | Purpose |
| --- | --- |
| [data/](data/) | Preserves the original business exports used to identify data issues and prepare the later import. |
| [sql/](sql/) | Defines the PostgreSQL database and provides SQL checks for its business rules. |
| [tests/](tests/) | Automates schema installation, permission checks and concurrent-booking tests in disposable databases. |

The root documents describe the project: [MODEL.md](MODEL.md) contains the data design, [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md) defines the required reports, and this README explains setup and usage.

## Getting started

### Prerequisites

- Docker with a running Docker engine.
- Python 3 for the integration test runner. No third-party Python packages are required.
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

### 2. Verify the schema

```powershell
python tests/check_schema.py --container labdb
```

The runner creates a uniquely named disposable database, installs the schema, executes the SQL verification script, and checks permissions and concurrent bookings through separate sessions. It removes its generated database afterward. Successful execution reports `All integration checks passed.`

The runner uses the standard container's local `postgres` administrator connection. The schema's NOLOGIN group roles are cluster-wide and remain after test-database cleanup.

### 3. Initialize the project database

Run these commands separately against a new database, stopping if a command fails:

```powershell
docker exec labdb createdb -U postgres bright_path
Get-Content -Raw sql/schema.sql | docker exec -i labdb psql -U postgres -d bright_path -v ON_ERROR_STOP=1
```

The schema installs in one transaction under the `bright_path` namespace. It requires an owner with role-creation and extension-installation privileges. It is a one-time initialization script and does not replace existing objects. An existing `btree_gist` extension must be installed in `public`.

The project database initially contains no business data. CSV import and seed scripts are planned; the source files should not be imported directly into the normalized tables.

### Native PostgreSQL alternative

With PostgreSQL running locally and its command-line tools on PATH:

```powershell
createdb -h localhost -p 5432 -U postgres bright_path
psql -h localhost -p 5432 -U postgres -d bright_path -v ON_ERROR_STOP=1 -f sql/schema.sql
```

The SQL verification script also works with a native installation. The Python integration runner currently uses Docker.

## Database usage

### Scheduling and attendance

SCHEDULED, COMPLETED and NO_SHOW sessions reserve tutor time. DRAFT and CANCELLED sessions do not. Intervals include their start and exclude their end, allowing back-to-back bookings.

Deferred constraints check participant counts and attendance at transaction completion. Session and participation changes must therefore be made together. Cancelling a session requires cancelling its participants; completing a session requires attended participation and no unresolved EXPECTED attendance.

### Transactions and auditing

Scheduling, rate, guardian-link and billing writes require `SERIALIZABLE` isolation. Before making audited changes, supply an active actor ID and a reason within the same transaction.

An administrator or trusted importer creates the initial actor. This `psql` example captures its generated ID and sets the change context:

```sql
INSERT INTO bright_path.actor(display_name, actor_kind)
VALUES ('Centre manager', 'STAFF') RETURNING actor_id \gset

BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT bright_path.set_change_context(:actor_id, 'Initial scheduling setup');
-- Execute the required changes.
COMMIT;
```

Subsequent transactions should use the appropriate existing actor ID. The application is responsible for identifying authenticated staff; the database records the supplied identity and the actual changes.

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

## Verification

The current implementation passed **39 SQL checks** and additional permission and concurrency tests on PostgreSQL 17.12.

Coverage includes:

- Identical, partial and enclosing booking conflicts, adjacent sessions and cancelled slots.
- Group participation, attendance consistency and stable record identities.
- Rescheduling history, historical rate selection and immutable billing.
- Audit protection, restricted deletion and application/importer permissions.
- Concurrent tutor conflicts and concurrent student bookings with different tutors.

To run only the rollback-based SQL checks against the initialized project database:

```powershell
Get-Content -Raw sql/verify.sql | docker exec -i labdb psql -U postgres -d bright_path -v ON_ERROR_STOP=1
```

Fixture rows roll back, although identity sequences may advance. Role tests use `SET SESSION AUTHORIZATION`; password authentication and the future JDBC application's identity handling require separate verification.

## Data quality and reporting

The supplied exports contain conflicting tutor bookings, a multi-row rescheduling chain, repeated current rates, inconsistent email capitalization and tutor-subject discrepancies. Import processing must preserve the originals, record its decisions and keep unresolved conflicts out of the operational schedule.

Required reporting uses **February 2025**, including tutors with no completed sessions. Revenue must use historical rates rather than the current rate repeated in the source exports. Full details are documented in [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md) and [MODEL.md](MODEL.md).

