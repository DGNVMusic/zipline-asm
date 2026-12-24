; Folders and tags (src/server/routes/api/user/folders, .../tags).

%include "macros.inc"
%include "endpoint.inc"

extern endpoint_run

; the folder in the row `a`, without its relations
%define FOLDER_OF(a) `'id', `, a, `."id", 'createdAt', `, TS_OPEN, a, `."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, a, `."updatedAt"`, TS_CLOSE, \
    `, 'name', `, a, `."name", 'public', `, a, `."public", 'parentId', `, a, `."parentId", `, \
    `'userId', `, a, `."userId", '_count', json_build_object(`, \
    `'children', (SELECT count(*) FROM "Folder" k WHERE k."parentId" = `, a, `."id"), `, \
    `'files', (SELECT count(*) FROM "File" k WHERE k."folderId" = `, a, `."id"))`

; "parent" as a list shows it: the one above, without its own
%define PARENT_OF_D `'parent', (SELECT json_build_object('id', y."id", 'name', y."name", `, \
    `'parentId', y."parentId") FROM "Folder" y WHERE y."id" = d."parentId")`

; "files" of the folder d, newest first
%define FILES_OF_D `'files', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, FILE_FIELDS, \
    `, 'password', f."password" IS NOT NULL, 'url', `, FILE_URL, `) ORDER BY f."createdAt" DESC) `, \
    `FROM "File" f WHERE f."folderId" = d."id"), '[]'::jsonb)`

%define SUMMARY(id) `SELECT jsonb_build_object(`, FOLDER_OF("d"), `, `, PARENT_OF_D, \
    `)::text FROM "Folder" d WHERE d."id" = `, id

; the folder of the path exists and the caller may manage its owner
%define EDITABLE `SELECT 4001 WHERE NOT EXISTS (SELECT 1 FROM "Folder" d JOIN "User" u `, \
    `ON u."id" = d."userId" WHERE d."id" = `, P, ` AND `, MANAGES("u"), `)`

; whether the folder of the path is `from`, or above it (or the chain loops)
%define ABOVE(from) `EXISTS (WITH RECURSIVE a(id, parent, path, loops) AS (`, \
    `SELECT "id", "parentId", ARRAY["id"], false FROM "Folder" WHERE "id" = `, from, \
    ` UNION ALL SELECT y."id", y."parentId", a.path || y."id", y."id" = ANY(a.path) `, \
    `FROM "Folder" y JOIN a ON y."id" = a.parent WHERE NOT a.loops) `, \
    `SELECT 1 FROM a WHERE a.id = `, P, ` OR a.loops)`

%define FLAG_VALID(k) `COALESCE(`, Q(k), `, 'true') NOT IN ('true', 'false')`

; ---------------------------------------------------------------- folders ---

ENDPOINT api_folders_list, A_USER
    QUERY "noincl"
    QUERY "user"
    QUERY "parentId"
    QUERY "root"
    CHECK `SELECT 1000 WHERE `, FLAG_VALID("noincl"), ` OR `, FLAG_VALID("root")
    CHECK `SELECT 4009 WHERE COALESCE(`, Q("user"), `, '') <> '' AND NOT EXISTS (`, \
        `SELECT 1 FROM "User" u WHERE u."id" = `, Q("user"), ` AND `, MANAGES("u"), `)`
    REPLY `SELECT COALESCE(jsonb_agg(CASE WHEN `, Q("noincl"), ` = 'true' `, \
        `THEN jsonb_build_object(`, FOLDER_OF("d"), `, `, PARENT_OF_D, `) `, \
        `ELSE jsonb_build_object(`, FOLDER_OF("d"), `, `, PARENT_OF_D, `) `, \
        `|| jsonb_build_object(`, FILES_OF_D, `) END ORDER BY d."createdAt" DESC), '[]'::jsonb)::text `, \
        `FROM "Folder" d WHERE d."userId" = COALESCE(NULLIF(`, Q("user"), `, ''), `, ME, `) `, \
        `AND (CASE WHEN COALESCE(`, Q("parentId"), `, '') <> '' THEN d."parentId" = `, Q("parentId"), \
        ` WHEN `, Q("root"), ` = 'true' THEN d."parentId" IS NULL ELSE true END)`
END_ENDPOINT

