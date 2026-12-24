"""The server export and the version 3 and 4 imports. Run as part of app.py."""

import json

auth = {"authorization": lambda side: side.token}
WHEN = "2024-03-02T10:20:30.000Z"
# differs between two servers by nature
VOLATILE = {"id", "userId", "inviterId", "fileId", "folderId", "parentId", "fileRequestId", "createdAt",
            "password", "totpSecret", "deletesAt", "expiresAt", "lastUsed", "code", "name", "tagIds"}


def shape(export):
    """An export with the ids, times and hashes taken out, each list sorted."""
    data = export["data"]
    out = {"keys": sorted(export), "request": sorted(export["request"]), "versions": export["versions"]["export"],
           "os": sorted(export["request"]["os"]), "settings": sorted(data["settings"])}
    for section, rows in data.items():
        if section == "settings":
            continue
        kept = []
        for row in rows:
            item = {}
            for key, value in row.items():
                if key in VOLATILE:
                    value = "null" if value is None else type(value).__name__
                elif key in ("files",):
                    value = len(value)
                elif key == "data":
                    value = sorted(value)
                elif key in ("vanity", "avatar") and value:
                    value = str(value)[:20]
                item[key] = value
            kept.append(json.dumps(item, sort_keys=True))
        # metrics depend on when the tasks happened to run
        out[section] = sorted(kept) if section != "metrics" else sorted(set(kept))[:1]
    return out


def export4():
    """One export with something of every kind, and things an import must skip."""
    user = lambda i, name, role="USER": {"id": i, "createdAt": WHEN, "username": name, "password": "$argon2id$x",
                                         "avatar": None, "role": role, "view": {"align": "left"}, "totpSecret": None}
    file = lambda i, name, owner, **more: {
        "id": i, "createdAt": WHEN, "deletesAt": None, "name": name, "size": 3, "type": "text/plain", "views": 2,
        "maxViews": None, "favorite": False, "password": None, "originalName": "o.txt", "userId": owner, **more}
    url = lambda i, code, owner, **more: {
        "id": i, "createdAt": WHEN, "code": code, "vanity": None, "destination": "https://example.com/" + code,
        "views": 1, "maxViews": None, "password": None, "enabled": True, "userId": owner, **more}
    return {
        "versions": {"zipline": "4.0.0", "node": "v22", "export": "4"},
        "request": {"user": "a:b", "date": WHEN, "env": {"A": "1"},
                    "os": {"platform": "linux", "arch": "x64", "cpus": 4, "hostname": "h", "release": "6"}},
        "data": {
            "settings": {},
            "users": [user("imp-one", "imported_one", "ADMIN"), user("imp-two", "imported_two"),
                      user("imp-taken", "admin"), user("imp-me", "somebody_else")],
            "userPasskeys": [{"id": "pk1", "createdAt": WHEN, "lastUsed": None, "name": "key", "reg": {"a": 1},
                              "userId": "imp-one"},
                             {"id": "pk2", "createdAt": WHEN, "name": "key", "reg": {}, "userId": "imp-one"},
                             {"id": "pk3", "createdAt": WHEN, "name": "key", "reg": {}, "userId": "nobody"}],
            "userQuotas": [{"id": "q1", "createdAt": WHEN, "filesQuota": "BY_BYTES", "maxBytes": "1mb",
                            "maxFiles": None, "maxUrls": 5, "userId": "imp-one"},
                           {"id": "q2", "createdAt": WHEN, "filesQuota": "BY_FILES", "maxFiles": 2,
                            "userId": "imp-one"}],
            "userOauthProviders": [
                {"id": "o1", "createdAt": WHEN, "provider": "GITHUB", "username": "gh", "accessToken": "t",
                 "refreshToken": None, "oauthId": "77", "userId": "imp-one"},
                {"id": "o2", "createdAt": WHEN, "provider": "GITHUB", "username": "gh2", "accessToken": "t",
                 "oauthId": "77", "userId": "imp-two"}],
            "userTags": [{"id": "t1", "createdAt": WHEN, "name": "imported tag", "color": None,
                          "files": ["f1", "f2", "gone"], "userId": "imp-one"},
                         {"id": "t2", "createdAt": WHEN, "name": "imported tag", "color": "#fff", "files": [],
                          "userId": "imp-two"}],
            "invites": [{"id": "i1", "createdAt": WHEN, "expiresAt": None, "code": "impinv", "uses": 1,
                         "maxUses": 3, "inviterId": "imp-one"},
                        {"id": "i2", "createdAt": WHEN, "code": "impinv2", "uses": 0, "inviterId": "nobody"}],
            "folders": [{"id": "d2", "createdAt": WHEN, "name": "child", "public": False, "files": [],
                         "userId": "imp-one", "parentId": "d1"},
                        {"id": "d1", "createdAt": WHEN, "name": "top", "public": True, "files": ["f1"],
                         "userId": "imp-one", "parentId": None},
                        {"id": "d3", "createdAt": WHEN, "name": "top", "public": True, "files": [],
                         "userId": "imp-one"},
                        {"id": "d4", "createdAt": WHEN, "name": "stray", "public": False, "files": [],
                         "userId": "imp-two", "parentId": "d1"}],
            "urls": [url("u1", "impcode1", "imp-one", vanity="impvanity"), url("u2", "impcode1", "imp-one"),
                     url("u3", "impcode3", None), url("u4", "impcode4", "imp-two", discordPreviewMode="none")],
            "files": [file("f1", "import-a.txt", "imp-one", folderId="d1", fileRequestId="imp-request"),
                      file("f2", "import-b.txt", "imp-one", folderId="gone", uploaderName="someone"),
                      file("f3", "import-a.txt", "imp-two"), file("f4", "no-owner.txt", None),
                      file("f5", "import-c.txt", "imp-two", folderId="d1", fileRequestId="imp-request",
                           favorite=True, deletesAt="2199-01-01T00:00:00.000Z"),
                      file("f6", "import-d.txt", "imp-me", anonymous=True, maxViews=9)],
            "fileRequests": [
                {"id": "imp-request", "createdAt": WHEN, "name": "drop", "vanity": "imp-drop", "enabled": True,
                 "allowedTypes": [".PNG, jpg", "png", " txt "], "tagIds": ["t1", "gone"], "folderId": "d1",
                 "maxFiles": 3, "maxBytes": 1000, "userId": "imp-one"},
                {"id": "imp-other", "createdAt": WHEN, "name": "drop2", "vanity": "imp-drop", "enabled": False,
                 "userId": "imp-two", "folderId": "d1", "description": "d"}],
            "thumbnails": [],
            "metrics": [{"id": "m1", "createdAt": WHEN, "data": {"users": 1}}],
        },
    }


