; Where the database is, from the same variables as upstream: DATABASE_URL, or
; all of DATABASE_{USERNAME,PASSWORD,HOST,PORT,NAME}. Each has a _FILE form.
;
; Hosts are IPv4 addresses or "localhost" until the DNS client exists, and
; connections are not encrypted until the TLS client does.

%include "macros.inc"
%include "db.inc"

extern env_setting, parse_u64, parse_ipv4, mem_eq, find_byte
extern log_begin, log_msg, log_end
extern db_conn_reset

%define URL_MAX 4096

section .rodata
LSTR n_url, "DATABASE_URL"
LSTR n_user, "DATABASE_USERNAME"
LSTR n_pass, "DATABASE_PASSWORD"
LSTR n_host, "DATABASE_HOST"
LSTR n_port, "DATABASE_PORT"
LSTR n_name, "DATABASE_NAME"
LSTR scheme_long, "postgresql://"
LSTR scheme_short, "postgres://"
LSTR localhost, "localhost"
LSTR k_sslmode, "sslmode="
LSTR v_require, "require"
LSTR v_verify_ca, "verify-ca"
LSTR v_verify_full, "verify-full"
LSTR v_no_verify, "no-verify"
LSTR log_name, "config"
LSTR e_url, "DATABASE_URL must look like postgresql://user:password@host:port/database"
LSTR e_host, "the database host must be an IPv4 address or localhost (DNS is not supported yet)"
LSTR e_port, "the database port must be between 1 and 65535"
LSTR e_tls, "TLS database connections are not supported yet (remove sslmode)"
LSTR e_partial, "set DATABASE_URL, or all of DATABASE_USERNAME, DATABASE_PASSWORD, DATABASE_HOST, DATABASE_PORT and DATABASE_NAME"

section .bss align=8
global cfg_db, cfg_db_enabled
cfg_db:         resb DBCFG_size
cfg_db_enabled: resq 1
decoded:        resb URL_MAX + 4

section .text

; ERR name: rax = message, rdx = its length
%macro ERR 1
    lea rax, [%1]
    mov edx, %1_len
%endmacro

hex_digit:                          ; al -> 0..15, CF set if not a hex digit
    sub al, '0'
    cmp al, 9
    jbe .ok
    add al, '0'
    or al, 32
    sub al, 'a'
    cmp al, 5
    ja .bad
    add al, 10
.ok:
    clc
    ret
.bad:
    stc
    ret

; decode(rdi = out, rsi = text, rdx = len) -> rax = length | -1, rdi advanced
; Percent-decoding. A NUL cannot be sent to the server, so %00 is refused.
decode:
    mov r8, rdi
    lea r9, [rsi + rdx]
.next:
    cmp rsi, r9
    jae .done
    mov al, [rsi]
    inc rsi
    cmp al, '%'
    jne .put
    lea rcx, [rsi + 2]
    cmp rcx, r9
    ja .bad
    mov al, [rsi]
    call hex_digit
    jc .bad
    shl al, 4
    mov cl, al
    mov al, [rsi + 1]
    call hex_digit
    jc .bad
    or al, cl
    add rsi, 2
.put:
    test al, al
    jz .bad
    mov [rdi], al
    inc rdi
    jmp .next
.done:
    mov rax, rdi
    sub rax, r8
    ret
.bad:
    mov rax, -1
    ret

; host_address(ptr, len) -> address in network byte order | -EINVAL
host_address:
    push rdi
    push rsi
    lea rdx, [localhost]
    mov ecx, localhost_len
    call mem_eq
    pop rsi
    pop rdi
    test eax, eax
    jz parse_ipv4
    mov eax, 0x0100007f             ; 127.0.0.1
    ret

; last_byte(ptr, len, byte) -> index | -1
last_byte:
    mov rax, rsi
.next:
    dec rax
    js .done
    cmp [rdi + rax], dl
    jne .next
.done:
    ret

; db_url_parse(url, len, cfg) -> 0 | pointer to an error message (length rdx)
; cfg's strings point into a static buffer: one URL at a time.
FUNC db_url_parse
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdx                    ; cfg
    mov r12, rdi                    ; position
    lea r13, [rdi + rsi]            ; end
    cmp rsi, URL_MAX
    ja .bad_url

%macro SCHEME 1
    cmp rsi, %1_len
    jb %%no
    push rdi
    push rsi
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    pop rsi
    pop rdi
    test eax, eax
    jz %%no
    add r12, %1_len
    jmp .authority
%%no:
%endmacro
    SCHEME scheme_long
    SCHEME scheme_short
    jmp .bad_url

.authority:
    mov r14, r12                    ; authority end
.find_end:
    cmp r14, r13
    jae .found_end
    mov al, [r14]
    cmp al, '/'
    je .found_end
    cmp al, '?'
    je .found_end
    cmp al, '#'
    je .found_end
    inc r14
    jmp .find_end
.found_end:
    mov rdi, r12
    mov rsi, r14
    sub rsi, r12
    mov edx, '@'
    call last_byte
    test rax, rax
    js .bad_url                     ; no user
    mov r15, rax                    ; userinfo length

    ; user[:password]
    mov rdi, r12
    mov rsi, r15
    mov edx, ':'
    call find_byte
    test rax, rax
    jns .have_colon
    mov rax, r15
.have_colon:
    push rax                        ; user length, encoded
    lea rdi, [decoded]
    mov [rbx + DBCFG.user], rdi
    mov rsi, r12
    mov rdx, rax
    call decode
    pop rcx
    cmp rax, 1
    jl .bad_url
    mov [rbx + DBCFG.user_len], rax
    mov [rbx + DBCFG.pass], rdi
    xor eax, eax
    cmp rcx, r15
    jae .have_pass
    lea rsi, [r12 + rcx + 1]
    mov rdx, r15
    sub rdx, rcx
    dec rdx
    call decode
    test rax, rax
    js .bad_url
