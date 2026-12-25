; Runs every test in the table; exit status 1 if any check failed.

%include "macros.inc"

extern cstr_len, write_all, fmt_u64

%macro TESTS 1-*
  %rep %0
    extern %1
    %rotate 1
  %endrep
    section .rodata
  %rep %0
    name_%1: db %str(%1), 0
    %rotate 1
  %endrep
    align 8
    table:
  %rep %0
    dq %1, name_%1
    %rotate 1
  %endrep
    dq 0, 0
    section .text
%endmacro

TESTS test_mem_eq, test_find_byte, test_parse_u64, test_fmt_u64, test_sbuf, \
      test_arena, test_arena_guard, test_time, test_json_escape, test_env, \
      test_parse_ipv4, test_http_valid, test_http_rejects, test_http_limits, \
      test_http_truncation, test_http_fuzz, test_sha, test_sha_streaming, \
      test_hmac, test_pbkdf2, test_codecs, test_aes_gcm, test_blake2b, \
      test_argon2id, test_password, test_secrets, test_crypto_truncation, \
      test_scram, test_db_url, test_json_parse, test_migrations, \
      test_parse_duration, test_parse_size, test_parse_iso_date, test_trim, \
      test_pct_decode, test_pct_encode, test_plurals, test_html_escape, test_bytes_text, test_crc32, \
      test_x25519, test_p256_ecdh, test_chacha20_poly1305, test_hkdf, test_signatures, test_x509_chains, \
      test_x509_fuzz, test_sigv4, test_hotp, test_base32, test_ed25519, test_cbor, test_qr, test_webauthn

section .rodata
LSTR s_fail, "FAIL "
LSTR s_check, ", check "
LSTR s_newline, 10
LSTR s_passed, "unit tests passed", 10
LSTR s_failed, "unit tests FAILED", 10

section .bss align=8
global check_count
check_count: resq 1
current:  resq 1
failures: resq 1

section .text

; puts(ptr, len)
puts:
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 2
    jmp write_all

%macro SAY 1
    lea rdi, [%1]
    mov esi, %1_len
    call puts
%endmacro

; test_fail(): preserves every register
FUNC test_fail
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    inc qword [failures]
    SAY s_fail
    mov rdi, [current]
    call cstr_len
    mov rsi, rax
    call puts
    SAY s_check
    sub rsp, 32
    mov rdi, rsp
    mov rsi, [check_count]
    call fmt_u64
    mov rsi, rax
    sub rsi, rsp
    mov rdi, rsp
    call puts
    add rsp, 32
    SAY s_newline
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

global _start:function
_start:
    lea rbx, [table]
.next:
    mov rax, [rbx]
    test rax, rax
    jz .done
    mov rcx, [rbx + 8]
    mov [current], rcx
    mov qword [check_count], 0
    push rbx
    call rax
    pop rbx
    add rbx, 16
    jmp .next
.done:
    cmp qword [failures], 0
    jne .failed
    SAY s_passed
    xor edi, edi
    SYSCALL SYS_exit_group
.failed:
    SAY s_failed
    mov edi, 1
    SYSCALL SYS_exit_group