def export3():
    user = lambda name, **more: {"username": name, "password": "$argon2id$x", "avatar": None,
                                 "administrator": False, "super_administrator": False, "embed": {}, "oauth": [],
                                 **more}
    file = lambda name, owner, **more: {"name": name, "type": "text/plain", "size": 4, "user": owner, "views": 1,
                                        "created_at": WHEN, "favorite": False, **more}
    oauth = [{"provider": "DISCORD", "username": "d", "oauth_id": "900", "access_token": "a",
              "refresh_token": None}]
    link = lambda code, owner, **more: {"destination": "https://example.com/3", "code": code, "created_at": WHEN,
                                        "views": 0, "user": owner, **more}
    return {
        "versions": {"zipline": "3.7.0", "node": "v18", "export": "3"},
        "request": {"user": "x", "date": WHEN, "env": {},
                    "os": {"platform": "linux", "arch": "x64", "cpus": 1, "hostname": "h", "release": "5"}},
        "user_map": {}, "thumbnail_map": {}, "folder_map": {}, "file_map": {}, "url_map": {}, "invite_map": {},
        "users": {"9": user("three_admin", administrator=True, oauth=oauth),
                  "2": user("three_user", password="", totp_secret="S"), "3": user("admin"),
                  "4": user("merged_into_me")},
        "files": {"20": file("v3-a.txt", "9", max_views=0, original_name=""), "11": file("v3-a.txt", "2"),
                  "12": file("v3-b.txt", "2", expires_at="not a date", password=""),
                  "13": file("v3-c.txt", None), "14": file("v3-d.txt", "4", max_views=3)},
        "thumbnails": {},
        "folders": {"5": {"name": "v3 folder", "public": False, "created_at": WHEN, "user": "9",
                          "files": ["20", "20"]},
                    "6": {"name": "v3 broken", "public": False, "created_at": WHEN, "user": "9",
                          "files": ["20", "11"]}},
        "urls": {"1": link("v3code", "9", vanity="", max_views=0), "2": link("v3code", "2"),
                 "3": link("v3other", None)},
        "invites": {}, "stats": [{"created_at": WHEN, "data": 1}],
    }


