"""The database client and migrations against a real PostgreSQL, and against a
fake server that misbehaves. Standard library only; needs Docker.

    python3 -I tests/database/test_database.py build/zipline build/dbtool ../zipline
"""

import base64
import hashlib
import json
import os
import random
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request

BINARY = os.path.abspath(sys.argv.pop(1))
TOOL = os.path.abspath(sys.argv.pop(1))
UPSTREAM = os.path.abspath(sys.argv.pop(1))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MIGRATIONS = sorted(os.listdir(os.path.join(ROOT, "assets/drizzle")))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from harness import IMAGE, PASSWORD, PASSWORD_URL, SECRET, Postgres, docker, free_port  # noqa: E402

SCRATCH = tempfile.TemporaryDirectory()


def asset(*parts):
    with open(os.path.join(ROOT, "assets", *parts), "rb") as f:
        return f.read()


class Server:
    def __init__(self, env, workers=1):
        self.port = free_port()
        self.log = tempfile.TemporaryFile()
        self.process = subprocess.Popen(
            [BINARY],
            env={
                "CORE_PORT": str(self.port),
                "ZIPLINE_WORKERS": str(workers),
                "CORE_SECRET": SECRET,
                "DATASOURCE_LOCAL_DIRECTORY": os.path.join(SCRATCH.name, "uploads"),
                "CORE_TEMP_DIRECTORY": os.path.join(SCRATCH.name, "tmp"),
                **env,
            },
            stdout=self.log,
            stderr=self.log,
        )

    def output(self):
        self.log.seek(0)
        return self.log.read().decode(errors="replace")

    def wait_ready(self):
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            if "server started" in self.output():
                return self
            if self.process.poll() is not None:
                break
            time.sleep(0.02)
        raise AssertionError("server did not start:\n" + self.output())

    def healthcheck(self):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{self.port}/api/healthcheck", timeout=30) as r:
                return r.status, json.load(r)
        except urllib.error.HTTPError as e:
            with e:
                return e.code, json.load(e)

    def stop(self):
        if self.process.poll() is None:
            self.process.send_signal(signal.SIGTERM)
        try:
            self.process.wait(10)
        finally:
            self.process.kill()
            text = self.output()
            self.log.close()
        return text


def start_and_stop(env):
    server = Server(env)
    try:
        server.wait_ready()
    finally:
        text = server.stop()
    return text


def start_and_fail(env):
    """A start that has to end with status 1; returns the log."""
    server = Server(env)
    try:
        status = server.process.wait(60)
    finally:
        text = server.stop()
    if status != 1:
        raise AssertionError(f"exit status {status}:\n{text}")
    return text


def tool_input(url, queries):
    def field(value):
        if value is None:
            return struct.pack("<I", 0xFFFFFFFF)
        data = value if isinstance(value, bytes) else value.encode()
        return struct.pack("<I", len(data)) + data

    data = b"q" + field(url)
    for sql, *params in queries:
        data += field(struct.pack("<I", len(params))) + field(sql)
        data += b"".join(field(p) for p in params)
    return data


def tool(url, *queries):
    result = subprocess.run([TOOL], input=tool_input(url, queries), capture_output=True, timeout=60)
    if result.returncode < 0:
        raise AssertionError(f"dbtool died with signal {-result.returncode}")
    return result.returncode, result.stdout.decode(errors="replace")


