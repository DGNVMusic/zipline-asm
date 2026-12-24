; The dashboard pages for folders, tags, file requests, statistics, users,
; invites, the server and the rest, as data. A page names the API routes it
; reads; one statement turns their replies into what its template shows. A form
; names an action: one statement turns its fields into a request body, which the
; API route of the same job takes, so that the rules exist once.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "db.inc"
%include "app.inc"

extern request, response, req_arena, req_query, req_query_len, body_override
extern user, ralloc, sb_new, sb_put, sb_putc, sb_put_u64, json_escape, pct_decode, pct_encode
extern mem_eq, mem_copy, db_exec, db_text, db_q, db_params
extern page_start, page_user, form_post, field, data_begin, splice, page_send, redirect
extern call_api, form, message, api_body, page, signed, st_file_requests_route
extern api_folders_list, api_folders_create, api_folder_get, api_folder_put, api_folder_patch
extern api_folder_delete, api_tags_list, api_tags_create, api_tag_patch, api_tag_delete
extern api_requests_list, api_requests_create, api_requests_patch, api_requests_delete
extern api_instance_stats, api_users_list, api_users_create, api_user_one, api_user_edit
extern api_user_remove, api_invites_list, api_invites_create, api_invite_delete
extern api_invite_web, api_register, api_server_public, api_settings_get, api_settings_patch
extern api_server_status, api_zeros_list, api_zeros_clear, api_clear_temp, api_requery_size
extern api_public_folder, api_user_get, api_user_patch, api_export_list, api_export_create
extern api_export_delete, api_incomplete_list, api_incomplete_delete, api_files_list
extern api_file_get, api_file_patch, api_files_bulk_patch

%define DATA_MAX (6 << 20)

%define P_USER   0
%define P_ADMIN  1
%define P_SUPER  2
%define P_PUBLIC 16

; a source's query
%define Q_FIXED  0              ; as written
%define Q_PAGE   1              ; the page's own, or as written when it has none
%define Q_PARAM  2              ; as written, then the path parameter

; what follows an action that worked
%define THEN_HERE    0          ; back to the page
%define THEN_SHOW    1          ; the page again, with the reply in "result"
%define THEN_UP      2          ; to the list above the page
%define THEN_HOME    3          ; to the dashboard

struc PAGE
    .tpl     resq 2
    .nav     resq 2
    .flags   resq 1
    .sources resq 1
    .shape   resq 2
    .actions resq 1
endstruc
struc SOURCE
    .name    resq 2
    .handler resq 1
    .kind    resq 1
    .query   resq 2
    .param   resq 1             ; 1: the handler gets the path parameter
endstruc
struc ACTION
    .name    resq 2
    .handler resq 1
    .sql     resq 2
    .then    resq 1
    .pad     resq 1
endstruc

; DASH handler, template, nav, flags, sources, shape, actions
%macro DASH 7
section .rodata
%%t: db %2
%%tl equ $ - %%t
%%n: db %3
%%nl equ $ - %%n
section .data
align 8
%%desc:
    dq %%t, %%tl, %%n, %%nl, %4, %5, %6, %6 %+ _len, %7
section .text
global %1
%1:
    lea rdx, [%%desc]
    jmp dash_page
section .data
%endmacro

; SOURCE name, handler, kind, query, takes the parameter
%macro READ 3-5 "", 0
section .rodata
%%n: db %1
%%nl equ $ - %%n
%%q: db %4
%%ql equ $ - %%q
section .data
    dq %%n, %%nl, %2, %3, %%q, %%ql, %5
%endmacro
%macro END_LIST 0
    dq 0, 0, 0, 0, 0, 0, 0
%endmacro
; DO name, handler, then, sql
%macro DO 4
section .rodata
%%n: db %1
%%nl equ $ - %%n
section .data
    dq %%n, %%nl, %2, %4, %4 %+ _len, %3, 0
%endmacro

; ------------------------------------------------------------- statements ---

; an action's: f holds the form's fields in order, "_p" the path parameter.
; It returns the body, the parameter and the query of the call.
%define FIELDS `WITH f AS (SELECT p->>0 AS n, p->>1 AS v, i FROM jsonb_array_elements($1::jsonb) `, \
    `WITH ORDINALITY t(p, i)) SELECT `
%define F(k) `(SELECT v FROM f WHERE n = '`, k, `' ORDER BY i LIMIT 1)`
%define FILLED(k) `NULLIF(`, F(k), `, '')`
%define ON(k) `EXISTS (SELECT 1 FROM f WHERE n = '`, k, `')`
%define ALL_(k) `COALESCE((SELECT jsonb_agg(v ORDER BY i) FROM f WHERE n = '`, k, `' AND v <> ''), '[]')`
; a number as typed: null when empty, and left as text for the API to refuse
%define NUMV(k) `CASE WHEN `, F(k), ` ~ '^[0-9]{1,15}$' THEN to_jsonb((`, F(k), `)::bigint) `, \
    `WHEN COALESCE(`, F(k), `, '') = '' THEN 'null'::jsonb ELSE to_jsonb(`, F(k), `) END`
%define MB(k) `CASE WHEN `, F(k), ` ~ '^[0-9]{1,9}([.][0-9]+)?$' THEN to_jsonb(round((`, F(k), \
    `)::numeric * 1048576)) WHEN COALESCE(`, F(k), `, '') = '' THEN 'null'::jsonb ELSE to_jsonb(`, F(k), `) END`
%define HERE_PARAM F("_p"), `, ''`
%define ID_PARAM F("id"), `, ''`

SQL a_none, FIELDS, `'{}'::text, `, HERE_PARAM
SQL a_by_id, FIELDS, `'{}'::text, `, ID_PARAM

SQL a_folder_create, FIELDS, `(`, `jsonb_strip_nulls(jsonb_build_object('name', `, F("name"), \
    `, 'parentId', `, FILLED("parentId"), `)) || jsonb_build_object('isPublic', `, ON("isPublic"), `)`, `)::text, `, `'', ''`
