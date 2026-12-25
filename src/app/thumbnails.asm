; Video thumbnails (src/lib/tasks/run/thumbnails.ts and src/offload/thumbnails.ts):
; made by ffmpeg in the task process, on its interval, when an administrator
; asks, or right after an upload when the server is set to. Also serving them
; (src/lib/api/thumbnail.ts).

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"
%include "http.inc"

extern db_exec, db_q, db_params, ralloc, sb_new, sb_put, sb_putc, mem_copy, mem_eq
extern log_begin, log_msg, log_kv, log_kv_u64, log_end, make_cuid, time_mono_ms
extern st_temp_dir, st_datasource_dir, st_features_thumbnails_enabled
extern st_features_thumbnails_format, data_path, stored_path, ds_s3, ds_put, ds_reset
extern ffmpeg_run, ff_error, ff_error_len, write_all, copy_file
extern reply, not_found, api_internal, res_header, query_token_ok, response
extern sanitize_filename, json_get

%define FLAG_NEW    1              ; new videos were uploaded
%define FLAG_RERUN  2              ; make them all again
%define FAILURES    128
%define HOUR_MS     3600000

struc FAIL
    .id       resb 24
    .attempts resq 1
    .retry_at resq 1
endstruc

section .rodata
LSTR log_name, "tasks"
LSTR msg_done, "generated thumbnail"
LSTR msg_failed, "failed to generate thumbnail"
LSTR msg_no_ffmpeg, "cannot find ffmpeg executable, set FFMPEG_PATH or add ffmpeg to your PATH"
LSTR msg_no_output, "ffmpeg produced an empty thumbnail"
LSTR msg_no_read, "could not read file from datasource"
LSTR k_id, "fileId"
LSTR k_err, "err"
LSTR k_size, "size"
LSTR k_rerun, "rerun"
LSTR temp_prefix, "/zthumbnail_"
LSTR name_prefix, ".thumbnail."
LSTR mime_jpg, "image/jpeg"
LSTR mime_png, "image/png"
LSTR mime_webp, "image/webp"
LSTR type_file, "file"
LSTR k_token, "token"
LSTR h_cache, "cache-control"
LSTR v_nostore, "no-store"
LSTR m_status, `{"status":"Thumbnails are being generated`
LSTR m_status_rerun, " (rerun)"
LSTR m_status_end, `. This may take a while, check your logs for progress."}`
a_ffmpeg:   db "ffmpeg", 0
a_nostdin:  db "-nostdin", 0
a_loglevel: db "-loglevel", 0
a_error:    db "error", 0
a_filterth: db "-filter_threads", 0
a_threads:  db "-threads", 0
a_one:      db "1", 0
a_maxpix:   db "-max_pixels", 0
a_pixels:   db "35389440", 0
a_i:        db "-i", 0
a_an:       db "-an", 0
a_sn:       db "-sn", 0
a_dn:       db "-dn", 0
a_filter_o: db "-filter:v", 0
a_filter:   db "scale=w='min(640,iw)':h='min(640,ih)':force_original_aspect_ratio=decrease,thumbnail=10", 0
a_frames:   db "-frames:v", 0
a_y:        db "-y", 0
ext_jpg:    db "jpg", 0
ext_png:    db "png", 0
ext_webp:   db "webp", 0

SQL sql_videos, `SELECT "id", "name" FROM "File" WHERE "type" LIKE 'video/%' AND "size" > 0 `, \
    `AND ($1::boolean OR "id" NOT IN (SELECT "fileId" FROM "Thumbnail")) ORDER BY "createdAt"`
SQL sql_publish, `INSERT INTO "Thumbnail" ("id", "updatedAt", "path", "fileId") `, \
    `SELECT $1, now(), $2, f."id" FROM "File" f WHERE f."id" = $3 AND f."name" = $4 `, \
    `ON CONFLICT ("fileId") DO UPDATE SET "path" = excluded."path", "createdAt" = now(), `, \
    `"updatedAt" = now() RETURNING "id"`
