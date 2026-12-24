"""The routes around files: tags and folders. Run as part of app.py."""

import json
import os
import time
import urllib.parse

auth = {"authorization": lambda side: side.token}


def keep(key):
    def save(side, headers, raw):
        side.vars[key] = json.loads(raw)["id"]
    return save


def at(template):
    """A path with saved values filled in, percent-encoded."""
    return lambda side: template.format(**{k: urllib.parse.quote(v, safe="%") for k, v in side.vars.items()})


def body(value):
    """A JSON body in which "{key}" stands for a saved value."""
    def fill(side, item):
        if isinstance(item, dict):
            return {k: fill(side, v) for k, v in item.items()}
        if isinstance(item, list):
            return [fill(side, v) for v in item]
        if isinstance(item, str) and item.startswith("{") and item.endswith("}"):
            return side.vars[item[1:-1]]
        return item
    return lambda side: fill(side, value)


class Calls:
    def __init__(self, d, headers=auth):
        self.d, self.headers = d, headers

    def __call__(self, label, method, path, data=None, **kwargs):
        if data is not None:
            kwargs["json_body"] = body(data)
        self.d.check(label, method, at(path), headers=self.headers, **kwargs)


def tags(call):
    call("tags, none yet", "GET", "/api/user/tags")
    call("create tag", "POST", "/api/user/tags", {"name": " work ", "color": "#f00"}, save=keep("work"))
    call("create second tag", "POST", "/api/user/tags", {"name": "play", "color": "#00ff00"}, save=keep("play"))
    call("tag name taken", "POST", "/api/user/tags", {"name": "work", "color": "#000000"})
    for label, data in (("bad color", {"name": "x", "color": "red"}), ("no name", {"color": "#000"}),
                        ("blank name", {"name": "  ", "color": "#000"}), ("no color", {"name": "x"})):
        call(f"tag, {label}", "POST", "/api/user/tags", data, compare_body=False)
    call("tags", "GET", "/api/user/tags")
    call("tag", "GET", "/api/user/tags/{work}")
    call("tag that is not there", "GET", "/api/user/tags/nothing")
    call("rename tag", "PATCH", "/api/user/tags/{play}", {"name": "fun", "color": "#123456"})
    call("rename tag onto another", "PATCH", "/api/user/tags/{play}", {"name": "work"})
    call("change nothing on a tag", "PATCH", "/api/user/tags/{play}", {})
    call("patch a missing tag", "PATCH", "/api/user/tags/nothing", {"name": "z"})


def tagging(call):
    one = "/api/user/files/{f1_id}"
    call("tag a file", "PATCH", one, {"tags": ["{work}", "{play}"]})
    call("unknown tag", "PATCH", one, {"tags": ["nothing"]})
    call("tags of the wrong type", "PATCH", one, {"tags": "x"}, compare_body=False)
    call("a tag with its files", "GET", "/api/user/tags/{work}")
    call("search by tag", "GET", "/api/user/files?page=1&searchField=tags&searchQuery={work}")
    call("search by two tags", "GET", "/api/user/files?page=1&searchField=tags&searchQuery={work},{play}")
    call("search by an unknown tag", "GET", "/api/user/files?page=1&searchField=tags&searchQuery=nothing")
    call("search by no tag", "GET", "/api/user/files?page=1&searchField=tags&searchQuery=%2C")
    call("untag a file", "PATCH", one, {"tags": []})
    call("tag it again", "PATCH", one, {"tags": ["{work}"]})
    call("delete a tag", "DELETE", "/api/user/tags/{work}")
    call("delete it again", "DELETE", "/api/user/tags/{work}")
    call("the file without it", "GET", one)