SQL a_folder_drop, FIELDS, `(`, `jsonb_build_object('delete', 'folder', 'childrenAction', 'root')`, `)::text, `, ID_PARAM
SQL a_folder_save, FIELDS, `(`, `jsonb_build_object('name', `, F("name"), `, 'isPublic', `, \
    ON("isPublic"), `, 'parentId', `, FILLED("parentId"), `)`, `)::text, `, HERE_PARAM
SQL a_folder_add, FIELDS, `(`, `jsonb_build_object('id', `, F("file"), `)`, `)::text, `, HERE_PARAM
SQL a_folder_remove, FIELDS, `(`, `jsonb_build_object('delete', 'file', 'id', `, F("id"), `)`, `)::text, `, HERE_PARAM
SQL a_folder_delete, FIELDS, `(`, `jsonb_strip_nulls(jsonb_build_object('delete', 'folder', `, \
    `'childrenAction', `, F("childrenAction"), `, 'targetFolderId', `, FILLED("targetFolderId"), `))`, `)::text, `, HERE_PARAM

SQL a_tag_create, FIELDS, `(`, `jsonb_build_object('name', `, F("name"), `, 'color', `, F("color"), `)`, `)::text, `, `'', ''`
SQL a_tag_save, FIELDS, `(`, `jsonb_build_object('name', `, F("name"), `, 'color', `, F("color"), `)`, `)::text, `, ID_PARAM

; what both forms of a file request send
%define REQUEST_BODY `jsonb_build_object('name', `, F("name"), `, 'vanity', `, F("vanity"), \
    `, 'description', `, F("description"), `, 'folderId', `, FILLED("folderId"), \
    `, 'maxFiles', `, NUMV("maxFiles"), `, 'maxBytes', `, MB("maxBytes"), `, 'closeAtBytes', `, \
    MB("closeAtBytes"), `, 'expiresAt', `, FILLED("expiresAt"), ` || ':00Z', 'allowedTypes', `, \
    `CASE WHEN COALESCE(`, F("allowedTypes"), `, '') = '' THEN '[]'::jsonb ELSE `, \
    `jsonb_build_array(`, F("allowedTypes"), `) END, 'tagIds', `, ALL_("tag"), \
    `, 'showReceivedFiles', `, ON("showReceivedFiles"), `, 'allowUploaderInfo', `, \
    ON("allowUploaderInfo"), `, 'allowUploadOptions', `, ON("allowUploadOptions"), \
    `, 'enabled', `, ON("enabled"), `)`
SQL a_request_create, FIELDS, `(`, REQUEST_BODY, ` || jsonb_strip_nulls(jsonb_build_object('password', `, \
    FILLED("password"), `))`, `)::text, `, `'', ''`
SQL a_request_save, FIELDS, `(`, REQUEST_BODY, ` || CASE WHEN `, ON("removePassword"), \
    ` THEN '{"password":null}'::jsonb ELSE jsonb_strip_nulls(jsonb_build_object('password', `, \
    FILLED("password"), `)) END`, `)::text, `, HERE_PARAM
SQL a_request_pause, FIELDS, `'{"enabled":false}'::text, `, ID_PARAM
SQL a_request_resume, FIELDS, `'{"enabled":true}'::text, `, ID_PARAM

SQL a_user_create, FIELDS, `(`, `jsonb_build_object('username', `, F("username"), `, 'password', `, \
    F("password"), `, 'role', `, F("role"), `)`, `)::text, `, `'', ''`
SQL a_user_save, FIELDS, `(`, `jsonb_strip_nulls(jsonb_build_object('username', `, FILLED("username"), \
    `, 'password', `, FILLED("password"), `, 'role', `, FILLED("role"), `))`, `)::text, `, HERE_PARAM
SQL a_user_quota, FIELDS, `(`, `jsonb_build_object('quota', jsonb_build_object('filesType', `, \
    F("filesType"), `, 'maxUrls', `, NUMV("maxUrls"), `) || CASE `, F("filesType"), \
    ` WHEN 'BY_FILES' THEN jsonb_build_object('maxFiles', `, NUMV("maxFiles"), `) `, \
    `WHEN 'BY_BYTES' THEN jsonb_build_object('maxBytes', `, FILLED("maxBytes"), `) ELSE '{}' END)`, `)::text, `, HERE_PARAM
SQL a_user_delete, FIELDS, `(`, `jsonb_build_object('delete', `, ON("delete"), `)`, `)::text, `, HERE_PARAM

SQL a_invite_create, FIELDS, `(`, `jsonb_build_object('expiresAt', `, F("expiresAt"), `) || `, \
    `jsonb_strip_nulls(jsonb_build_object('maxUses', `, NUMV("maxUses"), `))`, `)::text, `, `'', ''`

; a setting is sent when its field differs from what it was: "s." the value,
; "o." the old one, "t." its kind. No body: nothing differs, nothing to do.
SQL a_settings, FIELDS, `(SELECT jsonb_object_agg(s.k, CASE `, \
    `WHEN s.v = '' AND s.t <> 'a' THEN 'null'::jsonb `, \
    `WHEN s.t = 'b' THEN to_jsonb(s.v = 'true') `, \
    `WHEN s.t = 'n' AND s.v ~ '^[0-9]{1,15}$' THEN to_jsonb(s.v::bigint) `, \
    `WHEN s.t = 'a' THEN COALESCE((SELECT jsonb_agg(btrim(x)) FROM unnest(string_to_array(s.v, ',')) x `, \
    `WHERE btrim(x) <> ''), '[]') `, \
    `WHEN s.t = 'j' AND pg_input_is_valid(s.v, 'jsonb') THEN s.v::jsonb ELSE to_jsonb(s.v) END) `, \
    `FROM (SELECT substr(f.n, 3) AS k, replace(f.v, chr(13), '') AS v, `, \
    `(SELECT y.v FROM f y WHERE y.n = 't.' || substr(f.n, 3) LIMIT 1) AS t, `, \
    `replace((SELECT y.v FROM f y WHERE y.n = 'o.' || substr(f.n, 3) LIMIT 1), chr(13), '') AS o `, \
    `FROM f WHERE f.n LIKE 's.%') s WHERE s.v IS DISTINCT FROM s.o)::text, '', ''`