ENDPOINT api_folders_create, A_USER | X_ID | RL(2), "folder created"
    FIELD "name", T_STR | F_REQ | F_TRIM | F_NONEMPTY
    FIELD "isPublic", T_BOOL
    FIELD "files", T_STRARR
    FIELD "parentId", T_STR
    CHECK `SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM "Folder" WHERE "id" = `, B("parentId"), \
        `) THEN 4007 WHEN NOT EXISTS (SELECT 1 FROM "Folder" WHERE "id" = `, B("parentId"), \
        ` AND "userId" = `, ME, `) THEN 3003 END WHERE COALESCE(`, B("parentId"), `, '') <> ''`
    CHECK `SELECT 1026 WHERE `, HAS("files"), ` AND NOT EXISTS (SELECT 1 FROM "File" `, \
        `WHERE "userId" = `, ME, ` AND "id" IN `, B_LIST("files"), `)`
    EXEC `INSERT INTO "Folder" ("id", "updatedAt", "name", "public", "parentId", "userId") `, \
        `VALUES (`, NEW_ID, `, now(), `, B("name"), `, COALESCE((`, B("isPublic"), `)::boolean, false), `, \
        `NULLIF(`, B("parentId"), `, ''), `, ME, `)`
    EXEC `UPDATE "File" SET "folderId" = `, NEW_ID, `, "updatedAt" = now() `, \
        `WHERE "userId" = `, ME, ` AND `, HAS("files"), ` AND "id" IN `, B_LIST("files")
    REPLY `SELECT jsonb_build_object(`, FOLDER_OF("d"), `, `, PARENT_OF_D, `, `, FILES_OF_D, \
        `)::text FROM "Folder" d WHERE d."id" = `, NEW_ID
END_ENDPOINT

