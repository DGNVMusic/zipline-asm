; Instance statistics (src/server/routes/api/stats.ts) and the page of a public
; folder (.../server/folder.ts).

%include "macros.inc"
%include "endpoint.inc"

extern endpoint_run

; --------------------------------------------------------------- statistics ---

; a date as JavaScript reads ISO 8601, with a day that the month has
%define DATE_OK(k) `(COALESCE(`, Q(k), `, '') = '' OR CASE WHEN `, Q(k), \
    ` ~ '^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])([T ]([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9]([.][0-9]+)?)?(Z|[+-]([01][0-9]|2[0-3]):?[0-5][0-9])?)?$' `, \
    `THEN substr(`, Q(k), `, 9, 2)::int <= date_part('day', make_date(substr(`, Q(k), \
    `, 1, 4)::int, substr(`, Q(k), `, 6, 2)::int, 1) + interval '1 month - 1 day') ELSE false END)`

%define ALL `(`, Q("all"), ` = 'true')`
%define FROM_DATE `COALESCE(NULLIF(`, Q("from"), `, '')::timestamptz, now() - interval '7 days')`
%define TO_DATE `COALESCE(NULLIF(`, Q("to"), `, '')::timestamptz, now())`
%define IN_RANGE `(COALESCE(`, ALL, `, false) OR m."createdAt" BETWEEN `, \
    FROM_DATE, ` AND `, TO_DATE, `)`
%define SHOWN_USERS `(`, CFG("metricsUsers"), ` <> 0)`

ENDPOINT api_instance_stats, A_USER
    QUERY "from"
    QUERY "to"
    QUERY "all"
    CHECK `SELECT 1000 WHERE COALESCE(`, Q("all"), `, 'false') NOT IN ('true', 'false') OR NOT `, \
        DATE_OK("from"), ` OR NOT `, DATE_OK("to")
    CHECK `SELECT 3001 WHERE `, CFG("metrics"), ` = 0`
    CHECK `SELECT 3000 WHERE `, CFG("metricsAdmin"), ` <> 0 AND `, ROLE_N, ` = 0`
    CHECK `SELECT CASE WHEN `, FROM_DATE, ` > `, TO_DATE, ` THEN 1058 WHEN `, FROM_DATE, \
        ` > now() THEN 1059 END WHERE NOT COALESCE(`, ALL, `, false)`
    ; at most 500 points: the ends, and evenly spaced ones between
    REPLY `WITH points AS (SELECT m.*, row_number() OVER (ORDER BY m."createdAt" DESC) - 1 AS i, `, \
        `count(*) OVER () AS n FROM "Metric" m WHERE `, IN_RANGE, `) `, \
        `SELECT json_build_object('latest', (SELECT json_build_object('id', m."id", `, \
        `'createdAt', `, TS_OPEN, `m."createdAt"`, TS_CLOSE, `, 'updatedAt', `, TS_OPEN, \
        `m."updatedAt"`, TS_CLOSE, `, 'data', CASE WHEN `, SHOWN_USERS, ` THEN m."data" `, \
        `ELSE m."data" || '{"filesUsers":[],"urlsUsers":[]}'::jsonb END) FROM points m WHERE m.i = 0), `, \
        `'points', COALESCE((SELECT json_agg(json_build_object('id', m."id", 'createdAt', `, \
        TS_OPEN, `m."createdAt"`, TS_CLOSE, `, 'users', (m."data"->>'users')::int, `, \
        `'files', (m."data"->>'files')::int, 'fileViews', (m."data"->>'fileViews')::int, `, \
        `'urls', (m."data"->>'urls')::int, 'urlViews', (m."data"->>'urlViews')::int, `, \
        `'storage', (m."data"->>'storage')::bigint) ORDER BY m.i) FROM points m WHERE m.n <= 500 `, \
        `OR m.i = 0 OR m.i = m.n - 1 OR m.i IN (SELECT round(k * (m.n - 1) / 499.0) `, \
        `FROM generate_series(1, 498) k)), '[]'::json))::text WHERE $1::jsonb IS NOT NULL`