class Migrations(unittest.TestCase):
    def check_history(self, database, adopted=False):
        history = Postgres.history(database)
        self.assertEqual([row[0] for row in history], MIGRATIONS)
        for i, (name, digest, millis, no_applied_at) in enumerate(history):
            self.assertEqual(digest, hashlib.sha256(asset("drizzle", name, "migration.sql")).hexdigest())
            self.assertEqual(no_applied_at, "t" if adopted and i == 0 else "f")

    def test_empty_database_then_nothing_to_do(self):
        database = Postgres.new_database()
        env = {"DATABASE_URL": Postgres.url(database)}
        first = start_and_stop(env)
        self.assertIn(f"database is up to date applied={len(MIGRATIONS)}", first)
        self.check_history(database)
        second = start_and_stop(env)
        self.assertIn("database is up to date applied=0", second)
        self.check_history(database)

    def test_creates_a_missing_database(self):
        name = Postgres.new_name() + ' "quoted"'
        url = Postgres.url(name.replace(" ", "%20").replace('"', "%22"))
        self.assertIn("database created", start_and_stop({"DATABASE_URL": url}))
        self.assertEqual(len(Postgres.history(name)), len(MIGRATIONS))

    def test_settings_in_parts_and_from_files(self):
        database = Postgres.new_database()
        with tempfile.NamedTemporaryFile("w") as secret:
            secret.write(PASSWORD + "\n")
            secret.flush()
            text = start_and_stop({
                "DATABASE_USERNAME": "zipline",
                "DATABASE_PASSWORD_FILE": secret.name,
                "DATABASE_HOST": "localhost",
                "DATABASE_PORT": str(Postgres.port),
                "DATABASE_NAME": database,
            })
        self.assertIn("server started", text)
        self.check_history(database)

    def test_two_instances_at_once(self):
        database = Postgres.new_database()
        servers = [Server({"DATABASE_URL": Postgres.url(database)}) for _ in range(2)]
        try:
            for server in servers:
                server.wait_ready()
        finally:
            logs = [server.stop() for server in servers]
        applied = sorted(int(re.search(r"applied=(\d+)", log).group(1)) for log in logs)
        self.assertEqual(applied, [0, len(MIGRATIONS)])
        self.check_history(database)

    def test_a_failing_migration_changes_nothing(self):
        database = Postgres.new_database()
        env = {"DATABASE_URL": Postgres.url(database)}
        start_and_stop(env)
        # forget the last two: the first of them cannot be applied twice
        Postgres.psql(database, f"DELETE FROM drizzle.__drizzle_migrations WHERE name >= '{MIGRATIONS[-2]}'")
        text = start_and_fail(env)
        self.assertIn("migration failed, nothing was applied", text)
        self.assertIn("sqlstate=", text)
        self.assertEqual(len(Postgres.history(database)), len(MIGRATIONS) - 2)

    def prisma_database(self, rows=None):
        database = Postgres.new_database()
        baseline = asset("drizzle", MIGRATIONS[0], "migration.sql").decode()
        Postgres.psql(database, baseline)
        if rows is None:
            rows = re.findall(r"\('(\d{14}_\w+)', '([0-9a-f]{64})'\)", asset("sql/prisma_check.sql").decode())
        values = ",".join(f"('{name}', '{checksum}', now(), 1)" for name, checksum in rows)
        Postgres.psql(database, f"""
            CREATE TABLE _prisma_migrations (migration_name text, checksum text,
                finished_at timestamptz, applied_steps_count int, rolled_back_at timestamptz);
            INSERT INTO _prisma_migrations (migration_name, checksum, finished_at, applied_steps_count)
                VALUES {values};
        """)
        return database, rows

    def test_adopts_a_prisma_database(self):
        database, _ = self.prisma_database()
        text = start_and_stop({"DATABASE_URL": Postgres.url(database)})
        self.assertIn("adopted the prisma migration history", text)
        self.assertIn(f"applied={len(MIGRATIONS) - 1}", text)
        self.check_history(database, adopted=True)

    def test_refuses_an_incomplete_prisma_history(self):
        _, rows = self.prisma_database()
        for bad, problem in (
            (rows[:-1], "was not applied"),
            (rows + [rows[0]], "more than once"),
            (rows[:-1] + [(rows[-1][0], "0" * 64)], "unknown checksum"),
            (rows + [("20270101000000_from_the_future", "0" * 64)], "unknown applied migration"),
        ):
            database, _ = self.prisma_database(bad)
            text = start_and_fail({"DATABASE_URL": Postgres.url(database)})
            self.assertIn(problem, text)
            self.assertEqual(Postgres.psql(database, "SELECT to_regnamespace('drizzle') IS NULL"), "t")