ENDPOINT api_folder_get, A_USER
    QUERY "noincl"
    CHECK `SELECT 1000 WHERE `, FLAG_VALID("noincl")
    CHECK EDITABLE
    ; the chain above is built from its top down
    REPLY `WITH RECURSIVE above(id, name, parent, depth, path) AS (`, \
        `SELECT y."id", y."name", y."parentId", 0, ARRAY[y."id"] FROM "Folder" y `, \
        `WHERE y."id" = (SELECT "parentId" FROM "Folder" WHERE "id" = `, P, `) `, \
        `UNION ALL SELECT y."id", y."name", y."parentId", a.depth + 1, a.path || y."id" `, \
        `FROM "Folder" y JOIN above a ON y."id" = a.parent WHERE NOT y."id" = ANY(a.path)), `, \
        `chain(depth, value) AS (SELECT depth, jsonb_build_object('id', id, 'name', name, `, \
        `'parentId', parent, 'parent', NULL) FROM above WHERE depth = (SELECT max(depth) FROM above) `, \
        `UNION ALL SELECT a.depth, jsonb_build_object('id', a.id, 'name', a.name, `, \
        `'parentId', a.parent, 'parent', c.value) FROM above a JOIN chain c ON a.depth = c.depth - 1) `, \
        `SELECT (jsonb_build_object(`, FOLDER_OF("d"), \
        `, 'parent', (SELECT value FROM chain WHERE depth = 0), `, \
        `'children', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, FOLDER_OF("c"), \
        `) ORDER BY c."createdAt" DESC) FROM "Folder" c WHERE c."parentId" = d."id"), '[]'::jsonb)) `, \
        `|| CASE WHEN `, Q("noincl"), ` = 'true' THEN '{}'::jsonb ELSE jsonb_build_object(`, \
        FILES_OF_D, `) END)::text FROM "Folder" d WHERE d."id" = `, P
END_ENDPOINT

ENDPOINT api_folder_put, A_USER, "file added to folder"
    FIELD "id", T_STR | F_REQ
    CHECK EDITABLE
    CHECK `SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM "File" f JOIN "User" u ON u."id" = f."userId" `, \
        `WHERE f."id" = `, B("id"), ` AND `, MANAGES("u"), `) THEN 4000 `, \
        `WHEN EXISTS (SELECT 1 FROM "File" WHERE "id" = `, B("id"), ` AND "folderId" = `, P, `) THEN 1011 END`
    EXEC `UPDATE "File" SET "folderId" = `, P, `, "updatedAt" = now() WHERE "id" = `, B("id")
    REPLY SUMMARY(P)
END_ENDPOINT

ENDPOINT api_folder_patch, A_USER, "folder updated"
    FIELD "isPublic", T_BOOL
    FIELD "name", T_STR | F_TRIM | F_NONEMPTY
    FIELD "parentId", T_STR | F_NULL
    CHECK EDITABLE
    CHECK `SELECT CASE WHEN `, B("parentId"), ` = `, P, ` THEN 1015 `, \
        `WHEN NOT EXISTS (SELECT 1 FROM "Folder" WHERE "id" = `, B("parentId"), `) THEN 4007 `, \
        `WHEN NOT EXISTS (SELECT 1 FROM "Folder" WHERE "id" = `, B("parentId"), \
        ` AND "userId" = `, ME, `) THEN 3003 `, \
        `WHEN `, ABOVE(B("parentId")), ` THEN 1016 END WHERE `, B("parentId"), ` IS NOT NULL`
    EXEC `UPDATE "Folder" SET "public" = COALESCE((`, B("isPublic"), `)::boolean, "public"), `, \
        `"name" = COALESCE(`, B("name"), `, "name"), `, \
        `"parentId" = CASE WHEN `, HAS("parentId"), ` THEN `, B("parentId"), ` ELSE "parentId" END, `, \
        `"updatedAt" = now() WHERE "id" = `, P, ` AND (`, HAS("isPublic"), ` OR `, HAS("name"), \
        ` OR `, HAS("parentId"), `)`
    REPLY SUMMARY(P)
END_ENDPOINT

; what a deletion was asked to do
%define DEL_FOLDER `(`, B("delete"), ` = 'folder')`
%define ACTION `COALESCE(`, B("childrenAction"), `, '')`
%define TARGET `COALESCE(`, B("targetFolderId"), `, '')`
%define MOVING DEL_FOLDER, ` AND `, ACTION, ` = 'folder' AND `, TARGET, ` <> ''`
%define CASCADING DEL_FOLDER, ` AND `, ACTION, ` IN ('cascade', 'cascade-files')`
%define TREE `WITH RECURSIVE tree(id) AS (SELECT "id" FROM "Folder" WHERE "id" = `, P, \
    ` UNION SELECT y."id" FROM "Folder" y JOIN tree ON y."parentId" = tree.id) `

ENDPOINT api_folder_delete, A_USER, "folder deleted or emptied"
    FIELD "delete", T_STR | F_REQ
    FIELD "id", T_STR | F_TRIM | F_NONEMPTY
    FIELD "childrenAction", T_STR
    FIELD "targetFolderId", T_STR
    CHECK `SELECT 1000 WHERE `, B("delete"), ` NOT IN ('file', 'folder') OR `, ACTION, \
        ` NOT IN ('', 'root', 'folder', 'cascade', 'cascade-files')`
    CHECK EDITABLE
    ; a folder: where its contents go
    CHECK `SELECT 4008 WHERE `, MOVING, ` AND NOT EXISTS (SELECT 1 FROM "Folder" WHERE "id" = `, TARGET, `)`
    CHECK `SELECT 4008, NULL::text, 403 WHERE `, MOVING, \
        ` AND NOT EXISTS (SELECT 1 FROM "Folder" d JOIN "User" u ON u."id" = d."userId" `, \
        `WHERE d."id" = `, TARGET, ` AND `, MANAGES("u"), `)`
    CHECK `SELECT 1016 WHERE `, MOVING, ` AND (`, TARGET, ` = `, P, ` OR `, ABOVE(TARGET), `)`
    CHECK `SELECT 1019 WHERE `, DEL_FOLDER, ` AND `, ACTION, ` = 'folder' AND `, TARGET, ` = ''`
    ; a file: which one
    CHECK `SELECT CASE WHEN `, B("id"), ` IS NULL THEN 1013 `, \
        `WHEN NOT EXISTS (SELECT 1 FROM "File" f JOIN "User" u ON u."id" = f."userId" `, \
        `WHERE f."id" = `, B("id"), ` AND `, MANAGES("u"), `) THEN 4000 `, \
        `WHEN NOT EXISTS (SELECT 1 FROM "File" WHERE "id" = `, B("id"), ` AND "folderId" = `, P, \
        `) THEN 1012 END WHERE `, B("delete"), ` = 'file'`
    EXEC `UPDATE "Folder" SET "parentId" = CASE WHEN `, ACTION, ` = 'folder' THEN `, TARGET, \
        ` END, "updatedAt" = now() WHERE "parentId" = `, P, ` AND `, DEL_FOLDER, \
        ` AND `, ACTION, ` IN ('root', 'folder')`
    EXEC `UPDATE "File" SET "folderId" = CASE WHEN `, ACTION, ` = 'folder' THEN `, TARGET, \
        ` END, "updatedAt" = now() WHERE "folderId" = `, P, ` AND `, DEL_FOLDER, \
        ` AND `, ACTION, ` IN ('root', 'folder')`
    UNLINK TREE, `DELETE FROM "File" WHERE "folderId" IN (SELECT id FROM tree) AND `, \
        DEL_FOLDER, ` AND `, ACTION, ` = 'cascade-files' RETURNING "name"`
    EXEC TREE, `DELETE FROM "Folder" WHERE "id" IN (SELECT id FROM tree) AND `, CASCADING
    EXEC `DELETE FROM "Folder" WHERE "id" = `, P, ` AND `, DEL_FOLDER, ` AND NOT `, \
        ACTION, ` IN ('cascade', 'cascade-files')`
    EXEC `UPDATE "File" SET "folderId" = NULL, "updatedAt" = now() WHERE "id" = `, B("id"), \
        ` AND "folderId" = `, P, ` AND `, B("delete"), ` = 'file'`
    REPLY `SELECT CASE WHEN `, DEL_FOLDER, ` THEN '{"success":true}' `, \
        `ELSE jsonb_build_object('folder', (SELECT jsonb_build_object(`, FOLDER_OF("d"), `, `, PARENT_OF_D, \
        `) FROM "Folder" d WHERE d."id" = `, P, `))::text END`
END_ENDPOINT

; ------------------------------------------------------------------- tags ---

%define TAG_OF_G `'id', g."id", 'createdAt', `, TS_OPEN, `g."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `g."updatedAt"`, TS_CLOSE, \
    `, 'name', g."name", 'color', g."color", 'files', COALESCE((SELECT json_agg(json_build_object(`, \
    `'id', x."A")) FROM "_FileToTag" x WHERE x."B" = g."id"), '[]'::json)`
