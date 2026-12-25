%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "db.inc"
%include "net.inc"

extern cstr_len
%include "test.inc"

extern arena_init, arena_reset, sb_init
extern json_parse, json_get, json_write
extern scram_init, scram_first, scram_final, scram_verify
extern db_url_parse
extern migrations, migrations_end
extern parse_u64, time_civil, sb_put_pad

section .rodata
; RFC 7677 section 3
rfc_user: db "user"
rfc_nonce: db "rOprNGfwEbeRWgbNEkqO"
rfc_nonce_len equ $ - rfc_nonce
rfc_server_first: db "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
rfc_server_first_len equ $ - rfc_server_first
rfc_password: db "pencil"
rfc_server_final: db "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="
rfc_server_final_len equ $ - rfc_server_final
forged_final: db "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G8="
other_nonce: db "r=xOprNGfwEbeRWgbNEkqOabc,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
other_nonce_len equ $ - other_nonce
same_nonce: db "r=rOprNGfwEbeRWgbNEkqO,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
same_nonce_len equ $ - same_nonce

section .bss align=16
scram: resb SCRAM_size
cfg:   resb DBCFG_size
arena: resb ARENA_size
sb:    resb SB_size
buf:   resb SCRAM_CLIENT_MAX

section .text

%macro FINAL 2                      ; server-first, length
    lea rdi, [scram]
    lea rsi, [%1]
    mov rdx, %2
    lea rcx, [rfc_password]
    mov r8d, 6
    lea r9, [buf]
    call scram_final
%endmacro

FUNC test_scram
    push rbx
    lea rdi, [scram]
    call scram_init
    CHECK_EQ rax, 0
    CHECK_EQ qword [scram + SCRAM.nonce_len], SCRAM_NONCE_LEN
    lea rax, [rfc_user]
    mov [scram + SCRAM.user], rax
    mov qword [scram + SCRAM.user_len], 4
    lea rax, [rfc_nonce]
    mov [scram + SCRAM.nonce], rax
    mov qword [scram + SCRAM.nonce_len], rfc_nonce_len

    lea rdi, [scram]
    lea rsi, [buf]
    call scram_first
    mov rbx, rax
    lea rax, [buf]
    CHECK_BYTES rax, rbx, "n,,n=user,r=rOprNGfwEbeRWgbNEkqO"

    FINAL rfc_server_first, rfc_server_first_len
    mov rbx, rax
    lea rax, [buf]
    CHECK_BYTES rax, rbx, "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ="

    lea rdi, [scram]
    lea rsi, [rfc_server_final]
    mov edx, rfc_server_final_len
    call scram_verify
    CHECK_EQ rax, 0
    lea rdi, [scram]
    lea rsi, [forged_final]
    mov edx, rfc_server_final_len
    call scram_verify
    CHECK_EQ rax, -EACCES

    FINAL other_nonce, other_nonce_len      ; not an extension of ours
    CHECK_EQ rax, -EPROTO
    FINAL same_nonce, same_nonce_len        ; the server added nothing
    CHECK_EQ rax, -EPROTO
    FINAL rfc_server_first, 40              ; truncated
    CHECK_EQ rax, -EPROTO
    pop rbx
    ret

; URL text -> rax = 0 or an error message
%macro URL 1
    TEXT rdi, rsi, %1
    lea rdx, [cfg]
    call db_url_parse
%endmacro

%macro FIELD_IS 2                   ; DBCFG field, expected
    mov r12, [cfg + %1]
    mov r13, [cfg + %1_len]
    CHECK_BYTES r12, r13, %2
%endmacro

%macro BAD_URL 1
    URL %1
    test rax, rax
    setnz al
    movzx eax, al
    CHECK_EQ eax, 1
%endmacro

%macro TLS_IS 3                     ; url, .tls, .verify
    URL %1
    CHECK_EQ rax, 0
    CHECK_EQ qword [cfg + DBCFG.tls], %2
    CHECK_EQ qword [cfg + DBCFG.verify], %3
