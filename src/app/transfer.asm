; Moving a whole instance: the version 4 export and the version 3 and 4 imports
; (src/server/routes/api/server/export.ts and import/).
;
; An export is written to an unnamed temporary file, a batch of rows at a time
; through a cursor, and then sent. An import is handed to PostgreSQL as one
; value: it checks its shape, and one statement per record moves it over, with
; the old ids and their new ones kept in a temporary table.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "http.inc"
%include "app.inc"

extern auth_require, user, response, res_header, reply, time_now_ms, time_now, time_fmt_iso
extern reply_json, reply_json_db, api_error, api_internal, plain_error
extern query_get, body_left, body_read, content_type_is
extern sb_new, sb_put, sb_putc, sb_put_u64, json_escape, mem_eq, mem_copy, fmt_u64
extern db_exec, db_text, db_script, db_q, db_params, db_arena_ready, db_conn
extern make_cuid, token_create, write_all, env_all, cstr_len, find_byte
extern st_temp_dir, st_files_route, st_urls_route, st_extensionless
extern log_begin, log_msg, log_end

%define IMPORT_MAX (256 << 20)
%define FETCH_ROWS 100

section .rodata
LSTR log_name, "server"
LSTR msg_import, "imported data from an export"
LSTR v_true, "true"
LSTR v_false, "false"
LSTR q_counts, "counts"
LSTR q_nometrics, "nometrics"
LSTR type_json_c, "application/json; charset=utf-8"
LSTR mime_json, "application/json"
LSTR h_disposition, "content-disposition"
LSTR sql_begin_read, "BEGIN ISOLATION LEVEL REPEATABLE READ"
LSTR sql_commit, "COMMIT"
LSTR sql_rollback, "ROLLBACK"
LSTR export_prefix, "/zsexport_"

SQL sql_counts, `SELECT json_build_object('users', (SELECT count(*) FROM "User"), `, \
    `'files', (SELECT count(*) FROM "File"), 'urls', (SELECT count(*) FROM "Url"), `, \
    `'folders', (SELECT count(*) FROM "Folder"), 'fileRequests', (SELECT count(*) FROM "FileRequest"), `, \
    `'invites', (SELECT count(*) FROM "Invite"), 'thumbnails', (SELECT count(*) FROM "Thumbnail"), `, \
    `'metrics', (SELECT count(*) FROM "Metric"))::text`

; ---------------------------------------------------------------- the export ---

%define ISO(c) TS_OPEN, c, TS_CLOSE

SQL sql_settings, `SELECT (to_jsonb(z) || jsonb_build_object('createdAt', `, ISO(`z."createdAt"`), \
    `, 'updatedAt', `, ISO(`z."updatedAt"`), `))::text FROM "Zipline" z LIMIT 1`

; SECTION name, object members, FROM clause
%macro SECTION 3+
section .rodata
%%head: db `,"`, %1, `":[`
%%head_len equ $ - %%head
%%sql: db `DECLARE zx NO SCROLL CURSOR FOR SELECT json_build_object(`, %2, %3
%%sql_len equ $ - %%sql
section .data
    dq %%head, %%head_len, %%sql, %%sql_len
%endmacro
%define SECTION_size 32
%define BASE(a) `'createdAt', `, ISO(a), `, 'id', `
%define IN_ORDER(a) ` ORDER BY `, a, `."createdAt", `, a, `."id"`

section .data
align 8
sections:
SECTION "users", \
    {BASE(`u."createdAt"`), `u."id", 'username', u."username", 'password', u."password", `, \
    `'avatar', u."avatar", 'role', u."role", 'view', u."view", 'totpSecret', u."totpSecret")::text`}, \
    {` FROM "User" u`, IN_ORDER(`u`)}
SECTION "userPasskeys", \
    {BASE(`p."createdAt"`), `p."id", 'lastUsed', `, ISO(`p."lastUsed"`), \
    `, 'name', p."name", 'reg', p."reg", 'userId', p."userId")::text`}, \
    {` FROM "UserPasskey" p`, IN_ORDER(`p`)}
SECTION "userQuotas", \
    {BASE(`q."createdAt"`), `q."id", 'filesQuota', q."filesQuota", 'maxBytes', q."maxBytes", `, \
    `'maxFiles', q."maxFiles", 'maxUrls', q."maxUrls", 'userId', q."userId")::text`}, \
    {` FROM "UserQuota" q WHERE q."userId" IS NOT NULL`, IN_ORDER(`q`)}
SECTION "userOauthProviders", \
    {BASE(`o."createdAt"`), `o."id", 'provider', o."provider", 'username', o."username", `, \
    `'accessToken', o."accessToken", 'refreshToken', o."refreshToken", 'oauthId', o."oauthId", `, \
    `'userId', o."userId")::text`}, \
    {` FROM "OAuthProvider" o`, IN_ORDER(`o`)}
SECTION "userTags", \
    {BASE(`t."createdAt"`), `t."id", 'name', t."name", 'color', t."color", 'files', `, \
    `COALESCE((SELECT json_agg(x."A") FROM "_FileToTag" x WHERE x."B" = t."id"), '[]'), `, \
    `'userId', t."userId")::text`}, \
    {` FROM "Tag" t WHERE t."userId" IS NOT NULL`, IN_ORDER(`t`)}
SECTION "invites", \
    {BASE(`i."createdAt"`), `i."id", 'code', i."code", 'uses', i."uses", 'maxUses', i."maxUses", `, \
    `'expiresAt', `, ISO(`i."expiresAt"`), `, 'inviterId', i."inviterId")::text`}, \
    {` FROM "Invite" i`, IN_ORDER(`i`)}
SECTION "folders", \
    {BASE(`d."createdAt"`), `d."id", 'name', d."name", 'public', d."public", 'userId', d."userId", `, \
    `'files', COALESCE((SELECT json_agg(x."id") FROM "File" x WHERE x."folderId" = d."id"), '[]'), `, \
    `'parentId', d."parentId")::text`}, \
    {` FROM "Folder" d`, IN_ORDER(`d`)}
SECTION "urls", \
    {BASE(`l."createdAt"`), `l."id", 'code', l."code", 'vanity', l."vanity", `, \
    `'destination', l."destination", 'views', l."views", 'maxViews', l."maxViews", `, \
    `'password', l."password", 'enabled', l."enabled", `, \
    `'discordPreviewMode', l."discordPreviewMode", `, \
    `'discordComponentEmbed', l."discordComponentEmbed", 'userId', l."userId")::text`}, \
    {` FROM "Url" l WHERE l."userId" IS NOT NULL`, IN_ORDER(`l`)}
SECTION "files", \
    {BASE(`f."createdAt"`), `f."id", 'deletesAt', `, ISO(`f."deletesAt"`), \
    `, 'name', f."name", 'size', f."size", 'favorite', f."favorite", 'anonymous', f."anonymous", `, \
    `'originalName', f."originalName", 'type', f."type", 'views', f."views", `, \
    `'maxViews', f."maxViews", 'password', f."password", `, \
    `'discordPreviewMode', f."discordPreviewMode", `, \
    `'discordComponentEmbed', f."discordComponentEmbed", 'uploaderName', f."uploaderName", `, \
    `'uploaderNote', f."uploaderNote", 'fileRequestId', f."fileRequestId", 'userId', f."userId") `, \
    `::jsonb || jsonb_build_object('folderId', f."folderId")`}, \
    {` FROM "File" f`, IN_ORDER(`f`)}