SQL sql_thumbnail_of, `SELECT f."id", f."password" FROM "Thumbnail" t JOIN "File" f ON f."id" = t."fileId" `, \
    `WHERE t."path" = $1 AND (f."deletesAt" IS NULL OR f."deletesAt" > now()) `, \
    `AND (coalesce(f."maxViews", 0) = 0 OR f."views" < f."maxViews") `, \
    `AND lower(f."name") NOT LIKE '.thumbnail%' LIMIT 2`

section .bss align=16
wanted:     resq 1                  ; a page shared by every process: FLAG_*
failures:   resb FAILURES * FAIL_size
argv:       resq 32
temp_path:  resb 4608
thumb_name: resb 128
thumb_len:  resq 1
db_id:      resb 24
statbuf:    resb 144
global rerun_asked
rerun_asked: resq 1

section .text

; thumbnails_init(): before the processes are forked
FUNC thumbnails_init
    xor edi, edi
    mov esi, 4096
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    ja .out
    mov [wanted], rax
.out:
    ret

; thumbnails_request(flags): have the task process look for work soon
FUNC thumbnails_request
    mov rax, [wanted]
    test rax, rax
    jz .out
    lock or [rax], rdi
.out:
    ret

; thumbnails_pending() -> eax: whether any were asked for
FUNC thumbnails_pending
    xor eax, eax
    mov rcx, [wanted]
    test rcx, rcx
    jz .out
    mov eax, [rcx]
.out:
    ret

; thumbnails_poll(): the task process, each time it wakes
FUNC thumbnails_poll
    mov rax, [wanted]
    test rax, rax
    jz .out
    xor edi, edi
    xchg edi, [rax]
    test edi, edi
    jz .out
    shr edi, 1                      ; FLAG_RERUN
    and edi, 1
    jmp make_thumbnails
.out:
    ret

; thumbnails_task(): on the interval
FUNC thumbnails_task
    xor edi, edi
    jmp make_thumbnails

; format() -> rax = the extension, rsi = the mimetype, edx = its length
format:
    lea rax, [ext_jpg]
    lea rsi, [mime_jpg]
    mov edx, mime_jpg_len
    mov rcx, [st_features_thumbnails_format + 8]
    mov r8, [st_features_thumbnails_format]
    cmp rcx, 3
    jb .out
    cmp byte [r8], 'p'
    jne .webp
    lea rax, [ext_png]
    lea rsi, [mime_png]
    mov edx, mime_png_len
.webp:
    cmp byte [r8], 'w'
    jne .out
    lea rax, [ext_webp]
    lea rsi, [mime_webp]
    mov edx, mime_webp_len
.out:
    ret

; failure(id) -> rax = its entry, or an unused or the oldest one with another id
failure:
    push rbx
    push r12
    push r13
    mov r12, rdi
    lea rbx, [failures]
    mov r13, rbx                    ; the one to take over
    xor ecx, ecx
.entry:
    push rcx
    push rcx
    mov rdi, rbx
    mov esi, 24
    mov rdx, r12
    mov ecx, 24
    call mem_eq
    pop rcx
    pop rcx
    test eax, eax
    jnz .found
    mov rax, [rbx + FAIL.retry_at]
    cmp rax, [r13 + FAIL.retry_at]
    jae .next
    mov r13, rbx
.next:
    add rbx, FAIL_size
    inc ecx
    cmp ecx, FAILURES
    jb .entry
    mov rax, r13
    mov qword [rax + FAIL.attempts], 0
    mov qword [rax + FAIL.retry_at], 0
    push rax
    mov rdi, rax
    mov rsi, r12
    mov edx, 24
    call mem_copy
    pop rax
    jmp .out
.found:
    mov rax, rbx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; report_failure(id, ptr, len)
