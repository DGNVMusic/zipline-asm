; "zipline ctl <command>": upstream's ziplinectl (src/ctl), without the commands
; of the embedded database. It reads and changes the database directly, so it
; works whether or not the server is running.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern write_all, cstr_len, mem_eq, mem_copy, pct_encode, env_setting
extern sb_init, sb_put, sb_putc, sb_put_u64, json_escape, json_parse, json_write
extern db_exec, db_text, db_script, db_q, db_params, db_arena_ready
extern arena_init, arena_reset, password_hash, mime_guess
extern ds_s3, ds_size, ds_put
extern dir_each, data_path, bytes_text, time_mono_ms, make_cuid
extern st_secret, st_temp_dir, st_datasource_dir, st_default_avatar, st_website_tos
extern st_files_route, st_urls_route, st_extensionless, st_tampered
extern cfg_port, cfg_host_ptr, cfg_host_len, utf8_valid, parse_u64, fmt_u64, req_arena

%define OUT_SIZE (4 << 20)
%define STAT_BYTES 144
%define S_IFDIR 0x4000

section .rodata
LSTR newline, 10
LSTR usage, {"Usage: zipline ctl <command>", 10, \
    "  read-config [-f]                               the configuration as JSON, as the server sees it", 10, \
    "  list-users [-f] [-e key...] [-i user_id]       all users; -e list shows the extra keys", 10, \
    "  set-user -i <user_id> <property> <value>       username, password, role, avatar, token or totpSecret", 10, \
    "  import-dir [-i user_id] [-f folder_id] [--skip-db] [--skip-ds] <directory>", 10, \
    "  export-config [-y] [-d]                        the settings as environment variables", 10}
LSTR a_read_config, "read-config"
LSTR a_list_users, "list-users"
LSTR a_set_user, "set-user"
LSTR a_import_dir, "import-dir"
LSTR a_export_config, "export-config"
LSTR o_i, "-i"
LSTR o_id, "--id"
LSTR o_f, "-f"
LSTR o_format, "--format"
LSTR o_folder, "--folder"
LSTR o_e, "-e"
LSTR o_extra, "--extra"
LSTR o_skip_db, "--skip-db"
LSTR o_skip_ds, "--skip-ds"
LSTR o_y, "-y"
LSTR o_yml, "--yml"
LSTR o_d, "-d"
LSTR o_defaults, "--show-defaults"
LSTR v_list, "list"
LSTR v_true, "true"
LSTR v_false, "false"
LSTR v_password, "password"
LSTR v_role, "role"
LSTR v_local, "local"
LSTR v_thumbnail, ".thumbnail"
LSTR v_octet, "application/octet-stream"
LSTR m_no_database, "could not reach the database"
LSTR m_unsupported, "Unsupported field: "
LSTR m_no_user, "User not found"
LSTR m_bad_role, "Invalid role: "
LSTR m_boolean, "Invalid value: true and false are read as booleans, which this field does not take"
LSTR m_not_saved, "The change was refused by the database"
LSTR m_not_directory, "Not a directory: "
LSTR m_no_admin, {'No superadmin found or "administrator" user.'}
LSTR m_first_admin, {'No "administrator" found, using '}
LSTR m_no_folder, "Folder not found: "
LSTR m_in_use, "A file name is already in use. No files imported."
LSTR m_bad_name, "Skipping a file whose name is not UTF-8"
LSTR m_copy_failed, "Could not copy a file into the datasource: "
LSTR m_secret_default, "changethis"
LSTR k_database_url, "DATABASE_URL"
LSTR k_db_user, "DATABASE_USERNAME"
LSTR k_db_pass, "DATABASE_PASSWORD"
LSTR k_db_host, "DATABASE_HOST"
LSTR k_db_port, "DATABASE_PORT"
LSTR k_db_name, "DATABASE_NAME"
LSTR list_keys, {"Listing possible keys:", 10, "id", 10, "username", 10, "createdAt", 10, \
    "updatedAt", 10, "role", 10, "view", 10, "avatar", 10, "quickLinks", 10, "sessions", 10, \
    "oauthProviders", 10, "totpEnabled", 10, "passkeys", 10, "quota"}

; ----------------------------------------------------------------- the SQL ---

%define ISO(c) TS_OPEN, c, TS_CLOSE

; $1: what the environment overrides; $2: what only the environment holds
%define K_(col, d) `COALESCE(m->'`, col, `', '`, d, `'::jsonb)`
%define N_(col) `m->'`, col, `'`
%define HOOK(p) `CASE WHEN m ?| ARRAY['`, p, `WebhookUrl', '`, p, `Username', '`, p, `AvatarUrl', '`, \
    p, `Content', '`, p, `Embed'] THEN jsonb_build_object('webhookUrl', m->'`, p, `WebhookUrl', `, \
    `'username', m->'`, p, `Username', 'avatarUrl', m->'`, p, `AvatarUrl', 'content', m->'`, p, \
    `Content', 'embed', CASE WHEN m ? '`, p, `Embed' THEN '{"title":null,"description":null,`, \
    `"footer":null,"color":null,"thumbnail":false,"imageOrVideo":false,"timestamp":false,`, \
    `"url":false}'::jsonb || (m->'`, p, `Embed') END) END`
%define PROVIDER(p) `CASE WHEN m ? '`, p, `ClientId' THEN jsonb_strip_nulls(jsonb_build_object(`, \
    `'clientId', m->'`, p, `ClientId', 'clientSecret', m->'`, p, `ClientSecret')) `, \
    `|| jsonb_build_object('redirectUri', m->'`, p, `RedirectUri') ELSE '{}' END`