def folders(call):
    call("folders, none yet", "GET", "/api/user/folders")
    call("create folder", "POST", "/api/user/folders", {"name": " Documents "}, save=keep("docs"))
    call("create nested", "POST", "/api/user/folders", {"name": "Inner", "parentId": "{docs}"}, save=keep("inner"))
    call("create with files", "POST", "/api/user/folders",
         {"name": "Deeper", "parentId": "{inner}", "isPublic": True, "files": ["{f1_id}", "nothing"]},
         save=keep("deeper"))
    call("create with no such files", "POST", "/api/user/folders", {"name": "x", "files": ["nothing"]})
    call("create with no files", "POST", "/api/user/folders", {"name": "x", "files": []})
    call("create in no folder", "POST", "/api/user/folders", {"name": "x", "parentId": "nothing"})
    for label, data in (("blank name", {"name": " "}), ("no name", {}), ("text flag", {"name": "x", "isPublic": "y"})):
        call(f"folder, {label}", "POST", "/api/user/folders", data, compare_body=False)
    for label, query in (("all", ""), ("without files", "?noincl=true"), ("root", "?root=true"),
                         ("children", "?parentId={docs}"), ("own id", "?user={user}"), ("nobody's", "?user=nothing")):
        call(f"folders, {label}", "GET", "/api/user/folders" + query)
    call("folders, bad flag", "GET", "/api/user/folders?root=1", compare_body=False)
    call("folder", "GET", "/api/user/folders/{deeper}")
    call("folder in the middle", "GET", "/api/user/folders/{inner}?noincl=true")
    call("top folder", "GET", "/api/user/folders/{docs}")
    call("folder that is not there", "GET", "/api/user/folders/nothing")

    call("add a file", "PUT", "/api/user/folders/{docs}", {"id": "{f2_id}"})
    call("add it again", "PUT", "/api/user/folders/{docs}", {"id": "{f2_id}"})
    call("add a missing file", "PUT", "/api/user/folders/{docs}", {"id": "nothing"})
    call("add to a missing folder", "PUT", "/api/user/folders/nothing", {"id": "{f2_id}"})
    call("add nothing", "PUT", "/api/user/folders/{docs}", {}, compare_body=False)
    call("files of a folder", "GET", "/api/user/files?page=1&folder={docs}")
    call("files of no folder", "GET", "/api/user/files?page=1&folder=nothing")
    call("files of nobody", "GET", "/api/user/files?page=1&id=nothing")
    call("files of oneself", "GET", "/api/user/files?page=1&id={user}&perpage=2")

    patch = "/api/user/folders/{deeper}"
    call("rename folder", "PATCH", patch, {"name": "Deepest", "isPublic": False})
    call("patch nothing on a folder", "PATCH", patch, {})
    call("own parent", "PATCH", patch, {"parentId": "{deeper}"})
    call("parent is a descendant", "PATCH", "/api/user/folders/{docs}", {"parentId": "{deeper}"})
    call("parent is missing", "PATCH", patch, {"parentId": "nothing"})
    call("to the top", "PATCH", patch, {"parentId": None})
    call("and back", "PATCH", patch, {"parentId": "{inner}"})

    remove = "/api/user/folders/{docs}"
    call("delete, what?", "DELETE", remove, {}, compare_body=False)
    call("delete, neither", "DELETE", remove, {"delete": "x"}, compare_body=False)
    call("remove a file that is elsewhere", "DELETE", remove, {"delete": "file", "id": "{f1_id}"})
    call("remove no file", "DELETE", remove, {"delete": "file"})
    call("remove a missing file", "DELETE", remove, {"delete": "file", "id": "nothing"})
    call("remove a file", "DELETE", remove, {"delete": "file", "id": "{f2_id}"})
    call("move to nowhere", "DELETE", remove, {"delete": "folder", "childrenAction": "folder"})
    call("move to a missing folder", "DELETE", remove,
         {"delete": "folder", "childrenAction": "folder", "targetFolderId": "nothing"})
    call("move into a descendant", "DELETE", remove,
         {"delete": "folder", "childrenAction": "folder", "targetFolderId": "{inner}"})

    call("another folder", "POST", "/api/user/folders", {"name": "Other", "files": ["{f2_id}"]}, save=keep("other"))
    call("delete, moving the contents", "DELETE", "/api/user/folders/{inner}",
         {"delete": "folder", "childrenAction": "folder", "targetFolderId": "{other}"})
    call("where they went", "GET", "/api/user/folders/{other}")
    call("delete, contents to the top", "DELETE", "/api/user/folders/{other}",
         {"delete": "folder", "childrenAction": "root"})
    call("folders after that", "GET", "/api/user/folders")

    call("move files", "PATCH", "/api/user/files/transaction", {"files": ["{f1_id}", "{f2_id}"], "folder": "{docs}"})
    call("move nothing", "PATCH", "/api/user/files/transaction", {"files": ["nothing"], "folder": "{docs}"})
    call("move to no folder", "PATCH", "/api/user/files/transaction", {"files": ["{f1_id}"], "folder": "nothing"})
    call("a child of it", "POST", "/api/user/folders", {"name": "child", "parentId": "{docs}", "files": ["{f3_id}"]},
         save=keep("child"))
    call("delete the tree and its files", "DELETE", remove, {"delete": "folder", "childrenAction": "cascade-files"})
    call("its files are gone", "GET", "/api/user/files/{f3_id}")
    call("and its child", "GET", "/api/user/folders/{child}")

    call("folder to cascade", "POST", "/api/user/folders", {"name": "Gone", "files": ["{f4_id}"]}, save=keep("gone"))
    call("cascade, keeping files", "DELETE", "/api/user/folders/{gone}",
         {"delete": "folder", "childrenAction": "cascade"})
    call("the file stays", "GET", "/api/user/files/{f4_id}")
    call("plain folder", "POST", "/api/user/folders", {"name": "Plain"}, save=keep("plain"))
    call("delete with no action", "DELETE", "/api/user/folders/{plain}", {"delete": "folder"})
    call("delete it again", "DELETE", "/api/user/folders/{plain}", {"delete": "folder"})