SQL a_requery, FIELDS, `(`, `jsonb_build_object('forceDelete', `, ON("forceDelete"), \
    `, 'forceUpdate', `, ON("forceUpdate"), `)`, `)::text, `, `'', ''`

SQL a_view, FIELDS, `(`, `jsonb_build_object('view', jsonb_build_object('enabled', `, ON("enabled"), \
    `, 'embed', `, ON("embed"), `, 'embedMediaOnly', `, ON("embedMediaOnly"), \
    `, 'disableTextFiles', `, ON("disableTextFiles"), `, 'showMimetype', `, ON("showMimetype"), \
    `, 'showTags', `, ON("showTags"), `, 'showFolder', `, ON("showFolder"), `, 'align', `, F("align"), \
    `, 'content', replace(`, F("content"), `, chr(13), ''), 'embedTitle', `, F("embedTitle"), `, 'embedDescription', `, \
    F("embedDescription"), `, 'embedSiteName', `, F("embedSiteName"), `, 'embedColor', `, F("embedColor"), `))`, `)::text, `, `'', ''`
SQL a_links, FIELDS, `(`, `jsonb_build_object('quickLinks', `, ALL_("link"), `)`, `)::text, `, `'', ''`
SQL a_avatar, FIELDS, `(`, `jsonb_build_object('avatar', `, F("avatar"), `)`, `)::text, `, `'', ''`
SQL a_no_avatar, FIELDS, `'{"avatar":""}'::text, '', ''`

SQL a_export_delete, FIELDS, `'{}'::text, '', 'id=' || `, F("id")
SQL a_pending_drop, FIELDS, `(`, `jsonb_build_object('id', jsonb_build_array(`, F("id"), `))`, `)::text, `, `'', ''`
SQL a_pending_done, FIELDS, `'{"completed":true}'::text, '', ''`

SQL a_move, FIELDS, `(`, `jsonb_build_object('files', jsonb_build_array(`, F("_p"), `), 'folder', `, F("folderId"), `)`, `)::text, `, `'', ''`
SQL a_unfile, FIELDS, `(`, `jsonb_build_object('delete', 'file', 'id', `, F("_p"), `)`, `)::text, `, F("current"), `, ''`
SQL a_tagging, FIELDS, `(`, `jsonb_build_object('tags', `, ALL_("tag"), `)`, `)::text, `, HERE_PARAM

SQL a_register, FIELDS, `(`, `jsonb_strip_nulls(jsonb_build_object('username', `, F("username"), \
    `, 'password', `, F("password"), `, 'code', `, FILLED("code"), `))`, `)::text, `, `'', ''`

; a page's: d holds "p", "me", "q" (its query), "fr", "result" and its sources
%define SHAPE `WITH w AS (SELECT $1::jsonb AS d) SELECT (d || jsonb_build_object(`
%define END_SHAPE `))::text FROM w`
%define QUERY_OF(k) `(SELECT x->>1 FROM jsonb_array_elements(d->'q') x WHERE x->>0 = '`, k, `' LIMIT 1)`
; the elements of a list, each with more members
%define EACH_OF(list) `COALESCE((SELECT jsonb_agg(e || jsonb_build_object(`
%define END_EACH_OF(list) `) ORDER BY i) FROM jsonb_array_elements(CASE jsonb_typeof(`, list, \
    `) WHEN 'array' THEN `, list, ` ELSE '[]' END) WITH ORDINALITY y(e, i)), '[]')`
%define ARRAY_OF(x) `CASE jsonb_typeof(`, x, `) WHEN 'array' THEN `, x, ` ELSE '[]'::jsonb END`
%define MARK(chosen+) `CASE WHEN `, chosen, ` THEN true END`

SQL s_plain, `SELECT $1::jsonb::text`

SQL s_folders, SHAPE, `'list', `, EACH_OF(x), \
    `'parentName', e->'parent'->>'name', 'fileCount', jsonb_array_length(`, ARRAY_OF(`e->'files'`), `)`, \
    END_EACH_OF(`d->'folders'`), END_SHAPE

SQL s_folder, SHAPE, \
    `'parents', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', e->>'id', 'name', e->>'name', `, \
    `'selected', `, MARK(`e->>'id' = d->'folder'->>'parentId'`), `) ORDER BY e->>'name') `, \
    `FROM jsonb_array_elements(`, ARRAY_OF(`d->'all'`), `) e WHERE e->>'id' <> d->>'p'), '[]'), `, \
    `'addable', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', e->>'id', 'name', e->>'name')) `, \
    `FROM jsonb_array_elements(`, ARRAY_OF(`d->'recent'->'page'`), `) e `, \
    `WHERE e->>'folderId' IS DISTINCT FROM d->>'p'), '[]')`, END_SHAPE

SQL s_tags, SHAPE, `'list', `, EACH_OF(x), `'count', jsonb_array_length(`, ARRAY_OF(`e->'files'`), `)`, \
    END_EACH_OF(`d->'tags'`), END_SHAPE

; a file request with what the templates show
%define REQUEST_EXTRAS `'link', (d->>'fr') || '/' || COALESCE(NULLIF(e->>'vanity', ''), e->>'id'), `, \
    `'maxMB', round((e->>'maxBytes')::numeric / 1048576, 2), `, \
    `'closeMB', round((e->>'closeAtBytes')::numeric / 1048576, 2), `, \
    `'expires', left(e->>'expiresAt', 16), `, \
    `'types', array_to_string(ARRAY(SELECT jsonb_array_elements_text(`, ARRAY_OF(`e->'allowedTypes'`), `)), ', ')`
%define FOLDER_OPTIONS(current) `'folderOptions', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, \
    `'id', o->>'id', 'name', o->>'name', 'selected', `, MARK({`o->>'id' = `, current}), `) ORDER BY o->>'name') `, \
    `FROM jsonb_array_elements(`, ARRAY_OF(`d->'folders'`), `) o), '[]')`
%define TAG_OPTIONS(chosen) `'tagOptions', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, \
    `'id', t->>'id', 'name', t->>'name', 'checked', `, MARK(chosen), `)) `, \
    `FROM jsonb_array_elements(`, ARRAY_OF(`d->'tags'`), `) t), '[]')`