SQL sql_config, `WITH z AS (SELECT jsonb_strip_nulls(to_jsonb(t) || $1::jsonb) AS m, $2::jsonb AS p `, \
    `FROM "Zipline" t LIMIT 1) SELECT jsonb_build_object(`, \
    `'core', jsonb_build_object('port', p->'port', 'hostname', p->'hostname', 'secret', p->'secret', `, \
    `'returnHttpsUrls', `, K_("coreReturnHttpsUrls", `false`), `, 'defaultDomain', `, \
    N_("coreDefaultDomain"), `, 'tempDirectory', p->'temp', 'trustProxy', `, \
    K_("coreTrustProxy", `false`), `, 'trustedProxies', `, K_("coreTrustedProxies", `[]`), \
    `, 'databaseUrl', p->'databaseUrl', 'database', '{"username":null,"password":null,"host":null,`, \
    `"port":null,"name":null}'::jsonb), `, \
    `'chunks', jsonb_build_object('max', `, K_("chunksMax", `"95mb"`), `, 'size', `, \
    K_("chunksSize", `"25mb"`), `, 'enabled', `, K_("chunksEnabled", `true`), `), `, \
    `'tasks', jsonb_build_object('deleteInterval', `, K_("tasksDeleteInterval", `"30min"`), \
    `, 'clearInvitesInterval', `, K_("tasksClearInvitesInterval", `"30min"`), \
    `, 'maxViewsInterval', `, K_("tasksMaxViewsInterval", `"30min"`), `, 'thumbnailsInterval', `, \
    K_("tasksThumbnailsInterval", `"30min"`), `, 'metricsInterval', `, \
    K_("tasksMetricsInterval", `"30min"`), `, 'cleanThumbnailsInterval', `, \
    K_("tasksCleanThumbnailsInterval", `"1d"`), `), `, \
    `'files', jsonb_build_object('route', `, K_("filesRoute", `"/u"`), `, 'length', `, \
    K_("filesLength", `6`), `, 'defaultFormat', `, K_("filesDefaultFormat", `"random"`), \
    `, 'disabledTypes', `, K_("filesDisabledTypes", `[]`), `, 'disabledTypesDefault', `, \
    N_("filesDisabledTypesDefault"), `, 'disabledExtensions', `, \
    K_("filesDisabledExtensions", `[]`), `, 'maxFileSize', `, K_("filesMaxFileSize", `"100mb"`), \
    `, 'defaultExpiration', `, N_("filesDefaultExpiration"), `, 'maxExpiration', `, \
    N_("filesMaxExpiration"), `, 'assumeMimetypes', `, K_("filesAssumeMimetypes", `false`), \
    `, 'defaultDateFormat', `, K_("filesDefaultDateFormat", `"YYYY-MM-DD_HH:mm:ss"`), \
    `, 'removeGpsMetadata', `, K_("filesRemoveGpsMetadata", `false`), \
    `, 'randomWordsNumAdjectives', `, K_("filesRandomWordsNumAdjectives", `3`), \
    `, 'randomWordsSeparator', `, K_("filesRandomWordsSeparator", `"-"`), \
    `, 'defaultCompressionFormat', `, K_("filesDefaultCompressionFormat", `"jpg"`), \
    `, 'maxFilesPerUpload', `, K_("filesMaxFilesPerUpload", `1000`), `, 'extensionlessUrls', `, \
    K_("filesExtensionlessUrls", `false`), `), `, \
    `'urls', jsonb_build_object('route', `, K_("urlsRoute", `"/go"`), `, 'length', `, \
    K_("urlsLength", `6`), `), 'fileRequests', jsonb_build_object('route', `, \
    K_("fileRequestsRoute", `"/request"`), `), `, \
    `'datasource', jsonb_build_object('type', 'local', 'local', jsonb_build_object('directory', p->'directory')), `, \
    `'features', jsonb_build_object('imageCompression', `, K_("featuresImageCompression", `true`), \
    `, 'robotsTxt', `, K_("featuresRobotsTxt", `false`), `, 'healthcheck', `, \
    K_("featuresHealthcheck", `true`), `, 'fileRequests', `, K_("featuresFileRequests", `true`), \
    `, 'userRegistration', `, K_("featuresUserRegistration", `false`), `, 'oauthRegistration', `, \
    K_("featuresOauthRegistration", `false`), `, 'deleteOnMaxViews', `, \
    K_("featuresDeleteOnMaxViews", `true`), `, 'thumbnails', jsonb_build_object('enabled', `, \
    K_("featuresThumbnailsEnabled", `true`), `, 'num_threads', `, \
    K_("featuresThumbnailsNumberThreads", `4`), `, 'format', `, \
    K_("featuresThumbnailsFormat", `"jpg"`), `, 'instantaneous', `, \
    K_("featuresThumbnailsInstantaneous", `false`), `), 'metrics', jsonb_build_object('enabled', `, \
    K_("featuresMetricsEnabled", `true`), `, 'adminOnly', `, \
    K_("featuresMetricsAdminOnly", `false`), `, 'showUserSpecific', `, \
    K_("featuresMetricsShowUserSpecific", `true`), `), 'versionChecking', `, \
    K_("featuresVersionChecking", `true`), `), `, \
    `'domains', `, K_("domains", `[]`), `, `, \
    `'invites', jsonb_build_object('enabled', `, K_("invitesEnabled", `true`), `, 'length', `, \
    K_("invitesLength", `8`), `), `, \
    `'website', jsonb_build_object('title', `, K_("websiteTitle", `"Zipline"`), `, 'titleLogo', `, \
    N_("websiteTitleLogo"), `, 'externalLinks', COALESCE((SELECT jsonb_agg(jsonb_build_object(`, \
    `'name', l->'name', 'url', l->'url') ORDER BY i) FROM jsonb_array_elements(m->'websiteExternalLinks') `, \
    `WITH ORDINALITY x(l, i)), CASE WHEN m ? 'websiteExternalLinks' THEN '[]'::jsonb ELSE `, \
    `'[{"name":"GitHub","url":"https://github.com/diced/zipline"},`, \
    `{"name":"Documentation","url":"https://zipline.diced.sh"}]'::jsonb END), 'loginBackground', `, \
    N_("websiteLoginBackground"), `, 'loginBackgroundBlur', `, \
    K_("websiteLoginBackgroundBlur", `true`), `, 'defaultAvatar', p->'avatar', 'tos', p->'tos', `, \
    `'theme', jsonb_build_object('default', `, K_("websiteThemeDefault", `"system"`), `, 'dark', `, \
    K_("websiteThemeDark", `"builtin:dark_blue"`), `, 'light', `, \
    K_("websiteThemeLight", `"builtin:light_blue"`), `)), `, \
    `'mfa', jsonb_build_object('totp', jsonb_build_object('enabled', `, \
    K_("mfaTotpEnabled", `false`), `, 'issuer', `, K_("mfaTotpIssuer", `"Zipline"`), `), `, \
    `'passkeys', jsonb_build_object('enabled', `, K_("mfaPasskeysEnabled", `false`), `, 'rpID', `, \
    N_("mfaPasskeysRpID"), `, 'origin', `, N_("mfaPasskeysOrigin"), `)), `, \
    `'oauth', jsonb_build_object('bypassLocalLogin', `, K_("oauthBypassLocalLogin", `false`), \
    `, 'loginOnly', `, K_("oauthLoginOnly", `false`), `, 'discord', CASE WHEN m ? 'oauthDiscordClientId' `, \
    `THEN jsonb_build_object('clientId', m->'oauthDiscordClientId', 'clientSecret', `, \
    `m->'oauthDiscordClientSecret', 'redirectUri', m->'oauthDiscordRedirectUri', 'allowedIds', `, \
    K_("oauthDiscordAllowedIds", `[]`), `, 'deniedIds', `, K_("oauthDiscordDeniedIds", `[]`), `) `, \
    `ELSE jsonb_strip_nulls(jsonb_build_object('allowedIds', m->'oauthDiscordAllowedIds', `, \
    `'deniedIds', m->'oauthDiscordDeniedIds')) END, `, \
    `'github', `, PROVIDER("oauthGithub"), `, 'google', `, PROVIDER("oauthGoogle"), `, `, \
    `'oidc', CASE WHEN m ? 'oauthOidcClientId' THEN jsonb_build_object(`, \
    `'clientId', m->'oauthOidcClientId', 'clientSecret', m->'oauthOidcClientSecret', `, \
    `'authorizeUrl', m->'oauthOidcAuthorizeUrl', 'userinfoUrl', m->'oauthOidcUserinfoUrl', `, \
    `'tokenUrl', m->'oauthOidcTokenUrl', 'endSessionUrl', m->'oauthOidcEndSessionUrl', `, \
    `'redirectUri', m->'oauthOidcRedirectUri') ELSE '{}' END), `, \
    `'discord', CASE WHEN EXISTS (SELECT 1 FROM jsonb_object_keys(m) k WHERE k ~ '^discord') THEN `, \
    `jsonb_build_object('webhookUrl', m->'discordWebhookUrl', 'username', m->'discordUsername', `, \
    `'avatarUrl', m->'discordAvatarUrl', 'onUpload', `, HOOK("discordOnUpload"), `, 'onShorten', `, \
    HOOK("discordOnShorten"), `, 'onFileRequest', `, HOOK("discordOnFileRequest"), `) END, `, \
    `'ratelimit', jsonb_build_object('enabled', `, K_("ratelimitEnabled", `true`), `, 'max', `, \
    K_("ratelimitMax", `10`), `, 'window', `, N_("ratelimitWindow"), `, 'adminBypass', `, \
    K_("ratelimitAdminBypass", `true`), `, 'allowList', `, K_("ratelimitAllowList", `[]`), `), `, \
    `'httpWebhook', jsonb_build_object('onUpload', `, N_("httpWebhookOnUpload"), `, 'onShorten', `, \
    N_("httpWebhookOnShorten"), `, 'onFileRequest', `, N_("httpWebhookOnFileRequest"), `), `, \
    `'pwa', jsonb_build_object('enabled', `, K_("pwaEnabled", `true`), `, 'title', `, \
    K_("pwaTitle", `"Zipline"`), `, 'shortName', `, K_("pwaShortName", `"Zipline"`), \
    `, 'description', `, K_("pwaDescription", `"Zipline"`), `, 'themeColor', `, \
    K_("pwaThemeColor", `"#000000"`), `, 'backgroundColor', `, \
    K_("pwaBackgroundColor", `"#000000"`), `))::text FROM z`

; export-config: column, variable, kind (b n s a j), the default of an empty setup
%define V(c, e, k, d) `('`, c, `', '`, e, `', '`, k, `', '`, d, `'),`
%define VN(c, e, k) `('`, c, `', '`, e, `', '`, k, `', NULL),`