def sign_in(d, name, password, key):
    """A token for another user, on each side."""
    for side in d.sides:
        data = json.dumps({"username": name, "password": password}).encode()
        _, headers, _ = side.request("POST", "/api/auth/login", data, {"content-type": "application/json"})
        cookie = headers["set-cookie"].split(";")[0]
        _, _, raw = side.request("GET", "/api/user/token", None, {"cookie": cookie})
        setattr(side, key, json.loads(raw)["token"])
    return {"authorization": lambda side: getattr(side, key)}


def users(d, call):
    make = lambda label, data, **kwargs: call(label, "POST", "/api/users", data, **kwargs)
    call("users, none but oneself", "GET", "/api/users")
    make("create user", {"username": " bob ", "password": "bobpassword"}, save=keep("bob"))
    make("create admin", {"username": "carol", "password": "carolpassword", "role": "ADMIN"}, save=keep("carol"))
    make("create superadmin", {"username": "x", "password": "xxxx", "role": "SUPERADMIN"})
    make("username taken", {"username": "bob", "password": "xxxx"})
    for label, data in (("blank password", {"username": "x", "password": " "}), ("no password", {"username": "x"}),
                        ("unknown role", {"username": "x", "password": "y", "role": "ROOT"})):
        make(f"user, {label}", data, compare_body=False)
    call("users", "GET", "/api/users")
    call("users without oneself", "GET", "/api/users?noincl=true")
    call("a user", "GET", "/api/users/{bob}")
    call("oneself as another", "GET", "/api/users/{user}")
    call("no such user", "GET", "/api/users/nothing")

    edit = lambda label, data, who="{bob}", **kwargs: call(label, "PATCH", "/api/users/" + who, data, **kwargs)
    edit("rename user", {"username": "bobby"})
    edit("quota by bytes", {"quota": {"filesType": "BY_BYTES", "maxBytes": "10mb", "maxUrls": 3}})
    edit("quota of nothing", {"quota": {"filesType": "BY_BYTES", "maxBytes": "0"}})
    edit("quota by files", {"quota": {"filesType": "BY_FILES", "maxFiles": 2}})
    edit("url limit only", {"quota": {"maxUrls": 9}})
    edit("no quota", {"quota": {"filesType": "NONE"}})
    edit("bytes missing", {"quota": {"filesType": "BY_BYTES"}})
    edit("files missing", {"quota": {"filesType": "BY_FILES"}})
    for label, data in (("zero files", {"quota": {"filesType": "BY_FILES", "maxFiles": 0}}),
                        ("unknown quota type", {"quota": {"filesType": "BY_X"}}),
                        ("quota as text", {"quota": "x"}), ("avatar not a URL", {"avatar": "x"})):
        edit(f"edit, {label}", data, compare_body=False)
    edit("new avatar", {"avatar": "data:image/png;base64,AAAA"})
    edit("new password", {"password": "another password"})
    edit("change nothing", {})
    edit("promote too far", {"role": "SUPERADMIN"})
    edit("edit oneself", {"username": "z"}, who="{user}")
    edit("edit nobody", {"username": "z"}, who="nothing")
    edit("rename onto another", {"username": "carol"}, compare_body=False)

    admin = Calls(d, sign_in(d, "carol", "carolpassword", "carol_token"))
    admin("an admin's list", "GET", "/api/users")
    admin("an admin reads the owner", "GET", "/api/users/{user}")
    admin("an admin edits the owner", "PATCH", "/api/users/{user}", {"username": "z"})
    admin("an admin makes an admin", "POST", "/api/users", {"username": "y", "password": "yyyy", "role": "ADMIN"})
    admin("an admin removes the owner", "DELETE", "/api/users/{user}", {})
    admin("an admin removes themselves", "DELETE", "/api/users/{carol}", {})

    bob = Calls(d, sign_in(d, "bobby", "another password", "bob_token"))
    bob("a user lists users", "GET", "/api/users")
    bob("a user makes a user", "POST", "/api/users", {"username": "y", "password": "yyyy"})
    bob("their avatar", "GET", "/api/user/avatar")
    call("no avatar", "GET", "/api/user/avatar")
    bob("their tag", "POST", "/api/user/tags", {"name": "bobs", "color": "#000"})
    call("another's tags", "GET", "/api/users/{bob}/tags")
    call("one's own tags that way", "GET", "/api/users/{user}/tags")
    call("nobody's tags", "GET", "/api/users/nothing/tags")
    bob("their folder", "POST", "/api/user/folders", {"name": "bobs"}, save=keep("bobs"))
    call("a folder of theirs", "GET", "/api/user/folders/{bobs}")
    call("their folders", "GET", "/api/user/folders?user={bob}")
    call("their files", "GET", "/api/user/files?page=1&id={bob}")
    bob("the owner's files", "GET", "/api/user/files?page=1&id={user}")
    bob("a folder that is not theirs", "PATCH", "/api/user/folders/{bobs}", {"parentId": None})
    bob("their activity", "GET", "/api/user/activity?days=3")
    call("activity", "GET", "/api/user/activity?days=2", compare_body=False)
    for query in ("?days=0", "?days=91", "?days=x", "?days=1.5"):
        call(f"activity {query}", "GET", "/api/user/activity" + query, compare_body=False)

    call("delete oneself", "DELETE", "/api/users/{user}", {})
    call("delete nobody", "DELETE", "/api/users/nothing", {})
    call("delete user and data", "DELETE", "/api/users/{bob}", {"delete": True})
    call("delete again", "DELETE", "/api/users/{bob}", {})
    call("delete admin", "DELETE", "/api/users/{carol}", {})


