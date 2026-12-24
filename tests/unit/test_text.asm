; The JavaScript-compatible helpers of core/text.asm.

%include "macros.inc"
%include "structs.inc"
%include "test.inc"

extern parse_duration, parse_size, parse_iso_date, trim, pct_decode, pct_encode, sb_init

section .rodata
t1: db 49, 100
t1_len equ $ - t1
t2: db 49, 46, 53, 104
t2_len equ $ - t2
t3: db 50, 32, 119, 101, 101, 107, 115
t3_len equ $ - t3
t4: db 49, 48, 48
t4_len equ $ - t4
t5: db 49, 48, 115
t5_len equ $ - t5
t6: db 51, 48, 109, 105, 110
t6_len equ $ - t6
t7: db 49, 121
t7_len equ $ - t7
t8: 
t8_len equ $ - t8
t9: db 45, 49, 100
t9_len equ $ - t9
t10: db 49, 120
t10_len equ $ - t10
t11: db 100
t11_len equ $ - t11
t12: db 49, 46
t12_len equ $ - t12
t13: db 49, 32, 100, 32
t13_len equ $ - t13
t14: db 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 57, 100
t14_len equ $ - t14
t15: db 49, 107, 98
t15_len equ $ - t15
t16: db 49, 46, 53, 77, 66
t16_len equ $ - t16
t17: db 49, 48, 48
t17_len equ $ - t17
t18: db 49, 48, 48, 109, 98
t18_len equ $ - t18
t19: db 49, 98
t19_len equ $ - t19
t20: db 49, 48, 97, 98, 99
t20_len equ $ - t20
t21: db 97, 98, 99
t21_len equ $ - t21
t22: 
t22_len equ $ - t22
t23: db 49, 57, 55, 48, 45, 48, 49, 45, 48, 50
t23_len equ $ - t23
t24: db 50, 48, 50, 54, 45, 49, 50, 45, 50, 52, 84, 49, 52, 58, 48, 53, 58, 48, 57, 90
t24_len equ $ - t24
t25: db 50, 48, 50, 54, 45, 49, 50, 45, 50, 52, 32, 49, 52, 58, 48, 53
t25_len equ $ - t25
t26: db 50, 48, 48, 48, 45, 48, 51, 45, 48, 49, 84, 48, 48, 58, 48, 48, 58, 48, 48, 46, 50, 53, 48, 43, 48, 49, 58, 48, 48
t26_len equ $ - t26
t27: db 50, 48, 48, 48, 45, 48, 51, 45, 48, 49, 84, 48, 48, 58, 48, 48, 45, 48, 49, 51, 48
t27_len equ $ - t27
t28: db 50, 48, 50, 54, 45, 49, 51, 45, 48, 49
t28_len equ $ - t28
t29: db 50, 48, 50, 54, 45, 49, 45, 48, 49
t29_len equ $ - t29
t30: db 50, 48, 50, 54, 45, 48, 49, 45, 48, 49, 84, 50, 53, 58, 48, 48
t30_len equ $ - t30
t31: db 50, 48, 50, 54, 45, 48, 49, 45, 48, 49, 120
t31_len equ $ - t31
t32: db 50, 48, 50, 54, 45, 48, 49, 45, 48, 49, 84, 48, 48, 58, 48, 48, 90, 122
t32_len equ $ - t32
t33: 
t33_len equ $ - t33
t34: db 32, 32, 120, 32, 121, 32, 9, 13, 10
t34_len equ $ - t34
t35: db 120, 32, 121
t35_len equ $ - t35
t36: db 194, 160, 227, 128, 128, 120, 239, 187, 191, 226, 128, 168
t36_len equ $ - t36
t37: db 120
t37_len equ $ - t37
t38: db 32, 32, 32
t38_len equ $ - t38
t39: 
t39_len equ $ - t39
t40: 
t40_len equ $ - t40
t41: 
t41_len equ $ - t41
t42: db 120
t42_len equ $ - t42
t43: db 120
t43_len equ $ - t43
t44: db 226, 128, 139, 120
t44_len equ $ - t44
t45: db 226, 128, 139, 120
t45_len equ $ - t45
t46: db 97, 37, 50, 48, 98, 43, 99
t46_len equ $ - t46
t47: db 97, 32, 98, 43, 99
t47_len equ $ - t47
t48: db 97, 37, 50, 48, 98, 43, 99
t48_len equ $ - t48
t49: db 97, 32, 98, 32, 99
t49_len equ $ - t49
t50: db 37, 99, 51, 37, 65, 57
t50_len equ $ - t50
t51: db 195, 169
t51_len equ $ - t51
t52: db 37, 50, 70, 37, 50, 101, 37, 50, 69
t52_len equ $ - t52
t53: db 47, 46, 46
t53_len equ $ - t53
t54: db 37, 48, 48
t54_len equ $ - t54
t55: db 0
t55_len equ $ - t55
t56: 
t56_len equ $ - t56
t57: 
t57_len equ $ - t57
t58: db 37, 122, 122
t58_len equ $ - t58
t59: db 37, 50
t59_len equ $ - t59
t60: db 37
t60_len equ $ - t60
t61: db 37, 102, 102
t61_len equ $ - t61
t62: db 37, 99, 51
t62_len equ $ - t62
t63: db 255
t63_len equ $ - t63
t64: db 97, 32, 98, 47, 195, 169, 39, 40, 41, 42
t64_len equ $ - t64
t65: db 97, 37, 50, 48, 98, 37, 50, 70, 37, 67, 51, 37, 65, 57, 39, 40, 41, 42
t65_len equ $ - t65
t66: db 65, 90, 97, 122, 48, 57, 45, 95, 46, 33, 126
t66_len equ $ - t66
t67: db 65, 90, 97, 122, 48, 57, 45, 95, 46, 33, 126
t67_len equ $ - t67
t68: db 34, 60, 62, 35, 63, 38, 61, 37, 43
t68_len equ $ - t68
t69: db 37, 50, 50, 37, 51, 67, 37, 51, 69, 37, 50, 51, 37, 51, 70, 37, 50, 54, 37, 51, 68, 37, 50, 53, 37, 50, 66
t69_len equ $ - t69
t70: db 0, 127, 226, 130, 172
t70_len equ $ - t70
t71: db 37, 48, 48, 37, 55, 70, 37, 69, 50, 37, 56, 50, 37, 65, 67
t71_len equ $ - t71