%define ONE_TAG(id) `SELECT json_build_object(`, TAG_OF_G, `)::text FROM "Tag" g WHERE g."id" = `, id
%define OWN_TAG `SELECT 9002 WHERE NOT EXISTS (SELECT 1 FROM "Tag" WHERE "id" = `, P, \
    ` AND "userId" = `, ME, `)`
%define BAD_COLOR `SELECT 1000 WHERE `, B("color"), ` !~ '^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})$'`

ENDPOINT api_tags_list, A_USER
    REPLY `SELECT COALESCE(json_agg(json_build_object(`, TAG_OF_G, `) ORDER BY g."createdAt"), `, \
        `'[]'::json)::text FROM "Tag" g WHERE g."userId" = `, ME
END_ENDPOINT

ENDPOINT api_tags_create, A_USER | X_ID | RL(1), "tag created"
    FIELD "name", T_STR | F_REQ | F_TRIM | F_NONEMPTY
    FIELD "color", T_STR | F_REQ
    CHECK BAD_COLOR
    CHECK `SELECT 1033 WHERE EXISTS (SELECT 1 FROM "Tag" WHERE "name" = `, B("name"), `)`
    EXEC `INSERT INTO "Tag" ("id", "updatedAt", "name", "color", "userId") VALUES (`, \
        NEW_ID, `, now(), `, B("name"), `, `, B("color"), `, `, ME, `)`
    REPLY ONE_TAG(NEW_ID)
END_ENDPOINT

ENDPOINT api_tag_get, A_USER
    CHECK OWN_TAG
    REPLY ONE_TAG(P)
END_ENDPOINT

ENDPOINT api_tag_patch, A_USER, "tag updated"
    FIELD "name", T_STR | F_TRIM | F_NONEMPTY
    FIELD "color", T_STR
    CHECK BAD_COLOR
    CHECK OWN_TAG
    CHECK `SELECT 1034 WHERE EXISTS (SELECT 1 FROM "Tag" WHERE "name" = `, B("name"), \
        ` AND "id" <> `, P, `)`
    EXEC `UPDATE "Tag" SET "name" = COALESCE(`, B("name"), `, "name"), "color" = COALESCE(`, \
        B("color"), `, "color"), "updatedAt" = now() WHERE "id" = `, P, \
        ` AND (`, HAS("name"), ` OR `, HAS("color"), `)`
    REPLY ONE_TAG(P)
END_ENDPOINT

ENDPOINT api_tag_delete, A_USER, "tag deleted"
    CHECK OWN_TAG
    EXEC `DELETE FROM "Tag" WHERE "id" = `, P
    REPLY OK_REPLY
END_ENDPOINT
