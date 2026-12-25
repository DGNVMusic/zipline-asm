-- the ten largest files
SELECT "name", "size", 'kb' AS unit
FROM "File"
WHERE "size" > 1024 AND "name" LIKE '%.png'
/* newest first
   among equals */
ORDER BY "size" DESC, "createdAt" DESC
LIMIT 10;
