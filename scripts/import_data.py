"""Import the supplied CSV files into an initialized, empty Bright Path database.
Examples:
  python scripts/import_data.py --database bright_path --container labdb
  python scripts/import_data.py --database bright_path --native --user postgres
"""
import argparse
import csv
import hashlib
import io
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {
    'tutors.csv': ('source_tutor', ['tutor', 'subjects']),
    'rate_changes.csv': ('source_rate', ['student_name', 'old_rate_ghs', 'new_rate_ghs', 'effective_from', 'changed_by']),
    'sessions.csv': ('source_session', ['session_id', 'student_name', 'guardian_name', 'guardian_phone', 'guardian_email', 'tutor', 'subject', 'scheduled_for', 'duration_min', 'status', 'rescheduled_from', 'hourly_rate_ghs', 'progress_notes']),
}


def build_script(data_dir):
    fingerprint = hashlib.sha256()
    copies = []
    for filename, (table, headers) in SOURCES.items():
        raw = (data_dir / filename).read_bytes()
        fingerprint.update(filename.encode() + b'\0' + len(raw).to_bytes(8, 'big') + raw)
        reader = csv.reader(io.StringIO(raw.decode('utf-8-sig'), newline=''))
        if next(reader, None) != headers:
            raise ValueError(f'{filename}: unexpected CSV headers')
        output = io.StringIO(newline='')
        writer = csv.writer(output, lineterminator='\n', quoting=csv.QUOTE_ALL)
        count = 0
        for count, row in enumerate(reader, 1):
            if len(row) != len(headers):
                raise ValueError(f'{filename}: row {count} has an unexpected field count')
            writer.writerow([count, *row])
        if not count:
            raise ValueError(f'{filename}: no source records')
        body = output.getvalue()
        # psql treats a line containing only \. as its COPY end marker even
        # inside multiline CSV fields. Reject it rather than interpret it as SQL.
        if any(line.rstrip('\r') == r'\.' for line in body.split('\n')):
            raise ValueError(f'{filename}: unsupported COPY terminator inside a field')
        columns = ','.join(['source_row', *headers])
        copies.append(f'CREATE TEMP TABLE load_{table} ON COMMIT DROP AS SELECT {columns} FROM bright_path_import.{table} WITH NO DATA;\n'
                      f'COPY load_{table} ({columns}) FROM STDIN WITH (FORMAT csv);\n'
                      + body + '\\.\n'
                      + f'INSERT INTO bright_path_import.{table}(batch_id,{columns}) SELECT :batch_id,{columns} FROM load_{table};\n')
    script = (ROOT / 'sql/import.sql').read_text(encoding='utf-8-sig')
    return (script.replace('__SOURCE_FINGERPRINT__', fingerprint.hexdigest())
            .replace('-- LOAD_CSV_DATA', '\n'.join(copies))
            .replace('-- NORMALIZE_DATA', (ROOT / 'sql/seed.sql').read_text(encoding='utf-8-sig')))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--database', required=True)
    parser.add_argument('--container', default='labdb')
    parser.add_argument('--native', action='store_true')
    parser.add_argument('--host', default='localhost')
    parser.add_argument('--port', default='5432')
    parser.add_argument('--user', default='postgres')
    parser.add_argument('--data-dir', type=Path, default=ROOT / 'data')
    args = parser.parse_args()
    try:
        sql = build_script(args.data_dir)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    base = ['psql', '-X', '-v', 'ON_ERROR_STOP=1', '-U', args.user, '-d', args.database]
    command = (base + ['-h', args.host, '-p', args.port] if args.native
               else ['docker', 'exec', '-i', args.container, *base])
    result = subprocess.run(command, input=sql, text=True, encoding='utf-8')
    raise SystemExit(result.returncode)


if __name__ == '__main__':
    main()