END_ENDPOINT

; ------------------------------------------------------------ public folder ---

; the folder of the path, by id or name; fd is its row
%define THE_FOLDER `(SELECT * FROM "Folder" WHERE "id" = `, P, ` OR "name" = `, P, \
    ` ORDER BY ("id" = `, P, `) DESC LIMIT 1)`

; where files can be sent into it: its newest open file request
%define UPLOAD_URL `(SELECT (`, J, `->>'rr') || '/' || COALESCE(r."vanity", r."id") `, \
    `FROM "FileRequest" r WHERE `, CFG("fileRequests"), ` <> 0 AND r."folderId" = fd."id" `, \
    `AND r."enabled" AND (r."expiresAt" IS NULL OR r."expiresAt" > now()) `, \
    `AND (r."maxFiles" IS NULL OR (SELECT count(*) FROM "File" x WHERE x."fileRequestId" = r."id") `, \
    `< r."maxFiles") AND (r."closeAtBytes" IS NULL OR (SELECT COALESCE(sum(x."size"), 0) `, \
    `FROM "File" x WHERE x."fileRequestId" = r."id") < r."closeAtBytes") `, \
    `ORDER BY r."createdAt" DESC LIMIT 1)`

; a positive whole number as zod coerces one
%define WHOLE(k) `COALESCE(`, Q(k), ` ~ '^ *[+]?0*[1-9][0-9]{0,8}([.]0*)? *$', true)`
%define PAGE `COALESCE(`, Q("page"), `::numeric::int, 1)`
%define PER_PAGE `COALESCE(`, Q("perpage"), `::numeric::int, 15)`
%define SORT `COALESCE(`, Q("sortBy"), `, 'createdAt')`
%define ASCENDING `(`, Q("order"), ` IS NOT DISTINCT FROM 'asc')`
%define NUMBER_KEY `CASE `, SORT, ` WHEN 'createdAt' THEN extract(epoch FROM f."createdAt") `, \
    `WHEN 'updatedAt' THEN extract(epoch FROM f."updatedAt") `, \
    `WHEN 'deletesAt' THEN extract(epoch FROM f."deletesAt") WHEN 'size' THEN f."size" `, \
    `WHEN 'views' THEN f."views" WHEN 'favorite' THEN f."favorite"::int END`
%define TEXT_KEY `CASE `, SORT, ` WHEN 'id' THEN f."id" WHEN 'name' THEN f."name" `, \
    `WHEN 'originalName' THEN f."originalName" WHEN 'type' THEN f."type" END`
%define BY(key) `CASE WHEN `, ASCENDING, ` THEN `, key, ` END ASC, `, \
    `CASE WHEN NOT `, ASCENDING, ` THEN `, key, ` END DESC`
; finished files of the folder
%define SHOWN `f."folderId" = fd."id" AND f."id" NOT IN (SELECT i."metadata"->'file'->>'id' `, \
    `FROM "IncompleteFile" i WHERE i."userId" = fd."userId" AND i."status" <> 'COMPLETE')`
%define TOTAL `(SELECT count(*) FROM "File" f WHERE `, SHOWN, `)`