SQL s_requests, SHAPE, `'list', `, EACH_OF(x), REQUEST_EXTRAS, END_EACH_OF(`d->'requests'`), `, `, \
    FOLDER_OPTIONS(`''`), `, `, TAG_OPTIONS(`false`), END_SHAPE

%define THE_REQUEST `(SELECT e FROM jsonb_array_elements(`, ARRAY_OF(`d->'requests'`), \
    `) e WHERE e->>'id' = d->>'p' LIMIT 1)`
SQL s_request, SHAPE, \
    `'request', (SELECT e || jsonb_build_object(`, REQUEST_EXTRAS, `) FROM (SELECT `, THE_REQUEST, ` AS e) r `, \
    `WHERE e IS NOT NULL), `, \
    FOLDER_OPTIONS({THE_REQUEST, `->>'folderId'`}), `, `, \
    TAG_OPTIONS({`COALESCE(`, THE_REQUEST, `->'tagIds' ? (t->>'id'), false)`}), END_SHAPE

; the charts: one line per series over the points, oldest first, in 600 by 140
SQL s_metrics, `WITH w AS (SELECT $1::jsonb AS d), `, \
    `pt AS (SELECT extract(epoch FROM (x->>'createdAt')::timestamptz) AS at, x FROM w, `, \
    `jsonb_array_elements(CASE jsonb_typeof(d->'stats'->'points') WHEN 'array' THEN d->'stats'->'points' `, \
    `ELSE '[]' END) x), `, \
    `span AS (SELECT min(at) AS first, GREATEST(max(at) - min(at), 1) AS wide FROM pt), `, \
    `s(ord, title, key, size) AS (VALUES (1, 'Files', 'files', false), (2, 'URLs', 'urls', false), `, \
    `(3, 'Users', 'users', false), (4, 'Storage used', 'storage', true), (5, 'File views', 'fileViews', false), `, \
    `(6, 'URL views', 'urlViews', false)), `, \
    `c AS (SELECT s.ord, s.title, s.size, COALESCE(max((pt.x->>s.key)::numeric), 0) AS top, `, \
    `(array_agg((pt.x->>s.key)::numeric ORDER BY pt.at DESC))[1] AS last FROM s, pt GROUP BY 1, 2, 3), `, \
    `l AS (SELECT s.ord, string_agg(round((pt.at - span.first) * 600 / span.wide) || ',' || `, \
    `round(145 - (pt.x->>s.key)::numeric * 140 / GREATEST(c.top, 1), 1), ' ' ORDER BY pt.at) AS points, `, \
    `count(*) AS n FROM s JOIN c USING (ord), pt, span GROUP BY s.ord) `, \
    `SELECT (d || jsonb_build_object('charts', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, \
    `'title', c.title, 'size', `, MARK(`c.size`), `, 'top', c.top, 'last', c.last, `, \
    `'points', CASE WHEN l.n = 1 THEN '0,' || split_part(l.points, ',', 2) || ' 600,' || `, \
    `split_part(l.points, ',', 2) ELSE l.points END) ORDER BY c.ord) FROM c JOIN l USING (ord)), '[]'), `, \
    `'from', `, QUERY_OF("from"), `, 'to', `, QUERY_OF("to"), `, 'all', `, \
    MARK({QUERY_OF("all"), ` = 'true'`}), `, 'types', COALESCE((SELECT jsonb_agg(t || jsonb_build_object(`, \
    `'share', round((t->>'sum')::numeric * 100 / GREATEST((SELECT max((y->>'sum')::numeric) `, \
    `FROM jsonb_array_elements(d->'stats'->'latest'->'data'->'types') y), 1))) `, \
    `ORDER BY (t->>'sum')::numeric DESC) FROM jsonb_array_elements(CASE jsonb_typeof(`, \
    `d->'stats'->'latest'->'data'->'types') WHEN 'array' THEN d->'stats'->'latest'->'data'->'types' `, \
    `ELSE '[]' END) t), '[]')))::text FROM w`

%define ROLES_FOR(current) `'roles', (SELECT jsonb_agg(jsonb_build_object('id', r, 'selected', `, \
    MARK({`r = `, current}), `) ORDER BY n) FROM (VALUES (1, 'USER'), (2, 'ADMIN'), (3, 'SUPERADMIN')) v(n, r) `, \
    `WHERE r <> 'SUPERADMIN' OR d->'me'->>'role' = 'SUPERADMIN')`

SQL s_users, SHAPE, ROLES_FOR(`'USER'`), END_SHAPE

%define QUOTA `d->'user'->'quota'`
SQL s_user, SHAPE, ROLES_FOR(`d->'user'->>'role'`), `, `, \
    `'byBytes', `, MARK({QUOTA, `->>'filesQuota' = 'BY_BYTES' AND `, QUOTA, `->>'maxBytes' IS NOT NULL`}), \
    `, 'byFiles', `, MARK({QUOTA, `->>'filesQuota' = 'BY_FILES'`}), END_SHAPE

SQL s_invites, SHAPE, `'list', `, EACH_OF(x), \
    `'link', '/auth/register?code=' || (e->>'code')`, END_EACH_OF(`d->'invites'`), END_SHAPE

; the settings, a form field each, grouped by the start of their names
SQL s_settings, `WITH w AS (SELECT $1::jsonb AS d), `, \
    `s AS (SELECT e.key, e.value, COALESCE(substring(e.key FROM '^(discordOn[A-Z][a-z]+|httpWebhook|`, \
    `featuresThumbnails|featuresMetrics|oauth[A-Z][a-z]+|[a-z]+)'), 'other') AS grp, `, \
    `d->'settings'->'tampered' ? e.key AS locked, `, \
    `CASE WHEN jsonb_typeof(e.value) = 'boolean' THEN 'b' `, \
    `WHEN jsonb_typeof(e.value) = 'number' OR e.key = 'ratelimitWindow' THEN 'n' `, \
    `WHEN e.key = 'websiteExternalLinks' OR e.key LIKE '%Embed' THEN 'j' `, \
    `WHEN jsonb_typeof(e.value) = 'array' THEN 'a' ELSE 's' END AS kind `, \
    `FROM w, jsonb_each(d->'settings'->'settings') e), `, \
    `v AS (SELECT s.*, CASE WHEN s.value = 'null' THEN '' WHEN s.kind = 'a' THEN `, \
    `array_to_string(ARRAY(SELECT jsonb_array_elements_text(s.value)), ', ') `, \
    `WHEN s.kind = 'j' THEN jsonb_pretty(s.value) ELSE s.value #>> '{}' END AS shown FROM s) `, \
    `SELECT (d || jsonb_build_object('groups', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, \
    `'name', g.grp, 'fields', g.fields) ORDER BY g.grp) FROM (SELECT grp, jsonb_agg(jsonb_build_object(`, \
    `'key', key, 'kind', kind, 'value', shown, 'locked', `, MARK(`locked`), `, `, \
    `'bool', `, MARK(`kind = 'b'`), `, 'on', `, MARK(`value = 'true'`), `, `, \
    `'area', `, MARK(`kind = 'j'`), `, 'line', `, MARK(`kind NOT IN ('b', 'j')`), `) ORDER BY key) `, \
    `AS fields FROM v GROUP BY grp) g), '[]')))::text FROM w`

SQL s_actions, SHAPE, `'super', `, MARK(`d->'me'->>'role' = 'SUPERADMIN'`), `, `, \
    `'statusText', jsonb_pretty(d->'status'), 'resultText', jsonb_pretty(d->'result'), `, \
    `'zeroCount', jsonb_array_length(`, ARRAY_OF(`d->'zeros'->'files'`), `)`, END_SHAPE

SQL s_public, SHAPE, `'folder', d->'folder'->'folder', 'files', d->'folder'->'page', `, \
    `'prev', CASE WHEN COALESCE(`, QUERY_OF("page"), `, '1') ~ '^[0-9]{1,6}$' THEN `, \
    `NULLIF(COALESCE(`, QUERY_OF("page"), `, '1')::int - 1, 0) END, `, \
    `'next', CASE WHEN COALESCE(`, QUERY_OF("page"), `, '1') ~ '^[0-9]{1,6}$' AND `, \
    `COALESCE(`, QUERY_OF("page"), `, '1')::int < (d->'folder'->>'pages')::int THEN `, \
    `COALESCE(`, QUERY_OF("page"), `, '1')::int + 1 END`, END_SHAPE

%define VIEW `d->'me_'->'user'->'view'`
%define TICK(k) `'`, k, `', `, MARK({VIEW, `->>'`, k, `' = 'true'`})
%define LINK(n, id, title) `(`, n, `, '`, id, `', '`, title, `')`
SQL s_view, SHAPE, `'view', `, VIEW, `, 'avatar', (SELECT avatar FROM "User" WHERE id = d->'me'->>'id'), `, \
    `'on', jsonb_build_object(`, TICK("enabled"), `, `, TICK("embed"), `, `, TICK("embedMediaOnly"), `, `, \
    TICK("disableTextFiles"), `, `, TICK("showMimetype"), `, `, TICK("showTags"), `, `, \
    TICK("showFolder"), `), `, \
    `'aligns', (SELECT jsonb_agg(jsonb_build_object('id', a, 'selected', `, \
    MARK({`a = COALESCE(`, VIEW, `->>'align', 'left')`}), `) ORDER BY n) `, \
    `FROM (VALUES (1, 'left'), (2, 'center'), (3, 'right')) v(n, a)), `, \
    `'links', (SELECT jsonb_agg(jsonb_build_object('id', id, 'title', title, 'checked', `, \
    MARK({`COALESCE(d->'me_'->'user'->'quickLinks' ? id, false)`}), `) ORDER BY n) FROM (VALUES `, \
    LINK("1", "uploadFile", "Upload file"), `, `, LINK("2", "uploadText", "Upload text"), `, `, \
    LINK("3", "files", "Files"), `, `, LINK("4", "folders", "Folders"), `, `, LINK("5", "urls", "URLs"), `, `, \
    LINK("6", "metrics", "Metrics"), `, `, LINK("7", "settings", "Settings"), `, `, \
    LINK("8", "administrator", "Administrator"), `, `, LINK("9", "users", "Users"), `, `, \
    LINK("10", "invites", "Invites"), `, `, LINK("11", "serverActions", "Server actions"), `, `, \
    LINK("12", "serverSettings", "Server settings"), \
    `) v(n, id, title) WHERE n <= 7 OR d->'me'->>'role' <> 'USER')`, END_SHAPE

SQL s_exports, SHAPE, `'pending', COALESCE(d->'pending', '[]'::jsonb)`, END_SHAPE

SQL s_organise, SHAPE, FOLDER_OPTIONS(`d->'file'->>'folderId'`), `, `, \
    TAG_OPTIONS({`EXISTS (SELECT 1 FROM jsonb_array_elements(`, ARRAY_OF(`d->'file'->'tags'`), \
    `) h WHERE h->>'id' = t->>'id')`}), END_SHAPE

SQL s_register, SHAPE, `'code', `, QUERY_OF("code"), `, `, \
    `'open', `, MARK({`d->'server'->'features'->>'userRegistration' = 'true' `, \
    `OR jsonb_typeof(d->'invite'->'invite') = 'object'`}), `, `, \
    `'inviter', d->'invite'->'invite'->'inviter'->>'username', 'tos', d->'server'->>'tos'`, END_SHAPE

; ------------------------------------------------------------------ pages ---

section .data
align 8
src_folders:
    READ "folders", api_folders_list, Q_FIXED
    END_LIST
act_folders:
    DO "create", api_folders_create, THEN_HERE, a_folder_create
    DO "delete", api_folder_delete, THEN_HERE, a_folder_drop
    END_LIST
DASH page_folders, "folders", "nav_folders", P_USER, src_folders, s_folders, act_folders

align 8
src_folder:
    READ "folder", api_folder_get, Q_FIXED, "", 1
    READ "all", api_folders_list, Q_FIXED, "noincl=true"
    READ "recent", api_files_list, Q_FIXED, "page=1&perpage=100"
    END_LIST
act_folder:
    DO "save", api_folder_patch, THEN_HERE, a_folder_save
    DO "add", api_folder_put, THEN_HERE, a_folder_add
    DO "remove", api_folder_delete, THEN_HERE, a_folder_remove
    DO "delete", api_folder_delete, THEN_UP, a_folder_delete
    END_LIST
DASH page_folder, "folder", "nav_folders", P_USER, src_folder, s_folder, act_folder

align 8
src_tags:
    READ "tags", api_tags_list, Q_FIXED
    END_LIST
act_tags:
    DO "create", api_tags_create, THEN_HERE, a_tag_create
    DO "save", api_tag_patch, THEN_HERE, a_tag_save
    DO "delete", api_tag_delete, THEN_HERE, a_by_id
    END_LIST
DASH page_tags, "tags", "nav_tags", P_USER, src_tags, s_tags, act_tags

align 8
src_requests:
    READ "requests", api_requests_list, Q_FIXED
    READ "folders", api_folders_list, Q_FIXED, "noincl=true"
    READ "tags", api_tags_list, Q_FIXED
    END_LIST
act_requests:
    DO "create", api_requests_create, THEN_HERE, a_request_create
    DO "pause", api_requests_patch, THEN_HERE, a_request_pause
    DO "resume", api_requests_patch, THEN_HERE, a_request_resume
    DO "delete", api_requests_delete, THEN_HERE, a_by_id
    END_LIST
DASH page_requests, "requests", "nav_requests", P_USER, src_requests, s_requests, act_requests

act_request:
    DO "save", api_requests_patch, THEN_HERE, a_request_save
    END_LIST
DASH page_request_edit, "request_edit", "nav_requests", P_USER, src_requests, s_request, act_request

align 8
src_metrics:
    READ "stats", api_instance_stats, Q_PAGE
    END_LIST
act_none:
    END_LIST
DASH page_metrics, "metrics", "nav_metrics", P_USER, src_metrics, s_metrics, act_none

align 8
src_users:
    READ "users", api_users_list, Q_FIXED
    END_LIST
act_users:
    DO "create", api_users_create, THEN_HERE, a_user_create
    END_LIST
DASH page_users, "users", "nav_users", P_ADMIN, src_users, s_users, act_users

align 8
src_user:
    READ "user", api_user_one, Q_FIXED, "", 1
    READ "files", api_files_list, Q_PARAM, "page=1&perpage=100&id="
    END_LIST
act_user:
    DO "save", api_user_edit, THEN_HERE, a_user_save
    DO "quota", api_user_edit, THEN_HERE, a_user_quota
    DO "delete", api_user_remove, THEN_UP, a_user_delete
    END_LIST
DASH page_user_edit, "user", "nav_users", P_ADMIN, src_user, s_user, act_user

align 8
src_invites:
    READ "invites", api_invites_list, Q_FIXED
    END_LIST
act_invites:
    DO "create", api_invites_create, THEN_HERE, a_invite_create
    DO "delete", api_invite_delete, THEN_HERE, a_by_id
    END_LIST
DASH page_invites, "invites", "nav_invites", P_ADMIN, src_invites, s_invites, act_invites

align 8
src_settings:
    READ "settings", api_settings_get, Q_FIXED
    END_LIST
act_settings:
    DO "save", api_settings_patch, THEN_HERE, a_settings
    END_LIST
DASH page_server_settings, "server_settings", "nav_server", P_SUPER, src_settings, s_settings, act_settings

align 8
src_actions:
    READ "status", api_server_status, Q_FIXED
    READ "zeros", api_zeros_list, Q_FIXED
    END_LIST
act_actions:
    DO "temp", api_clear_temp, THEN_SHOW, a_none
    DO "zeros", api_zeros_clear, THEN_SHOW, a_none
    DO "requery", api_requery_size, THEN_SHOW, a_requery
    END_LIST
DASH page_server_actions, "server_actions", "nav_actions", P_ADMIN, src_actions, s_actions, act_actions

align 8
src_public:
    READ "folder", api_public_folder, Q_PAGE, "page=1", 1
    END_LIST
DASH page_public_folder, "public_folder", "nav_public", P_PUBLIC, src_public, s_public, act_none

align 8
src_register:
    READ "server", api_server_public, Q_FIXED
    READ "invite", api_invite_web, Q_PAGE
    END_LIST
act_register:
    DO "register", api_register, THEN_HOME, a_register
    END_LIST
DASH page_register, "register", "nav_register", P_PUBLIC, src_register, s_register, act_register

align 8
src_view:
    READ "me_", api_user_get, Q_FIXED
    END_LIST
act_view:
    DO "view", api_user_patch, THEN_HERE, a_view
    DO "links", api_user_patch, THEN_HERE, a_links
    DO "avatar", api_user_patch, THEN_HERE, a_avatar
    DO "noavatar", api_user_patch, THEN_HERE, a_no_avatar
    END_LIST
DASH page_view_settings, "view_settings", "nav_settings", P_USER, src_view, s_view, act_view

align 8
src_exports:
    READ "exports", api_export_list, Q_FIXED
    READ "pending", api_incomplete_list, Q_FIXED
    END_LIST
act_exports:
    DO "create", api_export_create, THEN_HERE, a_none
    DO "delete", api_export_delete, THEN_HERE, a_export_delete
    DO "forget", api_incomplete_delete, THEN_HERE, a_pending_drop
    DO "clear", api_incomplete_delete, THEN_HERE, a_pending_done
    END_LIST
DASH page_exports, "exports", "nav_settings", P_USER, src_exports, s_exports, act_exports

align 8
src_organise:
    READ "file", api_file_get, Q_FIXED, "", 1
    READ "folders", api_folders_list, Q_FIXED, "noincl=true"
    READ "tags", api_tags_list, Q_FIXED
    END_LIST
act_organise:
    DO "move", api_files_bulk_patch, THEN_HERE, a_move
    DO "unfile", api_folder_delete, THEN_HERE, a_unfile
    DO "tags", api_file_patch, THEN_HERE, a_tagging
    END_LIST
DASH page_organise, "organise", "nav_files", P_USER, src_organise, s_organise, act_organise

; ----------------------------------------------------------------- engine ---

section .rodata
LSTR n_action, "action"
LSTR a_dashboard, "/dashboard"
LSTR v_ok, "?ok=1"
LSTR r_user, "USER"
LSTR r_admin, "ADMIN"
LSTR r_super, "SUPERADMIN"
align 8
role_names: dq r_user, r_user_len, r_admin, r_admin_len, r_super, r_super_len

section .bss align=8
desc:       resq 1
param:      resq 2
result:     resq 2
own_query:  resq 2
data:       resq 1              ; SB*
status:     resq 1

section .text

; pairs(sb, text, len): `[name,value],..` of an urlencoded string, without the
; surrounding list; a pair that does not decode is left out. -> the number added
pairs:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov rbx, rdi                    ; sb
    mov r12, rsi                    ; cursor
    lea r13, [rsi + rdx]
    xor ebp, ebp                    ; added
.pair:
    cmp r12, r13
    jae .done
    mov r14, r12                    ; end of the pair
.scan:
    cmp r14, r13
    jae .scanned
    cmp byte [r14], '&'
    je .scanned
    inc r14
    jmp .scan
.scanned:
    mov r15, r12                    ; end of the name
.equals:
    cmp r15, r14
    jae .named
    cmp byte [r15], '='
    je .named
    inc r15
    jmp .equals
.named:
    mov rdi, r14
    sub rdi, r12
    add rdi, 16
    call ralloc
    mov [rsp], rax                  ; room for both halves
    mov rdi, rax
    mov rsi, r12
    mov rdx, r15
    sub rdx, r12
    mov ecx, 1
    call pct_decode
    test rax, rax
    jle .next                       ; no name
    mov [rsp + 8], rax
    mov rsi, r15
    cmp rsi, r14
    jae .valued
    inc rsi
.valued:
    mov rdx, r14
    sub rdx, rsi
    mov rdi, [rsp]
    add rdi, [rsp + 8]
    mov ecx, 1
    call pct_decode
    test rax, rax
    js .next
    mov [rsp + 16], rax
    mov rdi, rbx
    test rbp, rbp
    jz .first
    SBL ","
.first:
    SBL `["`
    mov rsi, [rsp]
    mov rdx, [rsp + 8]
    call json_escape
    SBL `","`
    mov rsi, [rsp]
    add rsi, [rsp + 8]
    mov rdx, [rsp + 16]
    call json_escape
    SBL `"]`
    inc rbp
.next:
    lea r12, [r14 + 1]
    jmp .pair
.done:
    mov rax, rbp
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; member(name, len): `,"name":` in the data
member:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rdi, [data]
    SBL `,"`
    SBM rbx, r12
    SBL `":`
    add rsp, 8
    pop r12
    pop rbx
    ret

; read_source(r12 = entry): call the route with its query and add the reply
read_source:
    push rbx
    push r13
    push r14
    mov rax, [r12 + SOURCE.query]
    mov rdx, [r12 + SOURCE.query + 8]
    cmp qword [r12 + SOURCE.kind], Q_PAGE
    jne .not_page
    cmp qword [own_query + 8], 0
    je .set
    mov rax, [own_query]
    mov rdx, [own_query + 8]
    jmp .set
.not_page:
    cmp qword [r12 + SOURCE.kind], Q_PARAM
    jne .set
    mov rbx, rax
    mov r13, rdx
    mov rdi, [param + 8]
    imul rdi, rdi, 3
    lea rdi, [rdi + r13 + 16]
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBM rbx, r13
    mov rsi, [param]
    mov rdx, [param + 8]
    call pct_encode
    mov rax, [r14 + SB.ptr]
    mov rdx, [r14 + SB.len]
.set:
    mov [req_query], rax
    mov [req_query_len], rdx
    xor esi, esi
    xor edx, edx
    cmp qword [r12 + SOURCE.param], 0
    je .call
    mov rsi, [param]
    mov rdx, [param + 8]
.call:
    mov rdi, [r12 + SOURCE.handler]
    call call_api
    cmp rax, 400
    jae .failed
    cmp qword [api_body + 8], 0
    je .out
    mov rdi, [r12 + SOURCE.name]
    mov rsi, [r12 + SOURCE.name + 8]
    call member
    mov rdi, [data]
    SBM [api_body], [api_body + 8]
    jmp .out
.failed:
    cmp qword [status], 200
    jne .out
    mov [status], rax
.out:
    pop r14
    pop r13
    pop rbx
    ret

; render(): the page, with `message`, `result` and `status` as they stand
render:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rax, [req_query]
    mov [own_query], rax
    mov rax, [req_query_len]
    mov [own_query + 8], rax
    mov edi, DATA_MAX
    call sb_new
    mov [data], rax
    mov rdi, rax
    SBL `{"p":"`
    mov rsi, [param]
    mov rdx, [param + 8]
    call json_escape
    SBL `","fr":"`
    mov rsi, [st_file_requests_route]
    mov rdx, [st_file_requests_route + 8]
    call json_escape
    SBL `"`
    cmp qword [signed], 0
    je .anonymous
    SBL `,"me":{"id":"`
    SBM [user + USER.id], [user + USER.id_len]
    SBL `","role":"`
    mov rax, [user + USER.role]
    shl rax, 4
    lea rcx, [role_names]
    SBM [rcx + rax], [rcx + rax + 8]
    SBL `"}`
.anonymous:
    cmp qword [result + 8], 0
    je .no_result
    SBL `,"result":`
    SBM [result], [result + 8]
.no_result:
    SBL `,"q":[`
    mov rsi, [own_query]
    mov rdx, [own_query + 8]
    call pairs
    mov rdi, [data]
    SBL "]"
    mov rbx, [desc]
    mov r12, [rbx + PAGE.sources]
.source:
    cmp qword [r12 + SOURCE.handler], 0
    je .read
    call read_source
    add r12, SOURCE_size
    jmp .source
.read:
    mov rax, [own_query]
    mov [req_query], rax
    mov rax, [own_query + 8]
    mov [req_query_len], rax
    mov r13, [data]
    mov rdi, r13
    SBL "}"
    cmp qword [r13 + SB.overflow], 0
    jne .too_much
    mov rax, [r13 + SB.ptr]
    DBP 0, rax, [r13 + SB.len]
    mov rbx, [desc]
    mov rdi, [rbx + PAGE.shape]
    mov rsi, [rbx + PAGE.shape + 8]
    mov edx, 1
    call db_text
    test rax, rax
    js .too_much
    jz .too_much
    mov r14, rax
    mov r15, rdx
    lea rdi, [rdx + 256]
    call data_begin
    mov rbx, [desc]
    mov rdi, [page]
    SBL `,"`
    SBM [rbx + PAGE.nav], [rbx + PAGE.nav + 8]
    SBL `":true`
    mov rdi, r14
    mov rsi, r15
    call splice
    mov rdi, [rbx + PAGE.tpl]
    mov rsi, [rbx + PAGE.tpl + 8]
    mov rdx, [status]
    call page_send
    jmp .out
.too_much:
    mov edi, 500
    call api_error_page
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; api_error_page(status): when the page itself cannot be built
api_error_page:
    sub rsp, 8
    xor edi, edi
    call data_begin
    lea rdi, [n_message]
    mov esi, n_message_len
    mov edx, 500
    call page_send
    add rsp, 8
    ret
section .rodata
LSTR n_message, "message"
section .text

; act(): the form's action, then what follows it
act:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call form_post
    test eax, eax
    jz .out
    lea rdi, [n_action]
    mov esi, n_action_len
    call field
    test rax, rax
    jz .unknown
    mov r12, rax
    mov r13, rdx
    mov rbx, [desc]
    mov rbx, [rbx + PAGE.actions]
.find:
    cmp qword [rbx + ACTION.handler], 0
    je .unknown
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx + ACTION.name]
    mov rcx, [rbx + ACTION.name + 8]
    call mem_eq
    test eax, eax
    jnz .found
    add rbx, ACTION_size
    jmp .find