report_failure:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_failed]
    mov esi, msg_failed_len
    call log_msg
    lea rdi, [k_id]
    mov esi, k_id_len
    mov rdx, rbx
    mov ecx, 24
    call log_kv
    lea rdi, [k_err]
    mov esi, k_err_len
    mov rdx, r12
    mov rcx, r13
    call log_kv
    call log_end
    ; wait longer each time: an hour, two, four ... a day
    mov rdi, rbx
    call failure
    mov rbx, rax
    mov rcx, [rbx + FAIL.attempts]
    inc qword [rbx + FAIL.attempts]
    cmp rcx, 5
    mov eax, 24
    jae .capped
    mov eax, 1
    shl eax, cl
.capped:
    imul r12, rax, HOUR_MS
    call time_mono_ms
    add rax, r12
    mov [rbx + FAIL.retry_at], rax
    pop r13
    pop r12
    pop rbx
    ret

; put_temp(rbx = id, rax = extension): temp_path = <temp>/zthumbnail_<id>.<ext>
put_temp:
    push r12
    push r13
    mov r13, rax
    lea rdi, [temp_path]
    mov rsi, [st_temp_dir]
    mov rdx, [st_temp_dir + 8]
    cmp rdx, 4096
    ja .too_long
    call mem_copy
    mov rdi, rax
    lea rsi, [temp_prefix]
    mov edx, temp_prefix_len
    call mem_copy
    mov rdi, rax
    mov rsi, rbx
    mov edx, 24
    call mem_copy
    mov byte [rax], '.'
    inc rax
.ext:
    mov cl, [r13]
    mov [rax], cl
    inc rax
    inc r13
    test cl, cl
    jnz .ext
    pop r13
    pop r12
    ret
.too_long:
    mov byte [temp_path], 0
    pop r13
    pop r12
    ret

%macro ARG 1
    mov qword [r15], %1
    add r15, 8
%endmacro
%macro ARG_OF 1
    lea rax, [%1]
    ARG rax
%endmacro

; one_thumbnail(row): make, store and record it
one_thumbnail:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbp, rdi                    ; the row
    mov rbx, [rbp + ROW_CELLS]      ; id
    cmp qword [rbp + ROW_CELLS + 8], 24
    jne .out

    mov rdi, rbx
    call failure
    mov r12, rax
    call time_mono_ms
    cmp qword [rerun_asked], 0
    jne .due
    cmp rax, [r12 + FAIL.retry_at]
    jb .out
.due:
    mov rdi, [rbp + ROW_CELLS + CELL_SIZE]
    mov rsi, [rbp + ROW_CELLS + CELL_SIZE + 8]
    call stored_path
    mov r12, rax                    ; the video
    cmp byte [rax], 0
    je .unreadable

    call format
    mov r13, rax                    ; extension
    call put_temp

    lea r15, [argv]
    ARG_OF a_ffmpeg
    ARG_OF a_nostdin
    ARG_OF a_loglevel
    ARG_OF a_error
    ARG_OF a_filterth
    ARG_OF a_one
    ARG_OF a_threads
    ARG_OF a_one
    ARG_OF a_maxpix
    ARG_OF a_pixels
    ARG_OF a_i
    ARG r12
    ARG_OF a_an
    ARG_OF a_sn
    ARG_OF a_dn
    ARG_OF a_filter_o
    ARG_OF a_filter
    ARG_OF a_frames
    ARG_OF a_one
    ARG_OF a_threads
    ARG_OF a_one
    ARG_OF a_y
    ARG_OF temp_path
    ARG 0
    lea rdi, [argv]
    call ffmpeg_run
    test eax, eax
    jz .ffmpeg_failed

    ; how large is it
    mov edi, AT_FDCWD
    lea rsi, [temp_path]
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .empty
    mov r12, rax
    mov rdi, rax
    lea rsi, [statbuf]
    SYSCALL SYS_fstat
    mov rdi, r12
    SYSCALL SYS_close
    mov r14, [statbuf + 48]         ; bytes
    test r14, r14
    jz .empty

    ; .thumbnail.<file>.<16 random characters>.<format>
    lea rdi, [thumb_name]
    lea rsi, [name_prefix]
    mov edx, name_prefix_len
    call mem_copy
    mov rdi, rax
    mov rsi, rbx
    mov edx, 24
    call mem_copy
    mov byte [rax], '.'
    lea r12, [rax + 1]
    lea rdi, [db_id]
    call make_cuid
    mov rdi, r12
    lea rsi, [db_id + 8]
    mov edx, 16
    call mem_copy
    mov byte [rax], '.'
    inc rax
    mov rcx, r13
