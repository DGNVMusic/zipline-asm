"""Upstream and the rewrite storing the same files in the same S3 server, each
under its own subdirectory."""

import json
import time

USERNAME, PASSWORD = "admin", "correct horse battery"
BOUNDARY = "multipart/form-data; boundary=bb"
auth = {"authorization": lambda side: side.token}


def env(bucket, name):
    return bucket.env(DATASOURCE_S3_SUBDIRECTORY=name)


def stored(d, bucket, label):
    """Both sides hold objects of the same names and sizes."""
    objects = bucket.objects()
    held = [{key.split("/", 1)[1]: size for key, size in objects.items() if key.split("/", 1)[0] == side.name}
            for side in d.sides]
    d.compare(f"{label}: objects", *held)


def s3(d, bucket, multipart):
    credentials = json.dumps({"username": USERNAME, "password": PASSWORD}).encode()
    as_json = {"content-type": "application/json"}
    for side in d.sides:
        status, _, raw = side.request("POST", "/api/setup", credentials, as_json)
        assert status == 200, (side.name, raw)
        status, headers, raw = side.request("POST", "/api/auth/login", credentials, as_json)
        assert status == 200, (side.name, raw)
        side.cookie = headers["set-cookie"].split(";")[0]
        status, _, raw = side.request("GET", "/api/user/token", headers={"cookie": side.cookie})
        side.token = json.loads(raw)["token"]
        side.vars = {"token": side.token, "subdirectory": side.name}

    signed = {"cookie": lambda side: side.cookie}
    data = bytes(range(256)) * 40

    def upload(label, name, content, headers=None):
        d.check(label, "POST", "/api/upload", body=multipart(("a.bin", "application/octet-stream", content)),
                headers={**auth, "content-type": BOUNDARY, "x-zipline-filename": name, **(headers or {})},
                compare_body=False)

    upload("s3 upload", "one", data)
    upload("s3 upload of a second", "two words", b"second")
    stored(d, bucket, "after uploads")
    assert len(bucket.objects()) == 4, bucket.objects()  # or the rest would compare nothing

    d.check("s3 raw", "GET", "/raw/one.bin")
    for wanted in ("bytes=0-0", "bytes=100-199", "bytes=10000-", "bytes=-7", "bytes=20000-", "bytes=0-"):
        d.check(f"s3 range {wanted}", "GET", "/raw/one.bin", headers={"range": wanted})
    d.check("s3 head", "HEAD", "/raw/one.bin", compare_body=False)
    d.check("s3 name with a space", "GET", "/raw/two%20words.bin")
    d.check("s3 download", "GET", "/raw/one.bin?download=1")
    d.check("s3 status", "GET", "/api/server/status", headers=auth)

    for side in d.sides:
        side.vars["first"] = side.sql('SELECT "id" FROM "File" WHERE "name" = \'one.bin\'')

    def one(side):
        return "/api/user/files/" + side.vars["first"]

    d.check("s3 rename onto a taken name", "PATCH", one, headers=auth, json_body={"name": "two words.bin"},
            compare_body=False)
    d.check("s3 rename", "PATCH", one, headers=auth, json_body={"name": "renamed +&.bin"}, compare_body=False)
    stored(d, bucket, "after renaming")
    d.check("s3 renamed", "GET", "/raw/renamed%20%2B%26.bin")
    d.check("s3 old name", "GET", "/raw/one.bin", not_found=True)

    d.check("s3 folder", "POST", "/api/user/folders", headers=signed, json_body={"name": "f"}, compare_body=False,
            save=lambda side, _, raw: side.vars.__setitem__("folder", json.loads(raw)["id"]))
    upload("s3 upload into a folder", "inside", b"in a folder",
           {"x-zipline-folder": lambda side: side.vars["folder"]})
    d.check("s3 folder export", "GET", lambda side: f"/api/user/folders/{side.vars['folder']}/export",
            headers=signed)

    upload("s3 upload seen once", "once", b"once", {"x-zipline-max-views": "1"})
    d.check("s3 first view", "GET", "/raw/once.bin")
    d.check("s3 second view", "GET", "/raw/once.bin", not_found=True)

    d.check("s3 delete", "DELETE", one, headers=auth, compare_body=False)
    time.sleep(3)  # the max-views task
    stored(d, bucket, "after deleting")

    # wrong sizes in the database are read back from the bucket
    for side in d.sides:
        side.sql('UPDATE "File" SET "size" = 0')
    d.check("s3 requery sizes", "POST", "/api/server/requery_size", headers=auth, json_body={}, compare_body=False)
    time.sleep(2)
    d.rows("s3 sizes afterwards", 'SELECT "name", "size" FROM "File" ORDER BY "name"')

    # an object that has gone missing
    for side in d.sides:
        bucket.shell(f"rm '/data/{bucket.NAME}/{side.name}/inside.bin'")
    d.check("s3 missing object", "GET", "/raw/inside.bin", not_found=True)
    d.check("s3 status afterwards", "GET", "/api/server/status", headers=auth)