.found:
    mov rdi, [form + 8]
    imul rdi, rdi, 6
    add rdi, [param + 8]
    add rdi, 4096
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBL `[["_p","`
    mov rsi, [param]
    mov rdx, [param + 8]
    call json_escape
    SBL `"],`
    mov rsi, [form]
    mov rdx, [form + 8]
    call pairs
    mov rdi, r12
    test rax, rax
    jnz .closed
    dec qword [r12 + SB.len]        ; the comma
.closed:
    SBL "]"
    cmp qword [r12 + SB.overflow], 0
    jne .unknown
    mov rax, [r12 + SB.ptr]
    DBP 0, rax, [r12 + SB.len]
    mov rdi, [rbx + ACTION.sql]
    mov rsi, [rbx + ACTION.sql + 8]
    mov edx, 1
    call db_exec
    test rax, rax
    jnz .unknown
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .unknown
    ; the body, the parameter, the query
    mov rax, [r12 + ROW_CELLS]
    mov rdx, [r12 + ROW_CELLS + 8]
    test rax, rax
    jz .leave                       ; there is nothing to change
    mov [body_override], rax
    mov [body_override + 8], rdx
    mov r13, [req_query]
    mov r14, [req_query_len]
    mov rax, [r12 + ROW_CELLS + 2 * CELL_SIZE]
    mov [req_query], rax
    mov rax, [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
    mov [req_query_len], rax
    mov rdi, [rbx + ACTION.handler]
    mov rsi, [r12 + ROW_CELLS + CELL_SIZE]
    mov rdx, [r12 + ROW_CELLS + CELL_SIZE + 8]
    call call_api
    mov [req_query], r13
    mov [req_query_len], r14
    cmp rax, 400
    jae .refused
    cmp qword [rbx + ACTION.then], THEN_SHOW
    jne .leave
    mov rax, [api_body]
    mov [result], rax
    mov rax, [api_body + 8]
    mov [result + 8], rax
    call render
    jmp .out
.leave:
    cmp qword [rbx + ACTION.then], THEN_HOME
    jne .not_home
    lea rdi, [a_dashboard]
    mov esi, a_dashboard_len
    call redirect
    jmp .out
.not_home:
    mov r12, [request + REQ.target_ptr]
    mov r13, [request + REQ.path_len]
    cmp qword [rbx + ACTION.then], THEN_UP
    jne .here
.up:
    dec r13
    jz .here
    cmp byte [r12 + r13], '/'
    jne .up
.here:
    lea rdi, [r13 + 16]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM r12, r13
    SBL "?ok=1"
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call redirect
    jmp .out
.refused:
    mov [status], rax
    call render
    jmp .out
.unknown:
    mov qword [status], 400
    call render
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; dash_page(param, len, description): GET and POST of one of the pages above
dash_page:
    push rbx
    push r12
    push r13
    mov [desc], rdx
    mov [param], rdi
    mov [param + 8], rsi
    mov qword [result], 0
    mov qword [result + 8], 0
    mov qword [status], 200
    call page_start
    mov rbx, [desc]
    test qword [rbx + PAGE.flags], P_PUBLIC
    jnz .allowed
    call page_user
    test eax, eax
    jz .out
    mov rax, [rbx + PAGE.flags]
    cmp [user + USER.role], rax     ; 1 needs ADMIN, 2 SUPERADMIN
    jae .allowed
    lea rdi, [a_dashboard]
    mov esi, a_dashboard_len
    call redirect
    jmp .out
.allowed:
    cmp qword [req_method_post], 0
    jne .post
    call render
    jmp .out
.post:
    call act
.out:
    pop r13
    pop r12
    pop rbx
    ret

extern req_method_post
