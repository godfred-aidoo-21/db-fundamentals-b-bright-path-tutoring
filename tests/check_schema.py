"""Integration checks using Docker's psql; no Python dependencies.
Run: python tests/check_schema.py --container labdb
Creates and removes its own disposable database. Never targets a business database.
"""
import argparse
import concurrent.futures
import json
import pathlib
import subprocess
import time
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--container', default='labdb')
    args = parser.parse_args()
    database = 'bright_path_check_' + uuid.uuid4().hex[:12]

    def docker(*arguments, **kwargs):
        return subprocess.run(['docker', 'exec', '-i', args.container, *arguments],
                              text=True, capture_output=True, timeout=60, **kwargs)

    def command():
        return ['docker', 'exec', '-i', args.container, 'psql', '-X', '-qAt',
                '-U', 'postgres', '-d', database, '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose']

    def run(sql, error=None):
        result = subprocess.run(command(), input=sql, text=True, capture_output=True, timeout=30)
        if error:
            assert result.returncode != 0 and error in result.stderr, result.stderr
        else:
            assert result.returncode == 0, result.stderr
        return result

    def transaction(body, actor, role='bright_path_app'):
        return (f'SET SESSION AUTHORIZATION {role}; BEGIN ISOLATION LEVEL SERIALIZABLE; '
                f"SELECT bright_path.set_change_context({actor}, 'Integration check'); " + body + '; COMMIT;')

    def booking(tutor, student, day):
        return f"""WITH made AS (
            INSERT INTO bright_path.session(tutor_id,subject_id,starts_at,ends_at,session_kind,status)
            VALUES ({tutor},{ids['subject']},'2099-03-{day:02d} 10:00+00','2099-03-{day:02d} 11:00+00',
                    'ONE_TO_ONE','SCHEDULED') RETURNING session_id)
            INSERT INTO bright_path.participation(session_id,student_id)
            SELECT session_id,{student} FROM made;"""

    def hold(sql):
        process = subprocess.Popen(command(), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True)
        process.stdin.write(sql + '\n\\echo READY\n')
        process.stdin.flush()
        # Read through the set_change_context result, then wait for psql's marker.
        with concurrent.futures.ThreadPoolExecutor() as pool:
            def read_ready():
                for line in process.stdout:
                    if line.strip() == 'READY':
                        return
                raise AssertionError(process.stderr.read())
            future = pool.submit(read_ready)
            try:
                future.result(timeout=15)
            except BaseException:
                process.kill()
                raise
        return process

    def finish(process):
        process.stdin.write('COMMIT;\n')
        process.stdin.close()
        process.wait(timeout=20)
        return process.returncode, process.stderr.read()

    created = docker('createdb', '-U', 'postgres', database)
    assert created.returncode == 0, created.stderr
    try:
        run((ROOT / 'sql/schema.sql').read_text(encoding='utf-8-sig'))
        result = run((ROOT / 'sql/verify.sql').read_text(encoding='utf-8-sig'))
        print('PASS: rollback-only verification (' + str(result.stderr.count('PASS:')) + ' checks)', flush=True)
        # This fixture is only in this script's uniquely named disposable database.
        fixture = """
        BEGIN ISOLATION LEVEL SERIALIZABLE;
        INSERT INTO bright_path.actor(display_name,actor_kind) VALUES ('Integration actor','STAFF');
        SELECT bright_path.set_change_context((SELECT actor_id FROM bright_path.actor),'Integration fixture');
        INSERT INTO bright_path.student(full_name) VALUES ('Student A'),('Student B');
        INSERT INTO bright_path.tutor(full_name) VALUES ('Tutor A'),('Tutor B');
        INSERT INTO bright_path.subject(name) VALUES ('Maths');
        COMMIT;
        SELECT json_build_object('actor',(SELECT actor_id FROM bright_path.actor),
            'student',(SELECT min(student_id) FROM bright_path.student),
            'second',(SELECT max(student_id) FROM bright_path.student),
            'tutor',(SELECT min(tutor_id) FROM bright_path.tutor),
            'other_tutor',(SELECT max(tutor_id) FROM bright_path.tutor),
            'subject',(SELECT subject_id FROM bright_path.subject));
        """
        ids = json.loads(run(fixture).stdout.strip().splitlines()[-1])
        actor = ids['actor']
        # SET SESSION AUTHORIZATION changes session_user as well as current_user.
        # It exercises actual application/importer privileges, not superuser DML.
        run(transaction("INSERT INTO bright_path.rate_version(student_id,effective_from,hourly_rate_ghs) "
                        f"VALUES ({ids['student']},'2099-01-01',60)", actor))
        print('PASS: application-role writes invoke owner-protected audit triggers', flush=True)
        run("SET SESSION AUTHORIZATION bright_path_app; INSERT INTO bright_path.session_event DEFAULT VALUES;", error='42501')
        run("SET SESSION AUTHORIZATION bright_path_app; UPDATE bright_path.rate_event SET reason='forged';", error='42501')
        run("SET SESSION AUTHORIZATION bright_path_app; ALTER TABLE bright_path.session DISABLE TRIGGER ALL;", error='42501')
        run("SET SESSION AUTHORIZATION bright_path_app; BEGIN; "
            f"INSERT INTO bright_path.rate_version(student_id,effective_from,hourly_rate_ghs) VALUES ({ids['second']},'2099-01-01',60);",
            error='25001')
        run(transaction("SET LOCAL bright_path.import_mode='on'; SET LOCAL bright_path.actor_id=''; "
                        f"INSERT INTO bright_path.rate_version(student_id,effective_from,hourly_rate_ghs) VALUES ({ids['second']},'2099-01-01',60)", actor), error='23514')
        before = run('SELECT count(*) FROM bright_path.rate_event').stdout.strip()
        run("SET SESSION AUTHORIZATION bright_path_importer; BEGIN ISOLATION LEVEL SERIALIZABLE; "
            "SET LOCAL bright_path.import_mode='on'; "
            f"INSERT INTO bright_path.rate_version(student_id,effective_from,hourly_rate_ghs) VALUES ({ids['second']},'2099-01-01',60); COMMIT;")
        assert run('SELECT count(*) FROM bright_path.rate_event').stdout.strip() == before
        print('PASS: audit permissions, isolation guard and import bypass authorization', flush=True)

        # The second tutor booking must wait on the first exclusion constraint.
        prefix = transaction('', actor).rsplit('; COMMIT;', 1)[0]
        first = hold(prefix + booking(ids['tutor'], ids['student'], 1) + 'SET CONSTRAINTS ALL IMMEDIATE;')
        with concurrent.futures.ThreadPoolExecutor() as pool:
            future = pool.submit(run, transaction("SET application_name='bright_path_blocked_booking'; "
                                + booking(ids['tutor'], ids['second'], 1), actor), '23P01')
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    blocked = run("SELECT count(*) FROM pg_stat_activity WHERE application_name='bright_path_blocked_booking' AND wait_event_type='Lock'").stdout.strip()
                    if blocked == '1':
                        break
                    time.sleep(0.05)
                else:
                    raise AssertionError('Second booking did not wait on the live first booking')
            finally:
                code, errors = finish(first)
                assert code == 0, errors
            future.result(timeout=20)
        print('PASS: concurrent tutor conflict waits then fails with 23P01', flush=True)

        # Both transactions reach their final-state reads while the other's
        # booking is uncommitted. SSI must abort one, preventing student write skew.
        first = hold(prefix + booking(ids['tutor'], ids['student'], 2) + 'SET CONSTRAINTS ALL IMMEDIATE;')
        second = hold(prefix + booking(ids['other_tutor'], ids['student'], 2) + 'SET CONSTRAINTS ALL IMMEDIATE;')
        outcome_a = finish(first)
        outcome_b = finish(second)
        outcomes = [outcome_a, outcome_b]
        assert sum(code == 0 for code, _ in outcomes) == 1, outcomes
        assert any(code != 0 and '40001' in errors for code, errors in outcomes), outcomes
        assert run("SELECT count(*) FROM bright_path.session WHERE starts_at='2099-03-02 10:00+00'").stdout.strip() == '1'
        print('PASS: concurrent student overlap aborts one transaction with 40001', flush=True)
        print('All integration checks passed.', flush=True)
    finally:
        # The name is generated here, never accepted from a caller or reused.
        cleanup = docker('dropdb', '-U', 'postgres', '--force', database)
        assert cleanup.returncode == 0, cleanup.stderr
        print('Removed disposable database ' + database, flush=True)


if __name__ == '__main__':
    main()