def invites(d, call):
    nobody = Calls(d, {})

    def keep_invite(key):
        def save(side, headers, raw):
            invite = json.loads(raw)
            side.vars[key], side.vars[key + "_code"] = invite["id"], invite["code"]
        return save

    make = lambda label, data, **kwargs: call(label, "POST", "/api/auth/invites", data, **kwargs)
    call("invites, none", "GET", "/api/auth/invites")
    make("invite for ever", {"expiresAt": "never"}, save=keep_invite("open"))
    make("invite for one", {"expiresAt": "1d", "maxUses": 1}, save=keep_invite("once"), compare_body=False)
    make("invite with no sense in its date", {"expiresAt": "soon"}, save=keep_invite("third"))
    for label, data in (("no expiry", {}), ("zero uses", {"expiresAt": "never", "maxUses": 0}),
                        ("uses as text", {"expiresAt": "never", "maxUses": "1"})):
        make(f"invite, {label}", data, compare_body=False)
    call("an invite", "GET", "/api/auth/invites/{open}")
    call("an invite by code", "GET", "/api/auth/invites/{open_code}")
    call("no such invite", "GET", "/api/auth/invites/nothing")
    nobody("web, no code", "GET", "/api/auth/invites/web")
    nobody("web, a code", "GET", "/api/auth/invites/web?code={open_code}")
    nobody("web, no such code", "GET", "/api/auth/invites/web?code=nothing")
    nobody("invites need a user", "GET", "/api/auth/invites")

    def register(label, data, **kwargs):
        nobody(label, "POST", "/api/auth/register", data, **kwargs)

    register("register with an invite", {"username": " dave ", "password": "davepassword", "code": "{once_code}"},
             save=lambda side, h, raw: side.vars.update(dave=json.loads(raw)["user"]["id"]))
    register("the invite is used up", {"username": "erin", "password": "erinpassword", "code": "{once_code}"})
    register("register with an unknown code", {"username": "erin", "password": "x", "code": "nothing"})
    register("register with a taken name", {"username": "dave", "password": "x"})
    register("register openly", {"username": "erin", "password": "erinpassword"},
             save=lambda side, h, raw: side.vars.update(erin=json.loads(raw)["user"]["id"]))
    register("register, no password", {"username": "frank"}, compare_body=False)
    nobody("web, used up", "GET", "/api/auth/invites/web?code={once_code}")
    call("delete an invite", "DELETE", "/api/auth/invites/{third}")
    call("delete it again", "DELETE", "/api/auth/invites/{third}")
    call("the invites left", "GET", "/api/auth/invites", compare_body=False)