.ext:
    mov dl, [rcx]
    test dl, dl
    jz .named
    mov [rax], dl
    inc rax
    inc rcx
    jmp .ext
.named:
    mov byte [rax], 0
    lea rcx, [thumb_name]
    sub rax, rcx
    mov [thumb_len], rax

    cmp qword [ds_s3], 0
    je .local
    call format                     ; rsi, edx = the mimetype
    mov rcx, rsi
    mov r8d, edx
    lea rdi, [temp_path]
    lea rsi, [thumb_name]
    mov rdx, [thumb_len]
    call ds_put
    test rax, rax
    jnz .store_failed
    jmp .stored
.local:
    lea rdi, [thumb_name]
    mov rsi, [thumb_len]
    call data_path
    mov r12, rax
    lea rdi, [temp_path]
    mov rsi, rax
    call copy_file
    test rax, rax
    jnz .store_failed
.stored:
    lea rdi, [db_id]
    call make_cuid
    lea rax, [db_id]
    mov [db_params], rax
    mov qword [db_params + 8], 24
    lea rax, [thumb_name]
    mov [db_params + 16], rax
    mov rax, [thumb_len]
    mov [db_params + 24], rax
    DBP 2, rbx, 24
    DBP 3, [rbp + ROW_CELLS + CELL_SIZE], [rbp + ROW_CELLS + CELL_SIZE + 8]
    DBCALL db_exec, sql_publish, 4
    test rax, rax
    jnz .discard
    cmp qword [db_q + PGQ.nrows], 0
    je .discard                     ; the file has gone or changed meanwhile

    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_done]
    mov esi, msg_done_len
    call log_msg
    lea rdi, [k_id]
    mov esi, k_id_len
    mov rdx, rbx
    mov ecx, 24
    call log_kv
    lea rdi, [k_size]
    mov esi, k_size_len
    mov rdx, r14
    call log_kv_u64
    call log_end
    jmp .remove
.discard:
    cmp qword [ds_s3], 0
    jne .remove                     ; the clean-up task finds it
    mov edi, AT_FDCWD
    mov rsi, r12
    xor edx, edx
    SYSCALL SYS_unlinkat
    jmp .remove
.ffmpeg_failed:
    mov rsi, [ff_error]
    mov rdx, [ff_error_len]
    test rdx, rdx
    jnz .say
    lea rsi, [msg_no_ffmpeg]
    mov edx, msg_no_ffmpeg_len
    jmp .say
.store_failed:
.unreadable:
    lea rsi, [msg_no_read]
    mov edx, msg_no_read_len
    jmp .say
.empty:
    lea rsi, [msg_no_output]
    mov edx, msg_no_output_len
.say:
    mov rdi, rbx
    call report_failure
.remove:
    mov edi, AT_FDCWD
    lea rsi, [temp_path]
    xor edx, edx
    SYSCALL SYS_unlinkat
    call ds_reset
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; make_thumbnails(rdi = 1: for every video, again)
make_thumbnails:
    push rbx
    push r12
    sub rsp, 8
    mov [rerun_asked], rdi
    cmp qword [st_features_thumbnails_enabled], 0
    je .out
    lea rax, [v_false]
    mov ecx, 5
    test rdi, rdi
    jz .which
    lea rax, [v_true]
    mov ecx, 4
