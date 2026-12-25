; The settings upstream keeps in the "Zipline" table, with the same environment
; overrides (src/lib/config). Loaded once, before the workers fork.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern arena_init, arena_alloc, arena_reset, env_mark, env_release, sb_init, sb_put, sb_putc, sb_put_u64
extern json_escape, json_write, json_parse, json_get, mem_copy, mem_eq
extern env_setting, parse_u64, parse_size, parse_duration, trim, make_cuid
extern db_arena_ready, db_exec, db_text, db_params, db_conn, pg_close
extern cfg_db_enabled
extern log_begin, log_msg, log_kv, log_end
extern ds_s3, s3_access, s3_secret, s3_region, s3_bucket, s3_endpoint, s3_path_style, s3_subdir

%define T_BOOL  0
%define T_NUM   1
%define T_STR   2       ; dest: pointer, length
%define T_ARR   3       ; dest: array of (pointer, length), count
%define T_SIZE  4       ; "100mb" -> bytes
%define T_DUR   5       ; "1d" -> dest: milliseconds, pointer, length
%define T_ROUTE 6       ; dest: pointer, length; trimmed, lower case
%define T_JSON  7       ; dest: pointer, length; the text
%define DOCUMENT_MAX 32768

struc ENT
    .col     resq 1
    .col_len resq 1
    .env     resq 1
    .env_len resq 1
    .type    resq 1
    .dest    resq 1
endstruc

; SET column, variable, type, destination
%macro SET 4
section .rodata
%%col: db %1
%%col_len equ $ - %%col
%%env: db %2
%%env_len equ $ - %%env
section .data
    dq %%col, %%col_len, %%env, %%env_len, %3, %4
%endmacro

; A string setting with its default.
%macro STR 2+
section .rodata
%%s: db %2, 0
%%len equ $ - %%s - 1
section .data
global st_%1
st_%1: dq %%s, %%len
%endmacro

%macro NUM 2
section .data
global st_%1
st_%1: dq %2
%endmacro

section .data
align 8
settings_start:
NUM return_https, 0
NUM files_length, 6
NUM assume_mimetypes, 0
NUM remove_gps, 0
NUM words_num, 3
NUM max_files, 1000
NUM extensionless, 0
NUM urls_length, 6
NUM robots, 1
NUM healthcheck, 1
NUM delete_max_views, 1
global st_max_file_size             ; bytes, then as written
section .rodata
max_file_size_default: db "100mb", 0
section .data
st_max_file_size: dq 100 << 20, max_file_size_default, 5
NUM pwa_enabled, 0
NUM invites_enabled, 1
NUM invites_length, 6
NUM user_registration, 0
STR default_avatar, ""
STR website_title, "Zipline"
STR theme_default, "system"
STR theme_dark, "builtin:dark_gray"
STR theme_light, "builtin:light_gray"
STR pwa_title, "Zipline"
STR pwa_short_name, "Zipline"
STR pwa_description, "Zipline"
STR pwa_theme_color, "#000000"
STR pwa_background_color, "#000000"
STR files_route, "/u"
STR urls_route, "/go"
STR default_format, "random"
STR date_format, "YYYY-MM-DD_HH:mm:ss"
STR words_sep, "-"
STR datasource_dir, "./uploads"
NUM core_trust_proxy, 0
global st_core_trusted_proxies
st_core_trusted_proxies: dq 0, 0
STR chunks_max, ""
STR chunks_size, ""
NUM chunks_enabled, 0
STR tasks_delete_interval, ""
STR tasks_clear_invites_interval, ""
STR tasks_max_views_interval, ""
STR tasks_thumbnails_interval, ""
STR tasks_metrics_interval, ""
STR tasks_clean_thumbnails_interval, ""
STR files_default_compression_format, ""
STR file_requests_route, ""
NUM features_image_compression, 0
NUM features_file_requests, 0
NUM features_oauth_registration, 0
NUM features_thumbnails_enabled, 0
NUM features_thumbnails_number_threads, 0
STR features_thumbnails_format, ""
NUM features_thumbnails_instantaneous, 0
NUM features_metrics_enabled, 0
NUM features_metrics_admin_only, 0
NUM features_metrics_show_user_specific, 0
NUM features_version_checking, 0
global st_domains
st_domains: dq 0, 0
STR website_title_logo, ""
STR website_external_links, ""
STR website_login_background, ""
NUM website_login_background_blur, 0
STR website_tos, ""
NUM oauth_bypass_local_login, 0
NUM oauth_login_only, 0
STR oauth_discord_client_id, ""
STR oauth_discord_client_secret, ""
STR oauth_discord_redirect_uri, ""
global st_oauth_discord_allowed_ids
st_oauth_discord_allowed_ids: dq 0, 0
global st_oauth_discord_denied_ids
st_oauth_discord_denied_ids: dq 0, 0
STR oauth_google_client_id, ""
STR oauth_google_client_secret, ""
STR oauth_google_redirect_uri, ""
STR oauth_github_client_id, ""
STR oauth_github_client_secret, ""
STR oauth_github_redirect_uri, ""
STR oauth_oidc_client_id, ""
STR oauth_oidc_client_secret, ""
STR oauth_oidc_authorize_url, ""
STR oauth_oidc_userinfo_url, ""
STR oauth_oidc_token_url, ""
STR oauth_oidc_end_session_url, ""
STR oauth_oidc_redirect_uri, ""
NUM mfa_totp_enabled, 0
STR mfa_totp_issuer, ""
NUM mfa_passkeys_enabled, 0
STR mfa_passkeys_rp_id, ""
STR mfa_passkeys_origin, ""
NUM ratelimit_enabled, 0
NUM ratelimit_max, 0
NUM ratelimit_window, 0
NUM ratelimit_admin_bypass, 0
global st_ratelimit_allow_list
st_ratelimit_allow_list: dq 0, 0
STR http_webhook_on_upload, ""
STR http_webhook_on_shorten, ""
STR http_webhook_on_file_request, ""
STR discord_webhook_url, ""
STR discord_username, ""
STR discord_avatar_url, ""
STR discord_on_upload_webhook_url, ""
STR discord_on_upload_username, ""
STR discord_on_upload_avatar_url, ""
STR discord_on_upload_content, ""
STR discord_on_upload_embed, ""
STR discord_on_shorten_webhook_url, ""
STR discord_on_shorten_username, ""
STR discord_on_shorten_avatar_url, ""
STR discord_on_shorten_content, ""
STR discord_on_shorten_embed, ""
STR discord_on_file_request_webhook_url, ""
STR discord_on_file_request_username, ""
STR discord_on_file_request_avatar_url, ""
STR discord_on_file_request_content, ""
STR discord_on_file_request_embed, ""
global st_default_domain, st_temp_dir, st_disabled_types, st_disabled_default
global st_disabled_ext, st_default_expiration, st_max_expiration, st_secret
st_default_domain:     dq 0, 0
st_temp_dir:           dq 0, 0
st_disabled_types:     dq 0, 0
st_disabled_default:   dq 0, 0
st_disabled_ext:       dq 0, 0
st_default_expiration: dq 0, 0, 0
st_max_expiration:     dq 0, 0, 0
st_secret:             dq 0, 0
; what the environment overrides: "column":value pairs, without the braces
st_tampered:           dq 0, 0
global st_tampered
settings_end:

