""""zipline ctl" against upstream's ziplinectl, each on its own database. Run as
part of app.py, while both servers are up."""

import json
import os
import re
import subprocess

ALL_KEYS = ["view", "quickLinks", "sessions", "oauthProviders", "totpEnabled", "passkeys", "quota", "avatar"]


def run(side, *args, expect=0):
    command = side.ctl + list(args)
    done = subprocess.run(command, cwd=side.cwd, env=side.env, capture_output=True, text=True, timeout=120)
    if expect is not None and done.returncode != expect:
        raise AssertionError(f"{side.name}: ctl {args} exited {done.returncode}\n{done.stdout}{done.stderr}")
    # upstream's logger shares standard output
    return "\n".join(line for line in done.stdout.splitlines()
                     if not re.match(r"(\x1b\[[0-9;]*m)*\[\d{4}-", line))


def local(text, side):
    """Without what is particular to one of the two."""
    directory = os.path.dirname(side.log)
    text = text.replace(side.database, "DATABASE").replace(str(side.port), "1111")
    # upstream's working directory is DIR/upstream, the rewrite's DIR
    text = text.replace(os.path.join(side.cwd, "uploads"), "CWD/uploads")
    text = text.replace(os.path.join(directory, side.name), "DIR/SIDE")
    return text


def ctl(d):
    def both(label, *args, clean=lambda text: text, **kwargs):
        d.compare(f"ctl {label}", *(clean(local(run(side, *(a(side) if callable(a) else a for a in args), **kwargs),
                                                 side)) for side in d.sides))

    def config(text):
        try:
            value = json.loads(text)
        except ValueError:
            raise AssertionError(f"not JSON: {text[:600]!r}")
        value["datasource"].pop("s3", None)
        return json.dumps(value, indent=1, sort_keys=True)

    def lines(text):
        return "\n".join(sorted(text.splitlines()))

    both("read-config", "read-config", clean=config)
    both("read-config -f, the keys", "read-config", "-f",
         clean=lambda text: "\n".join(sorted(re.findall(r'^ *"[^"]+":', text, re.M))))
    both("export-config", "export-config", clean=lines)
    both("export-config, everything, as yaml", "export-config", "-y", "-d", clean=lines)

    # values that need quoting and compacting
    for side in d.sides:
        side.sql("""UPDATE "Zipline" SET "websiteTitle" = 'a "quoted" title', "ratelimitWindow" = 30, """
                 """"filesDisabledExtensions" = '{exe,bat}', "websiteExternalLinks" = """
                 """'[{"name": "a b", "url": "https://example.com/x y"}]'::jsonb, """
                 """"discordWebhookUrl" = 'https://example.com/hook', "discordOnUploadContent" = 'hi', """
                 """"discordOnUploadEmbed" = '{"title": "t: x, y"}'::jsonb""")
    both("export-config after changes", "export-config", clean=lines)
    both("read-config after changes", "read-config", clean=config)

    def users(text):
        rows = json.loads(text)
        out = []
        for row in rows:
            row = dict(row)
            for key in ("id", "createdAt", "updatedAt"):
                row[key] = type(row[key]).__name__
            for key in ("sessions", "oauthProviders", "passkeys"):
                if key in row:
                    row[key] = sorted(sorted(item) for item in row[key])[:1]
            if row.get("quota"):
                row["quota"] = sorted(row["quota"])
            out.append(json.dumps(row, sort_keys=True))
        return "\n".join(sorted(out))

    both("list-users", "list-users", clean=users)
    both("list-users with everything", "list-users", "-f", "-e", *ALL_KEYS, clean=users)
    both("list-users -e list", "list-users", "-e", "list", clean=lines)
    for side in d.sides:
        side.one_user = side.sql("""SELECT "id" FROM "User" WHERE "username" = 'imported_two'""").strip()
    user = lambda side: side.one_user
    both("list one user", "list-users", "-i", user, clean=users)
    both("list nobody", "list-users", "-i", "nothing")

    def shown(text):
        return re.sub(r"\([a-z0-9]{20,}\)", "(ID)", text)

    for prop, value in (("username", "by_ctl"), ("role", "admin"), ("avatar", "data:x"), ("token", "new token"),
                        ("totpSecret", "SECRET"), ("password", "a new password")):
        both(f"set-user {prop}", "set-user", "-i", user, prop, value, clean=shown)
    for label, args in (("an unknown field", ("id", "x")), ("a bad role", ("role", "king"))):
        both(f"set-user, {label}", "set-user", "-i", user, *args, expect=None)
    both("set-user, nobody", "set-user", "-i", "nothing", "role", "user", expect=None)
    d.rows("ctl: the user", 'SELECT "username", "role", "avatar", "token", "totpSecret", "password" LIKE \'$argon2id$%\' '
                            'FROM "User" WHERE "username" = \'by_ctl\'')

    for side in d.sides:
        side.source = os.path.join(os.path.dirname(side.log), f"{side.name}-source")
        os.makedirs(os.path.join(side.source, "a directory is left out"))
        for name, size in (("one.txt", 3), ("two.PNG", 2000), ("no-extension", 0), (".thumbnail.x.jpg", 5),
                           ("z ü.tar.gz", 10), ("B.rs", 1)):
            with open(os.path.join(side.source, name), "wb") as file:
                file.write(b"x" * size)
    # upstream fails on a directory inside it, so that is compared without one
    for side in d.sides:
        os.rmdir(os.path.join(side.source, "a directory is left out"))
    source = lambda side: side.source

    def report(text):
        text = re.sub(r" in [0-9.]+m?s ", " in TIME ", text)
        return re.sub(r" [0-9.]+ [KMGT]?B/s", " SPEED", text)

    both("import-dir, a file as the directory", "import-dir", lambda side: side.source + "/one.txt", expect=None)
    both("import-dir, no such folder", "import-dir", "-f", "nothing", source, expect=None)
    both("import-dir", "import-dir", source, clean=report)
    d.rows("ctl: imported files", 'SELECT "name", "type", "size", u."username" FROM "File" f JOIN "User" u ON '
                                  'u."id" = f."userId" WHERE "name" IN (\'one.txt\', \'two.PNG\', \'no-extension\', '
                                  '\'z ü.tar.gz\', \'B.rs\') ORDER BY 1')
    d.compare("ctl: imported bytes", *(
        str(sorted((name, os.path.getsize(os.path.join(os.path.dirname(side.log), f"{side.name}-uploads", name)))
                   for name in os.listdir(side.source)
                   if os.path.exists(os.path.join(os.path.dirname(side.log), f"{side.name}-uploads", name))))
        for side in d.sides))
    both("import-dir again", "import-dir", "--skip-db", source, clean=report, expect=None)