class Startup(unittest.TestCase):
    def test_wrong_password(self):
        text = start_and_fail({"DATABASE_URL": Postgres.url("zipline", password="wrongsecret")})
        self.assertIn('sqlstate="28P01"', text)
        self.assertNotIn("wrongsecret", text)

    def test_nothing_listening(self):
        text = start_and_fail({"DATABASE_URL": f"postgresql://u:hunter2@127.0.0.1:{free_port()}/d"})
        self.assertIn("could not connect", text)
        self.assertNotIn("hunter2", text)

    def test_bad_settings(self):
        for env, message in (
            ({"DATABASE_URL": "postgresql://u:hunter2@[::1]/d"}, "host name or an IPv4 address"),
            ({"DATABASE_URL": "pglite:///tmp/x"}, "DATABASE_URL must look like"),
            ({"DATABASE_URL": "postgres://u:hunter2@127.0.0.1/d?sslcert=/c.pem"}, "client certificates"),
            ({"DATABASE_USERNAME": "zipline"}, "or all of DATABASE_USERNAME"),
        ):
            text = start_and_fail(env)
            self.assertIn(message, text)
            self.assertNotIn("hunter2", text)

    def test_healthcheck_follows_the_database(self):
        database = Postgres.new_database()
        server = Server({"DATABASE_URL": Postgres.url(database)})
        passing = (200, {"pass": True})
        kill = f"SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname = '{database}'"
        try:
            server.wait_ready()
            self.assertEqual(server.healthcheck(), passing)
            self.assertEqual(server.healthcheck(), passing)
            # a dropped connection is replaced without the client noticing
            # the worker's connection, and the scheduled tasks' one if they have connected
            self.assertIn(Postgres.psql("zipline", kill), ("1", "2"))
            self.assertEqual(server.healthcheck(), passing)

            Postgres.psql("zipline", f"ALTER DATABASE {database} ALLOW_CONNECTIONS false")
            Postgres.psql("zipline", kill)
            status, body = server.healthcheck()
            self.assertEqual((status, body["code"]), (500, 6003))
            Postgres.psql("zipline", f"ALTER DATABASE {database} ALLOW_CONNECTIONS true")
            self.assertEqual(server.healthcheck(), passing)
        finally:
            text = server.stop()
        self.assertIn("healthcheck query failed", text)