table:
    SET "coreReturnHttpsUrls", "CORE_RETURN_HTTPS_URLS", T_BOOL, st_return_https
    SET "coreDefaultDomain", "CORE_DEFAULT_DOMAIN", T_STR, st_default_domain
    SET "coreTempDirectory", "CORE_TEMP_DIRECTORY", T_STR, st_temp_dir
    SET "filesRoute", "FILES_ROUTE", T_ROUTE, st_files_route
    SET "filesLength", "FILES_LENGTH", T_NUM, st_files_length
    SET "filesDefaultFormat", "FILES_DEFAULT_FORMAT", T_STR, st_default_format
    SET "filesDisabledTypes", "FILES_DISABLED_TYPES", T_ARR, st_disabled_types
    SET "filesDisabledTypesDefault", "FILES_DISABLED_TYPES_DEFAULT", T_STR, st_disabled_default
    SET "filesDisabledExtensions", "FILES_DISABLED_EXTENSIONS", T_ARR, st_disabled_ext
    SET "filesMaxFileSize", "FILES_MAX_FILE_SIZE", T_SIZE, st_max_file_size
    SET "filesDefaultExpiration", "FILES_DEFAULT_EXPIRATION", T_DUR, st_default_expiration
    SET "filesMaxExpiration", "FILES_MAX_EXPIRATION", T_DUR, st_max_expiration
    SET "filesAssumeMimetypes", "FILES_ASSUME_MIMETYPES", T_BOOL, st_assume_mimetypes
    SET "filesDefaultDateFormat", "FILES_DEFAULT_DATE_FORMAT", T_STR, st_date_format
    SET "filesRemoveGpsMetadata", "FILES_REMOVE_GPS_METADATA", T_BOOL, st_remove_gps
    SET "filesRandomWordsNumAdjectives", "FILES_RANDOM_WORDS_NUM_ADJECTIVES", T_NUM, st_words_num
    SET "filesRandomWordsSeparator", "FILES_RANDOM_WORDS_SEPARATOR", T_STR, st_words_sep
    SET "filesMaxFilesPerUpload", "FILES_MAX_FILES_PER_UPLOAD", T_NUM, st_max_files
    SET "filesExtensionlessUrls", "FILES_EXTENSIONLESS_URLS", T_BOOL, st_extensionless
    SET "urlsRoute", "URLS_ROUTE", T_ROUTE, st_urls_route
    SET "urlsLength", "URLS_LENGTH", T_NUM, st_urls_length
    SET "featuresRobotsTxt", "FEATURES_ROBOTS_TXT", T_BOOL, st_robots
    SET "featuresHealthcheck", "FEATURES_HEALTHCHECK", T_BOOL, st_healthcheck
    SET "featuresDeleteOnMaxViews", "FEATURES_DELETE_ON_MAX_VIEWS", T_BOOL, st_delete_max_views
    SET "websiteTitle", "WEBSITE_TITLE", T_STR, st_website_title
    SET "websiteThemeDefault", "WEBSITE_THEME_DEFAULT", T_STR, st_theme_default
    SET "websiteThemeDark", "WEBSITE_THEME_DARK", T_STR, st_theme_dark
    SET "websiteThemeLight", "WEBSITE_THEME_LIGHT", T_STR, st_theme_light
    SET "pwaEnabled", "PWA_ENABLED", T_BOOL, st_pwa_enabled
    SET "pwaTitle", "PWA_TITLE", T_STR, st_pwa_title
    SET "pwaShortName", "PWA_SHORT_NAME", T_STR, st_pwa_short_name
    SET "pwaDescription", "PWA_DESCRIPTION", T_STR, st_pwa_description
    SET "pwaThemeColor", "PWA_THEME_COLOR", T_STR, st_pwa_theme_color
    SET "pwaBackgroundColor", "PWA_BACKGROUND_COLOR", T_STR, st_pwa_background_color
    SET "invitesEnabled", "INVITES_ENABLED", T_BOOL, st_invites_enabled
    SET "invitesLength", "INVITES_LENGTH", T_NUM, st_invites_length
    SET "featuresUserRegistration", "FEATURES_USER_REGISTRATION", T_BOOL, st_user_registration
    SET "websiteDefaultAvatar", "WEBSITE_DEFAULT_AVATAR", T_STR, st_default_avatar
    SET "coreTrustProxy", "CORE_TRUST_PROXY", T_BOOL, st_core_trust_proxy
    SET "coreTrustedProxies", "CORE_TRUSTED_PROXIES", T_ARR, st_core_trusted_proxies
    SET "chunksMax", "CHUNKS_MAX", T_STR, st_chunks_max
    SET "chunksSize", "CHUNKS_SIZE", T_STR, st_chunks_size
    SET "chunksEnabled", "CHUNKS_ENABLED", T_BOOL, st_chunks_enabled
    SET "tasksDeleteInterval", "TASKS_DELETE_INTERVAL", T_STR, st_tasks_delete_interval
    SET "tasksClearInvitesInterval", "TASKS_CLEAR_INVITES_INTERVAL", T_STR, st_tasks_clear_invites_interval
    SET "tasksMaxViewsInterval", "TASKS_MAX_VIEWS_INTERVAL", T_STR, st_tasks_max_views_interval
    SET "tasksThumbnailsInterval", "TASKS_THUMBNAILS_INTERVAL", T_STR, st_tasks_thumbnails_interval
    SET "tasksMetricsInterval", "TASKS_METRICS_INTERVAL", T_STR, st_tasks_metrics_interval
    SET "tasksCleanThumbnailsInterval", "TASKS_CLEAN_THUMBNAILS_INTERVAL", T_STR, st_tasks_clean_thumbnails_interval
    SET "filesDefaultCompressionFormat", "FILES_DEFAULT_COMPRESSION_FORMAT", T_STR, st_files_default_compression_format
    SET "fileRequestsRoute", "FILE_REQUESTS_ROUTE", T_STR, st_file_requests_route
    SET "featuresImageCompression", "FEATURES_IMAGE_COMPRESSION", T_BOOL, st_features_image_compression
    SET "featuresFileRequests", "FEATURES_FILE_REQUESTS", T_BOOL, st_features_file_requests
    SET "featuresOauthRegistration", "FEATURES_OAUTH_REGISTRATION", T_BOOL, st_features_oauth_registration
    SET "featuresThumbnailsEnabled", "FEATURES_THUMBNAILS_ENABLED", T_BOOL, st_features_thumbnails_enabled
    SET "featuresThumbnailsNumberThreads", "FEATURES_THUMBNAILS_NUM_THREADS", T_NUM, st_features_thumbnails_number_threads
    SET "featuresThumbnailsFormat", "FEATURES_THUMBNAILS_FORMAT", T_STR, st_features_thumbnails_format
    SET "featuresThumbnailsInstantaneous", "FEATURES_THUMBNAILS_INSTANTANEOUS", T_BOOL, st_features_thumbnails_instantaneous
    SET "featuresMetricsEnabled", "FEATURES_METRICS_ENABLED", T_BOOL, st_features_metrics_enabled
    SET "featuresMetricsAdminOnly", "FEATURES_METRICS_ADMIN_ONLY", T_BOOL, st_features_metrics_admin_only
    SET "featuresMetricsShowUserSpecific", "FEATURES_METRICS_SHOW_USER_SPECIFIC", T_BOOL, st_features_metrics_show_user_specific
    SET "featuresVersionChecking", "FEATURES_VERSION_CHECKING", T_BOOL, st_features_version_checking
    SET "domains", "DOMAINS", T_ARR, st_domains
    SET "websiteTitleLogo", "WEBSITE_TITLE_LOGO", T_STR, st_website_title_logo
    SET "websiteExternalLinks", "WEBSITE_EXTERNAL_LINKS", T_JSON, st_website_external_links
    SET "websiteLoginBackground", "WEBSITE_LOGIN_BACKGROUND", T_STR, st_website_login_background
    SET "websiteLoginBackgroundBlur", "WEBSITE_LOGIN_BACKGROUND_BLUR", T_BOOL, st_website_login_background_blur
    SET "websiteTos", "WEBSITE_TOS", T_STR, st_website_tos
    SET "oauthBypassLocalLogin", "OAUTH_BYPASS_LOCAL_LOGIN", T_BOOL, st_oauth_bypass_local_login
    SET "oauthLoginOnly", "OAUTH_LOGIN_ONLY", T_BOOL, st_oauth_login_only
    SET "oauthDiscordClientId", "OAUTH_DISCORD_CLIENT_ID", T_STR, st_oauth_discord_client_id
    SET "oauthDiscordClientSecret", "OAUTH_DISCORD_CLIENT_SECRET", T_STR, st_oauth_discord_client_secret
    SET "oauthDiscordRedirectUri", "OAUTH_DISCORD_REDIRECT_URI", T_STR, st_oauth_discord_redirect_uri
    SET "oauthDiscordAllowedIds", "OAUTH_DISCORD_ALLOWED_IDS", T_ARR, st_oauth_discord_allowed_ids
    SET "oauthDiscordDeniedIds", "OAUTH_DISCORD_DENIED_IDS", T_ARR, st_oauth_discord_denied_ids
    SET "oauthGoogleClientId", "OAUTH_GOOGLE_CLIENT_ID", T_STR, st_oauth_google_client_id
    SET "oauthGoogleClientSecret", "OAUTH_GOOGLE_CLIENT_SECRET", T_STR, st_oauth_google_client_secret
    SET "oauthGoogleRedirectUri", "OAUTH_GOOGLE_REDIRECT_URI", T_STR, st_oauth_google_redirect_uri
    SET "oauthGithubClientId", "OAUTH_GITHUB_CLIENT_ID", T_STR, st_oauth_github_client_id
    SET "oauthGithubClientSecret", "OAUTH_GITHUB_CLIENT_SECRET", T_STR, st_oauth_github_client_secret
    SET "oauthGithubRedirectUri", "OAUTH_GITHUB_REDIRECT_URI", T_STR, st_oauth_github_redirect_uri
    SET "oauthOidcClientId", "OAUTH_OIDC_CLIENT_ID", T_STR, st_oauth_oidc_client_id
    SET "oauthOidcClientSecret", "OAUTH_OIDC_CLIENT_SECRET", T_STR, st_oauth_oidc_client_secret
    SET "oauthOidcAuthorizeUrl", "OAUTH_OIDC_AUTHORIZE_URL", T_STR, st_oauth_oidc_authorize_url
    SET "oauthOidcUserinfoUrl", "OAUTH_OIDC_USERINFO_URL", T_STR, st_oauth_oidc_userinfo_url
    SET "oauthOidcTokenUrl", "OAUTH_OIDC_TOKEN_URL", T_STR, st_oauth_oidc_token_url
    SET "oauthOidcEndSessionUrl", "OAUTH_OIDC_END_SESSION_URL", T_STR, st_oauth_oidc_end_session_url
    SET "oauthOidcRedirectUri", "OAUTH_OIDC_REDIRECT_URI", T_STR, st_oauth_oidc_redirect_uri
    SET "mfaTotpEnabled", "MFA_TOTP_ENABLED", T_BOOL, st_mfa_totp_enabled
    SET "mfaTotpIssuer", "MFA_TOTP_ISSUER", T_STR, st_mfa_totp_issuer
    SET "mfaPasskeysEnabled", "MFA_PASSKEYS_ENABLED", T_BOOL, st_mfa_passkeys_enabled
    SET "mfaPasskeysRpID", "MFA_PASSKEYS_RP_ID", T_STR, st_mfa_passkeys_rp_id
    SET "mfaPasskeysOrigin", "MFA_PASSKEYS_ORIGIN", T_STR, st_mfa_passkeys_origin
    SET "ratelimitEnabled", "RATELIMIT_ENABLED", T_BOOL, st_ratelimit_enabled
    SET "ratelimitMax", "RATELIMIT_MAX", T_NUM, st_ratelimit_max
    SET "ratelimitWindow", "RATELIMIT_WINDOW", T_NUM, st_ratelimit_window
    SET "ratelimitAdminBypass", "RATELIMIT_ADMIN_BYPASS", T_BOOL, st_ratelimit_admin_bypass
    SET "ratelimitAllowList", "RATELIMIT_ALLOW_LIST", T_ARR, st_ratelimit_allow_list
    SET "httpWebhookOnUpload", "HTTP_WEBHOOK_ON_UPLOAD", T_STR, st_http_webhook_on_upload
    SET "httpWebhookOnShorten", "HTTP_WEBHOOK_ON_SHORTEN", T_STR, st_http_webhook_on_shorten
    SET "httpWebhookOnFileRequest", "HTTP_WEBHOOK_ON_FILE_REQUEST", T_STR, st_http_webhook_on_file_request
    SET "discordWebhookUrl", "DISCORD_WEBHOOK_URL", T_STR, st_discord_webhook_url
    SET "discordUsername", "DISCORD_USERNAME", T_STR, st_discord_username
    SET "discordAvatarUrl", "DISCORD_AVATAR_URL", T_STR, st_discord_avatar_url
    SET "discordOnUploadWebhookUrl", "DISCORD_ON_UPLOAD_WEBHOOK_URL", T_STR, st_discord_on_upload_webhook_url
    SET "discordOnUploadUsername", "DISCORD_ON_UPLOAD_USERNAME", T_STR, st_discord_on_upload_username
    SET "discordOnUploadAvatarUrl", "DISCORD_ON_UPLOAD_AVATAR_URL", T_STR, st_discord_on_upload_avatar_url
    SET "discordOnUploadContent", "DISCORD_ON_UPLOAD_CONTENT", T_STR, st_discord_on_upload_content
    SET "discordOnUploadEmbed", "DISCORD_ON_UPLOAD_EMBED", T_JSON, st_discord_on_upload_embed
    SET "discordOnShortenWebhookUrl", "DISCORD_ON_SHORTEN_WEBHOOK_URL", T_STR, st_discord_on_shorten_webhook_url
    SET "discordOnShortenUsername", "DISCORD_ON_SHORTEN_USERNAME", T_STR, st_discord_on_shorten_username
    SET "discordOnShortenAvatarUrl", "DISCORD_ON_SHORTEN_AVATAR_URL", T_STR, st_discord_on_shorten_avatar_url
    SET "discordOnShortenContent", "DISCORD_ON_SHORTEN_CONTENT", T_STR, st_discord_on_shorten_content
    SET "discordOnShortenEmbed", "DISCORD_ON_SHORTEN_EMBED", T_JSON, st_discord_on_shorten_embed
    SET "discordOnFileRequestWebhookUrl", "DISCORD_ON_FILE_REQUEST_WEBHOOK_URL", T_STR, st_discord_on_file_request_webhook_url
    SET "discordOnFileRequestUsername", "DISCORD_ON_FILE_REQUEST_USERNAME", T_STR, st_discord_on_file_request_username
    SET "discordOnFileRequestAvatarUrl", "DISCORD_ON_FILE_REQUEST_AVATAR_URL", T_STR, st_discord_on_file_request_avatar_url
    SET "discordOnFileRequestContent", "DISCORD_ON_FILE_REQUEST_CONTENT", T_STR, st_discord_on_file_request_content
    SET "discordOnFileRequestEmbed", "DISCORD_ON_FILE_REQUEST_EMBED", T_JSON, st_discord_on_file_request_embed