def settings(d, call):
    path = "/api/server/settings"
    for side in d.sides:
        side.vars["tmp"] = side.sql('SELECT "coreTempDirectory" FROM "Zipline"')

    def patch(label, data, **kwargs):
        call(label, "PATCH", path, data, **kwargs)

    call("settings", "GET", path)
    make = lambda data, **kwargs: call("an admin for settings", "POST", "/api/users", data, **kwargs)
    make({"username": "gina", "password": "ginapassword", "role": "ADMIN"}, save=keep("gina"))
    admin = Calls(d, sign_in(d, "gina", "ginapassword", "gina_token"))
    admin("settings as an admin", "GET", path)
    admin("settings changed by an admin", "PATCH", path, {"websiteTitle": "x"})
    Calls(d, {})("settings signed out", "GET", path)

    for number, data in enumerate((
        {}, {"nonsense": 1}, {"filesLength": 0}, {"filesLength": "6"}, {"filesLength": 6.5}, {"urlsRoute": "go"},
        {"filesRoute": "/api"}, {"filesRoute": "/rest"}, {"fileRequestsRoute": "/a/b"},
        {"fileRequestsRoute": "/folder"}, {"websiteThemeDark": "nope"}, {"websiteThemeDark": "system"},
        {"coreDefaultDomain": "UPPER.example"}, {"chunksMax": "0"}, {"chunksSize": "big"},
        {"tasksDeleteInterval": "-1"}, {"tasksDeleteInterval": "30d"}, {"filesDefaultExpiration": "0"},
        {"filesDisabledTypes": ["bad"]}, {"filesDisabledTypesDefault": "bad"}, {"filesDisabledExtensions": [".a"]},
        {"domains": "not a domain"}, {"domains": ["nodot"]}, {"websiteTitleLogo": "x"},
        {"oauthDiscordRedirectUri": "https://x.example/y"}, {"oauthDiscordAllowedIds": "1,x"},
        {"ratelimitWindow": -1}, {"ratelimitMax": 0}, {"pwaThemeColor": "zzz"}, {"websiteDefaultAvatar": "/no/such"},
        {"coreTempDirectory": "/no/such"}, {"websiteTos": "/etc/hostname"}, {"websiteTitle": 5},
        {"featuresRobotsTxt": "yes"}, {"filesDefaultFormat": "x"}, {"featuresThumbnailsFormat": "gif"},
        {"coreTrustedProxies": ["host"]}, {"websiteExternalLinks": "{"}, {"websiteExternalLinks": [{"name": "a"}]},
        {"discordOnUploadEmbed": {"color": "red"}}, {"mfaPasskeysOrigin": "ftp://x"}, {"mfaPasskeysRpID": "a b"},
        {"mfaPasskeysEnabled": True}, {"urlsRoute": "/u"}, {"fileRequestsRoute": "/go"},
        {"filesDefaultExpiration": "2d", "filesMaxExpiration": "1d"},
    )):
        patch(f"settings, invalid {number} {list(data)[:2]}", data, compare_body=False)
    call("settings, untouched", "GET", path)

    patch("settings, change many", {
        "websiteTitle": "Compared title", "coreDefaultDomain": "files.example.com", "chunksMax": " 50mb ",
        "tasksDeleteInterval": "0", "filesDisabledExtensions": "exe, sh", "filesDefaultExpiration": "1d",
        "filesMaxExpiration": "2w", "filesDefaultFormat": "uuid", "domains": "a.example.com, b.example.org",
        "websiteExternalLinks": '[{"name":"x","url":"https://example.com"}]', "filesDisabledTypesDefault": None,
        "discordOnUploadEmbed": {"title": "t", "color": "#fff"}, "oauthDiscordAllowedIds": "1,2",
        "ratelimitWindow": 60, "ratelimitAllowList": "1.2.3.4,::1", "coreTrustedProxies": ["10.0.0.0/8", "::1"],
        "mfaPasskeysRpID": " example.com ", "mfaPasskeysOrigin": "", "websiteThemeDark": "builtin:dark_blue",
        "httpWebhookOnUpload": "https://hooks.example.com/x", "unknownSetting": True,
    })
    call("settings after that", "GET", path)
    nobody = Calls(d, {})
    patch("turn invites off", {"invitesEnabled": False})
    nobody("invites are off", "GET", "/api/auth/invites/web?code={open_code}")
    nobody("register with invites off", "POST", "/api/auth/register",
           {"username": "h", "password": "hhhh", "code": "{open_code}"})
    patch("turn them on", {"invitesEnabled": True, "invitesLength": 10, "filesDefaultExpiration": None,
                           "filesMaxExpiration": None, "filesDisabledExtensions": ["exe"],
                           "filesDefaultFormat": "random", "tasksDeleteInterval": "30m"})
    nobody("invites are on", "GET", "/api/auth/invites/web?code={open_code}")