%endmacro

FUNC test_db_url
    push r12
    push r13
    URL "postgresql://zip%40line:p%3Aa%40ss@10.1.2.3:6000/my%20db?connect_timeout=5"
    CHECK_EQ rax, 0
    FIELD_IS DBCFG.user, "zip@line"
    FIELD_IS DBCFG.pass, "p:a@ss"
    FIELD_IS DBCFG.name, "my db"
    CHECK_EQ qword [cfg + DBCFG.port], 6000
    FIELD_IS DBCFG.host, "10.1.2.3"
    CHECK_EQ qword [cfg + DBCFG.tls], 0

    URL "postgres://solo@localhost"
    CHECK_EQ rax, 0
    FIELD_IS DBCFG.user, "solo"
    FIELD_IS DBCFG.pass, ""
    FIELD_IS DBCFG.name, "solo"
    CHECK_EQ qword [cfg + DBCFG.port], 5432

    URL "postgres://u:a@b@127.0.0.1/d?sslmode=disable"     ; the last @ counts
    CHECK_EQ rax, 0
    FIELD_IS DBCFG.pass, "a@b"
    FIELD_IS DBCFG.name, "d"

    BAD_URL "mysql://u:p@127.0.0.1/d"
    BAD_URL "postgresql://127.0.0.1/d"
    BAD_URL "postgresql://u:p@/d"
    BAD_URL "postgresql://u:p@[::1]/d"
    BAD_URL "postgresql://u:p@127.0.0.1:0/d"
    BAD_URL "postgresql://u:p@127.0.0.1:70000/d"
    BAD_URL "postgresql://u:p%00@127.0.0.1/d"
    BAD_URL "postgresql://u:p%4@127.0.0.1/d"
    BAD_URL "postgresql://u:p@h/d?sslcert=/tmp/c.pem"
    BAD_URL "postgresql://u:p@h/d?uselibpqcompat=true&sslmode=verify-ca"

    URL "postgresql://u:p@db.example.com:6432/d?a=1&sslmode=require&b=2"
    CHECK_EQ rax, 0
    FIELD_IS DBCFG.host, "db.example.com"
    FIELD_IS DBCFG.name, "d"
    CHECK_EQ qword [cfg + DBCFG.port], 6432
    CHECK_EQ qword [cfg + DBCFG.tls], 1
    CHECK_EQ qword [cfg + DBCFG.verify], TLS_VERIFY_FULL
    CHECK_EQ qword [cfg + DBCFG.rootcert], 0

    TLS_IS "postgres://u:p@h/d?sslmode=disable&sslrootcert=/ca", 0, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?sslmode=prefer", 1, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?sslmode=verify-ca", 1, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?sslmode=no-verify", 1, TLS_VERIFY_NONE
    TLS_IS "postgres://u:p@h/d?sslmode=something", 1, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?ssl=true", 1, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?ssl=1", 1, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?ssl=0", 0, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h/d?ssl=no-verify", 1, TLS_VERIFY_NONE
    TLS_IS "postgres://u:p@h/d?uselibpqcompat=true&sslmode=prefer", 1, TLS_VERIFY_NONE
    TLS_IS "postgres://u:p@h/d?uselibpqcompat=true&sslmode=require", 1, TLS_VERIFY_NONE
    TLS_IS "postgres://u:p@h/d?sslmode=require&uselibpqcompat=true&sslrootcert=/ca", 1, TLS_VERIFY_CA
    TLS_IS "postgres://u:p@h/d?uselibpqcompat=true&sslmode=verify-full", 1, TLS_VERIFY_FULL
    TLS_IS "postgres://u:p@h?sslmode=require", 1, TLS_VERIFY_FULL

    URL "postgres://u:p@h/d?sslrootcert=%2Ftmp%2Fmy+ca.pem#x"
    CHECK_EQ rax, 0
    CHECK_EQ qword [cfg + DBCFG.tls], 1
    mov rdi, [cfg + DBCFG.rootcert]
    call cstr_len
    mov r12, [cfg + DBCFG.rootcert]
    mov r13, rax
    CHECK_BYTES r12, r13, "/tmp/my ca.pem"
    FIELD_IS DBCFG.user, "u"
    FIELD_IS DBCFG.name, "d"

    ; with no database name the user's is used, and nothing overwrites it
    URL "postgres://user:secret@h?sslrootcert=/a/long/path/to/a/ca.pem"
    CHECK_EQ rax, 0
    FIELD_IS DBCFG.user, "user"
    FIELD_IS DBCFG.pass, "secret"
    FIELD_IS DBCFG.name, "user"
    FIELD_IS DBCFG.host, "h"

    BAD_URL "pglite:///tmp/x"
    pop r13
    pop r12
    ret