table_end:

section .rodata
LSTR log_name, "config"
LSTR k_variable, "variable"
LSTR n_secret, "CORE_SECRET"
LSTR n_type, "DATASOURCE_TYPE"
LSTR n_directory, "DATASOURCE_LOCAL_DIRECTORY"
LSTR n_local, "local"
LSTR n_changethis, "changethis"
LSTR t_true, "true"
LSTR t_false, "false"
LSTR t_temp_suffix, "/uploads/.tmp"
LSTR msg_secret, "CORE_SECRET must be set, at least 32 characters long and not 'changethis'"
LSTR msg_s3, "DATASOURCE_TYPE: must be 'local' or 's3'"
LSTR msg_s3_settings, "DATASOURCE_TYPE is s3: DATASOURCE_S3_ACCESS_KEY_ID, _SECRET_ACCESS_KEY, _REGION and _BUCKET are required"
LSTR n_s3, "s3"
LSTR n_access, "DATASOURCE_S3_ACCESS_KEY_ID"
LSTR n_secret_key, "DATASOURCE_S3_SECRET_ACCESS_KEY"
LSTR n_region, "DATASOURCE_S3_REGION"
LSTR n_bucket, "DATASOURCE_S3_BUCKET"
LSTR n_endpoint, "DATASOURCE_S3_ENDPOINT"
LSTR n_path_style, "DATASOURCE_S3_FORCE_PATH_STYLE"
LSTR n_subdir, "DATASOURCE_S3_SUBDIRECTORY"
LSTR msg_ignored, "ignoring invalid value"
LSTR msg_routes, "filesRoute and urlsRoute cannot match unless both are /"
LSTR msg_gps, "filesRemoveGpsMetadata is on but GPS removal is not implemented yet: uploads keep their metadata"
LSTR msg_load, "could not read the settings from the database"
SQL sql_ensure, `INSERT INTO "Zipline" ("id", "updatedAt", "coreTempDirectory") SELECT $1, now(), $2 WHERE NOT EXISTS (SELECT 1 FROM "Zipline")`
SQL sql_row, `SELECT row_to_json(z)::text FROM "Zipline" z LIMIT 1`