def server(d, call):
    nobody = Calls(d, {})
    nobody("public config", "GET", "/api/server/public")
    nobody("themes", "GET", "/api/server/themes")
    call("web config", "GET", "/api/server/settings/web")
    nobody("web config, signed out", "GET", "/api/server/settings/web")
    nobody("status, signed out", "GET", "/api/server/status")
    d.check("status", "GET", "/api/server/status", headers=auth, compare_body=False,
            save=lambda side, h, raw: setattr(side, "status", json.loads(raw)))
    for side in d.sides:
        side.status["storage"] = {k: type(v).__name__ for k, v in side.status["storage"].items()}
    d.compare("status contents", *(side.status for side in d.sides))
    call("server settings for the public", "PATCH", "/api/server/settings",
         {"featuresMetricsAdminOnly": True, "websiteTos": "{tos}", "featuresOauthRegistration": True,
          "oauthDiscordClientId": "id", "oauthDiscordClientSecret": "secret", "filesMaxFileSize": "3mb"})
    nobody("public config, changed", "GET", "/api/server/public")
    call("web config, changed", "GET", "/api/server/settings/web")
    call("and back", "PATCH", "/api/server/settings",
         {"featuresMetricsAdminOnly": False, "websiteTos": None, "featuresOauthRegistration": False,
          "oauthDiscordClientId": None, "oauthDiscordClientSecret": None, "filesMaxFileSize": "100mb"})


def profile(d, call):
    path = "/api/user"

    def patch(label, data, **kwargs):
        call(label, "PATCH", path, data, **kwargs)

    patch("profile, avatar", {"avatar": "data:image/png;base64,aGk="})
    call("the avatar", "GET", "/api/user/avatar")
    patch("profile, no avatar", {"avatar": None})
    call("no avatar left", "GET", "/api/user/avatar")
    patch("profile, quick links", {"quickLinks": ["files", "urls"]})
    patch("profile, view", {"view": {"enabled": True, "align": "left", "content": "hello", "embed": True,
                                     "embedMediaOnly": True, "embedTitle": "", "embedColor": None,
                                     "showTags": True, "nonsense": 1}})
    patch("profile, view again", {"view": {"embed": False, "embedMediaOnly": True, "content": None}})
    patch("profile, empty view", {"view": {}})
    for number, data in enumerate((
        {"quickLinks": ["nope"]}, {"quickLinks": ["files", "files"]}, {"quickLinks": "files"},
        {"quickLinks": None}, {"avatar": 5}, {"view": {"align": "up"}}, {"view": {"enabled": "yes"}},
        {"view": {"content": 4}}, {"view": {"align": None}}, {"view": []},
    )):
        patch(f"profile, invalid {number}", data, compare_body=False)
    call("profile after that", "GET", path, compare_body=False,
         save=lambda side, h, raw: setattr(side, "profile", json.loads(raw)["user"]))
    for side in d.sides:
        side.profile = {k: side.profile.get(k) for k in ("view", "quickLinks", "avatar", "username")}
    d.compare("profile contents", *(side.profile for side in d.sides))
    for side in d.sides:
        path = os.path.join(os.path.dirname(side.log), f"avatar-{side.name}.png")
        with open(path, "wb") as file:
            file.write(bytes(range(256)) * 3)
        side.vars["avatar_file"] = path
    call("a default avatar", "PATCH", "/api/server/settings", {"websiteDefaultAvatar": "{avatar_file}"})
    call("a user with it", "POST", "/api/users", {"username": "hank", "password": "hankpassword"})
    call("no default avatar", "PATCH", "/api/server/settings", {"websiteDefaultAvatar": None})
    d.rows("avatars", 'SELECT "username", md5(coalesce("avatar", \'\')) FROM "User" ORDER BY "username"')


