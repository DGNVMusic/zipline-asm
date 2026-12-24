; Upstream's migrations, byte for byte, so the recorded hashes match and either
; server can use a database the other one set up. The times are the folder
; names read as UTC, in milliseconds.

%include "macros.inc"
%include "db.inc"

%macro MIGRATION 2
section .rodata
%%name: db %1
%%name_end:
%%sql: incbin %strcat("assets/drizzle/", %1, "/migration.sql")
%%sql_end:
%%millis: db %2
%%millis_end:
section .data
    dq %%name, %%name_end - %%name
    dq %%sql, %%sql_end - %%sql
    dq %%millis, %%millis_end - %%millis
%endmacro

section .data align=8
global migrations:data, migrations_end:data
migrations:
    MIGRATION "20260819042236_baseline", "1787113356000"
    MIGRATION "20260821052222_settings_arrays", "1787289742000"
    MIGRATION "20260825012746_timestamps_with_timezone", "1787621266000"
    MIGRATION "20260825212558_query_indexes", "1787693158000"
    MIGRATION "20260916202000_trusted_proxies", "1789590000000"
    MIGRATION "20261004010621_oidc_logout", "1791075981000"
    MIGRATION "20261009174648_user_quick_links", "1791568008000"
    MIGRATION "20261023021651_short_url_discord_previews", "1792721811000"
    MIGRATION "20261023031710_file_discord_previews", "1792725430000"
    MIGRATION "20261208025829_file_request_links", "1796698709000"
    MIGRATION "20261215005655_file_requests_feature", "1797296215000"
section .data
migrations_end:

section .rodata
global prisma_check:data, prisma_check_len:data
prisma_check: incbin "assets/sql/prisma_check.sql"
prisma_check_end:
align 8
prisma_check_len: dq prisma_check_end - prisma_check