section .bss align=16
arena:   resb ARENA_size
defaults: resb 16384         ; settings_start..settings_end as first declared
env_before: resq 1
reloading: resq 1
env_value: resq 2
env_applied: resq 1
overrides_sb: resb SB_size
overrides_text: resb 16384
cwd:     resb 4096 + 32
new_id:  resb 24

section .text

; say(level, msg, len)
say:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rsi
    mov r12, rdx
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    call log_end
    add rsp, 8
    pop r12
    pop rbx
    ret

; ignored(name, len)
ignored:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_ignored]
    mov esi, msg_ignored_len
    call log_msg
    lea rdi, [k_variable]
    mov esi, k_variable_len
    mov rdx, rbx
    mov rcx, r12
    call log_kv
    call log_end
    add rsp, 8
    pop r12
    pop rbx
    ret

; alloc(size) -> pointer in the settings arena (traps when it is full)
alloc:
    mov rsi, rdi
    lea rdi, [arena]
    call arena_alloc
    test rax, rax
    js .full
    ret
.full:
    ud2

; keep(ptr, len) -> rax = a NUL-terminated copy, rdx = len
keep:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + 1]
    call alloc
    push rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    mov byte [rax], 0
    pop rax
    mov rdx, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; s3_setting(name, len, dest) -> rax = 1 when it has a value