SQL sql_export, `WITH s(col, env, kind, def) AS (VALUES `, \
    V("coreReturnHttpsUrls", "CORE_RETURN_HTTPS_URLS", "b", `false`), \
    VN("coreDefaultDomain", "CORE_DEFAULT_DOMAIN", "s"), \
    `('coreTempDirectory', 'CORE_TEMP_DIRECTORY', 's', to_jsonb($1::text)::text), `, \
    V("coreTrustProxy", "CORE_TRUST_PROXY", "b", `false`), \
    V("coreTrustedProxies", "CORE_TRUSTED_PROXIES", "a", `[]`), \
    V("chunksMax", "CHUNKS_MAX", "s", `"95mb"`), V("chunksSize", "CHUNKS_SIZE", "s", `"25mb"`), \
    V("chunksEnabled", "CHUNKS_ENABLED", "b", `true`), \
    V("tasksDeleteInterval", "TASKS_DELETE_INTERVAL", "s", `"30min"`), \
    V("tasksClearInvitesInterval", "TASKS_CLEAR_INVITES_INTERVAL", "s", `"30min"`), \
    V("tasksMaxViewsInterval", "TASKS_MAX_VIEWS_INTERVAL", "s", `"30min"`), \
    V("tasksThumbnailsInterval", "TASKS_THUMBNAILS_INTERVAL", "s", `"30min"`), \
    V("tasksMetricsInterval", "TASKS_METRICS_INTERVAL", "s", `"30min"`), \
    V("tasksCleanThumbnailsInterval", "TASKS_CLEAN_THUMBNAILS_INTERVAL", "s", `"1d"`), \
    V("filesRoute", "FILES_ROUTE", "s", `"/u"`), V("filesLength", "FILES_LENGTH", "n", `6`), \
    V("filesDefaultFormat", "FILES_DEFAULT_FORMAT", "s", `"random"`), \
    V("filesDisabledTypes", "FILES_DISABLED_TYPES", "a", `[]`), \
    VN("filesDisabledTypesDefault", "FILES_DISABLED_TYPES_DEFAULT", "s"), \
    V("filesDisabledExtensions", "FILES_DISABLED_EXTENSIONS", "a", `[]`), \
    V("filesMaxFileSize", "FILES_MAX_FILE_SIZE", "s", `"100mb"`), \
    VN("filesDefaultExpiration", "FILES_DEFAULT_EXPIRATION", "s"), \
    VN("filesMaxExpiration", "FILES_MAX_EXPIRATION", "s"), \
    V("filesAssumeMimetypes", "FILES_ASSUME_MIMETYPES", "b", `false`), \
    V("filesDefaultDateFormat", "FILES_DEFAULT_DATE_FORMAT", "s", `"YYYY-MM-DD_HH:mm:ss"`), \
    V("filesRemoveGpsMetadata", "FILES_REMOVE_GPS_METADATA", "b", `false`), \
    V("filesRandomWordsNumAdjectives", "FILES_RANDOM_WORDS_NUM_ADJECTIVES", "n", `3`), \
    V("filesRandomWordsSeparator", "FILES_RANDOM_WORDS_SEPARATOR", "s", `"-"`), \
    V("filesDefaultCompressionFormat", "FILES_DEFAULT_COMPRESSION_FORMAT", "s", `"jpg"`), \
    V("filesMaxFilesPerUpload", "FILES_MAX_FILES_PER_UPLOAD", "n", `1000`), \
    V("filesExtensionlessUrls", "FILES_EXTENSIONLESS_URLS", "b", `false`), \
    V("urlsRoute", "URLS_ROUTE", "s", `"/go"`), V("urlsLength", "URLS_LENGTH", "n", `6`), \
    V("fileRequestsRoute", "FILE_REQUESTS_ROUTE", "s", `"/request"`), \
    V("featuresImageCompression", "FEATURES_IMAGE_COMPRESSION", "b", `true`), \
    V("featuresRobotsTxt", "FEATURES_ROBOTS_TXT", "b", `false`), \
    V("featuresHealthcheck", "FEATURES_HEALTHCHECK", "b", `true`), \
    V("featuresFileRequests", "FEATURES_FILE_REQUESTS", "b", `true`), \
    V("featuresUserRegistration", "FEATURES_USER_REGISTRATION", "b", `false`), \
    V("featuresOauthRegistration", "FEATURES_OAUTH_REGISTRATION", "b", `false`), \
    V("featuresDeleteOnMaxViews", "FEATURES_DELETE_ON_MAX_VIEWS", "b", `true`), \
    V("featuresThumbnailsEnabled", "FEATURES_THUMBNAILS_ENABLED", "b", `true`), \
    V("featuresThumbnailsNumberThreads", "FEATURES_THUMBNAILS_NUM_THREADS", "n", `4`), \
    V("featuresThumbnailsFormat", "FEATURES_THUMBNAILS_FORMAT", "s", `"jpg"`), \
    V("featuresThumbnailsInstantaneous", "FEATURES_THUMBNAILS_INSTANTANEOUS", "b", `false`), \
    V("featuresMetricsEnabled", "FEATURES_METRICS_ENABLED", "b", `true`), \
    V("featuresMetricsAdminOnly", "FEATURES_METRICS_ADMIN_ONLY", "b", `false`), \
    V("featuresMetricsShowUserSpecific", "FEATURES_METRICS_SHOW_USER_SPECIFIC", "b", `true`), \
    V("featuresVersionChecking", "FEATURES_VERSION_CHECKING", "b", `true`), \
    V("domains", "DOMAINS", "a", `[]`), V("invitesEnabled", "INVITES_ENABLED", "b", `true`), \
    V("invitesLength", "INVITES_LENGTH", "n", `8`), \
    V("websiteTitle", "WEBSITE_TITLE", "s", `"Zipline"`), \
    VN("websiteTitleLogo", "WEBSITE_TITLE_LOGO", "s"), \
    VN("websiteExternalLinks", "WEBSITE_EXTERNAL_LINKS", "j"), \
    VN("websiteLoginBackground", "WEBSITE_LOGIN_BACKGROUND", "s"), \
    V("websiteLoginBackgroundBlur", "WEBSITE_LOGIN_BACKGROUND_BLUR", "b", `true`), \
    VN("websiteDefaultAvatar", "WEBSITE_DEFAULT_AVATAR", "s"), \
    VN("websiteTos", "WEBSITE_TOS", "s"), \
    V("websiteThemeDefault", "WEBSITE_THEME_DEFAULT", "s", `"system"`), \
    V("websiteThemeDark", "WEBSITE_THEME_DARK", "s", `"builtin:dark_blue"`), \
    V("websiteThemeLight", "WEBSITE_THEME_LIGHT", "s", `"builtin:light_blue"`), \
    V("oauthBypassLocalLogin", "OAUTH_BYPASS_LOCAL_LOGIN", "b", `false`), \
    V("oauthLoginOnly", "OAUTH_LOGIN_ONLY", "b", `false`), \
    VN("oauthDiscordClientId", "OAUTH_DISCORD_CLIENT_ID", "s"), \
    VN("oauthDiscordClientSecret", "OAUTH_DISCORD_CLIENT_SECRET", "s"), \
    VN("oauthDiscordRedirectUri", "OAUTH_DISCORD_REDIRECT_URI", "s"), \
    VN("oauthDiscordAllowedIds", "OAUTH_DISCORD_ALLOWED_IDS", "a"), \
    VN("oauthDiscordDeniedIds", "OAUTH_DISCORD_DENIED_IDS", "a"), \
    VN("oauthGoogleClientId", "OAUTH_GOOGLE_CLIENT_ID", "s"), \
    VN("oauthGoogleClientSecret", "OAUTH_GOOGLE_CLIENT_SECRET", "s"), \
    VN("oauthGoogleRedirectUri", "OAUTH_GOOGLE_REDIRECT_URI", "s"), \
    VN("oauthGithubClientId", "OAUTH_GITHUB_CLIENT_ID", "s"), \
    VN("oauthGithubClientSecret", "OAUTH_GITHUB_CLIENT_SECRET", "s"), \
    VN("oauthGithubRedirectUri", "OAUTH_GITHUB_REDIRECT_URI", "s"), \
    VN("oauthOidcClientId", "OAUTH_OIDC_CLIENT_ID", "s"), \
    VN("oauthOidcClientSecret", "OAUTH_OIDC_CLIENT_SECRET", "s"), \
    VN("oauthOidcAuthorizeUrl", "OAUTH_OIDC_AUTHORIZE_URL", "s"), \
    VN("oauthOidcUserinfoUrl", "OAUTH_OIDC_USERINFO_URL", "s"), \
    VN("oauthOidcTokenUrl", "OAUTH_OIDC_TOKEN_URL", "s"), \
    VN("oauthOidcEndSessionUrl", "OAUTH_OIDC_END_SESSION_URL", "s"), \
    VN("oauthOidcRedirectUri", "OAUTH_OIDC_REDIRECT_URI", "s"), \
    V("mfaTotpEnabled", "MFA_TOTP_ENABLED", "b", `false`), \
    V("mfaTotpIssuer", "MFA_TOTP_ISSUER", "s", `"Zipline"`), \
    V("mfaPasskeysEnabled", "MFA_PASSKEYS_ENABLED", "b", `false`), \
    VN("mfaPasskeysRpID", "MFA_PASSKEYS_RP_ID", "s"), \
    VN("mfaPasskeysOrigin", "MFA_PASSKEYS_ORIGIN", "s"), \
    V("ratelimitEnabled", "RATELIMIT_ENABLED", "b", `true`), \
    V("ratelimitMax", "RATELIMIT_MAX", "n", `10`), \
    VN("ratelimitWindow", "RATELIMIT_WINDOW", "n"), \
    V("ratelimitAdminBypass", "RATELIMIT_ADMIN_BYPASS", "b", `true`), \
    V("ratelimitAllowList", "RATELIMIT_ALLOW_LIST", "a", `[]`), \
    VN("httpWebhookOnUpload", "HTTP_WEBHOOK_ON_UPLOAD", "s"), \
    VN("httpWebhookOnShorten", "HTTP_WEBHOOK_ON_SHORTEN", "s"), \
    VN("httpWebhookOnFileRequest", "HTTP_WEBHOOK_ON_FILE_REQUEST", "s"), \
    VN("discordWebhookUrl", "DISCORD_WEBHOOK_URL", "s"), \
    VN("discordUsername", "DISCORD_USERNAME", "s"), \
    VN("discordAvatarUrl", "DISCORD_AVATAR_URL", "s"), \
    VN("discordOnUploadWebhookUrl", "DISCORD_ON_UPLOAD_WEBHOOK_URL", "s"), \
    VN("discordOnUploadUsername", "DISCORD_ON_UPLOAD_USERNAME", "s"), \
    VN("discordOnUploadAvatarUrl", "DISCORD_ON_UPLOAD_AVATAR_URL", "s"), \
    VN("discordOnUploadContent", "DISCORD_ON_UPLOAD_CONTENT", "s"), \
    VN("discordOnUploadEmbed", "DISCORD_ON_UPLOAD_EMBED", "j"), \
    VN("discordOnShortenWebhookUrl", "DISCORD_ON_SHORTEN_WEBHOOK_URL", "s"), \
    VN("discordOnShortenUsername", "DISCORD_ON_SHORTEN_USERNAME", "s"), \
    VN("discordOnShortenAvatarUrl", "DISCORD_ON_SHORTEN_AVATAR_URL", "s"), \
    VN("discordOnShortenContent", "DISCORD_ON_SHORTEN_CONTENT", "s"), \
    VN("discordOnShortenEmbed", "DISCORD_ON_SHORTEN_EMBED", "j"), \
    VN("discordOnFileRequestWebhookUrl", "DISCORD_ON_FILE_REQUEST_WEBHOOK_URL", "s"), \
    VN("discordOnFileRequestUsername", "DISCORD_ON_FILE_REQUEST_USERNAME", "s"), \
    VN("discordOnFileRequestAvatarUrl", "DISCORD_ON_FILE_REQUEST_AVATAR_URL", "s"), \
    VN("discordOnFileRequestContent", "DISCORD_ON_FILE_REQUEST_CONTENT", "s"), \
    VN("discordOnFileRequestEmbed", "DISCORD_ON_FILE_REQUEST_EMBED", "j"), \
    V("pwaEnabled", "PWA_ENABLED", "b", `true`), V("pwaTitle", "PWA_TITLE", "s", `"Zipline"`), \
    V("pwaShortName", "PWA_SHORT_NAME", "s", `"Zipline"`), \
    V("pwaDescription", "PWA_DESCRIPTION", "s", `"Zipline"`), \
    V("pwaThemeColor", "PWA_THEME_COLOR", "s", `"#000000"`), \
    `('pwaBackgroundColor', 'PWA_BACKGROUND_COLOR', 's', '"#000000"')), `, \
    `v AS (SELECT s.*, j.value AS raw, j.ord, (SELECT to_json(t.*) FROM "Zipline" t LIMIT 1) AS row `, \
    `FROM s JOIN (SELECT key, value, ordinality AS ord FROM `, \
    `json_each((SELECT to_json(t.*) FROM "Zipline" t LIMIT 1)) WITH ORDINALITY) j ON j.key = s.col), `, \
    `l AS (SELECT ord, env, CASE kind `, \
    `WHEN 'b' THEN raw #>> '{}' WHEN 'n' THEN raw #>> '{}' `, \
    `WHEN 's' THEN '"' || replace(raw #>> '{}', '"', '\\"') || '"' `, \
    `WHEN 'a' THEN CASE WHEN json_array_length(raw) > 0 THEN '"' || replace((SELECT string_agg(e, `, \
    `',' ORDER BY i) FROM json_array_elements_text(raw) WITH ORDINALITY x(e, i)), '"', '\\"') || '"' END `, \
    `ELSE '"' || replace(regexp_replace(raw::jsonb::text, '("(?:[^"\\\\]|\\\\.)*")| ', '\\1', 'g'), `, \
    `'"', '\\"') || '"' END AS shown FROM v WHERE raw::text <> 'null' `, \
    `AND ($3::boolean OR kind IN ('a', 'j') OR def IS NULL OR raw::jsonb <> def::jsonb)) `, \
    `SELECT string_agg($2::text || env || '=' || shown, E'\n' ORDER BY ord) FROM l WHERE shown IS NOT NULL`

