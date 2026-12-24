; The records of chunked uploads (src/server/routes/api/user/files/incomplete.ts).

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "endpoint.inc"

extern endpoint_run

ENDPOINT api_incomplete_list, A_USER
    REPLY `SELECT COALESCE(jsonb_agg(jsonb_build_object('id', i."id", `, \
        `'createdAt', `, TS_OPEN, `i."createdAt"`, TS_CLOSE, `, `, \
        `'updatedAt', `, TS_OPEN, `i."updatedAt"`, TS_CLOSE, `, `, \
        `'status', i."status", 'chunksTotal', i."chunksTotal", 'chunksComplete', i."chunksComplete", `, \
        `'metadata', jsonb_build_object('file', jsonb_build_object( `, \
        `'filename', i."metadata"->'file'->'filename', 'type', i."metadata"->'file'->'type', `, \
        `'id', i."metadata"->'file'->'id')), 'userId', i."userId") ORDER BY i."updatedAt" DESC), '[]')::text `, \
        `FROM "IncompleteFile" i WHERE i."userId" = `, ME
END_ENDPOINT

; only the records: the files stay
ENDPOINT api_incomplete_delete, A_USER | RL(1), "incomplete files deleted"
    FIELD "id", T_STRARR
    FIELD "completed", T_BOOL
    CHECK `SELECT 1000 WHERE NOT `, HAS("id"), ` AND `, B("completed"), ` IS DISTINCT FROM 'true'`
    CHECK `SELECT 1027 WHERE `, B_J("id"), ` = '[]'::jsonb`
    REPLY `WITH removed AS (DELETE FROM "IncompleteFile" WHERE "userId" = `, ME, \
        ` AND CASE WHEN `, HAS("id"), ` THEN "id" IN `, B_LIST("id"), \
        ` ELSE "status" = 'COMPLETE' END RETURNING 1) `, \
        `SELECT jsonb_build_object('count', count(*))::text FROM removed`
END_ENDPOINT
