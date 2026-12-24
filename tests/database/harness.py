"""A throwaway PostgreSQL in Docker, shared by the database and application tests."""

import os
import socket
import subprocess
import time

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