%define VIEW_U `COALESCE((SELECT jsonb_object_agg(key, value) FROM jsonb_each(u."view") WHERE key IN `, \
    `('enabled','disableTextFiles','align','showMimetype','showTags','showFolder','content','embed',`, \
    `'embedMediaOnly','embedTitle','embedDescription','embedColor','embedSiteName','discordComponentEmbed')), '{}')`
%define WANTED(k) `(k IN ('id', 'username', 'createdAt', 'updatedAt', 'role') OR k = ANY(string_to_array($2, ' ')))`

; $1: one user's id or NULL; $2: the extra keys asked for
SQL sql_users, `SELECT COALESCE(jsonb_agg((SELECT jsonb_object_agg(k, v) FROM jsonb_each(`, \
    `jsonb_build_object('id', u."id", 'username', u."username", 'createdAt', `, ISO(`u."createdAt"`), \
    `, 'updatedAt', `, ISO(`u."updatedAt"`), `, 'role', u."role", 'view', `, VIEW_U, \
    `, 'quickLinks', u."quickLinks", 'totpEnabled', u."totpSecret" IS NOT NULL, `, \
    `'sessions', COALESCE((SELECT jsonb_agg(to_jsonb(s) - 'oauthProvider' - 'oidcIdToken' `, \
    `|| jsonb_build_object('createdAt', `, ISO(`s."createdAt"`), `)) FROM "UserSession" s `, \
    `WHERE s."userId" = u."id"), '[]'), `, \
    `'oauthProviders', COALESCE((SELECT jsonb_agg(to_jsonb(o) - 'accessToken' - 'refreshToken' `, \
    `|| jsonb_build_object('createdAt', `, ISO(`o."createdAt"`), `, 'updatedAt', `, \
    ISO(`o."updatedAt"`), `)) FROM "OAuthProvider" o WHERE o."userId" = u."id"), '[]'), `, \
    `'passkeys', COALESCE((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('createdAt', `, \
    ISO(`p."createdAt"`), `, 'updatedAt', `, ISO(`p."updatedAt"`), `, 'lastUsed', `, \
    ISO(`p."lastUsed"`), `)) FROM "UserPasskey" p WHERE p."userId" = u."id"), '[]'), `, \
    `'quota', (SELECT to_jsonb(q) || jsonb_build_object('createdAt', `, ISO(`q."createdAt"`), \
    `, 'updatedAt', `, ISO(`q."updatedAt"`), `) FROM "UserQuota" q WHERE q."userId" = u."id")) `, \
    `|| CASE WHEN 'avatar' = ANY(string_to_array($2, ' ')) THEN jsonb_build_object('avatar', u."avatar") `, \
    `ELSE '{}' END) e(k, v) WHERE `, WANTED(k), `) ORDER BY u."createdAt", u."id"), '[]')::text `, \
    `FROM "User" u WHERE $1::text IS NULL OR u."id" = $1`

SQL sql_is_user, `SELECT 1 FROM "User" WHERE "id" = $1`
SQL sql_set_username, `UPDATE "User" SET "username" = $2, "updatedAt" = now() WHERE "id" = $1`
SQL sql_set_password, `WITH s AS (DELETE FROM "UserSession" WHERE "userId" = $1) `, \
    `UPDATE "User" SET "password" = $2, "updatedAt" = now() WHERE "id" = $1`
SQL sql_set_role, `UPDATE "User" SET "role" = $2::"Role", "updatedAt" = now() WHERE "id" = $1`
SQL sql_set_avatar, `UPDATE "User" SET "avatar" = $2, "updatedAt" = now() WHERE "id" = $1`
SQL sql_set_token, `UPDATE "User" SET "token" = $2, "updatedAt" = now() WHERE "id" = $1`
SQL sql_set_totp, `UPDATE "User" SET "totpSecret" = $2, "updatedAt" = now() WHERE "id" = $1`

SQL sql_admin, `SELECT "id", "username", CASE WHEN "username" = 'administrator' THEN 't' ELSE 'f' END `, \
    `FROM "User" WHERE "role" = 'SUPERADMIN' ORDER BY "username" <> 'administrator', "createdAt" LIMIT 1`
SQL sql_folder, `SELECT 1 FROM "Folder" WHERE "id" = $1 AND "userId" = $2`
LSTR sql_dir, `DROP TABLE IF EXISTS pg_temp.zdir; CREATE TEMP TABLE zdir (name text COLLATE "C" PRIMARY KEY, size bigint, type text, id text)`
SQL sql_dir_add, `INSERT INTO zdir VALUES ($1, $2::bigint, $3, $4)`
; $1 owner, $2 folder or NULL, $3 whether names must be free, $4 shared "/", $5 extensionless
SQL sql_dir_insert, `WITH taken AS (SELECT 1 FROM zdir d WHERE $3::boolean AND (EXISTS (SELECT 1 FROM "File" f `, \
    `WHERE f."name" = CASE WHEN $5::boolean THEN COALESCE(NULLIF(split_part(d.name, '.', 1), ''), d.name) `, \
    `ELSE d.name END OR ($5::boolean AND split_part(f."name", '.', 1) = `, \
    `COALESCE(NULLIF(split_part(d.name, '.', 1), ''), d.name))) OR ($4::boolean AND EXISTS `, \
    `(SELECT 1 FROM "Url" u WHERE u."code" = d.name OR u."vanity" = d.name))) `, \
    `UNION ALL SELECT 1 WHERE $3::boolean AND $5::boolean AND (SELECT count(*) <> count(DISTINCT `, \
    `COALESCE(NULLIF(split_part(name, '.', 1), ''), name)) FROM zdir)), `, \
    `ins AS (INSERT INTO "File" ("id", "updatedAt", "name", "type", "size", "userId", "folderId") `, \
    `SELECT d.id, now(), d.name, d.type, d.size, $1, $2 FROM zdir d WHERE NOT EXISTS (SELECT 1 FROM taken) `, \
    `RETURNING 1) SELECT (SELECT count(*) FROM taken), (SELECT count(*) FROM ins)`
