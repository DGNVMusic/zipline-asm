; Minimal assertions. A failed check reports its test and its number within
; that test (counting from 1, in execution order), and the run carries on.

extern test_fail, check_count, mem_eq

%macro CHECK_EQ 2
    inc qword [check_count]         ; before cmp: inc would clobber the flags
    cmp %1, %2
    je %%ok
    call test_fail
%%ok:
%endmacro

; CHECK_BYTES ptr, len, "expected"      (ptr and len must not use rdi or rsi)
%macro CHECK_BYTES 3
    jmp %%after
%%expected: db %3
%%after:
    mov rsi, %2
    mov rdi, %1
    lea rdx, [%%expected]
    mov ecx, %%after - %%expected
    call mem_eq
    CHECK_EQ eax, 1
%endmacro

; TEXT reg_ptr, reg_len, "literal"
%macro TEXT 3+
    jmp %%after
%%text: db %3
%%after:
    lea %1, [%%text]
    mov %2, %%after - %%text
%endmacro