section .bss align=8
buf: resb 256
sb:  resb SB_size

section .text

FUNC test_parse_duration
    ; '1d'
    lea rdi, [t1]
    mov esi, t1_len
    call parse_duration
    mov rcx, 86400000
    CHECK_EQ rax, rcx
    ; '1.5h'
    lea rdi, [t2]
    mov esi, t2_len
    call parse_duration
    mov rcx, 5400000
    CHECK_EQ rax, rcx
    ; '2 weeks'
    lea rdi, [t3]
    mov esi, t3_len
    call parse_duration
    mov rcx, 1209600000
    CHECK_EQ rax, rcx
    ; '100'
    lea rdi, [t4]
    mov esi, t4_len
    call parse_duration
    mov rcx, 100
    CHECK_EQ rax, rcx
    ; '10s'
    lea rdi, [t5]
    mov esi, t5_len
    call parse_duration
    mov rcx, 10000
    CHECK_EQ rax, rcx
    ; '30min'
    lea rdi, [t6]
    mov esi, t6_len
    call parse_duration
    mov rcx, 1800000
    CHECK_EQ rax, rcx
    ; '1y'
    lea rdi, [t7]
    mov esi, t7_len
    call parse_duration
    mov rcx, 31557600000
    CHECK_EQ rax, rcx
    ; ''
    lea rdi, [t8]
    mov esi, t8_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ; '-1d'
    lea rdi, [t9]
    mov esi, t9_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ; '1x'
    lea rdi, [t10]
    mov esi, t10_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ; 'd'
    lea rdi, [t11]
    mov esi, t11_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ; '1.'
    lea rdi, [t12]
    mov esi, t12_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ; '1 d '
    lea rdi, [t13]
    mov esi, t13_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ; '99999999999999999999d'
    lea rdi, [t14]
    mov esi, t14_len
    call parse_duration
    shr rax, 63
    CHECK_EQ rax, 1
    ret

FUNC test_parse_size
    ; '1kb'
    lea rdi, [t15]
    mov esi, t15_len
    call parse_size
    mov rcx, 1024
    CHECK_EQ rax, rcx
    ; '1.5MB'
    lea rdi, [t16]
    mov esi, t16_len
    call parse_size
    mov rcx, 1572864
    CHECK_EQ rax, rcx
    ; '100'
    lea rdi, [t17]
    mov esi, t17_len
    call parse_size
    mov rcx, 100
    CHECK_EQ rax, rcx
    ; '100mb'
    lea rdi, [t18]
    mov esi, t18_len
    call parse_size
    mov rcx, 104857600
    CHECK_EQ rax, rcx
    ; '1b'
    lea rdi, [t19]
    mov esi, t19_len
    call parse_size
    mov rcx, 1
    CHECK_EQ rax, rcx
    ; '10abc'
    lea rdi, [t20]
    mov esi, t20_len
    call parse_size
    mov rcx, 10
    CHECK_EQ rax, rcx
    ; 'abc'
    lea rdi, [t21]
    mov esi, t21_len
    call parse_size
    shr rax, 63
    CHECK_EQ rax, 1
    ; ''
    lea rdi, [t22]
    mov esi, t22_len
    call parse_size
    shr rax, 63
    CHECK_EQ rax, 1
    ret