SQL sql_dir_totals, `SELECT count(*), COALESCE(sum(size), 0) FROM zdir`
SQL sql_dir_next, `SELECT name, size, type FROM zdir WHERE name > $1 ORDER BY name LIMIT 1`
SQL sql_dir_undo, `DELETE FROM "File" WHERE "id" IN (SELECT id FROM zdir WHERE name >= $1)`

section .data
align 8
properties:
%macro PROPERTY 2
section .rodata
%%n: db %1
%%len equ $ - %%n
section .data
    dq %%n, %%len, %2, %2 %+ _len
%endmacro
    PROPERTY "username", sql_set_username
    PROPERTY "password", sql_set_password
    PROPERTY "role", sql_set_role
    PROPERTY "avatar", sql_set_avatar
    PROPERTY "token", sql_set_token
    PROPERTY "totpSecret", sql_set_totp
properties_end:

section .bss align=16
text_arena: resb ARENA_size
work_arena: resb ARENA_size      ; for the routines that allocate as in a request
out:       resq 1               ; SB*: what is printed
argv:      resq 1
argc:      resq 1
next:      resq 1               ; the next argument to read
opt_id:    resq 2
opt_folder: resq 2
opt_format: resq 1
opt_extra: resq 1               ; SB*
opt_skip_db: resq 1
opt_skip_ds: resq 1
opt_yml:   resq 1
opt_defaults: resq 1
words:     resq 4               ; the positional arguments, (pointer, length)
nwords:    resq 1
cwd:       resb 4096 + 8
source:    resb 8192            ; a file in the directory being imported
source_dir: resq 2
last:      resb 512
last_len:  resq 1
owner:     resb 64
owner_len: resq 1
number:    resb 32
hash:      resb 160
id:        resb 32
done_bytes: resq 1
total_bytes: resq 1
total_files: resq 1
done_files: resq 1
started:   resq 1
failed:    resq 1

section .text

; --------------------------------------------------------------- printing ---

; print(ptr, len): to standard output
print:
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 1
    jmp write_all

; line(ptr, len)
line:
    sub rsp, 8
    call print
    lea rdi, [newline]
    mov esi, 1
    call print
    add rsp, 8
    ret

; complain(ptr, len [, rdx, rcx]): a line on standard error, rdx/rcx appended
complain:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdx
    mov r12, rcx
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 2
    call write_all
    test r12, r12
    jz .end
    mov edi, 2
    mov rsi, rbx
    mov rdx, r12
    call write_all
.end:
    mov edi, 2
    lea rsi, [newline]
    mov edx, 1
    call write_all
    add rsp, 8
    pop r12
    pop rbx
    ret

; COMPLAIN message [, ptr, len]
%macro COMPLAIN 1-3 0, 0
    mov rcx, %3
    mov rdx, %2
    lea rdi, [%1]
    mov esi, %1_len
    call complain
%endmacro

; fresh() -> an empty SB over the output arena
fresh:
    push rbx
    lea rdi, [text_arena]
    call arena_reset
    lea rax, [text_arena]
    mov rbx, [rax + ARENA.base]
    mov [out], rbx
    mov rdi, rbx
    lea rsi, [rbx + SB_size]
    mov edx, OUT_SIZE - SB_size
    call sb_init
    mov rax, rbx
    pop rbx
    ret

; pretty(text, len): JSON.stringify(value, null, 2) of compact JSON
pretty:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    lea r13, [rdi + rsi]
    call fresh
    mov rbx, rax
    xor r14d, r14d                  ; depth
    xor r15d, r15d                  ; inside a string
.next:
    cmp r12, r13
    jae .done
    movzx esi, byte [r12]
    inc r12
    mov rdi, rbx
    test r15, r15
    jz .outside
    cmp esi, '\'
    jne .not_escape
    call sb_putc
    movzx esi, byte [r12]
    inc r12
    mov rdi, rbx
    call sb_putc
    jmp .next
.not_escape:
    cmp esi, '"'
    jne .emit
    xor r15d, r15d
    jmp .emit
.outside:
    cmp esi, '"'
    jne .not_quote
    mov r15d, 1
    jmp .emit
.not_quote:
    cmp esi, '{'
    je .open
    cmp esi, '['
    je .open
    cmp esi, '}'
    je .close
    cmp esi, ']'
    je .close
    cmp esi, ','
    je .comma
    cmp esi, ':'
    jne .emit
    call sb_putc
    mov rdi, rbx
    mov esi, ' '
.emit:
    call sb_putc
    jmp .next
.open:
    call sb_putc
    movzx eax, byte [r12]
    cmp al, '}'
    je .empty
    cmp al, ']'
    je .empty
    inc r14
    call .indent
    jmp .next
.empty:
    mov esi, eax
    inc r12
    mov rdi, rbx
    call sb_putc
    jmp .next
.close:
    push rsi
    push rsi
    dec r14
    call .indent
    pop rsi
    pop rsi
    mov rdi, rbx
    call sb_putc
    jmp .next
.comma:
    call sb_putc
    call .indent
    jmp .next
.indent:                            ; a new line at depth r14
    push rbp
    mov rdi, rbx
    mov esi, 10
    call sb_putc
    xor ebp, ebp
.space:
    lea rax, [r14 + r14]
    cmp rbp, rax
    jae .indented
    mov rdi, rbx
    mov esi, ' '
    call sb_putc
    inc rbp
    jmp .space
.indented:
    pop rbp
    ret
.done:
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; print_json(text, len): PostgreSQL's JSON as JavaScript prints it
print_json:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    call fresh                      ; the arena holds the parsed tree as well
    lea rdi, [text_arena]
    mov rsi, rbx
    mov rdx, r12
    call json_parse
    test rax, rax
    js .as_is
    mov r13, rax
    ; the writer's buffer comes out of what the tree left
    lea rdi, [r12 + r12 + 64]
    lea rcx, [text_arena]
    mov rax, [rcx + ARENA.cur]
    mov rdx, rdi
    add rdx, SB_size + 16
    add rdx, rax
    cmp rdx, [rcx + ARENA.end]
    ja .as_is
    mov rbx, rax
    mov r12, rdi
    mov rdi, rax
    lea rsi, [rax + SB_size]
    mov rdx, r12
    call sb_init
    mov rdi, rbx
    mov rsi, r13
    call json_write
    ; `pretty` reuses the arena, so the text is moved past what it writes
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    mov r12, rdx
    lea rcx, [text_arena]
    mov rdi, [rcx + ARENA.end]
    sub rdi, rdx
    mov r13, rdi
    call mem_copy
    cmp qword [opt_format], 0
    je .compact
    mov rdi, r13
    mov rsi, r12
    call pretty
    jmp .out
.compact:
    mov rdi, r13
    mov rsi, r12
    call line
    jmp .out
.as_is:
    mov rdi, rbx
    mov rsi, r12
    call line
.out:
    pop r13
    pop r12
    pop rbx
    ret

; -------------------------------------------------------------- arguments ---

; arg() -> rax = the next argument | 0, rdx = its length
arg:
    push rbx
    mov rax, [next]
    cmp rax, [argc]
    jae .none
    inc qword [next]
    mov rcx, [argv]
    mov rbx, [rcx + rax * 8]
    mov rdi, rbx
    call cstr_len
    mov rdx, rax
    mov rax, rbx
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop rbx
    ret

; IS literal: ZF clear when the argument in (rbx, r12) is this
%macro IS 1
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
%endmacro