.which:
    mov [db_params], rax
    mov [db_params + 8], rcx
    DBCALL db_exec, sql_videos, 1
    test rax, rax
    jnz .out
    mov rbx, [db_q + PGQ.first]
.video:
    test rbx, rbx
    jz .out
    mov r12, [rbx + ROW_NEXT]
    mov rdi, rbx
    call one_thumbnail
    mov rbx, r12
    jmp .video
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

section .rodata
v_true:  db "true"
v_false: db "false"
section .text

; request_thumbnails(id, len) -> the reply of POST /api/server/thumbnails
FUNC request_thumbnails
    push rbx
    mov rdi, FLAG_NEW
    cmp qword [rerun_asked], 0
    je .asked
    mov rdi, FLAG_NEW | FLAG_RERUN
.asked:
    call thumbnails_request
    mov edi, 256
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM m_status, m_status_len
    cmp qword [rerun_asked], 0
    je .end
    SBM m_status_rerun, m_status_rerun_len
.end:
    SBM m_status_end, m_status_end_len
    mov rax, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    pop rbx
    ret

; keep_rerun(body) -> 0: remember whether "rerun" was asked for
FUNC keep_rerun
    push rbx
    mov qword [rerun_asked], 0
    test rdi, rdi
    jz .out
    lea rsi, [k_rerun]
    mov edx, k_rerun_len
    call json_get
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_TRUE
    sete byte [rerun_asked]
.out:
    xor eax, eax
    xor edx, edx
    pop rbx
    ret

; thumbnail_serve(name, len): GET /raw/<a thumbnail's name>
FUNC thumbnail_serve
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    lea rdi, [h_cache]
    mov esi, h_cache_len
    lea rdx, [v_nostore]
    mov ecx, v_nostore_len
    call res_header
    DBP 0, r12, r13
    DBCALL db_exec, sql_thumbnail_of, 1
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 1
    jne .missing
    mov rbx, [db_q + PGQ.first]
    mov rax, [rbx + ROW_CELLS + CELL_SIZE]
    test rax, rax
    jz .open
    cmp qword [rbx + ROW_CELLS + CELL_SIZE + 8], 0
    je .open
    mov rdx, [rbx + ROW_CELLS]
    mov rcx, [rbx + ROW_CELLS + 8]
    lea rdi, [type_file]
    mov esi, type_file_len
    call query_token_ok
    test eax, eax
    jz .missing
.open:
    mov rdi, r12
    mov rsi, r13
    call stored_path
    cmp byte [rax], 0
    je .missing
    mov rsi, rax
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .missing
    mov rbx, rax
    mov rdi, rax
    lea rsi, [statbuf]
    SYSCALL SYS_fstat
    test rax, rax
    js .close_missing
    mov r14, [statbuf + 48]
    test r14, r14
    jz .close_missing

    ; the type by the name's extension: png, webp, else jpg
    lea r15, [mime_jpg]
    mov ecx, mime_jpg_len
    cmp byte [r12 + r13 - 1], 'p'
    jne .not_webp
    lea r15, [mime_webp]
    mov ecx, mime_webp_len
.not_webp:
    cmp byte [r12 + r13 - 3], 'p'
    jne .typed
    cmp byte [r12 + r13 - 1], 'g'
    jne .typed
    lea r15, [mime_png]
    mov ecx, mime_png_len
.typed:
    mov r12d, ecx
    mov [response + RES.file_fd], rbx
    mov qword [response + RES.file_off], 0
    mov [response + RES.file_len], r14
    mov [response + RES.ctype_ptr], r15
    mov [response + RES.ctype_len], r12
    jmp .out
.close_missing:
    mov rdi, rbx
    SYSCALL SYS_close
.missing:
    call not_found
    jmp .out
.internal:
    call api_internal
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