s3_setting:
    push rbx
    mov rbx, rdx
    call env_setting
    test rax, rax
    jz .none
    test rdx, rdx
    jz .none
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov [rbx], rax
    mov [rbx + 8], rdx
    mov eax, 1
    jmp .out
.none:
    mov qword [rbx + 8], 0
    xor eax, eax
.out:
    pop rbx
    ret

; s3_settings() -> 1 | 0 when a required one is missing. The datasource is
; configured by the environment only, as upstream's.
s3_settings:
    push rbx
%macro S3 2
    lea rdi, [%1]
    mov esi, %1_len
    lea rdx, [%2]
    call s3_setting
%endmacro
    S3 n_access, s3_access
    mov ebx, eax
    S3 n_secret_key, s3_secret
    and ebx, eax
    S3 n_region, s3_region
    and ebx, eax
    S3 n_bucket, s3_bucket
    and ebx, eax
    S3 n_endpoint, s3_endpoint
    S3 n_subdir, s3_subdir
    lea rdi, [n_path_style]
    mov esi, n_path_style_len
    call env_setting
    test rax, rax
    jz .done
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t_true]
    mov ecx, t_true_len
    call mem_eq
    mov [s3_path_style], rax
.done:
    mov eax, ebx
    pop rbx
    ret

