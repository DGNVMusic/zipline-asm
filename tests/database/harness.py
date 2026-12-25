"""A throwaway PostgreSQL in Docker, shared by the database and application tests."""

import json
import os
import socket
import subprocess
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

IMAGE = os.environ.get("ZIPLINE_TEST_POSTGRES", "postgres:16")
PASSWORD = "p@ss w:rd/%"
PASSWORD_URL = "p%40ss%20w%3Ard%2F%25"
SECRET = "test-secret-0123456789-abcdefghijklmnop"


def docker(*args, check=True, **kwargs):
    return subprocess.run(["docker", *args], check=check, capture_output=True, text=True, **kwargs)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Postgres:
    name = f"zipline-asm-test-{os.getpid()}"
    port = None
    databases = 0

    @classmethod
    def start(cls):
        docker(
            "run", "-d", "--rm", "--name", cls.name,
            "-e", "POSTGRES_USER=zipline", "-e", f"POSTGRES_PASSWORD={PASSWORD}",
            "-p", "127.0.0.1::5432", IMAGE,
        )
        cls.port = int(docker("port", cls.name, "5432").stdout.split(":")[-1])
        deadline = time.monotonic() + 60
        # TCP only answers once initialisation is over
        while docker("exec", cls.name, "pg_isready", "-h", "127.0.0.1", "-U", "zipline", check=False).returncode:
            if time.monotonic() > deadline:
                raise RuntimeError("PostgreSQL did not start")
            time.sleep(0.2)

    @classmethod
    def stop(cls):
        docker("rm", "-f", cls.name, check=False)

    @classmethod
    def psql(cls, database, sql):
        result = docker(
            "exec", "-i", cls.name, "psql", "-U", "zipline", "-d", database,
            "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1", input=sql,
        )
        return result.stdout.strip()

    @classmethod
    def new_name(cls):
        cls.databases += 1
        return f"test{cls.databases}"

    @classmethod
    def new_database(cls):
        name = cls.new_name()
        cls.psql("zipline", f"CREATE DATABASE {name}")
        return name

    @classmethod
    def url(cls, database, user="zipline", password=PASSWORD_URL):
        return f"postgresql://{user}:{password}@127.0.0.1:{cls.port}/{database}"

    @classmethod
    def history(cls, database):
        rows = cls.psql(
            database,
            "SELECT name, hash, created_at, applied_at IS NULL FROM drizzle.__drizzle_migrations ORDER BY id",
        )
        return [row.split("|") for row in rows.splitlines()]


class Request:
    def __init__(self, method, path, headers, body):
        self.method = method
        self.path, _, query = path.partition("?")
        self.query = dict(urllib.parse.parse_qsl(query, keep_blank_values=True))
        self.headers = headers
        self.body = body

    @property
    def json(self):
        return json.loads(self.body)

    @property
    def form(self):
        return dict(urllib.parse.parse_qsl(self.body.decode(), keep_blank_values=True))


class Bucket:
    """versitygw with the posix backend: a bucket is a directory, an object a file."""

    IMAGE = os.environ.get("ZIPLINE_TEST_S3", "versity/versitygw:v1.12.0")
    ACCESS, SECRET = "testaccess", "testsecret/with+odd=chars"
    NAME = "zipline-test"

    def __init__(self):
        self.container = f"zipline-asm-s3-{os.getpid()}"
        docker("run", "-d", "--rm", "--name", self.container, "-p", "127.0.0.1::7070", "-v", "/data",
               "-e", f"ROOT_ACCESS_KEY={self.ACCESS}", "-e", f"ROOT_SECRET_KEY={self.SECRET}",
               "-e", "VGW_BACKEND=posix", "-e", "VGW_BACKEND_ARG=/data", self.IMAGE)
        port = int(docker("port", self.container, "7070").stdout.split(":")[-1])
        self.endpoint = f"http://127.0.0.1:{port}"
        docker("exec", self.container, "mkdir", "-p", f"/data/{self.NAME}")
        deadline = time.monotonic() + 30
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), 1).close()
                break
            except OSError:
                if time.monotonic() > deadline:
                    raise
                time.sleep(0.1)

    def close(self):
        docker("rm", "-f", "-v", self.container, check=False)

    def shell(self, command, **kwargs):
        return docker("exec", "-i", self.container, "sh", "-c", command, **kwargs).stdout

    def empty(self):
        self.shell(f"rm -rf /data/{self.NAME} && mkdir /data/{self.NAME}")

    def objects(self):
        """{key: size}"""
        listing = self.shell(f"cd /data/{self.NAME} && find . -type f -exec stat -c '%s %n' {{}} +")
        found = {}
        for line in listing.splitlines():
            size, path = line.split(" ", 1)
            if not path.startswith("./.sgwtmp/"):
                found[path[2:]] = int(size)
        return found

    def env(self, **extra):
        return {
            "DATASOURCE_TYPE": "s3",
            "DATASOURCE_S3_ACCESS_KEY_ID": self.ACCESS,
            "DATASOURCE_S3_SECRET_ACCESS_KEY": self.SECRET,
            "DATASOURCE_S3_REGION": "us-east-1",
            "DATASOURCE_S3_BUCKET": self.NAME,
            "DATASOURCE_S3_ENDPOINT": self.endpoint,
            "DATASOURCE_S3_FORCE_PATH_STYLE": "true",
            **extra,
        }


class Mock:
    """An HTTP server that records what it is asked. `answer(request)` returns
    (status, body) or (status, body, headers); a dict or list body is JSON."""

    def __init__(self, answer=None):
        self.requests = []
        self.answer = answer or (lambda request: (200, {}))
        self.arrived = threading.Condition()
        mock = self

        class Handler(BaseHTTPRequestHandler):
            def serve(self):
                body = self.rfile.read(int(self.headers.get("content-length") or 0))
                headers = {name.lower(): value for name, value in self.headers.items()}
                request = Request(self.command, self.path, headers, body)
                status, reply, *extra = mock.answer(request)
                if isinstance(reply, (dict, list)):
                    reply = json.dumps(reply).encode()
                elif isinstance(reply, str):
                    reply = reply.encode()
                self.send_response(status)
                for name, value in (extra[0] if extra else {}).items():
                    self.send_header(name, value)
                self.send_header("content-length", str(len(reply)))
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(reply)
                with mock.arrived:
                    mock.requests.append(request)
                    mock.arrived.notify_all()

            do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = serve

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def wait(self, count=1, timeout=20):
        with self.arrived:
            if not self.arrived.wait_for(lambda: len(self.requests) >= count, timeout):
                raise AssertionError(f"{len(self.requests)} requests arrived, not {count}")
        return self.requests

    def close(self):
        self.server.shutdown()
        self.server.server_close()