def public_folder(d, call, upload, remember):
    nobody = Calls(d, {})

    def get(label, path, **kwargs):
        nobody(label, "GET", "/api/server/folder/" + path, **kwargs)

    for number, name in enumerate(("zz.txt", "aa.txt", "mm.txt"), 1):
        upload(f"upload to share {number}", [(name, "text/plain", b"y" * (4 - number) * 3)],
               save=remember(f"shared{number}"))
        for side in d.sides:
            side.sql(f"""UPDATE "File" SET "createdAt" = "createdAt" + interval '{number} seconds' """
                     f"""WHERE "id" = '{side.vars[f"shared{number}_id"]}'""")
    make = lambda data, key: call("a shared folder", "POST", "/api/user/folders", data, save=keep(key))
    make({"name": "Shared", "isPublic": True}, "top")
    make({"name": "Below", "isPublic": True, "parentId": "{top}", "files": ["{shared1_id}", "{shared2_id}", "{shared3_id}"]}, "below")
    make({"name": "Hidden", "parentId": "{below}"}, "hidden")
    make({"name": "Open child", "isPublic": True, "parentId": "{below}"}, "child")
    make({"name": "Under hidden", "isPublic": True, "parentId": "{hidden}"}, "under")
    for label, path in (("by id", "{below}"), ("by name", "Below"), ("top", "{top}"), ("under a private one", "{under}"),
                        ("private", "{hidden}"), ("missing", "nothing"), ("page two", "{below}?page=2&perpage=2"),
                        ("by size", "{below}?sortBy=size&order=asc"), ("oldest first", "{below}?order=asc")):
        get(f"public folder, {label}", path)
    for query in ("page=0", "perpage=101", "order=up", "sortBy=password", "page=x"):
        get(f"public folder?{query}", "{below}?" + query, compare_body=False)


def statistics(d, call):
    path = "/api/stats"
    for side in d.sides:
        side.sql('DELETE FROM "Metric"')
        side.sql("""INSERT INTO "Metric" ("id", "createdAt", "updatedAt", "data")
            SELECT 'metric' || n, date_trunc('day', now()) - (n || ' days')::interval, now(),
              jsonb_build_object('users', n, 'files', 2 * n, 'fileViews', 3, 'urls', 4, 'urlViews', 5,
                'storage', 6000000000, 'filesUsers', '[{"username":"a","sum":1,"storage":2,"views":3}]'::jsonb,
                'urlsUsers', '[{"username":"a","sum":1,"views":3}]'::jsonb, 'types', '[]'::jsonb)
            FROM generate_series(1, 30) n""")
    for label, query in (("a week", ""), ("all", "?all=true"), ("a range", "?from=2020-01-01&to=2099-01-01"),
                         ("an empty range", "?from=2020-01-01&to=2020-01-02"),
                         ("backwards", "?from=2021-01-01&to=2020-01-01"), ("from the future", "?from=2099-01-01&to=2100-01-01"),
                         ("not a date", "?from=yesterday"), ("bad flag", "?all=1")):
        call(f"statistics, {label}", "GET", path + query, compare_body=label not in ("not a date", "bad flag"))
    Calls(d, {})("statistics, signed out", "GET", path)
    call("statistics for admins, no names", "PATCH", "/api/server/settings",
         {"featuresMetricsAdminOnly": True, "featuresMetricsShowUserSpecific": False})
    call("statistics without names", "GET", path)
    Calls(d, sign_in(d, "hank", "hankpassword", "hank_token"))("statistics as a user", "GET", path)
    call("statistics off", "PATCH", "/api/server/settings", {"featuresMetricsEnabled": False})
    call("statistics, disabled", "GET", path)
    call("statistics as before", "PATCH", "/api/server/settings",
         {"featuresMetricsAdminOnly": False, "featuresMetricsShowUserSpecific": True, "featuresMetricsEnabled": True})