; apply_text(r15 = entry, rbx = text, r12 = length) -> rax = 1 when accepted
; For STR, SIZE, DUR and ROUTE.
apply_text:
    push r13
    push r14
    sub rsp, 8
    mov r13, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    cmp rax, T_STR
    je .string
    cmp rax, T_JSON
    je .string
    cmp rax, T_ROUTE
    je .route
    cmp rax, T_SIZE
    je .size
    mov rdi, rbx                    ; duration
    mov rsi, r12
    call parse_duration
    test rax, rax
    jle .bad
    mov [r13], rax
    mov rdi, rbx
    mov rsi, r12
    call keep
    mov [r13 + 8], rax
    mov [r13 + 16], rdx
    jmp .ok
.size:
    mov rdi, rbx
    mov rsi, r12
    call parse_size
    test rax, rax
    js .bad
    mov [r13], rax
    mov rdi, rbx
    mov rsi, r12
    call keep
    mov [r13 + 8], rax
    mov [r13 + 16], rdx
    jmp .ok
.route:
    mov rdi, rbx
    mov rsi, r12
    call trim
    test rdx, rdx
    jz .bad
    cmp byte [rax], '/'
    jne .bad
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov [r13], rax
    mov [r13 + 8], rdx
    xor ecx, ecx
.lower:
    cmp rcx, rdx
    jae .ok
    movzx esi, byte [rax + rcx]
    sub esi, 'A'
    cmp esi, 25
    ja .next_letter
    or byte [rax + rcx], 32
.next_letter:
    inc rcx
    jmp .lower
.string:
    mov rdi, rbx
    mov rsi, r12
    call keep
    mov [r13], rax
    mov [r13 + 8], rdx
.ok:
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    ret

; from_column(r15 = entry, rbx = JSON node)
from_column:
    push r12
    push r13
    push r14
    mov r13, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    mov rcx, [rbx + JSON.type]
    cmp rax, T_BOOL
    je .bool
    cmp rax, T_NUM
    je .number
    cmp rax, T_ARR
    je .array
    cmp rax, T_JSON
    je .document
.text:
    cmp rcx, J_STRING
    jne .out                        ; NULL keeps the default
    mov r12, [rbx + JSON.len]
    mov rbx, [rbx + JSON.ptr]
    call apply_text
    test eax, eax
    jnz .out
    jmp .invalid
    ; a jsonb column: kept as text
.document:
    cmp rcx, J_OBJECT
    je .write
    cmp rcx, J_ARRAY
    jne .text
.write:
    mov edi, SB_size + DOCUMENT_MAX
    call alloc
    mov r12, rax
    mov rdi, rax
    lea rsi, [rax + SB_size]
    mov edx, DOCUMENT_MAX
    call sb_init
    mov rdi, r12
    mov rsi, rbx
    call json_write
    cmp qword [r12 + SB.overflow], 0
    jne .invalid
    mov rax, [r12 + SB.ptr]
    mov [r13], rax
    mov rax, [r12 + SB.len]
    mov [r13 + 8], rax
    jmp .out
.bool:
    cmp rcx, J_TRUE
    je .true
    cmp rcx, J_FALSE
    jne .out
    mov qword [r13], 0
    jmp .out
.true:
    mov qword [r13], 1
    jmp .out
.number:
    cmp rcx, J_NUMBER
    jne .out
    mov rdi, [rbx + JSON.ptr]
    mov rsi, [rbx + JSON.len]
    call parse_u64
    test rax, rax
    js .invalid
    mov [r13], rax
    jmp .out
.array:
    cmp rcx, J_ARRAY
    jne .out
    mov r14, [rbx + JSON.len]       ; element count
    mov rdi, r14
    shl rdi, 4
    add rdi, 16
    call alloc
    mov r12, rax
    mov [r13], rax
    mov qword [r13 + 8], 0
    mov rbx, [rbx + JSON.child]
.element:
    test rbx, rbx
    jz .out
    cmp qword [rbx + JSON.type], J_STRING
    jne .next_element
    mov rdi, [rbx + JSON.ptr]
    mov rsi, [rbx + JSON.len]
    call keep
    mov rcx, [r13 + 8]
    shl rcx, 4
    mov [r12 + rcx], rax
    mov [r12 + rcx + 8], rdx
    inc qword [r13 + 8]
.next_element:
    mov rbx, [rbx + JSON.next]
    jmp .element
.invalid:
    mov rdi, [r15 + ENT.col]
    mov rsi, [r15 + ENT.col_len]
    call ignored
.out:
    pop r14
    pop r13
    pop r12
    ret

; record_override(): add "column":value, for the entry in r15 that the
; environment set, to the overrides
record_override:
    push rbx
    push r12
    push r13
    lea rdi, [overrides_sb]
    cmp qword [rdi + SB.len], 0
    je .name
    mov esi, ','
    call sb_putc