FUNC test_parse_iso_date
    ; '1970-01-02'
    lea rdi, [t23]
    mov esi, t23_len
    call parse_iso_date
    mov rcx, 86400000
    CHECK_EQ rax, rcx
    ; '2026-12-24T14:05:09Z'
    lea rdi, [t24]
    mov esi, t24_len
    call parse_iso_date
    mov rcx, 1798121109000
    CHECK_EQ rax, rcx
    ; '2026-12-24 14:05'
    lea rdi, [t25]
    mov esi, t25_len
    call parse_iso_date
    mov rcx, 1798121100000
    CHECK_EQ rax, rcx
    ; '2000-03-01T00:00:00.250+01:00'
    lea rdi, [t26]
    mov esi, t26_len
    call parse_iso_date
    mov rcx, 951865200250
    CHECK_EQ rax, rcx
    ; '2000-03-01T00:00-0130'
    lea rdi, [t27]
    mov esi, t27_len
    call parse_iso_date
    mov rcx, 951874200000
    CHECK_EQ rax, rcx
    ; '2026-13-01'
    lea rdi, [t28]
    mov esi, t28_len
    call parse_iso_date
    shr rax, 63
    CHECK_EQ rax, 1
    ; '2026-1-01'
    lea rdi, [t29]
    mov esi, t29_len
    call parse_iso_date
    shr rax, 63
    CHECK_EQ rax, 1
    ; '2026-01-01T25:00'
    lea rdi, [t30]
    mov esi, t30_len
    call parse_iso_date
    shr rax, 63
    CHECK_EQ rax, 1
    ; '2026-01-01x'
    lea rdi, [t31]
    mov esi, t31_len
    call parse_iso_date
    shr rax, 63
    CHECK_EQ rax, 1
    ; '2026-01-01T00:00Zz'
    lea rdi, [t32]
    mov esi, t32_len
    call parse_iso_date
    shr rax, 63
    CHECK_EQ rax, 1
    ; ''
    lea rdi, [t33]
    mov esi, t33_len
    call parse_iso_date
    shr rax, 63
    CHECK_EQ rax, 1
    ret

FUNC test_trim
    ; '  x y \t\r\n'
    lea rdi, [t34]
    mov esi, t34_len
    call trim
    CHECK_EQ rdx, t35_len
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t35]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; '\xa0\u3000x\ufeff\u2028'
    lea rdi, [t36]
    mov esi, t36_len
    call trim
    CHECK_EQ rdx, t37_len
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t37]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; '   '
    lea rdi, [t38]
    mov esi, t38_len
    call trim
    CHECK_EQ rdx, t39_len
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t39]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; ''
    lea rdi, [t40]
    mov esi, t40_len
    call trim
    CHECK_EQ rdx, t41_len
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t41]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; 'x'
    lea rdi, [t42]
    mov esi, t42_len
    call trim
    CHECK_EQ rdx, t43_len
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t43]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; '\u200bx'
    lea rdi, [t44]
    mov esi, t44_len
    call trim
    CHECK_EQ rdx, t45_len
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [t45]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ret