def maintenance(d, call, upload, remember):
    call("requery, nothing to do", "POST", "/api/server/requery_size", {})
    upload("upload to empty", [("e.txt", "text/plain", b"empty")], save=remember("emptied"))
    upload("upload to lose", [("l.txt", "text/plain", b"lost!!")], save=remember("lost"))
    for side in d.sides:
        side.sql(f"""UPDATE "File" SET "size" = 0 WHERE "id" IN ('{side.vars["emptied_id"]}', """
                 f"""'{side.vars["lost_id"]}')""")
        os.remove(os.path.join(os.path.dirname(side.log), f"{side.name}-uploads", side.vars["lost"]))
        with open(os.path.join(os.path.dirname(side.log), f"{side.name}-tmp", "leftover"), "w") as file:
            file.write("x")
    call("zero files", "GET", "/api/server/clear_zeros", compare_body=False)
    call("requery", "POST", "/api/server/requery_size", {})
    d.rows("sizes", 'SELECT count(*), sum("size") FROM "File"')
    call("requery, forced", "POST", "/api/server/requery_size", {"forceDelete": True, "forceUpdate": True})
    d.rows("sizes after forcing", 'SELECT count(*), sum("size") FROM "File"')
    call("requery, bad switch", "POST", "/api/server/requery_size", {"forceDelete": "yes"}, compare_body=False)
    for side in d.sides:
        side.sql(f"""UPDATE "File" SET "size" = 0 WHERE "id" = '{side.vars["emptied_id"]}'""")
    call("zero file", "GET", "/api/server/clear_zeros", compare_body=False)
    call("clear zeros", "DELETE", "/api/server/clear_zeros")
    d.rows("sizes after clearing", 'SELECT count(*), sum("size") FROM "File"')
    call("clear temp", "DELETE", "/api/server/clear_temp")
    Calls(d, {})("clear temp, signed out", "DELETE", "/api/server/clear_temp")

    # what the tasks remove, every two seconds here
    upload("upload to expire", [("x.txt", "text/plain", b"x")], save=remember("expiring"))
    upload("upload to view out", [("w.txt", "text/plain", b"w")], save=remember("viewed"))
    for side in d.sides:
        side.sql(f"""UPDATE "File" SET "deletesAt" = now() - interval '1 minute' """
                 f"""WHERE "id" = '{side.vars["expiring_id"]}'""")
        side.sql(f"""UPDATE "File" SET "maxViews" = 1, "views" = 1 WHERE "id" = '{side.vars["viewed_id"]}'""")
        side.sql("""UPDATE "Invite" SET "expiresAt" = now() - interval '1 minute' """)
    time.sleep(5)
    d.rows("after the tasks", 'SELECT (SELECT count(*) FROM "File"), (SELECT count(*) FROM "Invite")')
    for side in d.sides:
        side.left = sorted(os.listdir(os.path.join(os.path.dirname(side.log), f"{side.name}-uploads")))
    d.compare("stored files", *(len([n for n in side.left if not n.startswith(".")]) for side in d.sides))


def features(d, upload, remember):
    call = Calls(d)
    for number in range(1, 5):
        upload(f"upload for folders {number}", [(f"f{number}.txt", "text/plain", b"x" * number)],
               save=remember(f"f{number}"))
    tags(call)
    tagging(call)
    folders(call)
    users(d, call)
    invites(d, call)
    settings(d, call)
    for side in d.sides:
        path = os.path.join(os.path.dirname(side.log), f"tos-{side.name}.md")
        with open(path, "w") as file:
            file.write('# Terms\n"quoted" é\n')
        side.vars["tos"] = path
    server(d, call)
    profile(d, call)
    public_folder(d, call, upload, remember)
    statistics(d, call)
    maintenance(d, call, upload, remember)
    d.rows("user rows", 'SELECT "username", "role", "avatar" IS NULL FROM "User" ORDER BY "username"')
    d.rows("invite rows", 'SELECT "uses", "maxUses", "expiresAt" IS NULL FROM "Invite" ORDER BY "createdAt"')
    d.rows("quota rows", 'SELECT "filesQuota", "maxBytes", "maxFiles", "maxUrls" FROM "UserQuota"')
    d.rows("folder rows", 'SELECT "name", "public", "parentId" IS NULL FROM "Folder" ORDER BY "name"')
    d.rows("tag rows", 'SELECT "name", "color" FROM "Tag" ORDER BY "name"')
    d.rows("files in folders", 'SELECT count(*), count("folderId") FROM "File"')