ENDPOINT api_public_folder, A_NONE
    QUERY "page"
    QUERY "perpage"
    QUERY "sortBy"
    QUERY "order"
    CHECK `SELECT 1000 WHERE NOT `, WHOLE("page"), ` OR NOT `, WHOLE("perpage"), \
        ` OR COALESCE(`, Q("order"), `, 'asc') NOT IN ('asc', 'desc') OR `, SORT, \
        ` NOT IN ('id', 'createdAt', 'updatedAt', 'deletesAt', 'name', 'originalName', 'size', `, \
        `'type', 'views', 'favorite')`
    CHECK `SELECT 1000 WHERE `, PER_PAGE, ` > 100`
    CHECK `SELECT 9002 WHERE NOT COALESCE((SELECT "public" FROM `, THE_FOLDER, ` fd), false)`
    ; only public folders are shown above it, up to the first private one
    REPLY `WITH RECURSIVE fd AS `, THE_FOLDER, `, `, \
        `above(id, name, parent, depth, path) AS (`, \
        `SELECT y."id", y."name", y."parentId", 0, ARRAY[y."id"] FROM "Folder" y `, \
        `WHERE y."id" = (SELECT "parentId" FROM fd) AND y."public" `, \
        `UNION ALL SELECT y."id", y."name", y."parentId", a.depth + 1, a.path || y."id" `, \
        `FROM "Folder" y JOIN above a ON y."id" = a.parent WHERE y."public" AND NOT y."id" = ANY(a.path)), `, \
        `chain(depth, value) AS (SELECT depth, jsonb_build_object('id', id, 'name', name, `, \
        `'parentId', parent, 'public', true, 'parent', NULL) FROM above `, \
        `WHERE depth = (SELECT max(depth) FROM above) `, \
        `UNION ALL SELECT a.depth, jsonb_build_object('id', a.id, 'name', a.name, `, \
        `'parentId', a.parent, 'public', true, 'parent', c.value) FROM above a `, \
        `JOIN chain c ON a.depth = c.depth - 1) `, \
        `SELECT CASE WHEN `, Q("page"), ` IS NULL AND u.url IS NOT NULL THEN `, \
        `jsonb_build_object('folder', jsonb_build_object('id', fd."id", 'name', fd."name", `, \
        `'public', fd."public", 'uploadUrl', u.url), 'page', '[]'::jsonb, 'total', 0, 'pages', 0) `, \
        `ELSE jsonb_build_object('folder', jsonb_build_object('id', fd."id", `, \
        `'createdAt', `, TS_OPEN, `fd."createdAt"`, TS_CLOSE, `, 'updatedAt', `, TS_OPEN, \
        `fd."updatedAt"`, TS_CLOSE, `, 'name', fd."name", 'public', fd."public", `, \
        `'parentId', fd."parentId", 'userId', fd."userId", 'uploadUrl', u.url, `, \
        `'parent', (SELECT value FROM chain WHERE depth = 0), `, \
        `'children', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c."id", 'name', c."name", `, \
        `'createdAt', `, TS_OPEN, `c."createdAt"`, TS_CLOSE, `, 'updatedAt', `, TS_OPEN, \
        `c."updatedAt"`, TS_CLOSE, `, 'public', c."public", '_count', json_build_object(`, \
        `'children', (SELECT count(*) FROM "Folder" k WHERE k."parentId" = c."id"), `, \
        `'files', (SELECT count(*) FROM "File" k WHERE k."folderId" = c."id"))) `, \
        `ORDER BY c."createdAt" DESC) FROM "Folder" c WHERE c."parentId" = fd."id" AND c."public"), `, \
        `'[]'::jsonb)), `, \
        `'page', COALESCE((SELECT jsonb_agg((jsonb_build_object(`, FILE_FIELDS, \
        `, 'password', f."password" IS NOT NULL, 'url', `, FILE_URL, `) - 'tags') `, \
        `|| '{"uploaderName":null,"uploaderNote":null}'::jsonb ORDER BY `, BY(NUMBER_KEY), `, `, \
        BY(TEXT_KEY), `, `, BY(`f."id"`), `) `, \
        `FROM (SELECT * FROM "File" f WHERE `, SHOWN, ` ORDER BY `, BY(NUMBER_KEY), `, `, \
        BY(TEXT_KEY), `, `, BY(`f."id"`), ` OFFSET (`, PAGE, ` - 1)::bigint * `, PER_PAGE, \
        ` LIMIT `, PER_PAGE, `) f), '[]'::jsonb), `, \
        `'total', `, TOTAL, `, 'pages', (`, TOTAL, ` + `, PER_PAGE, ` - 1) / `, PER_PAGE, `) END::text `, \
        `FROM fd, LATERAL (SELECT `, UPLOAD_URL, ` AS url) u`
END_ENDPOINT