; parse and write back
%macro ROUND 2                      ; text, expected
    lea rdi, [arena]
    call arena_reset
    TEXT rsi, rdx, %1
    lea rdi, [arena]
    call json_parse
    mov r12, rax
    lea rdi, [sb]
    lea rsi, [buf]
    mov edx, SCRAM_CLIENT_MAX
    call sb_init
    mov rsi, r12
    call json_write
    lea r12, [buf]
    mov r13, [sb + SB.len]
    CHECK_BYTES r12, r13, {%2}
%endmacro

FUNC test_json_parse
    push r12
    push r13
    lea rdi, [arena]
    mov esi, 65536
    call arena_init
    CHECK_EQ rax, 0
    ROUND ' { "a" : [ 1 , -2.5e3 , true , false , null ] } ', '{"a":[1,-2.5e3,true,false,null]}'
    ROUND '"\u0041\u00e9\n\/"', {'"A', 0xc3, 0xa9, '\n/"'}

    TEXT rsi, rdx, '{"name":"first","n":{"x":1},"name":"last"}'
    lea rdi, [arena]
    call json_parse
    mov r12, rax
    mov rdi, rax
    TEXT rsi, rdx, "name"
    call json_get
    mov r13, rax
    CHECK_EQ qword [r13 + JSON.type], J_STRING
    mov rax, [r13 + JSON.ptr]
    mov rdx, [r13 + JSON.len]
    mov r13, rdx
    CHECK_BYTES rax, r13, "last"
    mov rdi, r12
    TEXT rsi, rdx, "absent"
    call json_get
    CHECK_EQ rax, 0

    TEXT rsi, rdx, "[1,]"
    lea rdi, [arena]
    call json_parse
    CHECK_EQ rax, -EINVAL
    pop r13
    pop r12
    ret

; the recorded time of each migration must be its folder name, read as UTC
FUNC test_migrations
    push rbx
    push r12
    push r13
    sub rsp, DT_size + 32
    lea rbx, [migrations]
.next:
    lea rax, [migrations_end]
    cmp rbx, rax
    jae .done
    mov rdi, [rbx + 32]
    mov rsi, [rbx + 40]
    call parse_u64
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov rdi, rax
    mov rsi, rsp
    call time_civil
    lea rdi, [sb]
    lea rsi, [rsp + DT_size]
    mov edx, 32
    call sb_init
%macro DIGITS 2
    mov rsi, [rsp + DT.%1]
    mov edx, %2
    call sb_put_pad
%endmacro
    DIGITS year, 4
    DIGITS month, 2
    DIGITS day, 2
    DIGITS hour, 2
    DIGITS min, 2
    DIGITS sec, 2
    mov rdi, [rbx]
    mov esi, 14
    lea rdx, [rsp + DT_size]
    mov ecx, 14
    call mem_eq
    CHECK_EQ eax, 1
    add rbx, 48
    jmp .next
.done:
    add rsp, DT_size + 32
    pop r13
    pop r12
    pop rbx
    ret