.name:
    lea rdi, [overrides_sb]
    mov esi, '"'
    call sb_putc
    lea rdi, [overrides_sb]
    mov rsi, [r15 + ENT.col]
    mov rdx, [r15 + ENT.col_len]
    call sb_put
    lea rdi, [overrides_sb]
    SBL `":`
    lea rdi, [overrides_sb]
    mov rbx, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    cmp rax, T_BOOL
    je .bool
    cmp rax, T_NUM
    je .number
    cmp rax, T_ARR
    je .array
    cmp rax, T_ROUTE
    je .route
    cmp rax, T_JSON
    je .json
    mov rbx, env_value
    jmp .string
.route:
.string:
    mov esi, '"'
    call sb_putc
    lea rdi, [overrides_sb]
    mov rsi, [rbx]
    mov rdx, [rbx + 8]
    call json_escape
    lea rdi, [overrides_sb]
    mov esi, '"'
    call sb_putc
    jmp .done
.json:
    lea rdi, [arena]
    mov rsi, [env_value]
    mov rdx, [env_value + 8]
    call json_parse
    test rax, rax
    js .not_json
    lea rdi, [overrides_sb]
    mov rsi, rax
    call json_write
    jmp .done
.not_json:
    lea rdi, [overrides_sb]
    mov rbx, env_value
    jmp .string
.bool:
    cmp qword [rbx], 0
    je .false
    SBL "true"
    jmp .done
.false:
    SBL "false"
    jmp .done
.number:
    mov rsi, [rbx]
    call sb_put_u64
    jmp .done
.array:
    mov esi, '['
    call sb_putc
    xor r12d, r12d
    mov r13, [rbx]                  ; (pointer, length) pairs
.element:
    cmp r12, [rbx + 8]
    jae .end
    lea rdi, [overrides_sb]
    test r12, r12
    jz .first
    mov esi, ','
    call sb_putc
    lea rdi, [overrides_sb]
.first:
    mov esi, '"'
    call sb_putc
    lea rdi, [overrides_sb]
    mov rsi, [r13]
    mov rdx, [r13 + 8]
    call json_escape
    lea rdi, [overrides_sb]
    mov esi, '"'
    call sb_putc
    add r13, 16
    inc r12
    jmp .element
.end:
    lea rdi, [overrides_sb]
    mov esi, ']'
    call sb_putc
.done:
    lea rax, [overrides_text]
    mov [st_tampered], rax
    mov rax, [overrides_sb + SB.len]
    mov [st_tampered + 8], rax
    pop r13
    pop r12
    pop rbx
    ret

; from_env(r15 = entry)
from_env:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rdi, [r15 + ENT.env]
    mov rsi, [r15 + ENT.env_len]
    call env_setting
    test rax, rax
    jz .out
    mov rbx, rax
    mov r12, rdx
    mov [env_value], rax
    mov [env_value + 8], rdx
    mov qword [env_applied], 1
    mov r13, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    cmp rax, T_BOOL
    je .bool
    cmp rax, T_NUM
    je .number
    cmp rax, T_ARR
    je .array
    call apply_text
    test eax, eax
    jnz .out
    jmp .invalid
.bool:
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [t_true]
    mov ecx, t_true_len
    call mem_eq
    test eax, eax
    jnz .true
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [t_false]
    mov ecx, t_false_len
    call mem_eq
    test eax, eax
    jz .invalid
    mov qword [r13], 0
    jmp .out
.true:
    mov qword [r13], 1
    jmp .out
.number:
    mov rdi, rbx
    mov rsi, r12
    call parse_u64
    test rax, rax
    js .invalid
    mov [r13], rax
    jmp .out
.array:
    ; comma separated; empty items are dropped, the rest trimmed
    lea rdi, [r12 * 8 + 32]
    shl rdi, 1
    call alloc
    mov r14, rax
    mov [r13], rax
    mov qword [r13 + 8], 0
    add r12, rbx                    ; end
.item:
    cmp rbx, r12
    jae .out
    mov rax, rbx
.scan:
    cmp rax, r12
    jae .scanned
    cmp byte [rax], ','
    je .scanned
    inc rax
    jmp .scan
.scanned:
    mov rdi, rbx
    mov rsi, rax
    sub rsi, rbx
    lea rbx, [rax + 1]
    test rsi, rsi
    jz .item
    call trim
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov rcx, [r13 + 8]
    shl rcx, 4
    mov [r14 + rcx], rax
    mov [r14 + rcx + 8], rdx
    inc qword [r13 + 8]
    jmp .item
.invalid:
    mov qword [env_applied], 0
    mov rdi, [r15 + ENT.env]
    mov rsi, [r15 + ENT.env_len]
    call ignored
.out:
    cmp qword [env_applied], 0
    je .unchanged
    mov qword [env_applied], 0
    call record_override
.unchanged:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; resolve_temp_dir(): an absolute path, by default ./uploads/.tmp
resolve_temp_dir:
    push rbx
    push r12
    sub rsp, 8
    lea rdi, [cwd]
    mov esi, 4096
    SYSCALL SYS_getcwd
    test rax, rax
    js .out
    lea rbx, [rax - 1]              ; length without the NUL
    mov r12, [st_temp_dir + 8]
    test r12, r12
    jnz .given
    lea rdi, [cwd]
    add rdi, rbx
    lea rsi, [t_temp_suffix]
    mov edx, t_temp_suffix_len
    call mem_copy
    lea rdi, [cwd]
    lea rsi, [rbx + t_temp_suffix_len]
    call keep
    mov [st_temp_dir], rax
    mov [st_temp_dir + 8], rdx
