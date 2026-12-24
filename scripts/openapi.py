"""Writes assets/openapi.json: upstream's OpenAPI document, cut down to the
operations this server has (src/app/routes.asm).

    python3 -I scripts/openapi.py ../zipline

Needs Docker, node and the upstream checkout with its node_modules. Upstream
runs from a temporary copy, so nothing is written into the checkout.
"""

import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, "tests", "database"))
from harness import SECRET, Postgres, free_port  # noqa: E402

# What prepareOpenApiSpec (upstream's scripts/lib/openapi.ts) adds afterwards.
PREPARE = """
import { readFileSync, writeFileSync } from 'fs';
import { prepareOpenApiSpec } from './scripts/lib/openapi';
const spec = prepareOpenApiSpec(JSON.parse(readFileSync('openapi.json', 'utf8')));
writeFileSync('openapi.json', JSON.stringify(spec));
"""


def routes():
    """(method, path) of every route, with a ':' for a path segment."""
    with open(os.path.join(ROOT, "src", "app", "routes.asm")) as f:
        for methods, path in re.findall(r'ROUTE\s+([M_A-Z |]+?),\s+"([^"]+)"', f.read()):
            for method in methods.split("|"):
                yield method.strip()[2:].lower(), path


def main():
    upstream = os.path.abspath(sys.argv[1])
    with tempfile.TemporaryDirectory() as directory:
        copy = os.path.join(directory, "upstream")
        shutil.copytree(upstream, copy, symlinks=True,
                        ignore=shutil.ignore_patterns("node_modules", "uploads", ".git", ".env*"))
        os.symlink(os.path.join(upstream, "node_modules"), os.path.join(copy, "node_modules"))
        with open(os.path.join(copy, "prepare.ts"), "w") as f:
            f.write(PREPARE)
        Postgres.start()
        try:
            env = {"PATH": os.environ["PATH"], "HOME": directory, "CORE_SECRET": SECRET,
                   "CORE_PORT": str(free_port()), "NODE_ENV": "development",
                   "DATABASE_URL": Postgres.url(Postgres.new_database()), "ZIPLINE_OUTPUT_OPENAPI": "true",
                   "DATASOURCE_LOCAL_DIRECTORY": os.path.join(directory, "uploads")}
            for script in ("./src/server", "./prepare.ts"):
                subprocess.run(["node", "--import", "tsx", script], cwd=copy, env=env, check=True,
                               stdout=subprocess.DEVNULL, timeout=300)
        finally:
            Postgres.stop()
        with open(os.path.join(copy, "openapi.json")) as f:
            spec = json.load(f)

    ours = {}
    for method, path in routes():
        ours.setdefault(re.sub(r":", "{}", path), set()).add(method)
    paths = {}
    for path, item in spec["paths"].items():
        methods = ours.get(re.sub(r"\{[^}]*\}", "{}", path), set())
        kept = {key: value for key, value in item.items() if key in methods or key == "parameters"}
        if any(key in methods for key in kept):
            paths[path] = kept
    missing = sorted(f"{method} {path}" for path, methods in ours.items() if path.startswith("/api/")
                     for method in methods
                     if not any(re.sub(r"\{[^}]*\}", "{}", p) == path and method in item
                                for p, item in paths.items()))
    spec["paths"] = paths
    with open(os.path.join(ROOT, "assets", "openapi.json"), "w") as f:
        json.dump(spec, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"{sum(len(item) for item in paths.values())} operations written")
    if missing:
        print("routes upstream does not document:", *missing, sep="\n  ")


if __name__ == "__main__":
    main()
