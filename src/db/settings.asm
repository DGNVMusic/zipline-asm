; Where the database is, from the same variables as upstream: DATABASE_URL, or
; all of DATABASE_{USERNAME,PASSWORD,HOST,PORT,NAME}. Each has a _FILE form.
;
; TLS follows upstream's driver (pg-connection-string): sslmode, ssl,
; sslrootcert and uselibpqcompat in the URL, and PGSSLMODE when the URL says
; nothing. prefer, require and verify-ca mean full verification unless
; uselibpqcompat=true. Client certificates are not supported.

%include "macros.inc"
%include "db.inc"
%include "net.inc"

extern env_setting, env_get, parse_u64, mem_eq, find_byte, mem_copy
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
LSTR k_sslmode, "sslmode"
LSTR k_sslrootcert, "sslrootcert"
LSTR k_sslcert, "sslcert"
LSTR k_sslkey, "sslkey"
LSTR k_ssl, "ssl"
LSTR k_compat, "uselibpqcompat"
LSTR n_pgsslmode, "PGSSLMODE"
LSTR v_disable, "disable"
LSTR v_prefer, "prefer"
LSTR v_require, "require"
LSTR v_verify_ca, "verify-ca"
LSTR v_verify_full, "verify-full"
LSTR v_no_verify, "no-verify"
LSTR v_true, "true"
LSTR v_false, "false"
LSTR v_one, "1"
LSTR v_zero, "0"
LSTR log_name, "config"
LSTR e_url, "DATABASE_URL must look like postgresql://user:password@host:port/database"
LSTR e_host, "the database host must be a host name or an IPv4 address"
LSTR e_port, "the database port must be between 1 and 65535"
LSTR e_client, "client certificates for the database (sslcert, sslkey) are not supported"
LSTR e_verify_ca, "sslmode=verify-ca needs sslrootcert"
LSTR e_partial, "set DATABASE_URL, or all of DATABASE_USERNAME, DATABASE_PASSWORD, DATABASE_HOST, DATABASE_PORT and DATABASE_NAME"

section .bss align=8
global cfg_db, cfg_db_enabled
cfg_db:         resb DBCFG_size
cfg_db_enabled: resq 1
decoded:        resb URL_MAX + 16
; what the query of the URL said
struc Q
    .ssl      resq 2                ; (pointer, length) each; pointer 0 if absent
    .mode     resq 2
    .root     resq 2
    .client   resq 2
    .compat   resq 2
endstruc
query:          resb Q_size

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
    xor r10d, r10d
decode_as:                          ; r10b: what + stands for, 0 for itself
    mov r8, rdi
    lea r9, [rsi + rdx]
.next:
    cmp rsi, r9
    jae .done
    mov al, [rsi]
    inc rsi
    cmp al, '+'
    jne .percent
    test r10b, r10b
    jz .put
    mov al, r10b
    jmp .put
.percent:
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

; host_name(rsi, rdx) -> 0 | CF set: anything but an IPv6 address
host_name:
    test rdx, rdx
    jz .bad
    xor ecx, ecx
.next:
    cmp rcx, rdx
    jae .ok
    cmp byte [rsi + rcx], ':'
    je .bad
    cmp byte [rsi + rcx], '['
    je .bad
    inc rcx
    jmp .next
.ok:
    clc
    ret
.bad:
    stc
    ret

; IS_VALUE pointer, length, constant -> eax 1 | 0
%macro IS_VALUE 3
    mov rdi, %1
    mov rsi, %2
    lea rdx, [%3]
    mov ecx, %3_len
    call mem_eq
%endmacro

; env_mode(rbx = cfg): PGSSLMODE, which speaks when the URL does not
env_mode:
    push r12
    push r13
    sub rsp, 8
    lea rdi, [n_pgsslmode]
    mov esi, n_pgsslmode_len
    call env_get
    test rax, rax
    jz .out
    mov r12, rax
    mov r13, rdx
    IS_VALUE r12, r13, v_no_verify
    test eax, eax
    jnz .unverified
%macro ON_MODE 1
    IS_VALUE r12, r13, %1
    test eax, eax
    jnz .on
%endmacro
    ON_MODE v_prefer
    ON_MODE v_require
    ON_MODE v_verify_ca
    ON_MODE v_verify_full
    jmp .out
.unverified:
    mov qword [rbx + DBCFG.verify], TLS_VERIFY_NONE
.on:
    mov qword [rbx + DBCFG.tls], 1
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; tls_defaults(rbx = cfg)
tls_defaults:
    mov qword [rbx + DBCFG.tls], 0
    mov qword [rbx + DBCFG.verify], TLS_VERIFY_FULL
    mov qword [rbx + DBCFG.rootcert], 0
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
    cmp r12, r14
    jae .bad_host
    cmp byte [r12], '['                ; an IPv6 literal
    je .bad_host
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
    mov rax, [rbx + DBCFG.name]     ; next free byte of .decoded
    mov [rbx + DBCFG.host], rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r15
    call decode
    test rax, rax
    js .bad_host
    mov [rbx + DBCFG.host_len], rax
    mov [rbx + DBCFG.name], rdi
    mov rsi, [rbx + DBCFG.host]
    mov rdx, rax
    call host_name
    jc .bad_host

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