def transfer(d):
    path = "/api/server/export"
    d.check("export counts", "GET", path + "?counts=true", headers=auth, ignore=("body",))
    d.check("export, anonymous", "GET", path)
    d.check("export, bad flag", "GET", path + "?counts=yes", headers=auth, compare_body=False)

    def exports(query=""):
        results = []
        for side in d.sides:
            status, headers, raw = side.request("GET", path + query, headers={"authorization": side.token})
            assert status == 200, f"{side.name}: export answered {status} {raw[:300]!r}"
            name = headers["content-disposition"].split("zipline4_export_")
            assert len(name) == 2 and headers["content-type"].startswith("application/json"), headers
            results.append(json.loads(raw))
        return results

    ours, theirs = exports()
    d.compare("export: the shape of it", json.dumps(shape(ours), indent=1), json.dumps(shape(theirs), indent=1))
    ours, theirs = exports("?nometrics=false")
    d.compare("export without metrics", str(ours["data"]["metrics"]), str(theirs["data"]["metrics"]))

    def post(label, version, data, **kwargs):
        d.check(label, "POST", f"/api/server/import/v{version}", headers=auth, json_body=data, **kwargs)

    # importing one's own export back adds nothing
    for side, own in zip(d.sides, exports("?nometrics=true")):
        side.own_export = own
    post("import what was exported", 4, lambda side: {"export4": side.own_export, "config": {}})

    post("import, nothing", 4, {}, compare_body=False)
    post("import, no config", 4, {"export4": export4()}, compare_body=False)
    post("import, wrong version", 3, {"export3": export4()}, compare_body=False)
    broken = export4()
    del broken["data"]["users"][0]["role"]
    post("import, a user without a role", 4, {"export4": broken, "config": {}}, compare_body=False)
    d.check("import, not JSON", "POST", "/api/server/import/v4",
            headers={**auth, "content-type": "application/json"}, body=b'{"a":', compare_body=False)
    d.check("import, anonymous", "POST", "/api/server/import/v4", json_body={})

    post("import version 4", 4, {"export4": export4(), "config": {"mergeCurrentUser": "imp-me"}})
    post("import it again", 4, {"export4": export4(), "config": {"mergeCurrentUser": "imp-me"}})
    older = export3()
    del older["stats"]
    post("import version 3 without statistics", 3, {"export3": older}, compare_body=False)
    post("import version 3", 3, {"export3": export3(), "importFromUser": "4"}, ignore=("body",))
    counts = []
    for side in d.sides:
        status, _, raw = side.request(
            "POST", "/api/server/import/v3", json.dumps({"export3": export3()}).encode(),
            {"authorization": side.token, "content-type": "application/json"})
        counts.append(f"{status} " + str({k: sorted(v) if isinstance(v, dict) else v for k, v in json.loads(raw).items()}))
    d.compare("import version 3 again", *counts)

    names = "('imported_one', 'imported_two', 'three_admin', 'three_user', 'somebody_else', 'merged_into_me')"
    mine = f'(SELECT "id" FROM "User" WHERE "username" IN {names} OR "username" = \'admin\')'
    for label, query in (
        ("users", f'SELECT "username", "role", "password" IS NULL, "totpSecret", "view"::text FROM "User" '
                  f'WHERE "username" IN {names} ORDER BY 1'),
        ("oauth", 'SELECT "provider", "username", "oauthId" FROM "OAuthProvider" ORDER BY 2'),
        ("quotas", 'SELECT "filesQuota", "maxBytes", "maxFiles", "maxUrls" FROM "UserQuota" ORDER BY 1, 2, 3'),
        ("passkeys", 'SELECT "name", "reg"::text FROM "UserPasskey" ORDER BY 1, 2'),
        ("folders", f'SELECT f."name", f."public", p."name", u."username" FROM "Folder" f '
                    f'JOIN "User" u ON u."id" = f."userId" LEFT JOIN "Folder" p ON p."id" = f."parentId" '
                    f'WHERE u."username" IN {names} ORDER BY 1, 4'),
        ("files", 'SELECT f."name", f."size", f."views", f."maxViews", f."favorite", f."anonymous", '
                  'f."originalName", f."password", f."uploaderName", d."name", r."name", u."username", '
                  'f."deletesAt" IS NULL FROM "File" f JOIN "User" u ON u."id" = f."userId" '
                  'LEFT JOIN "Folder" d ON d."id" = f."folderId" LEFT JOIN "FileRequest" r ON '
                  'r."id" = f."fileRequestId" WHERE f."name" ~ \'^(import-|v3-|no-owner)\' ORDER BY 1'),
        ("tags", 'SELECT g."name", g."color", count(t."A") FROM "Tag" g LEFT JOIN "_FileToTag" t ON '
                 't."B" = g."id" WHERE g."name" = \'imported tag\' GROUP BY 1, 2'),
        ("requests", 'SELECT r."id", r."vanity", r."name", r."enabled", r."allowUploadOptions", '
                     'r."discordPreviewMode", r."allowedTypes"::text, cardinality(r."tagIds"), d."name", '
                     'r."maxFiles", r."maxBytes" FROM "FileRequest" r LEFT JOIN "Folder" d ON '
                     'd."id" = r."folderId" WHERE r."id" LIKE \'imp-%\' ORDER BY 1'),
        ("urls", f'SELECT "code", "vanity", "views", "maxViews", "enabled", "discordPreviewMode" FROM "Url" '
                 f'WHERE "userId" IN {mine} AND "code" ~ \'^(impcode|v3)\' ORDER BY 1'),
        ("invites", 'SELECT "code", "uses", "maxUses", "expiresAt" IS NULL FROM "Invite" '
                    'WHERE "code" LIKE \'impinv%\' ORDER BY 1'),
    ):
        d.rows(f"imported {label}", query)