FUNC test_pct_decode
    ; 'a%20b+c' 0
    lea rdi, [buf]
    lea rsi, [t46]
    mov edx, t46_len
    mov ecx, 0
    call pct_decode
    CHECK_EQ rax, t47_len
    lea rdi, [buf]
    mov rsi, rax
    lea rdx, [t47]
    mov rcx, rax
    call mem_eq
    CHECK_EQ eax, 1
    ; 'a%20b+c' 1
    lea rdi, [buf]
    lea rsi, [t48]
    mov edx, t48_len
    mov ecx, 1
    call pct_decode
    CHECK_EQ rax, t49_len
    lea rdi, [buf]
    mov rsi, rax
    lea rdx, [t49]
    mov rcx, rax
    call mem_eq
    CHECK_EQ eax, 1
    ; '%c3%A9' 0
    lea rdi, [buf]
    lea rsi, [t50]
    mov edx, t50_len
    mov ecx, 0
    call pct_decode
    CHECK_EQ rax, t51_len
    lea rdi, [buf]
    mov rsi, rax
    lea rdx, [t51]
    mov rcx, rax
    call mem_eq
    CHECK_EQ eax, 1
    ; '%2F%2e%2E' 0
    lea rdi, [buf]
    lea rsi, [t52]
    mov edx, t52_len
    mov ecx, 0
    call pct_decode
    CHECK_EQ rax, t53_len
    lea rdi, [buf]
    mov rsi, rax
    lea rdx, [t53]
    mov rcx, rax
    call mem_eq
    CHECK_EQ eax, 1
    ; '%00' 0
    lea rdi, [buf]
    lea rsi, [t54]
    mov edx, t54_len
    mov ecx, 0
    call pct_decode
    CHECK_EQ rax, t55_len
    lea rdi, [buf]
    mov rsi, rax
    lea rdx, [t55]
    mov rcx, rax
    call mem_eq
    CHECK_EQ eax, 1
    ; '' 0
    lea rdi, [buf]
    lea rsi, [t56]
    mov edx, t56_len
    mov ecx, 0
    call pct_decode
    CHECK_EQ rax, t57_len
    lea rdi, [buf]
    mov rsi, rax
    lea rdx, [t57]
    mov rcx, rax
    call mem_eq
    CHECK_EQ eax, 1
    ; '%zz' 0
    lea rdi, [buf]
    lea rsi, [t58]
    mov edx, t58_len
    mov ecx, 0
    call pct_decode
    shr rax, 63
    CHECK_EQ rax, 1
    ; '%2' 0
    lea rdi, [buf]
    lea rsi, [t59]
    mov edx, t59_len
    mov ecx, 0
    call pct_decode
    shr rax, 63
    CHECK_EQ rax, 1
    ; '%' 0
    lea rdi, [buf]
    lea rsi, [t60]
    mov edx, t60_len
    mov ecx, 0
    call pct_decode
    shr rax, 63
    CHECK_EQ rax, 1
    ; '%ff' 0
    lea rdi, [buf]
    lea rsi, [t61]
    mov edx, t61_len
    mov ecx, 0
    call pct_decode
    shr rax, 63
    CHECK_EQ rax, 1
    ; '%c3' 0
    lea rdi, [buf]
    lea rsi, [t62]
    mov edx, t62_len
    mov ecx, 0
    call pct_decode
    shr rax, 63
    CHECK_EQ rax, 1
    ; '\udcff' 0
    lea rdi, [buf]
    lea rsi, [t63]
    mov edx, t63_len
    mov ecx, 0
    call pct_decode
    shr rax, 63
    CHECK_EQ rax, 1
    ret

FUNC test_pct_encode
    ; "a b/é'()*"
    lea rdi, [sb]
    lea rsi, [buf]
    mov edx, 256
    call sb_init
    lea rdi, [sb]
    lea rsi, [t64]
    mov edx, t64_len
    call pct_encode
    CHECK_EQ qword [sb + SB.len], t65_len
    lea rdi, [buf]
    mov rsi, [sb + SB.len]
    lea rdx, [t65]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; 'AZaz09-_.!~'
    lea rdi, [sb]
    lea rsi, [buf]
    mov edx, 256
    call sb_init
    lea rdi, [sb]
    lea rsi, [t66]
    mov edx, t66_len
    call pct_encode
    CHECK_EQ qword [sb + SB.len], t67_len
    lea rdi, [buf]
    mov rsi, [sb + SB.len]
    lea rdx, [t67]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; '"<>#?&=%+'
    lea rdi, [sb]
    lea rsi, [buf]
    mov edx, 256
    call sb_init
    lea rdi, [sb]
    lea rsi, [t68]
    mov edx, t68_len
    call pct_encode
    CHECK_EQ qword [sb + SB.len], t69_len
    lea rdi, [buf]
    mov rsi, [sb + SB.len]
    lea rdx, [t69]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ; '\x00\x7f€'
    lea rdi, [sb]
    lea rsi, [buf]
    mov edx, 256
    call sb_init
    lea rdi, [sb]
    lea rsi, [t70]
    mov edx, t70_len
    call pct_encode
    CHECK_EQ qword [sb + SB.len], t71_len
    lea rdi, [buf]
    mov rsi, [sb + SB.len]
    lea rdx, [t71]
    mov rcx, rsi
    call mem_eq
    CHECK_EQ eax, 1
    ret