class Encrypted(unittest.TestCase):
    """The same server with ssl switched on. The certificate names localhost
    only, so that 127.0.0.1 is the wrong host for it."""

    @classmethod
    def setUpClass(cls):
        script = """
            set -e
            cd "$PGDATA"
            openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 \\
                -keyout ca.key -out ca.crt -subj "/CN=Test Root" \\
                -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign"
            openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/CN=localhost"
            printf 'subjectAltName=DNS:localhost\\nextendedKeyUsage=serverAuth\\n' > ext
            openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \\
                -days 2 -extfile ext -out server.crt
            chown postgres server.key server.crt
            chmod 600 server.key
        """
        docker("exec", Postgres.name, "sh", "-c", script)
        cls.ca = os.path.join(SCRATCH.name, "pg-ca.crt")
        docker("cp", f"{Postgres.name}:/var/lib/postgresql/data/ca.crt", cls.ca)
        cls.plain_url = Postgres.url("zipline")
        status, cls.refusal = tool(cls.plain_url + "?sslmode=require", ("SELECT 1",))
        assert status == 1, cls.refusal
        Postgres.psql("zipline", "ALTER SYSTEM SET ssl = on")
        Postgres.psql("zipline", "SELECT pg_reload_conf()")
        time.sleep(0.5)

    @classmethod
    def tearDownClass(cls):
        Postgres.psql("zipline", "ALTER SYSTEM SET ssl = off")
        Postgres.psql("zipline", "SELECT pg_reload_conf()")

    def url(self, query, host="localhost", database="zipline"):
        return Postgres.url(database).replace("@127.0.0.1:", f"@{host}:") + "?" + query

    ENCRYPTED = "SELECT ssl, version FROM pg_stat_ssl WHERE pid = pg_backend_pid()"

    def encrypted(self, url, version="TLSv1.3"):
        status, out = tool(url, (self.ENCRYPTED,))
        self.assertEqual(status, 0, out)
        self.assertIn("t", out.split())
        self.assertIn(version, out)

    def refused(self, url, reason):
        status, out = tool(url, ("SELECT 1",))
        self.assertEqual(status, 1, out)
        self.assertIn(reason, out)

    def test_a_server_without_tls_is_not_used_in_the_clear(self):
        self.assertIn("does not accept TLS", self.refusal)

    def test_verification(self):
        root = f"sslrootcert={self.ca}"
        self.encrypted(self.url(f"sslmode=verify-full&{root}"))
        self.encrypted(self.url(f"sslmode=require&{root}"))
        self.encrypted(self.url("sslmode=no-verify", "127.0.0.1"))
        self.encrypted(self.url("uselibpqcompat=true&sslmode=require", "127.0.0.1"))
        self.encrypted(self.url(f"uselibpqcompat=true&sslmode=verify-ca&{root}", "127.0.0.1"))
        for mode in ("require", "prefer", "verify-full"):
            self.refused(self.url(f"sslmode={mode}"), "not signed by a trusted authority")
            self.refused(self.url(f"sslmode={mode}&{root}", "127.0.0.1"), "does not match the host name")
        self.refused(self.url("sslrootcert=/nonexistent"), "sslrootcert file could not be loaded")

    def test_plain_connections_still_work(self):
        status, out = tool(self.url("sslmode=disable"), (self.ENCRYPTED,))
        self.assertEqual(status, 0, out)
        self.assertIn("f", out.split())

    def test_large_values_cross_many_records(self):
        url = self.url(f"sslrootcert={self.ca}")
        value = "0123456789" * 30000
        status, out = tool(url, ("SELECT length($1::text), md5($1::text)", value),
                           ("SELECT repeat('z', 100000)",),
                           ("SELECT n FROM generate_series(1, 5000) n",))
        self.assertEqual(status, 0, out[:500])
        self.assertIn(hashlib.md5(value.encode()).hexdigest(), out)
        self.assertIn("z" * 100000, out)
        self.assertIn("5000", out)

    def test_the_server_runs_over_tls(self):
        database = Postgres.new_database()
        variables = {"DATABASE_USERNAME": "zipline", "DATABASE_PASSWORD": PASSWORD,
                     "DATABASE_HOST": "localhost", "DATABASE_PORT": str(Postgres.port),
                     "DATABASE_NAME": database, "PGSSLMODE": "require", "NODE_EXTRA_CA_CERTS": self.ca}
        server = Server(variables)
        passing = (200, {"pass": True})
        try:
            server.wait_ready()
            self.assertEqual(server.healthcheck(), passing)
            clear = Postgres.psql("zipline", "SELECT count(*) FROM pg_stat_ssl JOIN pg_stat_activity "
                                  f"USING (pid) WHERE datname = '{database}' AND NOT ssl")
            self.assertEqual(clear, "0")
            Postgres.psql("zipline", "SELECT pg_terminate_backend(pid) FROM pg_stat_activity "
                                     f"WHERE datname = '{database}'")
            self.assertEqual(server.healthcheck(), passing)
        finally:
            server.stop()