.have_pass:
    mov [rbx + DBCFG.pass_len], rax
    mov [rbx + DBCFG.name], rdi     ; next free byte

    ; host[:port]
    lea r12, [r12 + r15 + 1]
    mov rdi, r12
    mov rsi, r14
    sub rsi, r12
    mov edx, ':'
    call last_byte
    mov qword [rbx + DBCFG.port], 5432
    mov r15, r14
    sub r15, r12                    ; host length
    test rax, rax
    js .host
    mov r15, rax
    lea rdi, [r12 + rax + 1]
    mov rsi, r14
    sub rsi, rdi
    call parse_u64
    cmp rax, 65535
    ja .bad_port
    test rax, rax
    jz .bad_port
    mov [rbx + DBCFG.port], rax
.host:
    mov rdi, r12
    mov rsi, r15
    call host_address
    test rax, rax
    js .bad_host
    mov [rbx + DBCFG.addr], rax

    ; [/database][?query]
    mov r12, r14
    xor eax, eax
    cmp r12, r13
    jae .name_done
    cmp byte [r12], '/'
    jne .name_done
    inc r12
    mov r14, r12
.find_name_end:
    cmp r14, r13
    jae .name_end
    cmp byte [r14], '?'
    je .name_end
    cmp byte [r14], '#'
    je .name_end
    inc r14
    jmp .find_name_end
.name_end:
    mov rdi, [rbx + DBCFG.name]
    mov rsi, r12
    mov rdx, r14
    sub rdx, r12
    call decode
    test rax, rax
    js .bad_url
    mov r12, r14
.name_done:
    mov [rbx + DBCFG.name_len], rax
    test rax, rax
    jnz .query
    mov rax, [rbx + DBCFG.user]     ; as libpq: the user's own database
    mov [rbx + DBCFG.name], rax
    mov rax, [rbx + DBCFG.user_len]
    mov [rbx + DBCFG.name_len], rax

.query:                             ; only sslmode matters
    lea rax, [r12 + k_sslmode_len]
    cmp rax, r13
    ja .ok
    mov rdi, r12
    mov esi, k_sslmode_len
    lea rdx, [k_sslmode]
    mov ecx, k_sslmode_len
    call mem_eq
    test eax, eax
    jnz .sslmode
    inc r12
    jmp .query
.sslmode:
    add r12, k_sslmode_len
    mov rdi, r12
    mov rsi, r13
    sub rsi, r12
    mov edx, '&'
    call find_byte
    test rax, rax
    jns .have_value
    mov rax, r13
    sub rax, r12
.have_value:
    mov r15, rax
%macro TLS_MODE 1
    mov rdi, r12
    mov rsi, r15
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz .tls
%endmacro
    TLS_MODE v_require
    TLS_MODE v_verify_ca
    TLS_MODE v_verify_full
    TLS_MODE v_no_verify
.ok:
    xor eax, eax
    jmp .out
.bad_url:
    ERR e_url
    jmp .out
.bad_host:
    ERR e_host
    jmp .out
.bad_port:
    ERR e_port
    jmp .out
.tls:
    ERR e_tls
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; setting(name, len) -> rax = value | 0 when unset or empty, rdx = length
setting:
    call env_setting
    test rdx, rdx
    jnz .out
    xor eax, eax
.out:
    ret

; db_settings() -> 1 configured | 0 no database variables | -EINVAL (logged)
FUNC db_settings
    push rbx
    push r12
    sub rsp, 80                     ; (pointer, length) x 5
    mov qword [cfg_db_enabled], 0
    mov qword [cfg_db + DBCFG.timeout], 10
    call db_conn_reset

    lea rdi, [n_url]
    mov esi, n_url_len
    call setting
    test rax, rax
    jz .parts
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [cfg_db]
    call db_url_parse
    test rax, rax
    jnz .fail
    jmp .configured

.parts:
    xor r12d, r12d                  ; how many are set
%macro PART 2
    lea rdi, [%1]
    mov esi, %1_len
    call setting
    mov [rsp + 16 * %2], rax
    mov [rsp + 16 * %2 + 8], rdx
    test rax, rax
    jz %%unset
    inc r12d
%%unset:
%endmacro
    PART n_user, 0
    PART n_pass, 1
    PART n_host, 2
    PART n_port, 3
    PART n_name, 4
    xor eax, eax
    test r12d, r12d
    jz .out
    ERR e_partial
    cmp r12d, 5
    jne .fail

%macro STORE 2
    mov rax, [rsp + 16 * %2]
    mov [cfg_db + %1], rax
    mov rax, [rsp + 16 * %2 + 8]
    mov [cfg_db + %1_len], rax
%endmacro
    STORE DBCFG.user, 0
    STORE DBCFG.pass, 1
    STORE DBCFG.name, 4
    mov rdi, [rsp + 32]
    mov rsi, [rsp + 40]
    call host_address
    test rax, rax
    js .bad_host
    mov [cfg_db + DBCFG.addr], rax
    mov rdi, [rsp + 48]
    mov rsi, [rsp + 56]
    call parse_u64
    cmp rax, 65535
    ja .bad_port
    test rax, rax
    jz .bad_port
    mov [cfg_db + DBCFG.port], rax

.configured:
    mov qword [cfg_db_enabled], 1
    mov eax, 1
    jmp .out
.bad_host:
    ERR e_host
    jmp .fail
.bad_port:
    ERR e_port
.fail:
    mov rbx, rax
    mov r12, rdx
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    call log_end
    mov rax, -EINVAL
.out:
    add rsp, 80
    pop r12
    pop rbx
    ret