.out:
.given:
    add rsp, 8
    pop r12
    pop rbx
    ret

; load_row() -> 0 | -errno: the settings row, created on first start
load_row:
    push rbx
    push r12
    push r15
    call db_arena_ready
    test rax, rax
    js .out
    lea rdi, [new_id]
    call make_cuid
    lea rax, [new_id]
    DBP 0, rax, 24
    DBP 1, [st_temp_dir], [st_temp_dir + 8]
    DBCALL db_exec, sql_ensure, 2
    test rax, rax
    jnz .out
    DBCALL db_text, sql_row, 0
    test rax, rax
    js .out
    mov rsi, -EINVAL
    test rax, rax
    jz .fail
    mov rsi, rax
    lea rdi, [arena]
    call json_parse
    test rax, rax
    js .out
    mov r12, rax                    ; the row
    lea r15, [table]
.column:
    lea rax, [table_end]
    cmp r15, rax
    jae .done
    mov rdi, r12
    mov rsi, [r15 + ENT.col]
    mov rdx, [r15 + ENT.col_len]
    call json_get
    test rax, rax
    jz .next
    mov rbx, rax
    call from_column
.next:
    add r15, ENT_size
    jmp .column
.done:
    xor eax, eax
    jmp .out
.fail:
    mov rax, rsi
.out:
    pop r15
    pop r12
    pop rbx
    ret

; runtime_reload() -> 0 | -1: the settings again, from the start
FUNC runtime_reload
    push rbx
    push r12
    push r15
    lea rsi, [defaults]
    lea rdi, [settings_start]
    mov ecx, settings_end - settings_start
    rep movsb
    lea rdi, [arena]
    call arena_reset
    mov rdi, [env_before]
    call env_release
    mov qword [reloading], 1
    jmp runtime_load.load

; runtime_load() -> 0 | -1 (logged)
; Leaves the database connection closed, ready for the workers to fork.
FUNC runtime_load
    push rbx
    push r12
    push r15
    lea rdi, [arena]
    mov esi, 1 << 20
    call arena_init
    test rax, rax
    js .fail
    lea rdi, [defaults]
    lea rsi, [settings_start]
    mov ecx, settings_end - settings_start
    rep movsb
    call env_mark
    mov [env_before], rax
.load:
    lea rdi, [overrides_sb]
    lea rsi, [overrides_text]
    mov edx, 16384
    call sb_init
    mov qword [st_tampered + 8], 0

    lea rdi, [n_secret]
    mov esi, n_secret_len
    call env_setting
    mov [st_secret], rax
    mov [st_secret + 8], rdx
    cmp qword [cfg_db_enabled], 0
    je .secret_ok                   ; test mode: nothing to protect
    cmp rdx, 32
    jb .bad_secret
.secret_ok:

    lea rdi, [n_type]
    mov esi, n_type_len
    call env_setting
    test rax, rax
    jz .directory
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [n_local]
    mov ecx, n_local_len
    call mem_eq
    test eax, eax
    jnz .directory
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [n_s3]
    mov ecx, n_s3_len
    call mem_eq
    test eax, eax
    jz .bad_type
    call s3_settings
    test eax, eax
    jz .bad_s3
    mov qword [ds_s3], 1
.directory:
    lea rdi, [n_directory]
    mov esi, n_directory_len
    call env_setting
    test rax, rax
    jz .settings
    test rdx, rdx
    jz .settings
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov [st_datasource_dir], rax
    mov [st_datasource_dir + 8], rdx

.settings:
    cmp qword [cfg_db_enabled], 0
    je .environment
    call resolve_temp_dir           ; the value a new row is created with
    call load_row
    test rax, rax
    js .load_failed
.environment:
    lea r15, [table]
.variable:
    lea rax, [table_end]
    cmp r15, rax
    jae .checks
    call from_env
    add r15, ENT_size
    jmp .variable
.checks:
    call resolve_temp_dir
    ; the two public routes must differ unless both are the root
    mov rdi, [st_files_route]
    mov rsi, [st_files_route + 8]
    mov rdx, [st_urls_route]
    mov rcx, [st_urls_route + 8]
    call mem_eq
    test eax, eax
    jz .routes_ok
    cmp qword [st_files_route + 8], 1
    jne .bad_routes
.routes_ok:
    cmp qword [st_remove_gps], 0
    je .close
    mov edi, 1
    lea rsi, [msg_gps]
    mov edx, msg_gps_len
    call say
.close:
    cmp qword [cfg_db_enabled], 0
    je .ok
    cmp qword [reloading], 0
    jne .ok                         ; a worker keeps its connection
    lea rdi, [db_conn]
    call pg_close
.ok:
    xor eax, eax
    jmp .out
.bad_secret:
    lea rsi, [msg_secret]
    mov edx, msg_secret_len
    jmp .report
.bad_s3:
    lea rsi, [msg_s3_settings]
    mov edx, msg_s3_settings_len
    jmp .report
.bad_type:
    lea rsi, [msg_s3]
    mov edx, msg_s3_len
    jmp .report
.bad_routes:
    lea rsi, [msg_routes]
    mov edx, msg_routes_len
    jmp .report
.load_failed:
    lea rsi, [msg_load]
    mov edx, msg_load_len
.report:
    mov edi, 2
    call say
.fail:
    mov rax, -1
.out:
    pop r15
    pop r12
    pop rbx
    ret