.query:                             ; r12 = at the database name's end
    call tls_defaults
    lea rdi, [query]
    xor eax, eax
    mov ecx, Q_size / 8
    rep stosq
    ; Values are decoded into the free end of .decoded: past the host, and past
    ; the name unless that is the user's.
    mov r14, [rbx + DBCFG.host]
    add r14, [rbx + DBCFG.host_len]
    mov rax, [rbx + DBCFG.name]
    add rax, [rbx + DBCFG.name_len]
    cmp r14, rax
    cmovb r14, rax
.scan_query:
    cmp r12, r13
    jae .apply
    cmp byte [r12], '?'
    je .pair
    inc r12
    jmp .scan_query
.pair:
    inc r12                         ; past ? or &
    cmp r12, r13
    jae .apply
    mov r15, r12                    ; the end of this pair
.pair_end:
    cmp r15, r13
    jae .split
    cmp byte [r15], '&'
    je .split
    cmp byte [r15], '#'
    je .split
    inc r15
    jmp .pair_end
.split:
    mov rdi, r12
    mov rsi, r15
    sub rsi, r12
    mov edx, '='
    call find_byte
    test rax, rax
    js .next_pair                   ; no value says nothing
    push rax                        ; key length
    push rax
%macro KEY 2
    mov rax, [rsp]
    IS_VALUE r12, rax, %1
    test eax, eax
    mov r8d, %2
    jnz .wanted
%endmacro
    KEY k_ssl, Q.ssl
    KEY k_sslmode, Q.mode
    KEY k_sslrootcert, Q.root
    KEY k_sslcert, Q.client
    KEY k_sslkey, Q.client
    KEY k_compat, Q.compat
    add rsp, 16
    jmp .next_pair
.wanted:
    pop rax
    add rsp, 8
    lea rsi, [r12 + rax + 1]
    mov rdx, r15
    sub rdx, rsi
    push r8
    push r8
    mov rdi, r14
    mov r10d, ' '
    call decode_as
    pop r8
    add rsp, 8
    test rax, rax
    js .bad_url
    mov [query + r8], r14
    mov [query + r8 + 8], rax
    mov byte [rdi], 0
    lea r14, [rdi + 1]
.next_pair:
    mov r12, r15
    cmp r12, r13
    jae .apply
    cmp byte [r12], '&'
    je .pair

.apply:
    cmp qword [query + Q.client + 8], 0
    jne .client
    mov rax, [query + Q.mode + 8]
    or rax, [query + Q.root + 8]
    jnz .object
    cmp qword [query + Q.ssl], 0
    je .unsaid
    IS_VALUE [query + Q.ssl], [query + Q.ssl + 8], v_false
    test eax, eax
    jnz .ok
    IS_VALUE [query + Q.ssl], [query + Q.ssl + 8], v_zero
    test eax, eax
    jnz .ok
    cmp qword [query + Q.ssl + 8], 0
    je .ok
    mov qword [rbx + DBCFG.tls], 1
    IS_VALUE [query + Q.ssl], [query + Q.ssl + 8], v_no_verify
    test eax, eax
    jz .ok
    mov qword [rbx + DBCFG.verify], TLS_VERIFY_NONE
    jmp .ok
.unsaid:
    call env_mode
    jmp .ok
.object:
    mov qword [rbx + DBCFG.tls], 1
    cmp qword [query + Q.root + 8], 0
    je .modes
    mov rax, [query + Q.root]
    mov [rbx + DBCFG.rootcert], rax
.modes:
%macro MODE 2
    IS_VALUE [query + Q.mode], [query + Q.mode + 8], %1
    test eax, eax
    jnz %2
%endmacro
    cmp qword [query + Q.mode + 8], 0
    je .ok
    MODE v_disable, .off
    IS_VALUE [query + Q.compat], [query + Q.compat + 8], v_true
    test eax, eax
    jnz .libpq
    MODE v_no_verify, .unverified
    jmp .ok
.libpq:
    MODE v_prefer, .unverified
    MODE v_require, .libpq_require
    MODE v_verify_ca, .libpq_ca
    jmp .ok
.libpq_require:
    cmp qword [rbx + DBCFG.rootcert], 0
    je .unverified
    mov qword [rbx + DBCFG.verify], TLS_VERIFY_CA
    jmp .ok
.libpq_ca:
    cmp qword [rbx + DBCFG.rootcert], 0
    je .no_root
    mov qword [rbx + DBCFG.verify], TLS_VERIFY_CA
    jmp .ok
.unverified:
    mov qword [rbx + DBCFG.verify], TLS_VERIFY_NONE
    jmp .ok
.off:
    mov qword [rbx + DBCFG.tls], 0
.ok:
    xor eax, eax
    jmp .out
.client:
    ERR e_client
    jmp .out
.no_root:
    ERR e_verify_ca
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
    STORE DBCFG.host, 2
    mov rsi, [rsp + 32]
    mov rdx, [rsp + 40]
    call host_name
    jc .bad_host
    lea rbx, [cfg_db]
    call tls_defaults
    call env_mode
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