; options(command's -f takes a value) -> 1 | 0 when something is missing
options:
    push rbx
    push r12
    push r13
    mov r13, rdi
.next:
    call arg
    test rax, rax
    jz .done
    mov rbx, rax
    mov r12, rdx
%macro OPTION 2
    IS %1
    jnz %2
%endmacro
    OPTION o_i, .id
    OPTION o_id, .id
    test r13, r13
    jz .flag_f
    OPTION o_f, .folder
    OPTION o_folder, .folder
    jmp .rest
.flag_f:
    OPTION o_f, .format
    OPTION o_format, .format
.rest:
    OPTION o_e, .extra
    OPTION o_extra, .extra
    OPTION o_skip_db, .skip_db
    OPTION o_skip_ds, .skip_ds
    OPTION o_y, .yml
    OPTION o_yml, .yml
    OPTION o_d, .defaults
    OPTION o_defaults, .defaults
    mov rax, [nwords]
    cmp rax, 2
    jae .bad
    shl rax, 4
    lea rcx, [words]
    mov [rcx + rax], rbx
    mov [rcx + rax + 8], r12
    inc qword [nwords]
    jmp .next
.id:
    call arg
    test rax, rax
    jz .bad
    mov [opt_id], rax
    mov [opt_id + 8], rdx
    jmp .next
.folder:
    call arg
    test rax, rax
    jz .bad
    mov [opt_folder], rax
    mov [opt_folder + 8], rdx
    jmp .next
.format:
    mov qword [opt_format], 1
    jmp .next
.extra:                             ; every following word that is not an option
    mov rax, [next]
    cmp rax, [argc]
    jae .next
    mov rcx, [argv]
    mov rcx, [rcx + rax * 8]
    cmp byte [rcx], '-'
    je .next
    call arg
    mov rbx, rax
    mov r12, rdx
    mov rdi, [opt_extra]
    mov rsi, rbx
    mov rdx, r12
    call sb_put
    mov rdi, [opt_extra]
    mov esi, ' '
    call sb_putc
    jmp .extra
.skip_db:
    mov qword [opt_skip_db], 1
    jmp .next
.skip_ds:
    mov qword [opt_skip_ds], 1
    jmp .next
.yml:
    mov qword [opt_yml], 1
    jmp .next
.defaults:
    mov qword [opt_defaults], 1
    jmp .next
.bad:
    xor eax, eax
    jmp .out
.done:
    mov eax, 1
.out:
    pop r13
    pop r12
    pop rbx
    ret

; resolve(sb, path, len): the absolute, normalised form, as path.resolve
resolve:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov r14, [rbx + SB.len]         ; where this path starts
    test rdx, rdx
    jz .relative
    cmp byte [rsi], '/'
    je .segment
.relative:
    lea rdi, [cwd]
    mov esi, 4096
    SYSCALL SYS_getcwd
    lea rdi, [cwd]
    call cstr_len
    cmp rax, 1
    jbe .segment                    ; the root adds nothing
    mov rdi, rbx
    lea rsi, [cwd]
    mov rdx, rax
    call sb_put
.segment:
    cmp r12, r13
    jae .done
    cmp byte [r12], '/'
    jne .start
    inc r12
    jmp .segment
.start:
    mov r15, r12
.scan:
    cmp r12, r13
    jae .scanned
    cmp byte [r12], '/'
    je .scanned
    inc r12
    jmp .scan
.scanned:
    mov rdx, r12
    sub rdx, r15
    cmp byte [r15], '.'
    jne .append
    cmp rdx, 1
    je .segment
    cmp rdx, 2
    jne .append
    cmp byte [r15 + 1], '.'
    jne .append
    mov rax, [rbx + SB.len]         ; "..": drop the last segment
    mov rcx, [rbx + SB.ptr]
.pop:
    cmp rax, r14
    jbe .popped
    dec rax
    cmp byte [rcx + rax], '/'
    jne .pop
.popped:
    mov [rbx + SB.len], rax
    jmp .segment
.append:
    mov rdi, rbx
    mov esi, '/'
    call sb_putc
    mov rdi, rbx
    mov rsi, r15
    mov rdx, r12
    sub rdx, r15
    call sb_put
    jmp .segment
.done:
    cmp [rbx + SB.len], r14
    jne .out
    mov rdi, rbx
    mov esi, '/'
    call sb_putc
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------ read-config ---

; member_string(sb, name, len, value, len): `"name":"value",`
member_string:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rcx
    mov r13, r8
    push rsi
    push rdx
    mov esi, '"'
    call sb_putc
    pop rdx
    pop rsi
    mov rdi, rbx
    call sb_put
    mov rdi, rbx
    SBL `":"`
    mov rsi, r12
    mov rdx, r13
    call json_escape
    SBL `",`
    pop r13
    pop r12
    pop rbx
    ret

%macro MEMBER 3
    STRING rsi, edx, %1
    mov rcx, %2
    mov r8, %3
    mov rdi, rbx
    call member_string
%endmacro

; member_path(sb, name, len, setting): `"name":"<resolved>",` or "name":null
member_path:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rcx
    push rsi
    push rdx
    mov esi, '"'
    call sb_putc
    pop rdx
    pop rsi
    mov rdi, rbx
    call sb_put
    mov rdi, rbx
    SBL `":`
    cmp qword [r12 + 8], 0
    jne .path
    SBL "null,"
    jmp .out
.path:
    mov edi, 8192
    call scratch
    mov r13, rax
    mov rdi, rax
    mov rsi, [r12]
    mov rdx, [r12 + 8]
    call resolve
    mov rdi, rbx
    SBL `"`
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call json_escape
    SBL `",`
.out:
    pop r13
    pop r12
    pop rbx
    ret

%macro PATH 2
    STRING rsi, edx, %1
    lea rcx, [%2]
    mov rdi, rbx
    call member_path
%endmacro

; scratch(size) -> an SB in the output arena, after what is there
scratch:
    push rbx
    lea rcx, [text_arena]
    mov rbx, [rcx + ARENA.cur]
    lea rax, [rdi + 63]
    and rax, -16
    add rax, rbx
    mov [rcx + ARENA.cur], rax
    mov rdx, rdi
    mov rdi, rbx
    lea rsi, [rbx + SB_size]
    call sb_init
    mov rax, rbx
    pop rbx
    ret

; database_url(sb): as given, or put together from the DATABASE_ variables
database_url:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    lea rdi, [k_database_url]
    mov esi, k_database_url_len
    call env_setting
    test rax, rax
    jz .parts
    test rdx, rdx
    jz .parts
    mov rdi, rbx
    mov rsi, rax
    call sb_put
    jmp .out
.parts:
%macro PART 3
    lea rdi, [%1]
    mov esi, %1_len
    call env_setting
    mov r12, rax
    mov r13, rdx
    mov rdi, rbx
    SBL %2
    mov rsi, r12
    mov rdx, r13
    mov rdi, rbx
%if %3
    call pct_encode
%else
    call sb_put
%endif
%endmacro
    mov rdi, rbx
    PART k_db_user, "postgresql://", 1
    PART k_db_pass, ":", 1
    PART k_db_host, "@", 0
    PART k_db_port, ":", 0
    PART k_db_name, "/", 0
.out:
    pop r13
    pop r12
    pop rbx
    ret

read_config:
    push rbx
    push r12
    push r13
    call fresh
    mov edi, 32768
    call scratch
    mov r12, rax                    ; {tampered}
    mov rdi, rax
    SBL "{"
    SBM [st_tampered], [st_tampered + 8]
    SBL "}"
    mov edi, 65536
    call scratch
    mov rbx, rax                    ; the values only the environment holds
    mov rdi, rax
    SBL `{"port":`
    mov rsi, [cfg_port]
    call sb_put_u64
    SBL ","
    MEMBER "hostname", [cfg_host_ptr], [cfg_host_len]
    MEMBER "secret", [st_secret], [st_secret + 8]
    mov edi, 8192
    call scratch
    mov r13, rax
    mov rdi, rax
    call database_url
    MEMBER "databaseUrl", [r13 + SB.ptr], [r13 + SB.len]
    PATH "temp", st_temp_dir
    PATH "directory", st_datasource_dir
    PATH "avatar", st_default_avatar
    PATH "tos", st_website_tos
    mov rdi, rbx
    SBL `"end":0}`
    mov rax, [r12 + SB.ptr]
    DBP 0, rax, [r12 + SB.len]
    mov rax, [rbx + SB.ptr]
    DBP 1, rax, [rbx + SB.len]
    DBCALL db_text, sql_config, 2
    test rax, rax
    jle .failed
    mov rdi, rax
    mov rsi, rdx
    call print_json
    xor eax, eax
    jmp .out
.failed:
    COMPLAIN m_no_database
    mov eax, 1
.out:
    pop r13
    pop r12
    pop rbx
    ret

export_config:
    push rbx
    push r12
    call fresh
    mov edi, 8192
    call scratch
    mov rbx, rax
    STRING rsi, edx, "./uploads/.tmp"
    mov rdi, rbx
    call resolve
    mov rax, [rbx + SB.ptr]
    DBP 0, rax, [rbx + SB.len]
    STRING rax, ecx, "- "
    cmp qword [opt_yml], 0
    jne .prefixed
    xor ecx, ecx
.prefixed:
    mov [db_params + 16], rax
    mov [db_params + 24], rcx
    STRING rax, ecx, "false"
    cmp qword [opt_defaults], 0
    je .shown
    STRING rax, ecx, "true"
.shown:
    mov [db_params + 32], rax
    mov [db_params + 40], rcx
    DBCALL db_text, sql_export, 3
    test rax, rax
    js .failed
    jz .nothing
    mov rdi, rax
    mov rsi, rdx
    call line
.nothing:
    xor eax, eax
    jmp .out
.failed:
    COMPLAIN m_no_database
    mov eax, 1
.out:
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- list-users ---

list_users:
    push rbx
    mov rbx, [opt_extra]
    ; -e list
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    STRING rdx, ecx, "list "
    call mem_eq
    test eax, eax
    jz .query
    lea rdi, [list_keys]
    mov esi, list_keys_len
    call line
    xor eax, eax
    jmp .out
.query:
    DBP 0, [opt_id], [opt_id + 8]
    mov rax, [rbx + SB.ptr]
    DBP 1, rax, [rbx + SB.len]
    DBCALL db_text, sql_users, 2
    test rax, rax
    jle .failed
    mov rdi, rax
    mov rsi, rdx
    call print_json
    xor eax, eax
    jmp .out
.failed:
    COMPLAIN m_no_database
    mov eax, 1
.out:
    pop rbx
    ret

; --------------------------------------------------------------- set-user ---

set_user:
    push rbx
    push r12
    push r13
    push r14
    push r15
    cmp qword [nwords], 2
    jne .usage
    cmp qword [opt_id], 0
    je .usage
    mov r12, [words + 16]           ; the value
    mov r13, [words + 24]
    lea rbx, [properties]
.find:
    lea rax, [properties_end]
    cmp rbx, rax
    jae .unsupported
    mov rdi, [words]
    mov rsi, [words + 8]
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call mem_eq
    test eax, eax
    jnz .found
    add rbx, 32
    jmp .find
.found:
    DBP 0, [opt_id], [opt_id + 8]
    DBCALL db_exec, sql_is_user, 1
    test rax, rax
    jnz .database
    cmp qword [db_q + PGQ.nrows], 0
    je .no_user
    ; "true" and "false" become booleans, which no field takes; a password
    ; is hashed before that could matter
    lea rax, [sql_set_password]
    cmp [rbx + 16], rax
    je .password
    mov rdi, r12
    mov rsi, r13
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    test eax, eax
    jnz .boolean
    mov rdi, r12
    mov rsi, r13
    lea rdx, [v_false]
    mov ecx, v_false_len
    call mem_eq
    test eax, eax
    jnz .boolean
    lea rax, [sql_set_role]
    cmp [rbx + 16], rax
    jne .update
    ; a role in any case
    cmp r13, 16
    ja .bad_role
    xor ecx, ecx
.upper:
    cmp rcx, r13
    jae .uppered
    mov al, [r12 + rcx]
    cmp al, 'a'
    jb .keep
    cmp al, 'z'
    ja .keep
    sub al, 32
.keep:
    mov [hash + rcx], al
    inc rcx
    jmp .upper
.uppered:
%macro ROLE 1
    STRING rdx, ecx, %1
    lea rdi, [hash]
    mov rsi, r13
    call mem_eq
    test eax, eax
    jnz .role_ok
%endmacro
    ROLE "USER"
    ROLE "ADMIN"
    ROLE "SUPERADMIN"
    jmp .bad_role
.role_ok:
    lea r14, [hash]
    mov r15, r13
    jmp .store
.password:
    mov rdi, r12
    mov rsi, r13
    lea rdx, [hash]
    call password_hash
    test rax, rax
    js .database
    lea r14, [hash]
    mov r15, rax
    jmp .store
.update:
    mov r14, r12
    mov r15, r13
.store:
    DBP 0, [opt_id], [opt_id + 8]
    DBP 1, r14, r15
    mov rdi, [rbx + 16]
    mov rsi, [rbx + 24]
    mov edx, 2
    call db_exec
    test rax, rax
    jnz .refused
    ; "updated user(id) -> property = value"
    call fresh
    mov rbx, rax
    mov rdi, rax
    SBL "updated user("
    SBM [opt_id], [opt_id + 8]
    SBL ") -> "
    SBM [words], [words + 8]
    SBL " = "
    mov rdi, [words]
    mov rsi, [words + 8]
    lea rdx, [v_password]
    mov ecx, v_password_len
    call mem_eq
    test eax, eax
    jz .plain
    mov rdi, rbx
    SBL "*********"
    jmp .print
.plain:
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call sb_put
.print:
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
    xor eax, eax
    jmp .out
.usage:
    lea rdi, [usage]
    mov esi, usage_len
    call print
    jmp .one
.unsupported:
    COMPLAIN m_unsupported, [words], [words + 8]
    jmp .one
.no_user:
    COMPLAIN m_no_user
    jmp .one
.boolean:
    COMPLAIN m_boolean
    jmp .one
.bad_role:
    COMPLAIN m_bad_role, r12, r13
    jmp .one
.refused:
    COMPLAIN m_not_saved
    jmp .one
.database:
    COMPLAIN m_no_database
.one:
    mov eax, 1
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- import-dir ---

; source_path(name, len) -> the C path of a file of the directory | 0
source_path:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    xor eax, eax
    mov rcx, [source_dir + 8]
    add rcx, r12
    cmp rcx, 8000
    ja .out
    lea rdi, [source]
    mov rsi, [source_dir]
    mov rdx, [source_dir + 8]
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    mov byte [rax], 0
    lea rax, [source]
.out:
    pop r13
    pop r12
    pop rbx
    ret

; add_entry(name, len): a row of zdir for every file of the directory
add_entry:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, STAT_BYTES
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [work_arena]
    call arena_reset
    cmp qword [failed], 0
    jne .out
    cmp r12, 255
    ja .out
    cmp r12, v_thumbnail_len
    jb .wanted
    mov rdi, rbx
    mov rsi, v_thumbnail_len
    lea rdx, [v_thumbnail]
    mov ecx, v_thumbnail_len
    call mem_eq
    test eax, eax
    jnz .out
.wanted:
    mov rdi, rbx
    mov rsi, r12
    call source_path
    test rax, rax
    jz .out
    mov rsi, rax
    mov edi, AT_FDCWD
    mov rdx, rsp
    xor r10d, r10d
    SYSCALL SYS_newfstatat
    test rax, rax
    js .out
    mov eax, [rsp + 24]             ; st_mode
    and eax, S_IFMT
    cmp eax, S_IFREG
    jne .out                        ; only files can be stored
    mov r13, [rsp + 48]             ; st_size
    mov rdi, rbx
    mov rsi, r12
    call utf8_valid
    test eax, eax
    jz .bad_name
    ; the type, from what follows the last '.' (one that starts the name is no
    ; extension)
    mov rcx, r12
.dot:
    dec rcx
    jle .octet
    cmp byte [rbx + rcx], '.'
    jne .dot
    lea rdi, [rbx + rcx + 1]
    mov rsi, r12
    sub rsi, rcx
    dec rsi
    jz .octet
    call mime_guess
    test rax, rax
    jnz .typed
.octet:
    lea rax, [v_octet]
    mov edx, v_octet_len
.typed:
    mov r14, rax
    mov r15, rdx
    DBP 0, rbx, r12
    lea rdi, [number]
    mov rsi, r13
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    mov [db_params + 24], rax
    lea rax, [number]
    mov [db_params + 16], rax
    DBP 2, r14, r15
    lea rdi, [id]
    call make_cuid
    lea rax, [id]
    mov [db_params + 48], rax
    mov qword [db_params + 56], 24
    DBCALL db_exec, sql_dir_add, 4
    test rax, rax
    jz .out
    mov qword [failed], 1
    jmp .out
.bad_name:
    COMPLAIN m_bad_name
.out:
    add rsp, STAT_BYTES
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; size_text(sb, bytes) and rates
%macro SIZE 1
    mov rsi, %1
    mov rdi, rbx
    call bytes_text
%endmacro

; cell(row, n) -> rax, rdx
%macro CELL 2
    mov rax, [%1 + ROW_CELLS + (%2) * CELL_SIZE]
    mov rdx, [%1 + ROW_CELLS + (%2) * CELL_SIZE + 8]
%endmacro

; number_cell(row, n) -> rax
%macro NUMBER 2
    CELL %1, %2
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
%endmacro

; copy_in(from, name, len, type, type_len) -> 0 | -errno: into the datasource,
; never replacing
copy_in:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    mov r12, rsi
    mov r13, rdx
    lea rdi, [work_arena]
    mov rbx, rcx
    mov r15, r8
    call arena_reset
    cmp qword [ds_s3], 0
    je .local
    mov rdi, r12
    mov rsi, r13
    call ds_size
    test rax, rax
    jns .taken
    cmp rax, -ENOENT
    jne .out
    mov rdi, r14
    mov rsi, r12
    mov rdx, r13
    mov rcx, rbx
    mov r8, r15
    call ds_put
    jmp .out
.taken:
    mov rax, -EEXIST
    jmp .out
.local:
    mov rdi, r12
    mov rsi, r13
    call data_path
    mov r15, rax                    ; destination
    mov edi, AT_FDCWD
    mov rsi, r14
    mov edx, O_RDONLY | O_CLOEXEC
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
    mov edi, AT_FDCWD
    mov rsi, r15
    mov edx, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o644
    SYSCALL SYS_openat
    test rax, rax
    js .close_source
    mov r12, rax
.more:
    mov rdi, r12
    mov rsi, rbx
    xor edx, edx
    mov r10d, 1 << 30
    SYSCALL SYS_sendfile
    cmp rax, -EINTR
    je .more
    test rax, rax
    jg .more
    mov r13, rax
    mov rdi, r12
    SYSCALL SYS_close
    mov rax, r13
    test rax, rax
    jz .close_source
    mov r13, rax
    mov edi, AT_FDCWD
    mov rsi, r15
    xor edx, edx
    SYSCALL SYS_unlinkat
    mov rax, r13
.close_source:
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; upload_all() -> 0 | 1: copy what zdir lists, in name order
upload_all:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [last_len], 0
    mov qword [done_bytes], 0
    mov qword [done_files], 0
.next:
    call db_arena_ready
    lea rax, [last]
    mov [db_params], rax
    mov rax, [last_len]
    mov [db_params + 8], rax
    DBCALL db_exec, sql_dir_next, 1
    test rax, rax
    jnz .database
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .done
    CELL r12, 0
    mov [last_len], rdx
    lea rdi, [last]
    mov rsi, rax
    call mem_copy
    NUMBER r12, 1
    mov r13, rax                    ; size
    call fresh
    mov rbx, rax
    mov rdi, rax
    SBL "Uploading "
    lea rsi, [last]
    mov rdx, [last_len]
    call sb_put
    SBL " ("
    SIZE r13
    SBL ")..."
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
    call time_mono_ms
    mov [started], rax
    lea rdi, [last]
    mov rsi, [last_len]
    call source_path
    mov rdi, rax
    CELL r12, 2                     ; its type, for a bucket
    mov rcx, rax
    mov r8, rdx
    lea rsi, [last]
    mov rdx, [last_len]
    call copy_in
    test rax, rax
    jnz .copy_failed
    call time_mono_ms
    sub rax, [started]
    mov r14, rax                    ; milliseconds
    add [done_bytes], r13
    inc qword [done_files]
    call fresh
    mov rbx, rax
    mov rdi, rax
    SBL "Uploaded "
    lea rsi, [last]
    mov rdx, [last_len]
    call sb_put
    SBL " in "
    mov rsi, r14
    call sb_put_u64
    SBL "ms ("
    SIZE r13
    SBL ") "
    mov rsi, [done_files]
    call sb_put_u64
    SBL "/"
    mov rsi, [total_files]
    call sb_put_u64
    SBL " "
    SIZE [done_bytes]
    SBL "/"
    SIZE [total_bytes]
    SBL " "
    mov rax, r13
    imul rax, rax, 1000
    xor edx, edx
    mov rcx, r14
    test rcx, rcx
    jnz .rate
    mov ecx, 1
.rate:
    div rcx
    SIZE rax
    SBL "/s"
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
    jmp .next
.copy_failed:
    COMPLAIN m_copy_failed, 0, 0
    lea rdi, [last]
    mov rsi, [last_len]
    call complain_name
    cmp qword [opt_skip_db], 0
    jne .one
    lea rax, [last]
    mov [db_params], rax
    mov rax, [last_len]
    mov [db_params + 8], rax
    DBCALL db_exec, sql_dir_undo, 1
    jmp .one
.database:
    COMPLAIN m_no_database
.one:
    mov eax, 1
    jmp .out
.done:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

complain_name:
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 2
    jmp complain

import_dir:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, STAT_BYTES
    cmp qword [nwords], 1
    jne .usage
    call fresh
    mov edi, 8192
    call scratch
    mov rbx, rax
    mov rdi, rax
    mov rsi, [words]
    mov rdx, [words + 8]
    call resolve
    mov rdi, rbx
    xor esi, esi
    call sb_putc
    mov rax, [rbx + SB.ptr]
    mov [source_dir], rax
    mov rax, [rbx + SB.len]
    dec rax
    mov [source_dir + 8], rax
    mov edi, AT_FDCWD
    mov rsi, [source_dir]
    mov rdx, rsp
    xor r10d, r10d
    SYSCALL SYS_newfstatat
    test rax, rax
    js .not_directory
    mov eax, [rsp + 24]
    and eax, S_IFMT
    cmp eax, S_IFDIR
    jne .not_directory
    ; the path is kept apart: the output arena is reused below
    mov rsi, [source_dir]
    mov rdx, [source_dir + 8]
    lea rdi, [cwd]
    call mem_copy
    lea rax, [cwd]
    mov [source_dir], rax

    ; whose the files become
    cmp qword [opt_id], 0
    je .admin
    mov rsi, [opt_id]
    mov rdx, [opt_id + 8]
    cmp rdx, 64
    ja .database
    jmp .owned
.admin:
    DBCALL db_exec, sql_admin, 0
    test rax, rax
    jnz .database
    mov r12, [db_q + PGQ.first]
    test r12, r12
    jz .no_admin
    CELL r12, 2
    cmp byte [rax], 't'
    je .found_admin
    call fresh
    mov rbx, rax
    mov rdi, rax
    lea rsi, [m_first_admin]
    mov edx, m_first_admin_len
    call sb_put
    CELL r12, 1
    mov rsi, rax
    call sb_put
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
.found_admin:
    CELL r12, 0
    mov rsi, rax
.owned:
    mov [owner_len], rdx
    lea rdi, [owner]
    call mem_copy

    cmp qword [opt_folder], 0
    je .list
    DBP 0, [opt_folder], [opt_folder + 8]
    lea rax, [owner]
    mov [db_params + 16], rax
    mov rax, [owner_len]
    mov [db_params + 24], rax
    DBCALL db_exec, sql_folder, 2
    test rax, rax
    jnz .database
    cmp qword [db_q + PGQ.nrows], 0
    je .no_folder

.list:
    lea rdi, [sql_dir]
    mov esi, sql_dir_len
    call db_script
    test rax, rax
    jnz .database
    mov qword [failed], 0
    mov rdi, [source_dir]
    lea rsi, [add_entry]
    xor edx, edx
    call dir_each
    test rax, rax
    jnz .not_directory
    cmp qword [failed], 0
    jne .database
    call db_arena_ready
    DBCALL db_exec, sql_dir_totals, 0
    test rax, rax
    jnz .database
    mov r12, [db_q + PGQ.first]
    NUMBER r12, 0
    mov [total_files], rax
    NUMBER r12, 1
    mov [total_bytes], rax

    cmp qword [opt_skip_db], 0
    jne .stored
    xor r13d, r13d                  ; inserted
    cmp qword [total_files], 0
    je .inserted
    lea rax, [owner]
    mov [db_params], rax
    mov rax, [owner_len]
    mov [db_params + 8], rax
    DBP 1, [opt_folder], [opt_folder + 8]
    ; names have to be free when a file is found by its name alone
    xor edi, edi
    cmp qword [st_files_route + 8], 1
    jne .not_shared
    cmp qword [st_urls_route + 8], 1
    sete dil
.not_shared:
    mov r14, rdi                    ; shared
    mov r15, [st_extensionless]
    mov rdi, r14
    or rdi, r15
    call flag
    mov [db_params + 32], rax
    mov [db_params + 40], rdx
    mov rdi, r14
    call flag
    mov [db_params + 48], rax
    mov [db_params + 56], rdx
    mov rdi, r15
    call flag
    mov [db_params + 64], rax
    mov [db_params + 72], rdx
    DBCALL db_exec, sql_dir_insert, 5
    test rax, rax
    jnz .database
    mov r12, [db_q + PGQ.first]
    NUMBER r12, 0
    test rax, rax
    jnz .in_use
    NUMBER r12, 1
    mov r13, rax
.inserted:
    call fresh
    mov rbx, rax
    mov rdi, rax
    SBL "Inserted "
    mov rsi, r13
    call sb_put_u64
    SBL " files into the database."
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
.stored:
    cmp qword [opt_skip_ds], 0
    jne .success
    call upload_all
    test eax, eax
    jnz .one
    call fresh
    mov rbx, rax
    mov rdi, rax
    SBL "Done importing "
    mov rsi, [done_files]
    call sb_put_u64
    SBL " files."
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    call line
.success:
    xor eax, eax
    jmp .out
.usage:
    lea rdi, [usage]
    mov esi, usage_len
    call print
    jmp .one
.not_directory:
    COMPLAIN m_not_directory, [words], [words + 8]
    jmp .one
.no_admin:
    COMPLAIN m_no_admin
    jmp .one
.no_folder:
    COMPLAIN m_no_folder, [opt_folder], [opt_folder + 8]
    jmp .one
.in_use:
    COMPLAIN m_in_use
    jmp .one
.database:
    COMPLAIN m_no_database
.one:
    mov eax, 1
.out:
    add rsp, STAT_BYTES
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; flag(value) -> rax = "true" or "false", rdx = length
flag:
    test rdi, rdi
    jz .no
    lea rax, [v_true]
    mov edx, v_true_len
    ret
.no:
    lea rax, [v_false]
    mov edx, v_false_len
    ret

; ---------------------------------------------------------------- the entry ---

; ctl_main(argc, argv) -> the exit status; argv[2] names the command
FUNC ctl_main
    push rbx
    push r12
    push r13
    mov [argc], rdi
    mov [argv], rsi
    mov qword [next], 2
    lea rdi, [text_arena]
    mov esi, 32 << 20
    call arena_init
    test rax, rax
    js .usage
    lea rdi, [work_arena]
    mov esi, 1 << 20
    call arena_init
    test rax, rax
    js .usage
    lea rax, [work_arena]
    mov [req_arena], rax
    mov edi, 8192
    call scratch
    mov [opt_extra], rax
    call arg
    test rax, rax
    jz .usage
    mov rbx, rax
    mov r12, rdx
    ; only import-dir's -f takes a value
    xor r13d, r13d
    IS a_import_dir
    setnz r13b
    mov rdi, r13
    call options
    test eax, eax
    jz .usage
    ; the extras live at the start of the arena, which `fresh` reuses
    mov rax, [opt_extra]
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    cmp rdx, 500
    ja .usage
    mov [extra_sb + SB.len], rdx
    lea rdi, [extra_text]
    call mem_copy
    lea rax, [extra_text]
    mov [extra_sb + SB.ptr], rax
    lea rax, [extra_sb]
    mov [opt_extra], rax
%macro COMMAND 2
    IS %1
    jz %%next
    call %2
    jmp .out
%%next:
%endmacro
    COMMAND a_read_config, read_config
    COMMAND a_list_users, list_users
    COMMAND a_set_user, set_user
    COMMAND a_import_dir, import_dir
    COMMAND a_export_config, export_config
.usage:
    lea rdi, [usage]
    mov esi, usage_len
    call print
    mov eax, 1
.out:
    pop r13
    pop r12
    pop rbx
    ret

section .bss align=8
extra_sb:   resb SB_size
extra_text: resb 512