SECTION "fileRequests", \
    {BASE(`r."createdAt"`), `r."id", 'name', r."name", 'vanity', r."vanity", `, \
    `'description', r."description", 'enabled', r."enabled", `, \
    `'showReceivedFiles', r."showReceivedFiles", 'allowUploaderInfo', r."allowUploaderInfo", `, \
    `'allowUploadOptions', r."allowUploadOptions", 'discordPreviewMode', r."discordPreviewMode", `, \
    `'discordComponentEmbed', r."discordComponentEmbed", 'password', r."password", `, \
    `'expiresAt', `, ISO(`r."expiresAt"`), `, 'maxFiles', r."maxFiles", 'maxBytes', r."maxBytes", `, \
    `'closeAtBytes', r."closeAtBytes", 'allowedTypes', r."allowedTypes", 'tagIds', r."tagIds", `, \
    `'folderId', r."folderId") `, \
    `::jsonb || jsonb_build_object('userId', r."userId")`}, \
    {` FROM "FileRequest" r`, IN_ORDER(`r`)}
SECTION "thumbnails", \
    {BASE(`h."createdAt"`), `h."id", 'path', h."path", 'fileId', h."fileId")::text`}, \
    {` FROM "Thumbnail" h`, IN_ORDER(`h`)}
metrics_section:
SECTION "metrics", \
    {BASE(`m."createdAt"`), `m."id", 'data', m."data")::text`}, \
    {` FROM "Metric" m`, IN_ORDER(`m`)}
sections_end:

section .rodata
LSTR sql_fetch, "FETCH 100 FROM zx"
LSTR sql_close, "CLOSE zx"

; ---------------------------------------------------------------- the import ---

; Conditions on an element e (jsonb) of the import.
%define IS_(k, t) `(jsonb_typeof(e->'`, k, `') IS NOT DISTINCT FROM '`, t, `')`
%define STR(k) IS_(k, `string`)
%define NUM(k) IS_(k, `number`)
%define BOOL(k) IS_(k, `boolean`)
%define OBJ(k) IS_(k, `object`)
%define ARR(k) IS_(k, `array`)
%define NULLISH(k, t) `(COALESCE(jsonb_typeof(e->'`, k, `'), 'null') IN ('null', '`, t, `'))`
%define OPTIONAL(k, t) `(COALESCE(jsonb_typeof(e->'`, k, `'), '`, t, `') = '`, t, `')`
%define A_DATE `'^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])([T ]([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9]([.][0-9]+)?)?(Z|[+-]([01][0-9]|2[0-3]):?[0-5][0-9])?)?$'`
%define DATE(k) `(`, STR(k), ` AND e->>'`, k, `' ~ `, A_DATE, `)`
%define DATE_OR_NOT(k) `(e->>'`, k, `' IS NULL OR (`, STR(k), ` AND (e->>'`, k, `' = '' OR e->>'`, k, `' ~ `, A_DATE, `)))`
%define ONE_OF(k, list) `(`, STR(k), ` AND e->>'`, k, `' IN `, list, `)`
%define MAYBE_ONE_OF(k, list) `(e->>'`, k, `' IS NULL OR e->>'`, k, `' IN `, list, `)`
%define ROLES `('USER', 'ADMIN', 'SUPERADMIN')`

; every element of the list at `p` satisfies what follows; `missing` otherwise
%define EACH(p) `(jsonb_typeof(`, p, `) IS NOT DISTINCT FROM 'array' AND NOT EXISTS `, \
    `(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(`, p, `) = 'array' THEN `, p, \
    ` ELSE '[]' END) e WHERE NOT COALESCE(`
%define END_EACH `, false)))`
%define EACH_MEMBER(p) `(jsonb_typeof(`, p, `) IS NOT DISTINCT FROM 'object' AND NOT EXISTS `, \
    `(SELECT 1 FROM jsonb_each(CASE WHEN jsonb_typeof(`, p, `) = 'object' THEN `, p, \
    ` ELSE '{}' END) m(key, e) WHERE NOT COALESCE(`
%define STRINGS(k) `(`, ARR(k), ` AND NOT jsonb_path_exists(e->'`, k, `', '$[*] ? (@.type() != "string")'))`

%define D(k) `b->'export4'->'data'->'`, k, `'`

