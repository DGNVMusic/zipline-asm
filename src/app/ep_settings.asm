; /api/server/settings: the whole "Zipline" row, read and changed by the super
; administrator. The rules are the settings route's zod schema, and
; lib/config/validate.ts for those between settings.

%include "macros.inc"
%include "structs.inc"
%include "endpoint.inc"

extern endpoint_run, settings_verify, settings_changed_reply

%define ROW_JSON `(to_jsonb(z) - ARRAY['id', 'createdAt', 'updatedAt', 'firstSetup'])`
%define SETTINGS_REPLY `SELECT jsonb_build_object('settings', `, ROW_JSON, \
    `, 'tampered', (SELECT COALESCE(jsonb_agg(k), '[]'::jsonb) `, \
    `FROM jsonb_object_keys($1::jsonb->'env') k))::text FROM "Zipline" z LIMIT 1`
%define NO_ROW `SELECT 4010 WHERE $1::jsonb IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "Zipline")`

ENDPOINT api_settings_get, A_SUPER
    CHECK NO_ROW
    REPLY SETTINGS_REPLY
END_ENDPOINT

ENDPOINT api_settings_patch, A_SUPER | X_RAWBODY | RL(1), "settings updated"
    VERIFY settings_verify
    CHECK NO_ROW
    CHECK `WITH s(key, kind, arg) AS (VALUES ('coreTempDirectory','str',''),`, \
    `('coreDefaultDomain','domain?',''),('coreReturnHttpsUrls','bool',''),`, \
    `('coreTrustProxy','bool',''),('coreTrustedProxies','cidrs',''),('chunksEnabled','bool',''),`, \
    `('chunksMax','bytes',''),('chunksSize','bytes',''),('tasksDeleteInterval','interval',''),`, \
    `('tasksClearInvitesInterval','interval',''),('tasksMaxViewsInterval','interval',''),`, \
    `('tasksThumbnailsInterval','interval',''),('tasksMetricsInterval','interval',''),`, \
    `('tasksCleanThumbnailsInterval','interval',''),('filesRoute','route',''),`, \
    `('filesLength','int','1,64'),('filesDisabledTypes','mimes',''),`, \
    `('filesDisabledTypesDefault','mime?',''),`, \
    `('filesDefaultFormat','enum','|random|date|uuid|name|gfycat|random-words|'),`, \
    `('filesDisabledExtensions','extensions',''),('filesMaxFileSize','bytes',''),`, \
    `('filesDefaultExpiration','ms?',''),('filesMaxExpiration','ms?',''),`, \
    `('filesAssumeMimetypes','bool',''),('filesDefaultDateFormat','str',''),`, \
    `('filesRemoveGpsMetadata','bool',''),('filesRandomWordsNumAdjectives','int','1,20'),`, \
    `('filesRandomWordsSeparator','str',''),`, \
    `('filesDefaultCompressionFormat','enum','|jpg|jpeg|png|webp|jxl|'),`, \
    `('filesMaxFilesPerUpload','int','1,2147483647'),('filesExtensionlessUrls','bool',''),`, \
    `('urlsRoute','route',''),('urlsLength','int','1,64'),('fileRequestsRoute','segment',''),`, \
    `('featuresImageCompression','bool',''),('featuresRobotsTxt','bool',''),`, \
    `('featuresHealthcheck','bool',''),('featuresFileRequests','bool',''),`, \
    `('featuresUserRegistration','bool',''),('featuresOauthRegistration','bool',''),`, \
    `('featuresDeleteOnMaxViews','bool',''),('featuresThumbnailsEnabled','bool',''),`, \
    `('featuresThumbnailsNumberThreads','int','1,1024'),`, \
    `('featuresThumbnailsFormat','enum','|jpg|png|webp|'),`, \
    `('featuresThumbnailsInstantaneous','bool',''),('featuresMetricsEnabled','bool',''),`, \
    `('featuresMetricsAdminOnly','bool',''),('featuresMetricsShowUserSpecific','bool',''),`, \
    `('featuresVersionChecking','bool',''),('invitesEnabled','bool',''),`, \
    `('invitesLength','int','1,64'),('websiteTitle','str',''),('websiteTitleLogo','url?',''),`, \
    `('websiteExternalLinks','links',''),('websiteLoginBackground','url?',''),`, \
    `('websiteLoginBackgroundBlur','bool',''),('websiteDefaultAvatar','str?',''),`, \
    `('websiteTos','markdown?',''),`, \
    `('websiteThemeDefault','enum','|system|builtin:dark_gray|builtin:light_gray|builtin:black_dark|builtin:light_blue|builtin:dark_blue|builtin:catppuccin_frappe|builtin:catppuccin_latte|builtin:catppuccin_macchiato|builtin:catppuccin_mocha|builtin:midnight_orange|builtin:midnight_blue|builtin:midnight_purple|'),`, \
    `('websiteThemeDark','enum','|builtin:dark_gray|builtin:light_gray|builtin:black_dark|builtin:light_blue|builtin:dark_blue|builtin:catppuccin_frappe|builtin:catppuccin_latte|builtin:catppuccin_macchiato|builtin:catppuccin_mocha|builtin:midnight_orange|builtin:midnight_blue|builtin:midnight_purple|'),`, \
    `('websiteThemeLight','enum','|builtin:dark_gray|builtin:light_gray|builtin:black_dark|builtin:light_blue|builtin:dark_blue|builtin:catppuccin_frappe|builtin:catppuccin_latte|builtin:catppuccin_macchiato|builtin:catppuccin_mocha|builtin:midnight_orange|builtin:midnight_blue|builtin:midnight_purple|'),`, \
    `('oauthBypassLocalLogin','bool',''),('oauthLoginOnly','bool',''),`, \
    `('oauthDiscordClientId','str?',''),('oauthDiscordClientSecret','str?',''),`, \
    `('oauthDiscordRedirectUri','suffix?','/api/auth/oauth/discord'),`, \
    `('oauthDiscordAllowedIds','ids',''),('oauthDiscordDeniedIds','ids',''),`, \
    `('oauthGoogleClientId','str?',''),('oauthGoogleClientSecret','str?',''),`, \
    `('oauthGoogleRedirectUri','suffix?','/api/auth/oauth/google'),('oauthGithubClientId','str?',''),`, \
    `('oauthGithubClientSecret','str?',''),`, \
    `('oauthGithubRedirectUri','suffix?','/api/auth/oauth/github'),('oauthOidcClientId','str?',''),`, \
    `('oauthOidcClientSecret','str?',''),('oauthOidcAuthorizeUrl','url?',''),`, \
    `('oauthOidcTokenUrl','url?',''),('oauthOidcUserinfoUrl','url?',''),`, \
    `('oauthOidcEndSessionUrl','url?',''),('oauthOidcRedirectUri','suffix?','/api/auth/oauth/oidc'),`, \
    `('mfaTotpEnabled','bool',''),('mfaTotpIssuer','str',''),('mfaPasskeysEnabled','bool',''),`, \
    `('mfaPasskeysRpID','rpid?',''),('mfaPasskeysOrigin','origin?',''),`, \
    `('ratelimitEnabled','bool',''),('ratelimitMax','int','1,2147483647'),`, \
    `('ratelimitWindow','int?','0,2147483647'),('ratelimitAdminBypass','bool',''),`, \
    `('ratelimitAllowList','list',''),('httpWebhookOnUpload','url?',''),`, \
    `('httpWebhookOnShorten','url?',''),('httpWebhookOnFileRequest','url?',''),`, \
    `('discordWebhookUrl','url?',''),('discordUsername','str?',''),('discordAvatarUrl','url?',''),`, \
    `('discordOnUploadWebhookUrl','url?',''),('discordOnUploadUsername','str?',''),`, \
    `('discordOnUploadAvatarUrl','url?',''),('discordOnUploadContent','str?',''),`, \
    `('discordOnUploadEmbed','embed',''),('discordOnShortenWebhookUrl','url?',''),`, \
    `('discordOnShortenUsername','str?',''),('discordOnShortenAvatarUrl','url?',''),`, \
    `('discordOnShortenContent','str?',''),('discordOnShortenEmbed','embed',''),`, \
    `('discordOnFileRequestWebhookUrl','url?',''),('discordOnFileRequestUsername','str?',''),`, \
    `('discordOnFileRequestAvatarUrl','url?',''),('discordOnFileRequestContent','str?',''),`, \
    `('discordOnFileRequestEmbed','embed',''),('pwaEnabled','bool',''),('pwaTitle','str',''),`, \
    `('pwaShortName','str',''),('pwaDescription','str',''),('pwaThemeColor','color',''),`, \
    `('pwaBackgroundColor','color-prefix',''),('domains','domains','')`, \
    `), v AS (SELECT s.key, s.kind, s.arg, e.value AS j, jsonb_typeof(e.value) AS t, e.value #>> '{}' AS x, `, \
    `CASE WHEN jsonb_typeof(e.value) = 'number' THEN (e.value #>> '{}')::numeric END AS n `, \
    `FROM jsonb_each($1::jsonb->'b') e JOIN s ON s.key = e.key), `, \
    `d AS (SELECT v.*, regexp_match(lower(btrim(x)), '^(-?[0-9]*[.]?[0-9]+) *([a-z]*)$') AS r FROM v), `, \
    `m AS (SELECT d.*, r[1]::numeric * CASE WHEN r[2] IN ('','ms','msec','msecs','millisecond','milliseconds') THEN 1::numeric WHEN r[2] IN ('s','sec','secs','second','seconds') THEN 1000::numeric WHEN r[2] IN ('m','min','mins','minute','minutes') THEN 60000::numeric WHEN r[2] IN ('h','hr','hrs','hour','hours') THEN 3600000::numeric WHEN r[2] IN ('d','day','days') THEN 86400000::numeric WHEN r[2] IN ('w','week','weeks') THEN 604800000::numeric WHEN r[2] IN ('mo','month','months') THEN 2629800000::numeric WHEN r[2] IN ('y','yr','yrs','year','years') THEN 31557600000::numeric END AS ms FROM d), `, \
    `q AS (SELECT key, CASE kind `, \
    `WHEN 'bool' THEN CASE WHEN t <> 'boolean' THEN 'Invalid input: expected boolean' END `, \
    `WHEN 'str' THEN CASE WHEN t <> 'string' THEN 'Invalid input: expected string' END `, \
    `WHEN 'str?' THEN CASE WHEN t NOT IN ('string','null') THEN 'Invalid input: expected string' END `, \
    `WHEN 'domain?' THEN CASE WHEN t NOT IN ('string','null') OR (x <> '' AND x !~ '^[a-z0-9.-]+$') THEN 'Invalid domain format' END `, \
    `WHEN 'url?' THEN CASE WHEN t NOT IN ('string','null') OR x !~ '^[a-zA-Z][a-zA-Z0-9+.-]*:(//[^/?#[:space:]]+|[^/[:space:]])[^[:space:]]*$' THEN 'Invalid URL' END `, \
    `WHEN 'suffix?' THEN CASE WHEN t NOT IN ('string','null') OR x !~ '^[a-zA-Z][a-zA-Z0-9+.-]*:(//[^/?#[:space:]]+|[^/[:space:]])[^[:space:]]*$' OR right(x, length(arg)) <> arg THEN 'Invalid URL' END `, \
    `WHEN 'int' THEN CASE WHEN t <> 'number' OR n <> trunc(n) OR n < split_part(arg,',',1)::numeric OR n > split_part(arg,',',2)::numeric THEN 'Invalid number' END `, \
    `WHEN 'int?' THEN CASE WHEN t = 'null' THEN NULL WHEN t <> 'number' OR n <> trunc(n) OR n < split_part(arg,',',1)::numeric OR n > split_part(arg,',',2)::numeric THEN 'Invalid number' END `, \
    `WHEN 'bytes' THEN CASE WHEN t <> 'string' OR NOT COALESCE(x ~ '^[[:space:]]*[+]?([0-9]*[.])?[0-9]*[1-9]|^[[:space:]]*[+]?0*[1-9]', false) THEN 'Value must be greater than 0' END `, \
    `WHEN 'ms' THEN CASE WHEN t <> 'string' OR NOT COALESCE(ms > 0, false) THEN 'Value must be greater than 0' END `, \
    `WHEN 'ms?' THEN CASE WHEN t = 'null' THEN NULL WHEN t <> 'string' OR NOT COALESCE(ms > 0, false) THEN 'Value must be greater than 0' END `, \
    `WHEN 'interval' THEN CASE WHEN t <> 'string' OR NOT COALESCE(ms >= 0, false) THEN 'Value must be greater than or equal to 0' WHEN ms > 2147483647 THEN 'Value must be less than or equal to 2147483647ms' END `, \
    `WHEN 'enum' THEN CASE WHEN t <> 'string' OR position('|' || x || '|' in arg) = 0 OR position('|' in x) > 0 THEN 'Invalid option' END `, \
    `WHEN 'route' THEN CASE WHEN t <> 'string' OR left(x, 1) <> '/' THEN 'Invalid input: must start with "/"' WHEN x ~ '^/(dashboard|auth|api|raw|r|invite|view|robots\\.txt|manifest\\.json|favicon\\.ico)' THEN 'Provided route is reserved' END `, \
    `WHEN 'segment' THEN CASE WHEN t <> 'string' OR lower(btrim(x)) !~ '^/[a-z0-9_-]+$' THEN 'File requests route must be a single path segment starting with / (e.g. /request)' WHEN lower(btrim(x)) IN ('/folder','/dashboard','/auth','/api','/raw','/r','/invite','/view') THEN 'Provided route is reserved' END `, \
    `WHEN 'mimes' THEN CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'string' OR NOT (e #>> '{}') ~* '^[a-zA-Z0-9!#$&^_+.-]+/[a-zA-Z0-9!#$&^_+.-]+$') THEN 'Invalid MIME type' END `, \
    `WHEN 'mime?' THEN CASE WHEN t NOT IN ('string','null') OR x !~* '^[a-zA-Z0-9!#$&^_+.-]+/[a-zA-Z0-9!#$&^_+.-]+$' THEN 'Invalid MIME type' END `, \
    `WHEN 'extensions' THEN CASE WHEN t = 'string' THEN CASE WHEN EXISTS (SELECT 1 FROM unnest(string_to_array(x, ',')) u(p) WHERE btrim(p) <> '' AND NOT btrim(p) !~ '^[.]') THEN 'extension can''t include "."' END ELSE CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'string' OR NOT (e #>> '{}') !~ '^[.]') THEN 'extension can''t include "."' END END `, \
    `WHEN 'ids' THEN CASE WHEN t = 'string' THEN CASE WHEN EXISTS (SELECT 1 FROM unnest(string_to_array(x, ',')) u(p) WHERE btrim(p) <> '' AND NOT btrim(p) ~ '^[0-9]+$') THEN 'Discord ID must be a number' END ELSE CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'string' OR NOT (e #>> '{}') ~ '^[0-9]+$') THEN 'Discord ID must be a number' END END `, \
    `WHEN 'cidrs' THEN CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'string' OR NOT (e #>> '{}') ~ '^(([0-9]{1,3}[.]){3}[0-9]{1,3}(/([0-9]|[12][0-9]|3[0-2]))?|[0-9a-fA-F]*:[0-9a-fA-F:.]*(/[0-9]{1,3})?)$') THEN 'Invalid IP address or range' END `, \
    `WHEN 'domains' THEN CASE WHEN t = 'string' THEN CASE WHEN EXISTS (SELECT 1 FROM unnest(string_to_array(x, ',')) u(p) WHERE btrim(p) <> '' AND NOT btrim(p) ~* '^([a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9_])?[.])+[a-zA-Z]{2,63}$') THEN 'Invalid Domain' END ELSE CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'string' OR NOT (e #>> '{}') ~* '^([a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9_])?[.])+[a-zA-Z]{2,63}$') THEN 'Invalid Domain' END END `, \
    `WHEN 'list' THEN CASE WHEN t = 'string' THEN NULL ELSE CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'string' OR NOT true) THEN 'Invalid input' END END `, \
    `WHEN 'links' THEN CASE WHEN t <> 'array' THEN 'Invalid input: expected array' WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(j) a(e) WHERE jsonb_typeof(e) <> 'object' OR jsonb_typeof(e->'name') IS DISTINCT FROM 'string' OR jsonb_typeof(e->'url') IS DISTINCT FROM 'string' OR (e->>'url') !~ '^[a-zA-Z][a-zA-Z0-9+.-]*:(//[^/?#[:space:]]+|[^/[:space:]])[^[:space:]]*$') THEN 'Invalid external link' END `, \
    `WHEN 'embed' THEN CASE WHEN t NOT IN ('object','null') THEN 'Invalid input: expected object' WHEN t = 'object' AND COALESCE(j->>'color', '#000') !~ '^#?([a-f0-9]{6}|[a-f0-9]{3})$' THEN 'Invalid color' END `, \
    `WHEN 'markdown?' THEN CASE WHEN t NOT IN ('string','null') OR (x <> '' AND x !~ '[.]md$') THEN 'File is not a markdown file' END `, \
    `WHEN 'rpid?' THEN CASE WHEN t NOT IN ('string','null') OR btrim(x) !~ '^[a-zA-Z0-9.-]*$' THEN 'RP ID can only contain letters, numbers, dots, and hyphens. Example: example.com, localhost, zipline.example.com.' END `, \
    `WHEN 'origin?' THEN CASE WHEN t NOT IN ('string','null') OR (btrim(x) <> '' AND btrim(x) !~ '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$') THEN 'Origin must be a valid URL starting with http:// or https://' END `, \
    `WHEN 'color' THEN CASE WHEN t <> 'string' OR x !~ '^#?([a-f0-9]{6}|[a-f0-9]{3})$' THEN 'Invalid Color' END `, \
    `WHEN 'color-prefix' THEN CASE WHEN t <> 'string' OR x !~ '^#?([a-f0-9]{6}|[a-f0-9]{3})' THEN 'Invalid Color' END `, \
    `END AS message FROM m), `, \
    `i AS (SELECT jsonb_agg(jsonb_build_object('path', jsonb_build_array(key), 'message', message) ORDER BY key) AS issues `, \
    `FROM q WHERE message IS NOT NULL) `, \
    `SELECT 1022, NULL::text, NULL::text, CASE WHEN NOT EXISTS (SELECT 1 FROM v) THEN `, \
    `'[{"path":[],"message":"No settings provided to update"}]' ELSE issues::text END FROM i `, \
    `WHERE issues IS NOT NULL OR NOT EXISTS (SELECT 1 FROM v)`
    CHECK `SELECT NULL FROM "Zipline" WHERE $1::jsonb IS NOT NULL FOR UPDATE`
    EXEC `UPDATE "Zipline" z SET ("coreTempDirectory","coreDefaultDomain","coreReturnHttpsUrls",`, \
    `"coreTrustProxy","coreTrustedProxies","chunksEnabled","chunksMax","chunksSize",`, \
    `"tasksDeleteInterval","tasksClearInvitesInterval","tasksMaxViewsInterval",`, \
    `"tasksThumbnailsInterval","tasksMetricsInterval","tasksCleanThumbnailsInterval","filesRoute",`, \
    `"filesLength","filesDisabledTypes","filesDisabledTypesDefault","filesDefaultFormat",`, \
    `"filesDisabledExtensions","filesMaxFileSize","filesDefaultExpiration","filesMaxExpiration",`, \
    `"filesAssumeMimetypes","filesDefaultDateFormat","filesRemoveGpsMetadata",`, \
    `"filesRandomWordsNumAdjectives","filesRandomWordsSeparator","filesDefaultCompressionFormat",`, \
    `"filesMaxFilesPerUpload","filesExtensionlessUrls","urlsRoute","urlsLength","fileRequestsRoute",`, \
    `"featuresImageCompression","featuresRobotsTxt","featuresHealthcheck","featuresFileRequests",`, \
    `"featuresUserRegistration","featuresOauthRegistration","featuresDeleteOnMaxViews",`, \
    `"featuresThumbnailsEnabled","featuresThumbnailsNumberThreads","featuresThumbnailsFormat",`, \
    `"featuresThumbnailsInstantaneous","featuresMetricsEnabled","featuresMetricsAdminOnly",`, \
    `"featuresMetricsShowUserSpecific","featuresVersionChecking","invitesEnabled","invitesLength",`, \
    `"websiteTitle","websiteTitleLogo","websiteExternalLinks","websiteLoginBackground",`, \
    `"websiteLoginBackgroundBlur","websiteDefaultAvatar","websiteTos","websiteThemeDefault",`, \
    `"websiteThemeDark","websiteThemeLight","oauthBypassLocalLogin","oauthLoginOnly",`, \
    `"oauthDiscordClientId","oauthDiscordClientSecret","oauthDiscordRedirectUri",`, \
    `"oauthDiscordAllowedIds","oauthDiscordDeniedIds","oauthGoogleClientId",`, \
    `"oauthGoogleClientSecret","oauthGoogleRedirectUri","oauthGithubClientId",`, \
    `"oauthGithubClientSecret","oauthGithubRedirectUri","oauthOidcClientId","oauthOidcClientSecret",`, \
    `"oauthOidcAuthorizeUrl","oauthOidcTokenUrl","oauthOidcUserinfoUrl","oauthOidcEndSessionUrl",`, \
    `"oauthOidcRedirectUri","mfaTotpEnabled","mfaTotpIssuer","mfaPasskeysEnabled","mfaPasskeysRpID",`, \
    `"mfaPasskeysOrigin","ratelimitEnabled","ratelimitMax","ratelimitWindow","ratelimitAdminBypass",`, \
    `"ratelimitAllowList","httpWebhookOnUpload","httpWebhookOnShorten","httpWebhookOnFileRequest",`, \
    `"discordWebhookUrl","discordUsername","discordAvatarUrl","discordOnUploadWebhookUrl",`, \
    `"discordOnUploadUsername","discordOnUploadAvatarUrl","discordOnUploadContent",`, \
    `"discordOnUploadEmbed","discordOnShortenWebhookUrl","discordOnShortenUsername",`, \
    `"discordOnShortenAvatarUrl","discordOnShortenContent","discordOnShortenEmbed",`, \
    `"discordOnFileRequestWebhookUrl","discordOnFileRequestUsername","discordOnFileRequestAvatarUrl",`, \
    `"discordOnFileRequestContent","discordOnFileRequestEmbed","pwaEnabled","pwaTitle",`, \
    `"pwaShortName","pwaDescription","pwaThemeColor","pwaBackgroundColor","domains") = (SELECT `, \
    `r."coreTempDirectory",r."coreDefaultDomain",r."coreReturnHttpsUrls",r."coreTrustProxy",`, \
    `r."coreTrustedProxies",r."chunksEnabled",r."chunksMax",r."chunksSize",r."tasksDeleteInterval",`, \
    `r."tasksClearInvitesInterval",r."tasksMaxViewsInterval",r."tasksThumbnailsInterval",`, \
    `r."tasksMetricsInterval",r."tasksCleanThumbnailsInterval",r."filesRoute",r."filesLength",`, \
    `r."filesDisabledTypes",r."filesDisabledTypesDefault",r."filesDefaultFormat",`, \
    `r."filesDisabledExtensions",r."filesMaxFileSize",r."filesDefaultExpiration",`, \
    `r."filesMaxExpiration",r."filesAssumeMimetypes",r."filesDefaultDateFormat",`, \
    `r."filesRemoveGpsMetadata",r."filesRandomWordsNumAdjectives",r."filesRandomWordsSeparator",`, \
    `r."filesDefaultCompressionFormat",r."filesMaxFilesPerUpload",r."filesExtensionlessUrls",`, \
    `r."urlsRoute",r."urlsLength",r."fileRequestsRoute",r."featuresImageCompression",`, \
    `r."featuresRobotsTxt",r."featuresHealthcheck",r."featuresFileRequests",`, \
    `r."featuresUserRegistration",r."featuresOauthRegistration",r."featuresDeleteOnMaxViews",`, \
    `r."featuresThumbnailsEnabled",r."featuresThumbnailsNumberThreads",r."featuresThumbnailsFormat",`, \
    `r."featuresThumbnailsInstantaneous",r."featuresMetricsEnabled",r."featuresMetricsAdminOnly",`, \
    `r."featuresMetricsShowUserSpecific",r."featuresVersionChecking",r."invitesEnabled",`, \
    `r."invitesLength",r."websiteTitle",r."websiteTitleLogo",r."websiteExternalLinks",`, \
    `r."websiteLoginBackground",r."websiteLoginBackgroundBlur",r."websiteDefaultAvatar",`, \
    `r."websiteTos",r."websiteThemeDefault",r."websiteThemeDark",r."websiteThemeLight",`, \
    `r."oauthBypassLocalLogin",r."oauthLoginOnly",r."oauthDiscordClientId",`, \
    `r."oauthDiscordClientSecret",r."oauthDiscordRedirectUri",r."oauthDiscordAllowedIds",`, \
    `r."oauthDiscordDeniedIds",r."oauthGoogleClientId",r."oauthGoogleClientSecret",`, \
    `r."oauthGoogleRedirectUri",r."oauthGithubClientId",r."oauthGithubClientSecret",`, \
    `r."oauthGithubRedirectUri",r."oauthOidcClientId",r."oauthOidcClientSecret",`, \
    `r."oauthOidcAuthorizeUrl",r."oauthOidcTokenUrl",r."oauthOidcUserinfoUrl",`, \
    `r."oauthOidcEndSessionUrl",r."oauthOidcRedirectUri",r."mfaTotpEnabled",r."mfaTotpIssuer",`, \
    `r."mfaPasskeysEnabled",r."mfaPasskeysRpID",r."mfaPasskeysOrigin",r."ratelimitEnabled",`, \
    `r."ratelimitMax",r."ratelimitWindow",r."ratelimitAdminBypass",r."ratelimitAllowList",`, \
    `r."httpWebhookOnUpload",r."httpWebhookOnShorten",r."httpWebhookOnFileRequest",`, \
    `r."discordWebhookUrl",r."discordUsername",r."discordAvatarUrl",r."discordOnUploadWebhookUrl",`, \
    `r."discordOnUploadUsername",r."discordOnUploadAvatarUrl",r."discordOnUploadContent",`, \
    `r."discordOnUploadEmbed",r."discordOnShortenWebhookUrl",r."discordOnShortenUsername",`, \
    `r."discordOnShortenAvatarUrl",r."discordOnShortenContent",r."discordOnShortenEmbed",`, \
    `r."discordOnFileRequestWebhookUrl",r."discordOnFileRequestUsername",`, \
    `r."discordOnFileRequestAvatarUrl",r."discordOnFileRequestContent",r."discordOnFileRequestEmbed",`, \
    `r."pwaEnabled",r."pwaTitle",r."pwaShortName",r."pwaDescription",r."pwaThemeColor",`, \
    `r."pwaBackgroundColor",r."domains" FROM jsonb_populate_record(z, `, \
    `(SELECT COALESCE(jsonb_object_agg(key, CASE `, \
    `WHEN key IN ('filesDisabledExtensions','oauthDiscordAllowedIds','oauthDiscordDeniedIds','domains') AND jsonb_typeof(value) = 'string' THEN (SELECT COALESCE(jsonb_agg(btrim(p)) `, \
    `FILTER (WHERE btrim(p) <> ''), '[]'::jsonb) FROM unnest(string_to_array(value #>> '{}', ',')) u(p)) `, \
    `WHEN key = 'ratelimitAllowList' AND jsonb_typeof(value) = 'string' THEN to_jsonb(string_to_array(value #>> '{}', ',')) `, \
    `WHEN key IN ('websiteDefaultAvatar','mfaPasskeysRpID','mfaPasskeysOrigin') AND btrim(value #>> '{}') = '' THEN 'null'::jsonb `, \
    `WHEN key IN ('chunksMax','chunksSize','tasksDeleteInterval','tasksClearInvitesInterval','tasksMaxViewsInterval','tasksThumbnailsInterval','tasksMetricsInterval','tasksCleanThumbnailsInterval','filesMaxFileSize','filesDefaultExpiration','filesMaxExpiration','mfaPasskeysRpID','mfaPasskeysOrigin') AND jsonb_typeof(value) = 'string' THEN to_jsonb(btrim(value #>> '{}')) `, \
    `WHEN key = 'fileRequestsRoute' THEN to_jsonb(lower(btrim(value #>> '{}'))) `, \
    `WHEN key IN ('discordOnUploadEmbed','discordOnShortenEmbed','discordOnFileRequestEmbed') AND `, \
    `jsonb_typeof(value) = 'object' THEN '{"title":null,"description":null,"footer":null,"color":null,`, \
    `"thumbnail":false,"imageOrVideo":false,"timestamp":false,"url":false}'::jsonb || `, \
    `(SELECT COALESCE(jsonb_object_agg(k, w), '{}'::jsonb) FROM jsonb_each(value) z(k, w) WHERE k IN `, \
    `('title','description','footer','color','thumbnail','imageOrVideo','timestamp','url')) `, \
    `ELSE value END), '{}'::jsonb) FROM jsonb_each($1::jsonb->'b'))) r), "updatedAt" = now()`
    ; rules between settings, on the row as it would be saved
    CHECK `WITH i AS (SELECT CASE `, \
    `WHEN "mfaPasskeysEnabled" AND COALESCE("mfaPasskeysRpID", '') = '' THEN 'RP ID is required when passkeys are enabled' `, \
    `WHEN "mfaPasskeysEnabled" AND COALESCE("mfaPasskeysOrigin", '') = '' THEN 'Origin is required when passkeys are enabled' `, \
    `WHEN (SELECT r[1]::numeric * CASE WHEN r[2] IN ('','ms','msec','msecs','millisecond','milliseconds') THEN 1::numeric WHEN r[2] IN ('s','sec','secs','second','seconds') THEN 1000::numeric WHEN r[2] IN ('m','min','mins','minute','minutes') THEN 60000::numeric WHEN r[2] IN ('h','hr','hrs','hour','hours') THEN 3600000::numeric WHEN r[2] IN ('d','day','days') THEN 86400000::numeric WHEN r[2] IN ('w','week','weeks') THEN 604800000::numeric WHEN r[2] IN ('mo','month','months') THEN 2629800000::numeric WHEN r[2] IN ('y','yr','yrs','year','years') THEN 31557600000::numeric END FROM (SELECT regexp_match(lower(btrim("filesDefaultExpiration")), '^([0-9]*[.]?[0-9]+) *([a-z]*)$') AS r) p) > (SELECT r[1]::numeric * CASE WHEN r[2] IN ('','ms','msec','msecs','millisecond','milliseconds') THEN 1::numeric WHEN r[2] IN ('s','sec','secs','second','seconds') THEN 1000::numeric WHEN r[2] IN ('m','min','mins','minute','minutes') THEN 60000::numeric WHEN r[2] IN ('h','hr','hrs','hour','hours') THEN 3600000::numeric WHEN r[2] IN ('d','day','days') THEN 86400000::numeric WHEN r[2] IN ('w','week','weeks') THEN 604800000::numeric WHEN r[2] IN ('mo','month','months') THEN 2629800000::numeric WHEN r[2] IN ('y','yr','yrs','year','years') THEN 31557600000::numeric END FROM (SELECT regexp_match(lower(btrim("filesMaxExpiration")), '^([0-9]*[.]?[0-9]+) *([a-z]*)$') AS r) p) THEN 'filesDefaultExpiration must be less than or equal to filesMaxExpiration' `, \
    `WHEN "filesRoute" <> '/' AND lower("filesRoute") = lower("urlsRoute") THEN 'filesRoute and urlsRoute cannot match unless both are /' `, \
    `WHEN "fileRequestsRoute" IN (lower("filesRoute"), lower("urlsRoute")) THEN 'fileRequestsRoute cannot match filesRoute or urlsRoute' `, \
    `END AS message FROM "Zipline" LIMIT 1) SELECT 1022, NULL::text, NULL::text, `, \
    `jsonb_build_array(jsonb_build_object('path', '[]'::jsonb, 'message', message))::text FROM i `, \
    `WHERE message IS NOT NULL AND $1::jsonb IS NOT NULL`
    REPLY SETTINGS_REPLY
    CALL_AFTER settings_changed_reply
END_ENDPOINT