class Authentication(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        Postgres.psql("zipline", """
            CREATE ROLE trusted LOGIN;
            CREATE ROLE clear LOGIN PASSWORD 'pw';
            SET password_encryption = 'md5';
            CREATE ROLE legacy LOGIN PASSWORD 'pw';
        """)
        rules = "".join(f"host all {user} all {method}\\n" for user, method in
                        (("trusted", "trust"), ("clear", "password"), ("legacy", "md5")))
        docker("exec", Postgres.name, "sh", "-c",
               f'f="$PGDATA/pg_hba.conf"; printf "{rules}" | cat - "$f" > /tmp/hba && cat /tmp/hba > "$f"')
        Postgres.psql("zipline", "SELECT pg_reload_conf()")
        time.sleep(0.5)

    def test_trust_and_cleartext(self):
        for user, password in (("trusted", ""), ("clear", "pw")):
            status, out = tool(Postgres.url("zipline", user, password), ("SELECT current_user",))
            self.assertEqual((status, out), (0, f"{user}\nok 1 1\n"))

    def test_md5_is_refused(self):
        status, out = tool(Postgres.url("zipline", "legacy", "pw"), ("SELECT 1",))
        self.assertEqual(status, 1)
        self.assertIn("not supported", out)


class Queries(unittest.TestCase):
    def run_queries(self, *queries):
        status, out = tool(Postgres.url("zipline"), *queries)
        self.assertEqual(status, 0, out)
        return out

    def test_parameters_are_data(self):
        nasty = "'; DROP TABLE users; --\\ \"é€😀"
        out = self.run_queries(("SELECT $1::text, $2::int + 1, $3::text, $4::text", nasty, "41", None, ""))
        self.assertEqual(out, f"{nasty}\t42\t\\N\t\nok 1 1\n")

    def test_rows_and_counts(self):
        out = self.run_queries(
            ("CREATE TEMP TABLE t (n int, s text)",),
            ("INSERT INTO t SELECT g, repeat('x', g % 7) FROM generate_series(1, $1::int) g", "5000"),
            ("SELECT n, s FROM t ORDER BY n",),
            ("DELETE FROM t WHERE n > $1::int", "10"),
            ("SELECT n FROM t WHERE n > 100",),
        )
        rows = "".join(f"{n}\t{'x' * (n % 7)}\n" for n in range(1, 5001))
        self.assertEqual(out, "ok 0 0\nok 0 5000\n" + rows + "ok 5000 5000\nok 0 4990\nok 0 0\n")

    def test_values_larger_than_the_buffers(self):
        for size in (8191, 8192, 8193, 100000, 2000000):
            value = ("0123456789" * (size // 10 + 1))[:size]
            out = self.run_queries(("SELECT $1::text, md5($1::text)", value))
            self.assertEqual(out, f"{value}\t{hashlib.md5(value.encode()).hexdigest()}\nok 1 1\n")

    def test_an_error_leaves_the_connection_usable(self):
        out = self.run_queries(
            ("SELECT 1/0",),
            ("SELECT * FROM no_such_table",),
            ("SELECT $1::int", "abc"),
            ("SELECT g / (500 - g) FROM generate_series(1, 1000) g",),
            ("SELECT 'still here'",),
        )
        lines = out.splitlines()
        self.assertEqual([line[:11] for line in lines[:4]],
                         ["error 22012", "error 42P01", "error 22P02", "error 22012"])
        self.assertEqual(lines[4:], ["still here", "ok 1 1"])

    def test_a_result_too_big_for_memory(self):
        out = self.run_queries(
            ("SELECT repeat('x', 100000) FROM generate_series(1, 1000)",),
            ("SELECT 'still here'",),
        )
        self.assertIn("does not fit in memory", out)
        self.assertTrue(out.endswith("still here\nok 1 1\n"))


# ------------------------------------------------------------------ fake ----

def message(kind, body=b""):
    return kind + struct.pack("!I", len(body) + 4) + body


AUTH_OK = message(b"R", struct.pack("!I", 0))
READY = message(b"Z", b"I")


class FakeServer:
    """Accepts one connection and runs `script(socket)` on it."""

    def __init__(self, script):
        self.listener = socket.socket()
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(1)
        self.port = self.listener.getsockname()[1]
        self.url = f"postgresql://u:pencil@127.0.0.1:{self.port}/d"
        self.thread = threading.Thread(target=self.serve, args=(script,), daemon=True)
        self.thread.start()

    def serve(self, script):
        connection, _ = self.listener.accept()
        with connection:
            connection.settimeout(10)
            try:
                connection.recv(4096)
                script(connection)
                connection.shutdown(socket.SHUT_WR)
                while connection.recv(4096):
                    pass
            except OSError:
                pass

    def close(self):
        self.thread.join(15)
        self.listener.close()


def scram(connection, final):
    """A SCRAM exchange by a server that does not know the password."""
    connection.sendall(message(b"R", struct.pack("!I", 10) + b"SCRAM-SHA-256\0\0"))
    first = connection.recv(4096)
    nonce = first.split(b",r=")[1]
    reply = b"r=" + nonce + b"server,s=" + base64.b64encode(b"salt" * 4) + b",i=4096"
    connection.sendall(message(b"R", struct.pack("!I", 11) + reply))
    connection.recv(4096)
    connection.sendall(final + AUTH_OK + READY)


class Hostile(unittest.TestCase):
    def talk(self, script):
        server = FakeServer(script)
        try:
            return tool(server.url, ("SELECT 1",))
        finally:
            server.close()

    def test_a_server_that_cannot_prove_it_knows_the_password(self):
        forged = message(b"R", struct.pack("!I", 12) + b"v=" + base64.b64encode(bytes(32)))
        for final in (forged, b""):
            status, out = self.talk(lambda c: scram(c, final))
            self.assertEqual(status, 1)
            self.assertIn("did not prove", out)

    def test_damaged_replies(self):
        row = message(b"D", struct.pack("!HI", 2, 3) + b"abc" + struct.pack("!i", -1))
        reply = message(b"1") + message(b"2") + row + message(b"C", b"SELECT 1\0") + READY
        status, out = self.talk(lambda c: (c.sendall(AUTH_OK + READY), c.recv(4096), c.sendall(reply)))
        self.assertEqual((status, out), (0, "abc\t\\N\nok 1 1\n"))

        error = message(b"E", b"SERROR\0C12345\0M" + b"long " * 400 + b"\0\0")
        login = message(b"R", struct.pack("!I", 10) + b"SCRAM-SHA-256\0\0")
        good = AUTH_OK + READY + reply + error + login
        rng = random.Random(1)
        for i in range(300):
            data = bytearray(good[: len(AUTH_OK + READY + reply)] if i % 2 else rng.choice([good, error, login]))
            for _ in range(rng.randint(1, 4)):
                at = rng.randrange(len(data))
                data[at] = rng.choice([0, 1, 0x7F, 0x80, 0xFF, rng.randrange(256)])
            if i % 3 == 0:
                del data[rng.randrange(len(data)):]
            self.talk(lambda c, d=bytes(data): c.sendall(d))  # tool() fails on a crash


@unittest.skipUnless(
    shutil.which("node") and os.path.isdir(os.path.join(UPSTREAM, "node_modules/drizzle-orm")),
    f"needs node and {UPSTREAM}/node_modules",
)
class Upstream(unittest.TestCase):
    """Upstream's own migrator, on its own migration files."""

    SCRIPT = """
        import { Client } from 'pg';
        import { drizzle } from 'drizzle-orm/node-postgres';
        import { migrate } from 'drizzle-orm/node-postgres/migrator';
        const client = new Client({ connectionString: process.env.DATABASE_URL });
        await client.connect();
        await migrate(drizzle({ client }), { migrationsFolder: 'drizzle' });
        await client.end();
    """

    def upstream_migrate(self, database):
        subprocess.run(
            ["node", "--input-type=module", "-e", self.SCRIPT], cwd=UPSTREAM, check=True, timeout=60,
            env={**os.environ, "DATABASE_URL": Postgres.url(database)},
        )

    def schema(self, database):
        dump = docker("exec", Postgres.name, "pg_dump", "-U", "zipline", "--schema-only", database).stdout
        return [line for line in dump.splitlines() if not re.match(r"\\(un)?restrict", line)]

    def test_same_schema_and_history(self):
        ours, theirs = Postgres.new_database(), Postgres.new_database()
        start_and_stop({"DATABASE_URL": Postgres.url(ours)})
        self.upstream_migrate(theirs)
        self.assertEqual(self.schema(ours), self.schema(theirs))
        self.assertEqual(Postgres.history(ours), Postgres.history(theirs))

        # each accepts the other's work and finds nothing to do
        before = Postgres.history(ours)
        self.upstream_migrate(ours)
        self.assertEqual(Postgres.history(ours), before)
        self.assertIn("applied=0", start_and_stop({"DATABASE_URL": Postgres.url(theirs)}))

    def test_embedded_copies_are_current(self):
        folder = os.path.join(UPSTREAM, "drizzle")
        names = sorted(n for n in os.listdir(folder) if os.path.exists(os.path.join(folder, n, "migration.sql")))
        self.assertEqual(MIGRATIONS, names)
        for name in names:
            with open(os.path.join(folder, name, "migration.sql"), "rb") as f:
                self.assertEqual(asset("drizzle", name, "migration.sql"), f.read(), name)
        with open(os.path.join(UPSTREAM, "src/lib/db/migration/prisma-history.ts")) as f:
            source = f.read().split("] as const")[0]
        theirs = re.findall(r"'(\d{14}_\w+)',\s*'([0-9a-f]{64})'", source)
        ours = re.findall(r"\('(\d{14}_\w+)', '([0-9a-f]{64})'\)", asset("sql/prisma_check.sql").decode())
        self.assertEqual(ours, theirs)


if __name__ == "__main__":
    if not shutil.which("docker") or docker("image", "inspect", IMAGE, check=False).returncode:
        print(f"database tests SKIPPED: need Docker and the {IMAGE} image (docker pull {IMAGE})")
        sys.exit(0)
    Postgres.start()
    try:
        unittest.main()
    finally:
        Postgres.stop()