SQL sql_check4, `WITH w AS (SELECT b::jsonb AS b FROM zimport) SELECT 1 FROM w WHERE NOT COALESCE(`, \
    `jsonb_typeof(b->'config') = 'object' `, \
    `AND COALESCE(jsonb_typeof(b->'config'->'settings'), 'boolean') = 'boolean' `, \
    `AND COALESCE(jsonb_typeof(b->'config'->'mergeCurrentUser'), 'null') IN ('null', 'string') `, \
    `AND b->'export4'->'versions'->>'export' = '4' `, \
    `AND jsonb_typeof(b->'export4'->'versions'->'zipline') = 'string' `, \
    `AND jsonb_typeof(b->'export4'->'versions'->'node') = 'string' `, \
    `AND jsonb_typeof(b->'export4'->'request'->'date') = 'string' `, \
    `AND jsonb_typeof(b->'export4'->'request'->'user') = 'string' `, \
    `AND jsonb_typeof(b->'export4'->'request'->'os'->'cpus') = 'number' `, \
    `AND jsonb_typeof(b->'export4'->'request'->'env') = 'object' `, \
    `AND `, EACH(D("users")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, STR("username"), \
    ` AND `, NULLISH("password", "string"), ` AND `, NULLISH("avatar", "string"), ` AND `, \
    ONE_OF("role", ROLES), ` AND `, OBJ("view"), ` AND `, NULLISH("totpSecret", "string"), END_EACH, \
    ` AND `, EACH(D("userPasskeys")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, STR("name"), \
    ` AND `, OBJ("reg"), ` AND `, STR("userId"), END_EACH, \
    ` AND `, EACH(D("userQuotas")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, \
    ONE_OF("filesQuota", `('BY_BYTES', 'BY_FILES')`), ` AND `, NULLISH("maxBytes", "string"), \
    ` AND `, NULLISH("maxFiles", "number"), ` AND `, NULLISH("maxUrls", "number"), END_EACH, \
    ` AND `, EACH(D("userOauthProviders")), STR("id"), ` AND `, \
    ONE_OF("provider", `('DISCORD', 'GOOGLE', 'GITHUB', 'OIDC')`), ` AND `, STR("username"), \
    ` AND `, STR("accessToken"), ` AND `, STR("userId"), END_EACH, \
    ` AND `, EACH(D("userTags")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, STR("name"), \
    ` AND `, NULLISH("color", "string"), ` AND `, STRINGS("files"), ` AND `, STR("userId"), END_EACH, \
    ` AND `, EACH(D("invites")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, \
    DATE_OR_NOT("expiresAt"), ` AND `, STR("code"), ` AND `, NUM("uses"), ` AND `, \
    NULLISH("maxUses", "number"), ` AND `, STR("inviterId"), END_EACH, \
    ` AND `, EACH(D("folders")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, STR("name"), \
    ` AND `, BOOL("public"), ` AND `, STRINGS("files"), ` AND `, STR("userId"), ` AND `, \
    NULLISH("parentId", "string"), END_EACH, \
    ` AND `, EACH(D("urls")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, STR("code"), \
    ` AND `, NULLISH("vanity", "string"), ` AND `, STR("destination"), ` AND `, NUM("views"), \
    ` AND `, NULLISH("maxViews", "number"), ` AND `, NULLISH("password", "string"), ` AND `, \
    BOOL("enabled"), ` AND `, MAYBE_ONE_OF("discordPreviewMode", `('destination', 'components', 'none')`), \
    ` AND `, NULLISH("discordComponentEmbed", "object"), END_EACH, \
    ` AND `, EACH(D("files")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, \
    DATE_OR_NOT("deletesAt"), ` AND `, STR("name"), ` AND `, NUM("size"), ` AND `, STR("type"), \
    ` AND `, NUM("views"), ` AND `, NULLISH("maxViews", "number"), ` AND `, BOOL("favorite"), \
    ` AND `, OPTIONAL("anonymous", "boolean"), ` AND `, NULLISH("password", "string"), \
    ` AND `, MAYBE_ONE_OF("discordPreviewMode", `('components', 'none')`), \
    ` AND `, NULLISH("discordComponentEmbed", "object"), \
    ` AND (e ? 'userId') AND `, NULLISH("userId", "string"), END_EACH, \
    ` AND (NOT (b->'export4'->'data' ? 'fileRequests') OR `, EACH(D("fileRequests")), \
    STR("id"), ` AND e->>'id' ~ '^[a-zA-Z0-9_-]{1,100}$' AND `, DATE("createdAt"), ` AND `, \
    STR("name"), ` AND `, BOOL("enabled"), ` AND `, OPTIONAL("showReceivedFiles", "boolean"), \
    ` AND `, OPTIONAL("allowUploaderInfo", "boolean"), ` AND `, \
    OPTIONAL("allowUploadOptions", "boolean"), ` AND `, \
    MAYBE_ONE_OF("discordPreviewMode", `('default', 'components', 'none')`), ` AND `, \
    DATE_OR_NOT("expiresAt"), ` AND `, NULLISH("maxFiles", "number"), ` AND `, \
    NULLISH("maxBytes", "number"), ` AND `, NULLISH("closeAtBytes", "number"), ` AND `, \
    OPTIONAL("allowedTypes", "array"), ` AND `, OPTIONAL("tagIds", "array"), ` AND `, STR("userId"), \
    END_EACH, `)`, \
    ` AND `, EACH(D("thumbnails")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, STR("path"), \
    ` AND `, STR("fileId"), END_EACH, \
    ` AND `, EACH(D("metrics")), STR("id"), ` AND `, DATE("createdAt"), ` AND `, OBJ("data"), END_EACH, \
    `, false)`

%define D3(k) `b->'export3'->'`, k, `'`

SQL sql_check3, `WITH w AS (SELECT b::jsonb AS b FROM zimport) SELECT 1 FROM w WHERE NOT COALESCE(`, \
    `COALESCE(jsonb_typeof(b->'importFromUser'), 'string') = 'string' `, \
    `AND b->'export3'->'versions'->>'export' = '3' `, \
    `AND jsonb_typeof(b->'export3'->'versions'->'zipline') = 'string' `, \
    `AND jsonb_typeof(b->'export3'->'versions'->'node') = 'string' `, \
    `AND jsonb_typeof(b->'export3'->'request'->'date') = 'string' `, \
    `AND jsonb_typeof(b->'export3'->'request'->'os'->'cpus') = 'number' `, \
    `AND jsonb_typeof(b->'export3'->'request'->'env') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'user_map') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'thumbnail_map') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'folder_map') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'file_map') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'url_map') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'invite_map') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'thumbnails') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'invites') = 'object' `, \
    `AND jsonb_typeof(b->'export3'->'stats') = 'array' `, \
    `AND NOT jsonb_path_exists(b->'export3'->'stats', '$[*] ? (!(@.created_at.type() == "string"))') `, \
    `AND `, EACH_MEMBER(D3("users")), STR("username"), ` AND `, NULLISH("password", "string"), \
    ` AND `, NULLISH("avatar", "string"), ` AND `, BOOL("administrator"), ` AND `, \
    BOOL("super_administrator"), ` AND `, OBJ("embed"), ` AND `, NULLISH("totp_secret", "string"), \
    ` AND `, ARR("oauth"), ` AND NOT jsonb_path_exists(e->'oauth', `, \
    `'$[*] ? (!(@.provider == "DISCORD" || @.provider == "GITHUB" || @.provider == "GOOGLE") `, \
    `|| !exists(@.username) || !exists(@.oauth_id) || !exists(@.access_token) `, \
    `|| !exists(@.refresh_token))')`, END_EACH, \
    ` AND `, EACH_MEMBER(D3("files")), STR("name"), ` AND `, NULLISH("original_name", "string"), \
    ` AND `, STR("type"), ` AND `, NUM("size"), ` AND `, NULLISH("user", "string"), ` AND `, \
    NULLISH("max_views", "number"), ` AND `, NUM("views"), ` AND `, STR("created_at"), ` AND `, \
    BOOL("favorite"), ` AND `, NULLISH("password", "string"), END_EACH, \
    ` AND `, EACH_MEMBER(D3("folders")), STR("name"), ` AND `, BOOL("public"), ` AND `, \
    STR("created_at"), ` AND `, NULLISH("user", "string"), ` AND `, STRINGS("files"), END_EACH, \
    ` AND `, EACH_MEMBER(D3("urls")), STR("destination"), ` AND `, NULLISH("vanity", "string"), \
    ` AND `, STR("code"), ` AND `, STR("created_at"), ` AND `, NULLISH("max_views", "number"), \
    ` AND `, NUM("views"), ` AND `, NULLISH("user", "string"), END_EACH, \
    `, false)`

LSTR sql_prepare, "DROP TABLE IF EXISTS pg_temp.zimport, pg_temp.zmap, pg_temp.zrow, pg_temp.zctx; CREATE TEMP TABLE zimport (b json); CREATE TEMP TABLE zmap (kind text, old text, new text, owner text); CREATE INDEX ON zmap (kind, old); CREATE TEMP TABLE zrow (n bigint, k text, j jsonb); CREATE INDEX ON zrow (n); CREATE TEMP TABLE zctx (me text, merge text, shared boolean, stems boolean)"
LSTR sql_drop, "DROP TABLE IF EXISTS pg_temp.zimport, pg_temp.zmap, pg_temp.zrow, pg_temp.zctx"
LSTR sql_truncate, "TRUNCATE zrow"
SQL sql_load, `INSERT INTO zimport VALUES ($1::json)`
SQL sql_context, `INSERT INTO zctx SELECT $1, COALESCE(NULLIF(b::jsonb->'config'->>'mergeCurrentUser', ''), `, \
    `NULLIF(b::jsonb->>'importFromUser', '')), $2::boolean, $3::boolean FROM zimport`
SQL sql_count, `SELECT count(*) FROM zrow`

; PASS explode, per-record statement
%macro PASS 2
    dq %1, %1_len, %2, %2_len
%endmacro
%define PASS_size 32

%macro EXPLODE4 2
SQL %1, `INSERT INTO zrow SELECT o, NULL, e FROM zimport, `, \
    `jsonb_array_elements(b::jsonb->'export4'->'data'->'`, %2, `') WITH ORDINALITY t(e, o)`
%endmacro
%macro EXPLODE3 2
; in the order JavaScript walks an object: whole numbers first, ascending
SQL %1, `INSERT INTO zrow SELECT row_number() OVER (ORDER BY CASE WHEN key ~ '^(0|[1-9][0-9]{0,8})$' `, \
    `THEN key::bigint END NULLS LAST, o), key, value::jsonb FROM zimport, `, \
    `json_each(b->'export3'->'`, %2, `') WITH ORDINALITY t(key, value, o)`
%endmacro
EXPLODE4 x4_users, "users"
EXPLODE4 x4_oauth, "userOauthProviders"
EXPLODE4 x4_quotas, "userQuotas"
EXPLODE4 x4_passkeys, "userPasskeys"
EXPLODE4 x4_folders, "folders"
EXPLODE4 x4_requests, "fileRequests"
EXPLODE4 x4_files, "files"
EXPLODE4 x4_tags, "userTags"
EXPLODE4 x4_urls, "urls"
EXPLODE4 x4_invites, "invites"
EXPLODE4 x4_metrics, "metrics"
EXPLODE3 x3_users, "users"
EXPLODE3 x3_files, "files"
EXPLODE3 x3_folders, "folders"
EXPLODE3 x3_urls, "urls"

; a: a new id and token, and who is importing; x: the record
%define ROW `WITH a AS (SELECT $2::text AS newid, $3::text AS token, c.* FROM zctx c), `, \
    `x AS (SELECT k, j AS e FROM zrow WHERE n = $1::bigint)`
; the new id of an imported record of kind `k`, from the record member `m`
%define NEW(k, m) `(SELECT "new" FROM zmap WHERE kind = '`, k, `' AND old = x.e->>'`, m, `' LIMIT 1)`
%define OWNER(m) NEW(`user`, m)
%define TS(m) `(x.e->>'`, m, `')::timestamptz`
%define MAYBE_TS(m) `NULLIF(x.e->>'`, m, `', '')::timestamptz`
%define INT(m) `(x.e->>'`, m, `')::numeric::int`
%define BIG(m) `(x.e->>'`, m, `')::numeric::bigint`
%define E(m) `x.e->>'`, m, `'`
%define J_(m) `NULLIF(x.e->'`, m, `', 'null'::jsonb)`

SQL r4_users, ROW, `, `, \
    `ex AS (SELECT u."id" FROM "User" u, x WHERE u."username" = `, E("username"), \
    ` OR u."id" = `, E("id"), ` LIMIT 1), `, \
    `up AS (UPDATE "User" u SET "avatar" = `, E("avatar"), `, "totpSecret" = `, E("totpSecret"), \
    `, "view" = x.e->'view', "updatedAt" = now() FROM x, a WHERE u."id" = a.me AND `, E("id"), \
    ` = a.merge RETURNING u."id"), `, \
    `ins AS (INSERT INTO "User" ("id", "updatedAt", "username", "password", "avatar", "role", `, \
    `"view", "totpSecret", "token", "createdAt") SELECT a.newid, now(), `, E("username"), `, `, \
    E("password"), `, `, E("avatar"), `, (`, E("role"), `)::"Role", x.e->'view', `, \
    E("totpSecret"), `, a.token, `, TS("createdAt"), ` FROM x, a WHERE `, E("id"), \
    ` IS DISTINCT FROM a.merge AND NOT EXISTS (SELECT 1 FROM ex) RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'user', `, E("id"), `, r."id", NULL FROM `, \
    `(SELECT "id" FROM up UNION ALL SELECT "id" FROM ins) r, x`

SQL r4_oauth, ROW, `, `, \
    `ins AS (INSERT INTO "OAuthProvider" ("id", "updatedAt", "provider", "oauthId", "username", `, \
    `"accessToken", "refreshToken", "userId") SELECT a.newid, now(), (`, E("provider"), \
    `)::"OAuthProviderType", `, E("oauthId"), `, `, E("username"), `, `, E("accessToken"), `, `, \
    E("refreshToken"), `, `, OWNER("userId"), ` FROM x, a WHERE `, OWNER("userId"), \
    ` IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "OAuthProvider" o WHERE o."provider"::text = `, \
    E("provider"), ` AND (NOT x.e ? 'oauthId' OR o."oauthId" IS NOT DISTINCT FROM `, E("oauthId"), \
    `)) RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'oauth', `, E("id"), `, ins."id", NULL FROM ins, x`

SQL r4_quotas, ROW, `, `, \
    `ins AS (INSERT INTO "UserQuota" ("id", "updatedAt", "filesQuota", "maxBytes", "maxFiles", `, \
    `"maxUrls", "userId", "createdAt") SELECT a.newid, now(), (`, E("filesQuota"), \
    `)::"UserFilesQuota", `, E("maxBytes"), `, `, INT("maxFiles"), `, `, INT("maxUrls"), `, `, \
    OWNER("userId"), `, `, TS("createdAt"), ` FROM x, a WHERE `, OWNER("userId"), \
    ` IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "UserQuota" q WHERE q."userId" = `, OWNER("userId"), \
    `) RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'quota', `, E("id"), `, ins."id", NULL FROM ins, x`

SQL r4_passkeys, ROW, `, `, \
    `ins AS (INSERT INTO "UserPasskey" ("id", "updatedAt", "name", "reg", "userId") `, \
    `SELECT a.newid, now(), `, E("name"), `, x.e->'reg', `, OWNER("userId"), ` FROM x, a WHERE `, \
    OWNER("userId"), ` IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "UserPasskey" p WHERE p."name" = `, \
    E("name"), ` AND p."userId" = `, OWNER("userId"), `) RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'passkey', `, E("id"), `, ins."id", NULL FROM ins, x`

SQL r4_folders, ROW, `, `, \
    `ex AS (SELECT d."id" FROM "Folder" d, x WHERE d."name" = `, E("name"), ` AND d."userId" = `, \
    OWNER("userId"), ` LIMIT 1), `, \
    `ins AS (INSERT INTO "Folder" ("id", "updatedAt", "userId", "name", "public", "createdAt") `, \
    `SELECT a.newid, now(), `, OWNER("userId"), `, `, E("name"), `, (`, E("public"), \
    `)::boolean, `, TS("createdAt"), ` FROM x, a WHERE `, OWNER("userId"), \
    ` IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ex) RETURNING "id") `, \
    `INSERT INTO zmap SELECT r.kind, `, E("id"), `, r."id", `, OWNER("userId"), ` FROM `, \
    `(SELECT 'folder' AS kind, "id" FROM ins UNION ALL SELECT 'folder_kept', ex."id" FROM ex, x `, \
    `WHERE ex."id" = `, E("id"), ` AND `, OWNER("userId"), ` IS NOT NULL) r, x`

; the parents, once every folder is there
SQL r4_parents, ROW, ` UPDATE "Folder" d SET "parentId" = p."new" FROM x, a, zmap c, zmap p `, \
    `WHERE c.kind = 'folder' AND c.old = `, E("id"), ` AND d."id" = c."new" `, \
    `AND p.kind IN ('folder', 'folder_kept') AND p.old = `, E("parentId"), ` AND p.owner = c.owner`

SQL r4_requests, ROW, `, `, \
    `o AS (SELECT `, OWNER("userId"), ` AS id FROM x), `, \
    `ex AS (SELECT r."id", r."userId" FROM "FileRequest" r, x WHERE r."id" = `, E("id"), \
    ` OR r."vanity" = `, E("id"), ` LIMIT 1), `, \
    `ins AS (INSERT INTO "FileRequest" ("id", "updatedAt", "createdAt", "name", "vanity", `, \
    `"description", "enabled", "showReceivedFiles", "allowUploaderInfo", "allowUploadOptions", `, \
    `"discordPreviewMode", "discordComponentEmbed", "password", "expiresAt", "maxFiles", `, \
    `"maxBytes", "closeAtBytes", "allowedTypes", "tagIds", "folderId", "userId") `, \
    `SELECT `, E("id"), `, now(), `, TS("createdAt"), `, `, E("name"), `, `, \
    `CASE WHEN `, E("vanity"), ` ~ '^[a-zA-Z0-9_-]+$' AND NOT EXISTS (SELECT 1 FROM "FileRequest" r `, \
    `WHERE r."id" = `, E("vanity"), ` OR r."vanity" = `, E("vanity"), `) THEN `, E("vanity"), ` END, `, \
    E("description"), `, (`, E("enabled"), `)::boolean, `, \
    `COALESCE((`, E("showReceivedFiles"), `)::boolean, false), `, \
    `COALESCE((`, E("allowUploaderInfo"), `)::boolean, false), `, \
    `COALESCE((`, E("allowUploadOptions"), `)::boolean, true), `, \
    `COALESCE(`, E("discordPreviewMode"), `, 'default'), `, J_("discordComponentEmbed"), `, `, \
    E("password"), `, `, MAYBE_TS("expiresAt"), `, `, INT("maxFiles"), `, `, BIG("maxBytes"), `, `, \
    BIG("closeAtBytes"), `, ARRAY(SELECT t FROM (SELECT DISTINCT ON (t) t, i, k FROM `, \
    `(SELECT regexp_replace(lower(btrim(s.part, E' \t\r\n')), '^[.]', '') AS t, v.i, s.k FROM `, \
    `jsonb_array_elements_text(COALESCE(x.e->'allowedTypes', '[]')) WITH ORDINALITY v(value, i), `, \
    `string_to_table(v.value, ',') WITH ORDINALITY s(part, k)) w WHERE t <> '' ORDER BY t, i, k) y `, \
    `ORDER BY i, k), '{}', `, \
    `(SELECT m."new" FROM zmap m WHERE m.kind IN ('folder', 'folder_kept') AND m.old = `, \
    E("folderId"), ` AND m.owner = o.id LIMIT 1), o.id `, \
    `FROM x, a, o WHERE o.id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ex) RETURNING "id") `, \
    `INSERT INTO zmap SELECT r.kind, `, E("id"), `, r."id", o.id FROM `, \
    `(SELECT 'request' AS kind, "id" FROM ins UNION ALL SELECT 'request_kept', ex."id" `, \
    `FROM ex, x, o WHERE ex."id" = `, E("id"), ` AND ex."userId" = o.id) r, x, o`

; a name is taken by a file, and when files and short URLs share "/" by a URL
%define STEM(n) `CASE WHEN a.stems THEN split_part(`, n, `, '.', 1) ELSE `, n, ` END`
%define TAKEN(n) `(EXISTS (SELECT 1 FROM "File" t WHERE t."name" = `, STEM(n), \
    ` OR (a.stems AND split_part(t."name", '.', 1) = `, STEM(n), `)) `, \
    `OR (a.shared AND EXISTS (SELECT 1 FROM "Url" t WHERE t."code" IN (`, n, `, `, STEM(n), \
    `) OR t."vanity" IN (`, n, `, `, STEM(n), `))))`
%define SAFE_NAME `nm AS (SELECT CASE WHEN x.e->>'name' IN ('', '.', '..') `, \
    `OR x.e->>'name' ~ '[/\\\\]' THEN left(a.newid, 12) ELSE x.e->>'name' END AS n FROM x, a)`

SQL r4_files, ROW, `, `, SAFE_NAME, `, `, \
    `o AS (SELECT `, OWNER("userId"), ` AS id FROM x), `, \
    `ins AS (INSERT INTO "File" ("id", "updatedAt", "userId", "name", "size", "type", "folderId", `, \
    `"fileRequestId", "anonymous", "uploaderName", "uploaderNote", "originalName", "maxViews", `, \
    `"views", "deletesAt", "createdAt", "favorite", "password", "discordPreviewMode", `, \
    `"discordComponentEmbed") SELECT a.newid, now(), o.id, nm.n, `, BIG("size"), `, `, E("type"), \
    `, (SELECT m."new" FROM zmap m WHERE m.kind IN ('folder', 'folder_kept') AND m.old = `, \
    E("folderId"), ` AND m.owner = o.id LIMIT 1), `, \
    `(SELECT m.old FROM zmap m WHERE m.kind IN ('request', 'request_kept') AND m.old = `, \
    E("fileRequestId"), ` AND m.owner = o.id LIMIT 1), `, \
    `COALESCE((`, E("anonymous"), `)::boolean, false), `, E("uploaderName"), `, `, \
    E("uploaderNote"), `, `, E("originalName"), `, `, INT("maxViews"), `, `, INT("views"), `, `, \
    MAYBE_TS("deletesAt"), `, `, TS("createdAt"), `, (`, E("favorite"), `)::boolean, `, \
    E("password"), `, `, E("discordPreviewMode"), `, `, J_("discordComponentEmbed"), \
    ` FROM x, a, o, nm WHERE o.id IS NOT NULL AND NOT `, TAKEN(`nm.n`), ` RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'file', `, E("id"), `, ins."id", o.id FROM ins, x, o`

SQL r4_tags, ROW, `, `, \
    `o AS (SELECT `, OWNER("userId"), ` AS id FROM x), `, \
    `ex AS (SELECT g."id", g."userId" FROM "Tag" g, x WHERE g."name" = `, E("name"), ` LIMIT 1), `, \
    `ins AS (INSERT INTO "Tag" ("id", "updatedAt", "name", "color", "userId", "createdAt") `, \
    `SELECT a.newid, now(), `, E("name"), `, COALESCE(`, E("color"), `, '#000000'), o.id, `, \
    TS("createdAt"), ` FROM x, a, o WHERE o.id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ex) `, \
    `RETURNING "id"), `, \
    `tg AS (SELECT "id", true AS made FROM ins UNION ALL `, \
    `SELECT ex."id", false FROM ex, o WHERE ex."userId" = o.id), `, \
    `rel AS (INSERT INTO "_FileToTag" ("A", "B") SELECT m."new", tg."id" FROM tg, o, x, `, \
    `jsonb_array_elements_text(x.e->'files') f(old) JOIN zmap m ON m.kind = 'file' AND m.old = f.old `, \
    `WHERE m.owner = o.id ON CONFLICT DO NOTHING) `, \
    `INSERT INTO zmap SELECT k.kind, `, E("id"), `, tg."id", o.id FROM tg, x, o, `, \
    `LATERAL (SELECT 'tag' AS kind UNION ALL SELECT 'tag_made' WHERE tg.made) k`

; the tags of the file requests that were made
SQL r4_request_tags, ROW, `, `, \
    `l AS (SELECT array_agg(g."new" ORDER BY t.i) AS ids, r."new" AS id FROM x, `, \
    `jsonb_array_elements_text(COALESCE(x.e->'tagIds', '[]')) WITH ORDINALITY t(old, i), `, \
    `zmap r, zmap g WHERE r.kind = 'request' AND r.old = `, E("id"), \
    ` AND g.kind = 'tag' AND g.old = t.old AND g.owner = r.owner GROUP BY r."new") `, \
    `UPDATE "FileRequest" f SET "tagIds" = l.ids FROM l, a WHERE f."id" = l.id`

%define URL_TAKEN `(EXISTS (SELECT 1 FROM "Url" t WHERE t."code" IN (`, E("code"), `, `, \
    E("vanity"), `) OR t."vanity" IN (`, E("code"), `, `, E("vanity"), `)) OR (a.shared AND `, \
    `EXISTS (SELECT 1 FROM "File" t WHERE t."name" IN (`, E("code"), `, `, E("vanity"), `) `, \
    `OR (a.stems AND split_part(t."name", '.', 1) IN (`, E("code"), `, `, E("vanity"), `)))))`

SQL r4_urls, ROW, `, `, \
    `ins AS (INSERT INTO "Url" ("id", "updatedAt", "userId", "destination", "vanity", "code", `, \
    `"maxViews", "views", "enabled", "discordPreviewMode", "discordComponentEmbed", "createdAt", `, \
    `"password") SELECT a.newid, now(), `, OWNER("userId"), `, `, E("destination"), `, `, \
    E("vanity"), `, `, E("code"), `, `, INT("maxViews"), `, `, INT("views"), `, (`, E("enabled"), \
    `)::boolean, COALESCE(`, E("discordPreviewMode"), `, 'destination'), `, \
    J_("discordComponentEmbed"), `, `, TS("createdAt"), `, `, E("password"), \
    ` FROM x, a WHERE `, OWNER("userId"), ` IS NOT NULL AND NOT `, URL_TAKEN, ` RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'url', `, E("id"), `, ins."id", NULL FROM ins, x`

SQL r4_invites, ROW, `, `, \
    `ins AS (INSERT INTO "Invite" ("id", "updatedAt", "code", "uses", "maxUses", "inviterId", `, \
    `"createdAt", "expiresAt") SELECT a.newid, now(), `, E("code"), `, `, INT("uses"), `, `, \
    INT("maxUses"), `, `, OWNER("inviterId"), `, `, TS("createdAt"), `, `, MAYBE_TS("expiresAt"), \
    ` FROM x, a WHERE `, OWNER("inviterId"), ` IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "Invite" i `, \
    `WHERE i."code" = `, E("code"), ` AND i."inviterId" = `, OWNER("inviterId"), `) RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'invite', `, E("id"), `, ins."id", NULL FROM ins, x`

SQL r4_metrics, ROW, `, `, \
    `ins AS (INSERT INTO "Metric" ("id", "updatedAt", "createdAt", "data") `, \
    `SELECT a.newid, now(), `, TS("createdAt"), `, x.e->'data' FROM x, a RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'metric', `, E("id"), `, ins."id", NULL FROM ins, x`

%define COUNT_OF(k) `(SELECT count(*) FROM zmap WHERE kind = '`, k, `')`
SQL sql_result4, `SELECT json_build_object('imported', json_build_object(`, \
    `'users', (SELECT count(DISTINCT old) FROM zmap WHERE kind = 'user'), `, \
    `'oauthProviders', `, COUNT_OF("oauth"), `, 'quotas', `, COUNT_OF("quota"), \
    `, 'passkeys', `, COUNT_OF("passkey"), `, 'folders', `, COUNT_OF("folder"), \
    `, 'fileRequests', `, COUNT_OF("request"), `, 'files', `, COUNT_OF("file"), \
    `, 'tags', `, COUNT_OF("tag_made"), `, 'urls', `, COUNT_OF("url"), \
    `, 'invites', `, COUNT_OF("invite"), `, 'metrics', `, COUNT_OF("metric"), `))::text`

; version 3

%define OAUTH_FREE `NOT EXISTS (SELECT 1 FROM "OAuthProvider" q WHERE `, \
    `q."oauthId" IS NOT DISTINCT FROM (p.value->>'oauth_id'))`
%define DATE3(m) `CASE WHEN x.e->>'`, m, `' ~ `, A_DATE, ` THEN (x.e->>'`, m, \
    `')::timestamptz ELSE now() END`

SQL r3_users, ROW, `, `, \
    `ex AS (SELECT u."id" FROM "User" u, x WHERE u."username" = `, E("username"), ` LIMIT 1), `, \
    `up AS (UPDATE "User" u SET "avatar" = `, E("avatar"), `, "totpSecret" = `, E("totp_secret"), \
    `, "updatedAt" = now() FROM x, a WHERE u."id" = a.me AND x.k = a.merge RETURNING u."id"), `, \
    `ins AS (INSERT INTO "User" ("id", "updatedAt", "username", "password", "role", "token", `, \
    `"avatar", "totpSecret") SELECT a.newid, now(), `, E("username"), `, NULLIF(`, E("password"), \
    `, ''), (CASE WHEN (`, E("super_administrator"), `)::boolean THEN 'SUPERADMIN' WHEN (`, \
    E("administrator"), `)::boolean THEN 'ADMIN' ELSE 'USER' END)::"Role", a.token, `, E("avatar"), \
    `, `, E("totp_secret"), ` FROM x, a WHERE x.k IS DISTINCT FROM a.merge AND NOT EXISTS `, \
    `(SELECT 1 FROM ex) RETURNING "id"), `, \
    `r AS (SELECT "id" FROM up UNION ALL SELECT "id" FROM ins), `, \
    `pr AS (INSERT INTO "OAuthProvider" ("id", "updatedAt", "provider", "accessToken", `, \
    `"refreshToken", "oauthId", "username", "userId") SELECT 'c' || left(md5(a.newid || p.i), 23), `, \
    `now(), (p.value->>'provider')::"OAuthProviderType", COALESCE(p.value->>'access_token', ''), `, \
    `p.value->>'refresh_token', p.value->>'oauth_id', p.value->>'username', r."id" `, \
    `FROM r, a, x, jsonb_array_elements(x.e->'oauth') WITH ORDINALITY p(value, i) WHERE `, \
    OAUTH_FREE, `) `, \
    `INSERT INTO zmap SELECT 'user', x.k, r."id", NULL FROM r, x`

SQL r3_files, ROW, `, `, SAFE_NAME, `, `, \
    `o AS (SELECT `, OWNER("user"), ` AS id FROM x), `, \
    `ins AS (INSERT INTO "File" ("id", "updatedAt", "userId", "name", "originalName", "type", `, \
    `"size", "maxViews", "views", "deletesAt", "createdAt", "favorite", "password") `, \
    `SELECT a.newid, now(), o.id, nm.n, NULLIF(`, E("original_name"), `, ''), `, E("type"), `, `, \
    BIG("size"), `, NULLIF(`, INT("max_views"), `, 0), `, INT("views"), `, CASE WHEN NULLIF(`, \
    E("expires_at"), `, '') IS NOT NULL THEN `, DATE3("expires_at"), ` END, `, DATE3("created_at"), \
    `, (`, E("favorite"), `)::boolean, NULLIF(`, E("password"), `, '') FROM x, a, o, nm `, \
    `WHERE o.id IS NOT NULL AND NOT `, TAKEN(`nm.n`), ` RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'file', x.k, ins."id", NULL FROM ins, x`

SQL r3_folders, ROW, `, `, \
    `o AS (SELECT `, OWNER("user"), ` AS id FROM x), `, \
    `w AS (SELECT t.old, (SELECT m."new" FROM zmap m WHERE m.kind = 'file' AND m.old = t.old `, \
    `LIMIT 1) AS id FROM x, jsonb_array_elements_text(x.e->'files') t(old)), `, \
    `ins AS (INSERT INTO "Folder" ("id", "updatedAt", "userId", "name", "public", "createdAt") `, \
    `SELECT a.newid, now(), o.id, `, E("name"), `, (`, E("public"), `)::boolean, `, \
    DATE3("created_at"), ` FROM x, a, o WHERE o.id IS NOT NULL AND NOT EXISTS `, \
    `(SELECT 1 FROM w WHERE w.id IS NULL) RETURNING "id"), `, \
    `up AS (UPDATE "File" f SET "folderId" = ins."id", "updatedAt" = now() FROM ins `, \
    `WHERE f."id" IN (SELECT id FROM w)) `, \
    `INSERT INTO zmap SELECT 'folder', x.k, ins."id", NULL FROM ins, x`

SQL r3_urls, ROW, `, `, \
    `ins AS (INSERT INTO "Url" ("id", "updatedAt", "userId", "destination", "vanity", "code", `, \
    `"maxViews", "views", "createdAt") SELECT a.newid, now(), `, OWNER("user"), `, `, \
    E("destination"), `, NULLIF(`, E("vanity"), `, ''), `, E("code"), `, NULLIF(`, \
    INT("max_views"), `, 0), `, INT("views"), `, `, DATE3("created_at"), ` FROM x, a WHERE `, \
    OWNER("user"), ` IS NOT NULL AND NOT `, URL_TAKEN, ` RETURNING "id") `, \
    `INSERT INTO zmap SELECT 'url', x.k, ins."id", NULL FROM ins, x`

%define MAP_OF(k) `COALESCE((SELECT json_object_agg(old, "new") FROM zmap WHERE kind = '`, k, `'), '{}')`
SQL sql_result3, `SELECT json_build_object('users', `, MAP_OF("user"), `, 'files', `, \
    MAP_OF("file"), `, 'folders', `, MAP_OF("folder"), `, 'urls', `, MAP_OF("url"), `)::text`

section .data
align 8
passes4:
    PASS x4_users, r4_users
    PASS x4_oauth, r4_oauth
    PASS x4_quotas, r4_quotas
    PASS x4_passkeys, r4_passkeys
    PASS x4_folders, r4_folders
    PASS x4_folders, r4_parents
    PASS x4_requests, r4_requests
    PASS x4_files, r4_files
    PASS x4_tags, r4_tags
    PASS x4_requests, r4_request_tags
    PASS x4_urls, r4_urls
    PASS x4_invites, r4_invites
    PASS x4_metrics, r4_metrics
passes4_end:
passes3:
    PASS x3_users, r3_users
    PASS x3_files, r3_files
    PASS x3_folders, r3_folders
    PASS x3_urls, r3_urls
passes3_end:

section .bss align=16
uts:      resb 390              ; struct utsname
cpus:     resb 128
path:     resb 4608
newid:    resb 32
token:    resb 96
number:   resb 32
me:       resb 128
me_len:   resq 1
out_fd:   resq 1
out_len:  resq 1
rows:     resq 1                ; written in the current array

section .text

; superadmin() -> 1 | 0 with the error replied, as upstream's two middlewares
superadmin:
    sub rsp, 8
    call auth_require
    test eax, eax
    jz .out
    mov edi, 3000
    cmp qword [user + USER.role], ROLE_ADMIN
    jb .refuse
    mov edi, 3015
    cmp qword [user + USER.role], ROLE_SUPERADMIN
    jne .refuse
    mov eax, 1
    jmp .out
.refuse:
    call api_error
    xor eax, eax
.out:
    add rsp, 8
    ret

; emit(ptr, len) -> 0 | -errno: append to the export file
emit:
    add [out_len], rsi
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, [out_fd]
    jmp write_all

%macro EMIT 1+
    STRING rdi, esi, %1
    call emit
    test rax, rax
    jnz .io
%endmacro

; query_flag(name, len) -> rax = -1 absent, 0 false, 1 true, -2 neither
query_flag:
    sub rsp, 8
    call query_get
    add rsp, 8
    test rax, rax
    jz .absent
    push rax
    push rdx
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    pop rdx
    pop rdi
    test eax, eax
    jnz .true
    sub rsp, 8
    mov rsi, rdx
    lea rdx, [v_false]
    mov ecx, v_false_len
    call mem_eq
    add rsp, 8
    test eax, eax
    jnz .false
    mov rax, -2
    ret
.true:
    mov eax, 1
    ret
.false:
    xor eax, eax
    ret
.absent:
    mov rax, -1
    ret

; request_head() -> the start of the export, up to the settings, as an SB
; Everything here comes from the process, not the database.
request_head:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call env_all
    mov r12, rax                    ; envp
    mov r13d, 16384
    test r12, r12
    jz .sized
    mov r14, r12
.size:
    mov rdi, [r14]
    test rdi, rdi
    jz .sized
    call cstr_len
    imul rax, rax, 6
    lea r13, [r13 + rax + 16]
    add r14, 8
    jmp .size
.sized:
    mov rdi, r13
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"versions":{"export":"4","node":"x86-64","zipline":"4.8.5"},"request":{"date":"`
    call time_now
    mov rsi, rax
    mov rdi, rbx
    call time_fmt_iso
    SBL `Z","env":{`
    xor r15d, r15d                  ; members written
    test r12, r12
    jz .env_done
.env:
    mov r14, [r12]
    test r14, r14
    jz .env_done
    add r12, 8
    mov rdi, r14
    call cstr_len
    mov r13, rax
    mov rdi, r14
    mov rsi, rax
    mov edx, '='
    call find_byte                  ; -> rax = its index | -1
    cmp rax, r13
    jae .env
    mov r13, rax
    mov rdi, rbx
    test r15, r15
    jz .first
    SBL ","
.first:
    inc r15
    SBL `"`
    mov rsi, r14
    mov rdx, r13
    call json_escape
    SBL `":"`
    lea r14, [r14 + r13 + 1]
    push rdi
    mov rdi, r14
    call cstr_len
    pop rdi
    mov rsi, r14
    mov rdx, rax
    call json_escape
    SBL `"`
    jmp .env
.env_done:
    mov rdi, rbx
    SBL `},"user":"`
    SBM [user + USER.id], [user + USER.id_len]
    SBL ":"
    mov rsi, [user + USER.name]
    mov rdx, [user + USER.name_len]
    call json_escape
    SBL `","os":{"arch":"x64","platform":"linux","cpus":`
    xor edi, edi
    mov esi, 128
    lea rdx, [cpus]
    SYSCALL 204                     ; sched_getaffinity
    xor ecx, ecx
    xor edx, edx
.cpu:
    popcnt rax, [cpus + rcx * 8]
    add rdx, rax
    inc ecx
    cmp ecx, 16
    jb .cpu
    mov rsi, rdx
    mov rdi, rbx
    call sb_put_u64
    SBL `,"hostname":"`
    lea rdi, [uts]
    SYSCALL 63                      ; uname
    lea rdi, [uts + 65]             ; nodename
    call cstr_len
    mov rdi, rbx
    lea rsi, [uts + 65]
    mov rdx, rax
    call json_escape
    SBL `","release":"`
    lea rdi, [uts + 130]
    call cstr_len
    mov rdi, rbx
    lea rsi, [uts + 130]
    mov rdx, rax
    call json_escape
    SBL `"}},"data":{"settings":`
    mov rax, rbx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; export_rows() -> 0 | -errno: what the cursor gives, comma separated
export_rows:
    push rbx
    push r12
    push r13
    mov qword [rows], 0
.batch:
    call db_arena_ready
    DBCALL db_exec, sql_fetch, 0
    test rax, rax
    jnz .out
    mov rbx, [db_q + PGQ.first]
.row:
    test rbx, rbx
    jz .fetched
    cmp qword [rows], 0
    je .first
    STRING rdi, esi, ","
    call emit
    test rax, rax
    jnz .out
.first:
    inc qword [rows]
    mov rdi, [rbx + ROW_CELLS]
    mov rsi, [rbx + ROW_CELLS + 8]
    call emit
    test rax, rax
    jnz .out
    mov rbx, [rbx + ROW_NEXT]
    jmp .row
.fetched:
    cmp qword [db_q + PGQ.nrows], FETCH_ROWS
    jae .batch
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; open_unnamed() -> rax = a new file in the temporary directory that only this
; descriptor reaches | -errno
open_unnamed:
    push rbx
    cmp qword [st_temp_dir + 8], 4096
    ja .too_long
    lea rdi, [path]
    mov rsi, [st_temp_dir]
    mov rdx, [st_temp_dir + 8]
    call mem_copy
    mov rdi, rax
    lea rsi, [export_prefix]
    mov edx, export_prefix_len
    call mem_copy
    mov rbx, rax
    mov rdi, rax
    call make_cuid
    mov byte [rbx + 24], 0
    mov edi, AT_FDCWD
    lea rsi, [path]
    mov edx, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o600
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
    mov edi, AT_FDCWD
    lea rsi, [path]
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov rax, rbx
    jmp .out
.too_long:
    mov rax, -EINVAL
.out:
    pop rbx
    ret

; GET /api/server/export
FUNC api_server_export
    push rbx
    push r12
    push r13
    push r14
    push r15
    call superadmin
    test eax, eax
    jz .out
    lea rdi, [q_nometrics]
    mov esi, q_nometrics_len
    call query_flag
    cmp rax, -2
    je .invalid
    mov r13, rax                    ; -1: with the metrics
    lea rdi, [q_counts]
    mov esi, q_counts_len
    call query_flag
    cmp rax, -2
    je .invalid
    cmp rax, 1
    jne .full
    DBCALL db_text, sql_counts, 0
    test rax, rax
    jle .internal
    mov edi, 200
    mov rsi, rax
    call reply_json_db
    jmp .out

.full:
    call request_head
    mov r12, rax
    cmp qword [r12 + SB.overflow], 0
    jne .internal
    call open_unnamed
    test rax, rax
    js .internal
    mov [out_fd], rax
    mov qword [out_len], 0
    mov rdi, [r12 + SB.ptr]
    mov rsi, [r12 + SB.len]
    call emit
    test rax, rax
    jnz .io
    lea rdi, [sql_begin_read]
    mov esi, sql_begin_read_len
    call db_script
    test rax, rax
    jnz .io
    DBCALL db_text, sql_settings, 0
    test rax, rax
    js .rollback
    jz .no_settings
    mov rdi, rax
    mov rsi, rdx
    call emit
    test rax, rax
    jnz .rollback

    lea rbx, [sections]
.section:
    lea rax, [sections_end]
    cmp rbx, rax
    jae .sections_done
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    call emit
    test rax, rax
    jnz .rollback
    lea rax, [metrics_section]
    cmp rbx, rax
    jne .declare
    cmp r13, -1
    jne .closed
.declare:
    mov rdi, [rbx + 16]
    mov rsi, [rbx + 24]
    xor edx, edx
    call db_exec
    test rax, rax
    jnz .rollback
    call export_rows
    test rax, rax
    jnz .rollback
    DBCALL db_exec, sql_close, 0
    test rax, rax
    jnz .rollback
.closed:
    STRING rdi, esi, "]"
    call emit
    test rax, rax
    jnz .rollback
    add rbx, SECTION_size
    jmp .section
.sections_done:
    lea rdi, [sql_commit]
    mov esi, sql_commit_len
    call db_script
    EMIT "}}"

    ; the file is the reply
    mov edi, 200
    lea rsi, [type_json_c]
    mov edx, type_json_c_len
    xor ecx, ecx
    xor r8d, r8d
    call reply
    mov rax, [out_fd]
    mov [response + RES.file_fd], rax
    mov qword [response + RES.file_off], 0
    mov rax, [out_len]
    mov [response + RES.file_len], rax
    mov edi, 128
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "attachment; filename=zipline4_export_"
    call time_now_ms
    mov rsi, rax
    mov rdi, rbx
    call sb_put_u64
    SBL ".json"
    lea rdi, [h_disposition]
    mov esi, h_disposition_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call res_header
    jmp .out

.no_settings:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
    mov edi, [out_fd]
    SYSCALL SYS_close
    mov edi, 1023
    call api_error
    jmp .out
.rollback:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
.io:
    mov edi, [out_fd]
    SYSCALL SYS_close
.internal:
    call api_internal
    jmp .out
.invalid:
    mov edi, 1000
    call api_error
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- imports ---

; read_import() -> rax = the body in its own mapping, rdx = its length, rcx = the
; mapping's size | rax = 0 with the error replied
read_import:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [mime_json]
    mov esi, mime_json_len
    call content_type_is
    test eax, eax
    jnz .json
    mov edi, 415
    STRING rsi, edx, "Unsupported Media Type"
    cmp qword [body_left], 0
    jne .plain
    mov edi, 1000
    call api_error
    jmp .none
.json:
    mov r12, [body_left]
    mov edi, 400
    STRING rsi, edx, "Body cannot be empty when content-type is set to 'application/json'"
    test r12, r12
    jz .plain
    mov edi, 413
    STRING rsi, edx, "Request body is too large"
    cmp r12, IMPORT_MAX
    ja .plain
    lea r14, [r12 + 1]
    xor edi, edi
    mov rsi, r14
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .internal
    mov rbx, rax
    xor r13d, r13d
.read:
    cmp r13, r12
    jae .done
    lea rdi, [rbx + r13]
    mov rsi, r12
    sub rsi, r13
    call body_read
    test rax, rax
    jle .failed
    add r13, rax
    jmp .read
.done:
    mov rax, rbx
    mov rdx, r12
    mov rcx, r14
    jmp .out
.failed:
    mov rdi, rbx
    mov rsi, r14
    SYSCALL SYS_munmap
    mov edi, 400
    STRING rsi, edx, "Bad Request"
.plain:
    call plain_error
    jmp .none
.internal:
    call api_internal
.none:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; bool_text(flag) -> rax, rcx: "true" or "false"
bool_text:
    test rdi, rdi
    jz .no
    lea rax, [v_true]
    mov ecx, v_true_len
    ret
.no:
    lea rax, [v_false]
    mov ecx, v_false_len
    ret

; run_import(check, check_len, passes, passes_end) -> the reply is made, except
; for the final statement: eax = 1 when every record was handled
run_import:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r14, rdi                    ; the shape check
    mov r15, rsi
    mov r12, rdx                    ; the passes
    mov r13, rcx
    ; the signed-in user points into the result arena, which is reused
    mov rdx, [user + USER.id_len]
    cmp rdx, 128
    ja .internal
    mov [me_len], rdx
    lea rdi, [me]
    mov rsi, [user + USER.id]
    call mem_copy

    call read_import
    test rax, rax
    jz .out
    mov rbx, rax
    mov rbp, rcx
    mov [rsp], rdx
    lea rdi, [sql_prepare]
    mov esi, sql_prepare_len
    call db_script
    test rax, rax
    jnz .unmap_failed
    mov rax, [rsp]
    DBP 0, rbx, rax
    DBCALL db_exec, sql_load, 1
    mov [rsp], rax
    mov rdi, rbx
    mov rsi, rbp
    SYSCALL SYS_munmap
    cmp qword [rsp], 0
    je .loaded
    ; "22...": the text is not JSON this database takes
    cmp word [db_conn + PG.code], '22'
    jne .internal
    mov edi, 400
    STRING rsi, edx, "Body is not valid JSON but content-type is set to 'application/json'"
    call plain_error
    jmp .dropped
.loaded:
    mov rdi, r14
    mov rsi, r15
    xor edx, edx
    call db_exec
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 0
    je .shaped
    mov edi, 1000
    call api_error
    jmp .dropped
.shaped:
    lea rax, [me]
    mov [db_params], rax
    mov rax, [me_len]
    mov [db_params + 8], rax
    xor edi, edi
    cmp qword [st_files_route + 8], 1
    jne .shared
    cmp qword [st_urls_route + 8], 1
    sete dil
.shared:
    call bool_text
    mov [db_params + 16], rax
    mov [db_params + 24], rcx
    xor edi, edi
    cmp qword [st_extensionless], 0
    setne dil
    call bool_text
    mov [db_params + 32], rax
    mov [db_params + 40], rcx
    DBCALL db_exec, sql_context, 3
    test rax, rax
    jnz .internal

.pass:
    cmp r12, r13
    jae .done
    lea rdi, [sql_truncate]
    mov esi, sql_truncate_len
    call db_script
    test rax, rax
    jnz .internal
    mov rdi, [r12]
    mov rsi, [r12 + 8]
    xor edx, edx
    call db_exec
    test rax, rax
    jnz .internal
    mov rbp, [db_q + PGQ.affected]
    mov ebx, 1
.record:
    cmp rbx, rbp
    ja .next_pass
    call db_arena_ready
    lea rdi, [number]
    mov rsi, rbx
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    mov [db_params + 8], rax
    lea rax, [number]
    mov [db_params], rax
    lea rdi, [newid]
    call make_cuid
    lea rax, [newid]
    mov [db_params + 16], rax
    mov qword [db_params + 24], 24
    lea rdi, [token]
    call token_create
    test rax, rax
    js .internal
    mov [db_params + 40], rax
    lea rax, [token]
    mov [db_params + 32], rax
    mov rdi, [r12 + 16]
    mov rsi, [r12 + 24]
    mov edx, 3
    call db_exec
    test rax, rax
    jnz .internal
    inc rbx
    jmp .record
.next_pass:
    add r12, PASS_size
    jmp .pass
.done:
    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_import]
    mov esi, msg_import_len
    call log_msg
    call log_end
    mov eax, 1
    jmp .out
.unmap_failed:
    mov rdi, rbx
    mov rsi, rbp
    SYSCALL SYS_munmap
.internal:
    call api_internal
.dropped:
    lea rdi, [sql_drop]
    mov esi, sql_drop_len
    call db_script
    xor eax, eax
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; IMPORT handler, route number, version
%macro IMPORT 3
FUNC %1
    push rbx
    call superadmin
    test eax, eax
    jz %%out
    RATE %2, 5, 1, 1, %%out
    lea rdi, [sql_check%3]
    mov esi, sql_check%3_len
    lea rdx, [passes%3]
    lea rcx, [passes%3_end]
    call run_import
    test eax, eax
    jz %%out
    DBCALL db_text, sql_result%3, 0
    test rax, rax
    jle %%failed
    mov edi, 200
    mov rsi, rax
    call reply_json_db
    jmp %%drop
%%failed:
    call api_internal
%%drop:
    lea rdi, [sql_drop]
    mov esi, sql_drop_len
    call db_script
%%out:
    pop rbx
    ret
%endmacro

; POST /api/server/import/v4 and v3
IMPORT api_server_import4, 15, 4
IMPORT api_server_import3, 16, 3
