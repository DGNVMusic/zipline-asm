; Markdown to HTML, for .md files: what upstream's markdown-to-jsx makes of
; the usual constructs, with raw HTML shown as text. Everything written is
; either a tag this file spells out or escaped text.
;
; Blocks are parsed over an array of line slices; a quote or a list item is the
; same parser run over its lines with the marker taken off.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern sb_put, sb_putc, sb_put_u64, mem_eq, mem_eq_nocase, mem_copy, ralloc
extern hl_block

%define DEPTH_LIMIT  12         ; quotes and lists inside each other
%define INLINE_LIMIT 16         ; emphasis and links inside each other
%define REFS_MAX     512
%define NOTES_MAX    256
%define SLUGS_MAX    512
%define TEXT_LIMIT   2000       ; a link's text or address
%define RUN_MAX      8          ; backticks in a code span's fence

struc LN                        ; one line
    .ptr resq 1
    .len resq 1
endstruc

struc REF                       ; [label]: url "title"
    .label resq 2
    .url   resq 2
    .title resq 2
endstruc

section .rodata
LSTR n_note, "NOTE"
LSTR n_tip, "TIP"
LSTR n_important, "IMPORTANT"
LSTR n_warning, "WARNING"
LSTR n_caution, "CAUTION"
LSTR s_http, "http://"
LSTR s_https, "https://"
LSTR s_ftp, "ftp://"
LSTR s_www, "www."

; named entities that may be passed on as they are
entity_names:
    db "amp;lt;gt;quot;apos;nbsp;copy;reg;trade;mdash;ndash;hellip;lsquo;rsquo;ldquo;rdquo;"
    db "larr;rarr;uarr;darr;harr;lArr;rArr;times;divide;plusmn;minus;deg;micro;middot;bull;"
    db "para;sect;dagger;laquo;raquo;cent;pound;yen;euro;frac12;frac14;frac34;sup2;sup3;"
    db "alpha;beta;gamma;delta;pi;sigma;omega;infin;ne;le;ge;asymp;sum;radic;check;hearts;", 0

section .bss align=8
refs:       resb REFS_MAX * REF_size
ref_count:  resq 1
notes:      resb NOTES_MAX * REF_size    ; label, text
note_count: resq 1
slugs:      resq SLUGS_MAX * 2
slug_count: resq 1
m_depth:    resq 1
i_depth:    resq 1

section .text

%macro OUT 1+
    mov rdi, rbx
    SBL %1
%endmacro

%macro OUTM 2
    mov rdi, rbx
    SBM %1, %2
%endmacro

; ---------------------------------------------------------------- lines ----

; blank(ptr, len) -> eax = 1 when there is nothing but spaces and tabs
blank:
    xor eax, eax
.next:
    test rsi, rsi
    jz .yes
    cmp byte [rdi], ' '
    je .step
    cmp byte [rdi], 9
    jne .no
.step:
    inc rdi
    dec rsi
    jmp .next
.yes:
    mov eax, 1
.no:
    ret

; indent(ptr, len) -> rax = columns of leading space, rdx = the bytes they take
indent:
    xor eax, eax
    xor edx, edx
.next:
    cmp rdx, rsi
    jae .done
    cmp byte [rdi + rdx], ' '
    jne .tab
    inc rax
    inc rdx
    jmp .next
.tab:
    cmp byte [rdi + rdx], 9
    jne .done
    add rax, 4
    and rax, -4
    inc rdx
    jmp .next
.done:
    ret

; outdent(ptr, len, columns) -> rax = the line past that much leading space,
; rdx = what is left of it
outdent:
    xor eax, eax                ; bytes
    xor ecx, ecx                ; columns
.next:
    cmp rcx, rdx
    jae .done
    cmp rax, rsi
    jae .done
    cmp byte [rdi + rax], ' '
    jne .tab
    inc rcx
    inc rax
    jmp .next
.tab:
    cmp byte [rdi + rax], 9
    jne .done
    add rcx, 4
    and rcx, -4
    inc rax
    jmp .next
.done:
    mov rdx, rsi
    sub rdx, rax
    add rax, rdi
    ret

; trim_right(ptr, len) -> rdx = the length without trailing spaces
trim_right:
    mov rdx, rsi
.next:
    test rdx, rdx
    jz .done
    cmp byte [rdi + rdx - 1], ' '
    ja .done
    dec rdx
    jmp .next
.done:
    ret

; ------------------------------------------------------------ the start ----

; md_render(sb, ptr, len)
FUNC md_render
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov qword [ref_count], 0
    mov qword [note_count], 0
    mov qword [slug_count], 0
    mov qword [m_depth], 0
    mov qword [i_depth], 0
    mov qword [in_link], 0
    ; count the lines
    xor ecx, ecx
    mov r14, 1
.count:
    cmp rcx, r13
    jae .counted
    cmp byte [r12 + rcx], 10
    jne .count_on
    inc r14
.count_on:
    inc rcx
    jmp .count
.counted:
    mov rdi, r14
    shl rdi, 4
    call ralloc
    mov r15, rax                ; the lines
    xor r14d, r14d
    xor ecx, ecx                ; offset
.split:
    cmp rcx, r13
    jae .split_done
    mov rdx, rcx
.to_newline:
    cmp rdx, r13
    jae .line
    cmp byte [r12 + rdx], 10
    je .line
    inc rdx
    jmp .to_newline
.line:
    mov rax, r14
    shl rax, 4
    lea rsi, [r12 + rcx]
    mov [r15 + rax + LN.ptr], rsi
    mov rsi, rdx
    sub rsi, rcx
    ; a carriage return is not part of the line
    test rsi, rsi
    jz .stored
    cmp byte [r12 + rdx - 1], 13
    jne .stored
    dec rsi
.stored:
    mov [r15 + rax + LN.len], rsi
    inc r14
    lea rcx, [rdx + 1]
    jmp .split
.split_done:
    mov rdi, r15
    mov rsi, r14
    call definitions
    mov rdi, r15
    mov rsi, r14
    xor edx, edx
    call blocks
    call footnotes
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; definitions(lines, count): take out "[label]: url" and "[^note]: text" lines
definitions:
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 16
    mov r12, rdi
    mov r13, rsi
    xor r14d, r14d              ; line
    xor ebp, ebp                ; the character of an open fence
.next:
    cmp r14, r13
    jae .out
    mov rax, r14
    shl rax, 4
    mov r15, rax
    mov rdi, [r12 + rax + LN.ptr]
    mov rsi, [r12 + rax + LN.len]
    mov [rsp], rdi
    mov [rsp + 8], rsi
    call indent
    cmp rax, 3
    ja .step
    mov rdi, [rsp]
    add rdi, rdx
    mov rsi, [rsp + 8]
    sub rsi, rdx
    cmp rsi, 3
    jb .step
    mov al, [rdi]
    cmp al, '`'
    je .fence
    cmp al, '~'
    je .fence
    test ebp, ebp
    jnz .step
    cmp al, '['
    jne .step
    ; the label
    mov rcx, 1
.label:
    cmp rcx, rsi
    jae .step
    cmp byte [rdi + rcx], ']'
    je .labelled
    inc rcx
    cmp rcx, 200
    jb .label
    jmp .step
.labelled:
    cmp rcx, 1
    je .step
    lea rax, [rcx + 1]
    cmp rax, rsi
    jae .step
    cmp byte [rdi + rcx + 1], ':'
    jne .step
    lea r8, [rdi + 1]           ; label
    lea r9, [rcx - 1]
    lea r10, [rdi + rcx + 2]    ; the rest
    mov r11, rsi
    sub r11, rcx
    sub r11, 2
.lead:
    test r11, r11
    jz .step
    cmp byte [r10], ' '
    ja .body
    inc r10
    dec r11
    jmp .lead
.body:
    cmp byte [r8], '^'
    je .note
    cmp qword [ref_count], REFS_MAX
    jae .step
    mov rax, [ref_count]
    imul rax, rax, REF_size
    lea rdx, [refs]
    add rax, rdx
    mov [rax + REF.label], r8
    mov [rax + REF.label + 8], r9
    ; url, then an optional quoted title
    xor ecx, ecx
.url:
    cmp rcx, r11
    jae .url_end
    cmp byte [r10 + rcx], ' '
    jbe .url_end
    inc rcx
    jmp .url
.url_end:
    mov rdx, r10
    mov rdi, rcx
    cmp rdi, 2
    jb .url_set
    cmp byte [r10], '<'
    jne .url_set
    cmp byte [r10 + rcx - 1], '>'
    jne .url_set
    inc rdx
    sub rdi, 2
.url_set:
    mov [rax + REF.url], rdx
    mov [rax + REF.url + 8], rdi
    mov qword [rax + REF.title + 8], 0
.gap:
    cmp rcx, r11
    jae .stored
    cmp byte [r10 + rcx], ' '
    ja .title
    inc rcx
    jmp .gap
.title:
    mov dl, [r10 + rcx]
    cmp dl, '"'
    je .quoted
    cmp dl, "'"
    jne .step                   ; not a definition after all
.quoted:
    cmp byte [r10 + r11 - 1], dl
    jne .step
    mov rdx, r11
    sub rdx, rcx
    cmp rdx, 2
    jb .stored
    sub rdx, 2
    mov [rax + REF.title + 8], rdx
    lea rdx, [r10 + rcx + 1]
    mov [rax + REF.title], rdx
.stored:
    inc qword [ref_count]
    jmp .take
.note:
    cmp r9, 1
    jbe .step
    cmp qword [note_count], NOTES_MAX
    jae .step
    mov rax, [note_count]
    imul rax, rax, REF_size
    lea rdx, [notes]
    add rax, rdx
    inc r8
    dec r9
    mov [rax + REF.label], r8
    mov [rax + REF.label + 8], r9
    mov [rax + REF.url], r10
    mov [rax + REF.url + 8], r11
    inc qword [note_count]
.take:
    mov qword [r12 + r15 + LN.len], 0
    jmp .step
.fence:
    cmp rsi, 3
    jb .step
    cmp byte [rdi + 1], al
    jne .step
    cmp byte [rdi + 2], al
    jne .step
    test ebp, ebp
    jnz .closing
    movzx ebp, al
    jmp .step
.closing:
    movzx eax, al
    cmp eax, ebp
    jne .step
    xor ebp, ebp
.step:
    inc r14
    jmp .next
.out:
    add rsp, 16
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; footnotes(): what was defined, after everything else
footnotes:
    push r12
    push r13
    sub rsp, 8
    cmp qword [note_count], 0
    je .out
    OUT "<footer>"
    xor r12d, r12d
.next:
    cmp r12, [note_count]
    jae .end
    imul r13, r12, REF_size
    lea rax, [notes]
    add r13, rax
    OUT `<div id="`
    mov rsi, [r13 + REF.label]
    mov rdx, [r13 + REF.label + 8]
    call escape
    OUT `">`
    mov rsi, [r13 + REF.label]
    mov rdx, [r13 + REF.label + 8]
    call escape
    OUT ": "
    mov rdi, [r13 + REF.url]
    mov rsi, [r13 + REF.url + 8]
    call inline
    OUT "</div>"
    inc r12
    jmp .next
.end:
    OUT "</footer>"
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; --------------------------------------------------------------- blocks ----

; fence_of(ptr, len) -> rax = how long the ``` or ~~~ at the start is | 0
fence_of:
    xor eax, eax
    cmp rsi, 3
    jb .out
    mov cl, [rdi]
    cmp cl, '`'
    je .run
    cmp cl, '~'
    jne .out
.run:
    cmp rax, rsi
    jae .counted
    cmp [rdi + rax], cl
    jne .counted
    inc rax
    jmp .run
.counted:
    cmp rax, 3
    jae .out
    xor eax, eax
.out:
    ret

; heading_level(ptr, len) -> rax = 1..6 for "# text" | 0
heading_level:
    xor eax, eax
.run:
    cmp rax, rsi
    jae .counted
    cmp byte [rdi + rax], '#'
    jne .counted
    inc rax
    jmp .run
.counted:
    test rax, rax
    jz .out
    cmp rax, 6
    ja .no
    cmp rax, rsi
    je .out
    cmp byte [rdi + rax], ' '
    je .out
    cmp byte [rdi + rax], 9
    je .out
.no:
    xor eax, eax
.out:
    ret

; is_rule(ptr, len) -> eax = 1 for three or more "-", "*" or "_", spaces between
is_rule:
    xor eax, eax
    test rsi, rsi
    jz .out
    mov cl, [rdi]
    cmp cl, '-'
    je .count
    cmp cl, '*'
    je .count
    cmp cl, '_'
    jne .out
.count:
    xor edx, edx
.next:
    test rsi, rsi
    jz .done
    cmp byte [rdi], cl
    jne .space
    inc edx
    jmp .step
.space:
    cmp byte [rdi], ' '
    je .step
    cmp byte [rdi], 9
    jne .out
.step:
    inc rdi
    dec rsi
    jmp .next
.done:
    cmp edx, 3
    setae al
.out:
    ret

; marker(ptr, len) -> rax = the bytes of a list marker and the space after it
; | 0, rdx = the number of an ordered one | -1 for a bullet, rcx = the bullet
; character or the delimiter after the number
marker:
    xor eax, eax
    test rsi, rsi
    jz .out
    mov cl, [rdi]
    mov rdx, -1
    cmp cl, '-'
    je .bullet
    cmp cl, '*'
    je .bullet
    cmp cl, '+'
    je .bullet
    xor edx, edx
    xor r8d, r8d
.digit:
    cmp r8, rsi
    jae .none
    movzx ecx, byte [rdi + r8]
    sub ecx, '0'
    cmp ecx, 9
    ja .delimiter
    imul rdx, rdx, 10
    add rdx, rcx
    inc r8
    cmp r8, 9
    jbe .digit
    jmp .none
.delimiter:
    test r8, r8
    jz .none
    mov cl, [rdi + r8]
    cmp cl, '.'
    je .after
    cmp cl, ')'
    jne .none
    jmp .after
.bullet:
    xor r8d, r8d
.after:
    inc r8                      ; past the marker
    cmp r8, rsi
    je .yes
    cmp byte [rdi + r8], ' '
    je .spaces
    cmp byte [rdi + r8], 9
    jne .none
.spaces:
    ; up to four spaces belong to the marker
    mov r9, r8
.space:
    cmp r9, rsi
    jae .yes_at
    cmp byte [rdi + r9], ' '
    ja .yes_at
    inc r9
    mov rax, r9
    sub rax, r8
    cmp rax, 4
    jbe .space
    lea r9, [r8 + 1]
.yes_at:
    mov r8, r9
.yes:
    mov rax, r8
    movzx ecx, cl
.out:
    ret
.none:
    xor eax, eax
    ret

; delimiter_row(ptr, len) -> eax = the columns of a table's "|---|:-:|" | 0
delimiter_row:
    xor eax, eax                ; columns
    xor ecx, ecx                ; cursor
    xor r8d, r8d                ; dashes in this cell
    xor r9d, r9d                ; pipes
.next:
    cmp rcx, rsi
    jae .end
    mov dl, [rdi + rcx]
    inc rcx
    cmp dl, ' '
    je .next
    cmp dl, 9
    je .next
    cmp dl, ':'
    je .next
    cmp dl, '-'
    jne .pipe
    inc r8d
    jmp .next
.pipe:
    cmp dl, '|'
    jne .no
    inc r9d
    test r8d, r8d
    jz .empty
    inc eax
    xor r8d, r8d
    jmp .next
.empty:
    cmp r9d, 1                  ; only the leading one
    jne .no
    jmp .next
.end:
    test r8d, r8d
    jz .last
    inc eax
.last:
    test r9d, r9d
    jz .no
    ret
.no:
    xor eax, eax
    ret

; interrupts(ptr, len) -> eax = 1 when the line ends a paragraph before it
interrupts:
    push r12
    push r13
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    call indent
    cmp rax, 3
    ja .no
    add r12, rdx
    sub r13, rdx
    test r13, r13
    jz .yes
    cmp byte [r12], '>'
    je .yes
    mov rdi, r12
    mov rsi, r13
    call fence_of
    test rax, rax
    jnz .yes
    mov rdi, r12
    mov rsi, r13
    call heading_level
    test rax, rax
    jnz .yes
    mov rdi, r12
    mov rsi, r13
    call is_rule
    test eax, eax
    jnz .yes
    mov rdi, r12
    mov rsi, r13
    call marker
    test rax, rax
    jz .no
    cmp rax, r13
    jae .no                     ; an empty item does not interrupt
    cmp rdx, -1
    je .yes
    cmp rdx, 1
    je .yes
.no:
    xor eax, eax
    jmp .out
.yes:
    mov eax, 1
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; LINE reg: the line at index reg of the array in r12, into rdi and rsi
%macro LINE 1
    mov rax, %1
    shl rax, 4
    mov rdi, [r12 + rax + LN.ptr]
    mov rsi, [r12 + rax + LN.len]
%endmacro

; blocks(lines, count, tight): tight: paragraphs stand without <p>
blocks:
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 64
%define B_TIGHT [rsp]
%define B_PTR   [rsp + 8]       ; the line without its indent
%define B_LEN   [rsp + 16]
%define B_IND   [rsp + 24]
%define B_A     [rsp + 32]
%define B_B     [rsp + 40]
%define B_C     [rsp + 48]
    mov r12, rdi
    mov r13, rsi
    mov B_TIGHT, rdx
    inc qword [m_depth]
    xor r14d, r14d              ; line
.next:
    cmp r14, r13
    jae .done
    LINE r14
    call blank
    test eax, eax
    jnz .step
    LINE r14
    call indent
    mov B_IND, rax
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    mov B_PTR, rdi
    mov B_LEN, rsi
    cmp qword B_IND, 4
    jae .indented
    call fence_of
    test rax, rax
    jnz .fenced
    mov rdi, B_PTR
    mov rsi, B_LEN
    call heading_level
    test rax, rax
    jnz .heading
    mov rdi, B_PTR
    mov rsi, B_LEN
    call is_rule
    test eax, eax
    jnz .rule
    mov rax, B_PTR
    cmp byte [rax], '>'
    jne .not_quote
    cmp qword [m_depth], DEPTH_LIMIT
    jb .quote
    jmp .paragraph
.not_quote:
    mov rdi, B_PTR
    mov rsi, B_LEN
    call marker
    test rax, rax
    jz .not_list
    cmp qword [m_depth], DEPTH_LIMIT
    jb .list
    jmp .paragraph
.not_list:
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .paragraph
    mov rdi, B_PTR
    mov rsi, B_LEN
    mov dl, '|'
    xor eax, eax
.find_pipe:
    cmp rax, rsi
    jae .paragraph
    cmp [rdi + rax], dl
    je .maybe_table
    inc rax
    jmp .find_pipe
.maybe_table:
    lea rcx, [r14 + 1]
    LINE rcx
    call delimiter_row
    test eax, eax
    jnz .table
    jmp .paragraph

.step:
    inc r14
    jmp .next

; ---- indented code
.indented:
    mov r15, r14                ; first line
    mov rbp, r14                ; past the last line with text
.indented_more:
    cmp r14, r13
    jae .indented_end
    LINE r14
    call blank
    test eax, eax
    jnz .indented_blank
    LINE r14
    call indent
    cmp rax, 4
    jb .indented_end
    inc r14
    mov rbp, r14
    jmp .indented_more
.indented_blank:
    inc r14
    jmp .indented_more
.indented_end:
    mov rdi, r15
    mov rsi, rbp
    mov edx, 4
    call join                   ; rax, rdx
    mov rsi, rax
    xor r8d, r8d
    mov rdi, rbx
    xor ecx, ecx
    call hl_block
    jmp .next

; ---- fenced code
.fenced:
    mov B_A, rax                ; the fence's length
    mov rcx, B_PTR
    movzx ecx, byte [rcx]
    mov B_B, rcx                ; its character
    ; the language is the first word after it
    mov rsi, B_PTR
    add rsi, rax
    mov rdx, B_LEN
    sub rdx, rax
.info_lead:
    test rdx, rdx
    jz .info
    cmp byte [rsi], ' '
    ja .info
    inc rsi
    dec rdx
    jmp .info_lead
.info:
    xor ecx, ecx
.word:
    cmp rcx, rdx
    jae .worded
    cmp byte [rsi + rcx], ' '
    jbe .worded
    inc rcx
    jmp .word
.worded:
    mov B_C, rsi
    mov rbp, rcx                ; the language's length
    inc r14
    mov r15, r14
.fenced_more:
    cmp r14, r13
    jae .fenced_end
    LINE r14
    call indent
    cmp rax, 3
    ja .fenced_line
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    cmp rsi, B_A
    jb .fenced_line
    mov rcx, B_B
    cmp [rdi], cl
    jne .fenced_line
    call fence_of
    cmp rax, B_A
    jb .fenced_line
    cmp rax, rsi
    jne .rest_blank
    jmp .closed
.rest_blank:
    add rdi, rax
    sub rsi, rax
    call blank
    test eax, eax
    jz .fenced_line
.closed:
    mov rdi, r15
    mov rsi, r14
    inc r14
    jmp .fenced_out
.fenced_line:
    inc r14
    jmp .fenced_more
.fenced_end:
    mov rdi, r15
    mov rsi, r14
.fenced_out:
    mov rdx, B_IND
    call join
    mov rsi, rax
    mov rcx, B_C
    mov r8, rbp
    mov rdi, rbx
    call hl_block
    jmp .next

; ---- # heading
.heading:
    mov B_A, rax                ; level
    mov rdi, B_PTR
    add rdi, rax
    mov rsi, B_LEN
    sub rsi, rax
    call trim_right
    ; closing hashes, after a space
    mov rcx, rdx
.hashes:
    test rcx, rcx
    jz .hashes_done
    cmp byte [rdi + rcx - 1], '#'
    jne .hashes_done
    dec rcx
    jmp .hashes
.hashes_done:
    test rcx, rcx
    jz .all_hashes
    cmp byte [rdi + rcx - 1], ' '
    ja .keep
.all_hashes:
    mov rdx, rcx
.keep:
    mov rsi, rdx
    call trim_right
    mov rsi, rdx
.heading_lead:
    test rsi, rsi
    jz .heading_out
    cmp byte [rdi], ' '
    ja .heading_out
    inc rdi
    dec rsi
    jmp .heading_lead
.heading_out:
    mov rdx, B_A
    call heading
    inc r14
    jmp .next

.rule:
    OUT "<hr/>"
    inc r14
    jmp .next

; ---- paragraphs, and setext headings
.paragraph:
    mov r15, r14
    inc r14
.paragraph_more:
    cmp r14, r13
    jae .paragraph_end
    LINE r14
    call blank
    test eax, eax
    jnz .paragraph_end
    ; "===" or "---" under it makes a heading
    LINE r14
    call indent
    cmp rax, 3
    ja .no_setext
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    call trim_right
    mov cl, [rdi]
    cmp cl, '='
    je .underline
    cmp cl, '-'
    jne .no_setext
.underline:
    xor eax, eax
.under:
    cmp rax, rdx
    jae .setext
    cmp [rdi + rax], cl
    jne .no_setext
    inc rax
    jmp .under
.setext:
    mov eax, 2
    mov edx, 1
    cmp cl, '='
    cmove eax, edx
    mov B_A, rax
    mov rdi, r15
    mov rsi, r14
    mov edx, 1000
    call join
    mov rdi, rax
    mov rsi, rdx
    call trim_right
    mov rsi, rdx
    mov rdx, B_A
    call heading
    inc r14
    jmp .next
.no_setext:
    LINE r14
    call interrupts
    test eax, eax
    jnz .paragraph_end
    inc r14
    jmp .paragraph_more
.paragraph_end:
    mov rdi, r15
    mov rsi, r14
    mov edx, 1000               ; all leading space goes
    call join
    mov rdi, rax
    mov rsi, rdx
    call trim_right
    mov B_A, rdi
    mov B_B, rdx
    cmp qword B_TIGHT, 0
    jne .bare
    OUT "<p>"
    mov rdi, B_A
    mov rsi, B_B
    call inline
    OUT "</p>"
    jmp .next
.bare:
    mov rdi, B_A
    mov rsi, B_B
    call inline
    jmp .next

; ---- quotes
.quote:
    mov rdi, r13
    sub rdi, r14
    shl rdi, 4
    call ralloc
    mov r15, rax                ; its lines
    xor ebp, ebp                ; how many
    mov qword B_A, 0            ; 1: the last one can go on
.quote_more:
    cmp r14, r13
    jae .quote_end
    LINE r14
    call blank
    test eax, eax
    jnz .quote_end
    LINE r14
    call indent
    cmp rax, 3
    ja .lazy
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    cmp byte [rdi], '>'
    jne .lazy
    inc rdi
    dec rsi
    test rsi, rsi
    jz .quoted
    cmp byte [rdi], ' '
    jne .quoted
    inc rdi
    dec rsi
.quoted:
    mov rax, rbp
    shl rax, 4
    mov [r15 + rax + LN.ptr], rdi
    mov [r15 + rax + LN.len], rsi
    inc rbp
    call blank
    xor eax, 1
    mov B_A, rax
    inc r14
    jmp .quote_more
.lazy:
    cmp qword B_A, 0
    je .quote_end
    LINE r14
    call interrupts
    test eax, eax
    jnz .quote_end
    LINE r14
    mov rax, rbp
    shl rax, 4
    mov [r15 + rax + LN.ptr], rdi
    mov [r15 + rax + LN.len], rsi
    inc rbp
    inc r14
    jmp .quote_more
.quote_end:
    mov rdi, r15
    mov rsi, rbp
    call quote
    jmp .next

; ---- tables
.table:
    mov B_A, rax                ; columns
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, rax
    call table                  ; rax = the line after it
    mov r14, rax
    jmp .next

; ---- lists
.list:
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    call list                   ; rax = the line after it
    mov r14, rax
    jmp .next

.done:
    dec qword [m_depth]
    add rsp, 64
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

; join(first, past, columns) -> rax = the lines of the array in r12 with that
; much indent taken off, one string with newlines between, rdx = its length.
; 1000 columns take all of it.
join:
    push r14
    push r15
    push rbp
    push rbx
    sub rsp, 24
    mov r14, rdi
    mov r15, rsi
    mov [rsp], rdx
    ; how much room
    xor edi, edi
    mov rcx, r14
.size:
    cmp rcx, r15
    jae .sized
    mov rax, rcx
    shl rax, 4
    add rdi, [r12 + rax + LN.len]
    inc rdi
    inc rcx
    jmp .size
.sized:
    add rdi, 8
    call ralloc
    mov rbp, rax
    mov rbx, rax                ; where the next byte goes
.line:
    cmp r14, r15
    jae .done
    LINE r14
    mov rdx, [rsp]
    call outdent
    mov rsi, rax
    mov rdi, rbx
    call mem_copy
    mov rbx, rax
    mov byte [rbx], 10
    inc rbx
    inc r14
    jmp .line
.done:
    mov rax, rbp
    mov rdx, rbx
    sub rdx, rbp
    test rdx, rdx
    jz .out
    dec rdx                     ; no newline at the end
.out:
    add rsp, 24
    pop rbx
    pop rbp
    pop r15
    pop r14
    ret

; heading(ptr, len, level): <hN id="slug">
heading:
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 16
    mov [rsp], rdi              ; the text
    mov [rsp + 8], rsi
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    OUT "<h"
    lea esi, [r14 + '0']
    mov rdi, rbx
    call sb_putc
    ; the slug: letters and digits in lower case, runs of space as "-"
    lea rdi, [r13 + 32]
    call ralloc
    mov r15, rax
    xor ecx, ecx
    xor ebp, ebp                ; its length
.slug:
    cmp rcx, r13
    jae .slugged
    movzx eax, byte [r12 + rcx]
    inc rcx
    cmp al, 0x80
    jae .put                    ; other letters stay
    cmp al, ' '
    je .dash
    cmp al, 10
    je .dash
    cmp al, '-'
    je .put
    mov edx, eax
    sub edx, '0'
    cmp edx, 9
    jbe .put
    or eax, 32
    mov edx, eax
    sub edx, 'a'
    cmp edx, 25
    ja .slug
    jmp .put
.dash:
    mov al, '-'
.put:
    mov [r15 + rbp], al
    inc rbp
    jmp .slug
.slugged:
    test rbp, rbp
    jz .open
    ; one seen before gets a number
    xor r12d, r12d              ; which slug
    xor r13d, r13d              ; how often
.seen:
    cmp r12, [slug_count]
    jae .counted
    mov rax, r12
    shl rax, 4
    lea rdx, [slugs]
    mov rdi, [rdx + rax]
    mov rsi, [rdx + rax + 8]
    mov rdx, r15
    mov rcx, rbp
    call mem_eq
    add r13, rax
    inc r12
    jmp .seen
.counted:
    mov rax, [slug_count]
    cmp rax, SLUGS_MAX
    jae .id
    inc qword [slug_count]
    shl rax, 4
    lea rdx, [slugs]
    mov [rdx + rax], r15
    mov [rdx + rax + 8], rbp
.id:
    OUT ` id="`
    mov rsi, r15
    mov rdx, rbp
    call escape
    test r13, r13
    jz .quote
    OUT "-"
    mov rsi, r13
    mov rdi, rbx
    call sb_put_u64
.quote:
    OUT `"`
.open:
    OUT ">"
    mov rdi, [rsp]
    mov rsi, [rsp + 8]
    call inline
    OUT "</h"
    lea esi, [r14 + '0']
    mov rdi, rbx
    call sb_putc
    OUT ">"
    add rsp, 16
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; quote(lines, count): <blockquote>, or an alert when it opens with "[!NOTE]"
quote:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    test r13, r13
    jz .plain
    LINE 0
    call trim_right
    cmp rdx, 4
    jb .plain
    cmp word [rdi], "[!"
    jne .plain
    cmp byte [rdi + rdx - 1], ']'
    jne .plain
    add rdi, 2
    sub rdx, 3
    mov r14, rdx                ; the name's length
    lea rax, [alerts]
.name:
    cmp qword [rax], 0
    je .plain
    push rax
    push rdi
    mov rsi, r14
    mov rdx, [rax]
    mov rcx, [rax + 8]
    call mem_eq_nocase
    mov ecx, eax
    pop rdi
    pop rax
    test ecx, ecx
    jnz .alert
    add rax, 32
    jmp .name
.alert:
    mov r14, rax
    OUT `<blockquote class="markdown-alert-`
    OUTM [r14 + 16], [r14 + 24]
    OUT `"><header>`
    OUTM [r14], [r14 + 8]
    OUT "</header>"
    lea rdi, [r12 + LN_size]
    lea rsi, [r13 - 1]
    jmp .body
.plain:
    OUT "<blockquote>"
    mov rdi, r12
    mov rsi, r13
.body:
    xor edx, edx
    call blocks
    OUT "</blockquote>"
    pop r14
    pop r13
    pop r12
    ret

; next_cell(cursor, end) -> rax = the cell without its spaces, rdx = its
; length, rcx = where the next one starts
next_cell:
    mov r8, rdi                 ; cursor
.lead:
    cmp r8, rsi
    jae .empty
    cmp byte [r8], ' '
    ja .start
    inc r8
    jmp .lead
.start:
    mov rax, r8
.next:
    cmp r8, rsi
    jae .end
    mov cl, [r8]
    cmp cl, '|'
    je .end
    cmp cl, '\'
    jne .code
    add r8, 2
    jmp .next
.code:
    inc r8
    cmp cl, '`'
    jne .next
    ; a "|" inside code does not split
    mov r9, r8
.closing:
    cmp r9, rsi
    jae .next
    cmp byte [r9], '`'
    je .closed
    inc r9
    jmp .closing
.closed:
    lea r8, [r9 + 1]
    jmp .next
.empty:
    mov rax, r8
.end:
    cmp r8, rsi
    cmova r8, rsi
    mov rdx, r8
    sub rdx, rax
.trim:
    test rdx, rdx
    jz .trimmed
    cmp byte [rax + rdx - 1], ' '
    ja .trimmed
    dec rdx
    jmp .trim
.trimmed:
    lea rcx, [r8 + 1]
    ret

; row_of(line's ptr, len) -> rax = the start of its first cell, rsi = its end
row_of:
    call trim_right
    lea rsi, [rdi + rdx]
.lead:
    cmp rdi, rsi
    jae .out
    cmp byte [rdi], ' '
    ja .pipe
    inc rdi
    jmp .lead
.pipe:
    cmp byte [rdi], '|'
    jne .trailing
    inc rdi
.trailing:
    cmp rdi, rsi
    jae .out
    cmp byte [rsi - 1], '|'
    jne .out
    cmp byte [rsi - 2], '\'
    je .out
    dec rsi
.out:
    mov rax, rdi
    ret

%define COLUMNS_MAX 64

; table(lines, count, line, columns) -> rax = the line after the table
table:
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, COLUMNS_MAX + 16
%define TB_CURSOR [rsp + COLUMNS_MAX]
%define TB_END    [rsp + COLUMNS_MAX + 8]
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    cmp r15, COLUMNS_MAX
    jbe .columns
    mov r15d, COLUMNS_MAX
.columns:
    ; how each column is aligned: 1 left, 2 right, 3 centre
    lea rax, [r14 + 1]
    LINE rax
    call row_of
    mov TB_CURSOR, rax
    mov TB_END, rsi
    xor ebp, ebp
.align:
    cmp rbp, r15
    jae .head
    mov rdi, TB_CURSOR
    mov rsi, TB_END
    call next_cell
    mov TB_CURSOR, rcx
    xor ecx, ecx
    test rdx, rdx
    jz .aligned
    cmp byte [rax], ':'
    sete cl
    cmp byte [rax + rdx - 1], ':'
    jne .aligned
    or cl, 2
.aligned:
    mov [rsp + rbp], cl
    inc rbp
    jmp .align
.head:
    OUT "<table><thead><tr>"
    LINE r14
    call row_of
    mov TB_CURSOR, rax
    mov TB_END, rsi
    xor ebp, ebp
.head_cell:
    cmp rbp, r15
    jae .head_done
    OUT "<th"
    call .style
    mov rdi, TB_CURSOR
    mov rsi, TB_END
    call next_cell
    mov TB_CURSOR, rcx
    mov rdi, rax
    mov rsi, rdx
    call inline
    OUT "</th>"
    inc rbp
    jmp .head_cell
.head_done:
    OUT "</tr></thead><tbody>"
    add r14, 2
.row:
    cmp r14, r13
    jae .done
    LINE r14
    call blank
    test eax, eax
    jnz .done
    LINE r14
    xor ecx, ecx
.piped:
    cmp rcx, rsi
    jae .done
    cmp byte [rdi + rcx], '|'
    je .is_row
    inc rcx
    jmp .piped
.is_row:
    call row_of
    mov TB_CURSOR, rax
    mov TB_END, rsi
    OUT "<tr>"
    xor ebp, ebp
.cell:
    cmp rbp, r15
    jae .row_done
    OUT "<td"
    call .style
    mov rdi, TB_CURSOR
    mov rsi, TB_END
    call next_cell
    mov TB_CURSOR, rcx
    mov rdi, rax
    mov rsi, rdx
    call inline
    OUT "</td>"
    inc rbp
    jmp .cell
.row_done:
    OUT "</tr>"
    inc r14
    jmp .row
.done:
    OUT "</tbody></table>"
    mov rax, r14
    add rsp, COLUMNS_MAX + 16
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    ret
; (called: the alignments are 8 bytes further down)
.style:
    mov al, [rsp + 8 + rbp]
    test al, al
    jz .unstyled
    cmp al, 1
    je .left
    cmp al, 2
    je .right
    OUT ` style="text-align:center">`
    ret
.left:
    OUT ` style="text-align:left">`
    ret
.right:
    OUT ` style="text-align:right">`
    ret
.unstyled:
    OUT ">"
    ret

; list(lines, count, at) -> rax = the line after the list
list:
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 112
%define L_COUNT   [rsp]         ; lines in the array
%define L_AT      [rsp + 8]
%define L_LINES   [rsp + 16]    ; the items' lines, markers taken off
%define L_USED    [rsp + 24]
%define L_ITEMS   [rsp + 32]    ; where each item starts in them
%define L_ITEM_N  [rsp + 40]
%define L_ORDERED [rsp + 48]
%define L_START   [rsp + 56]
%define L_BASE    [rsp + 64]    ; the first marker's indent
%define L_CONTENT [rsp + 72]    ; the column an item's text starts at
%define L_BLANKS  [rsp + 80]
%define L_LOOSE   [rsp + 88]
%define L_END     [rsp + 96]    ; past the last line with text
    mov r12, rdi
    mov L_COUNT, rsi
    mov L_AT, rdx
    mov rdi, rsi
    sub rdi, rdx
    mov r15, rdi
    shl rdi, 4
    add rdi, 16
    call ralloc
    mov L_LINES, rax
    lea rdi, [r15 * 8 + 16]
    call ralloc
    mov L_ITEMS, rax
    mov qword L_USED, 0
    mov qword L_ITEM_N, 0
    mov qword L_LOOSE, 0
    mov qword L_BLANKS, 0
    mov r14, L_AT
    LINE r14
    call indent
    mov L_BASE, rax
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    call marker
    xor ecx, ecx
    cmp rdx, -1
    setne cl
    mov L_ORDERED, rcx
    mov L_START, rdx

.item:
    ; a marker at line r14
    LINE r14
    call indent
    mov r15, rax                ; its indent
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    mov r13, rdi
    mov rbp, rsi
    call marker
    add r15, rax
    mov L_CONTENT, r15
    add r13, rax
    sub rbp, rax
    mov rax, L_ITEM_N
    mov rcx, L_ITEMS
    mov rdx, L_USED
    mov [rcx + rax * 8], rdx
    inc qword L_ITEM_N
    mov rdi, r13
    mov rsi, rbp
    call .append
    inc r14
    mov L_END, r14
    mov qword L_BLANKS, 0

.follow:
    cmp r14, L_COUNT
    jae .items_done
    LINE r14
    call blank
    test eax, eax
    jz .text
    inc qword L_BLANKS
    inc r14
    jmp .follow
.text:
    LINE r14
    call indent
    mov r15, rax
    LINE r14
    add rdi, rdx
    sub rsi, rdx
    mov r13, rdi
    mov rbp, rsi
    call marker
    mov rcx, rax                ; 0: not a marker
    cmp r15, L_CONTENT
    jae .inside
    test rcx, rcx
    jz .not_marker
    ; a marker indented two or more past the list's is a list inside the item
    mov rax, L_BASE
    add rax, 2
    cmp r15, rax
    jae .inside
    mov rdi, r13
    mov rsi, rbp
    call is_rule
    test eax, eax
    jnz .items_done
    mov rdi, r13
    mov rsi, rbp
    call marker
    xor ecx, ecx
    cmp rdx, -1
    setne cl
    cmp rcx, L_ORDERED
    jne .items_done
    cmp qword L_BLANKS, 0
    je .item
    mov qword L_LOOSE, 1
    jmp .item
.not_marker:
    ; a paragraph going on without its indent
    cmp qword L_BLANKS, 0
    jne .items_done
    LINE r14
    call interrupts
    test eax, eax
    jnz .items_done
    mov rdi, r13
    mov rsi, rbp
    call .append
    inc r14
    mov L_END, r14
    jmp .follow
.inside:
    ; blank lines inside an item belong to it
    cmp qword L_BLANKS, 0
    je .keep
    ; unless they are inside a list inside it, they part its paragraphs
    test rcx, rcx
    jnz .blanks
    cmp r15, L_CONTENT
    ja .blanks
    mov qword L_LOOSE, 1
.blanks:
    xor edi, edi
    xor esi, esi
    call .append
    dec qword L_BLANKS
    jnz .blanks
.keep:
    LINE r14
    mov rdx, L_CONTENT
    call outdent
    mov rdi, rax
    mov rsi, rdx
    call .append
    inc r14
    mov L_END, r14
    jmp .follow

.items_done:
    cmp qword L_ORDERED, 0
    je .ul
    OUT `<ol start="`
    mov rsi, L_START
    mov rdi, rbx
    call sb_put_u64
    OUT `">`
    jmp .render
.ul:
    OUT "<ul>"
.render:
    xor r15d, r15d              ; item
.each:
    cmp r15, L_ITEM_N
    jae .rendered
    mov rax, L_ITEMS
    mov r13, [rax + r15 * 8]    ; its first line
    lea rcx, [r15 + 1]
    mov rbp, L_USED
    cmp rcx, L_ITEM_N
    jae .sized
    mov rbp, [rax + rcx * 8]
.sized:
    sub rbp, r13                ; how many
    shl r13, 4
    add r13, L_LINES
    OUT "<li>"
    ; "[ ] " or "[x] " makes a task
    mov rdi, [r13 + LN.ptr]
    mov rsi, [r13 + LN.len]
    cmp rsi, 4
    jb .content
    cmp byte [rdi], '['
    jne .content
    cmp byte [rdi + 2], ']'
    jne .content
    cmp byte [rdi + 3], ' '
    jne .content
    mov al, [rdi + 1]
    cmp al, ' '
    je .unchecked
    or al, 32
    cmp al, 'x'
    jne .content
    OUT `<input type="checkbox" disabled="" checked=""/> `
    jmp .task
.unchecked:
    OUT `<input type="checkbox" disabled=""/> `
.task:
    add qword [r13 + LN.ptr], 4
    sub qword [r13 + LN.len], 4
.content:
    mov rdi, r13
    mov rsi, rbp
    mov rdx, L_LOOSE
    xor rdx, 1
    call blocks
    OUT "</li>"
    inc r15
    jmp .each
.rendered:
    cmp qword L_ORDERED, 0
    je .end_ul
    OUT "</ol>"
    jmp .out
.end_ul:
    OUT "</ul>"
.out:
    mov rax, L_END
    add rsp, 112
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
; (called: the frame is 8 bytes further down)
.append:
    mov rax, [rsp + 8 + 24]     ; used
    shl rax, 4
    add rax, [rsp + 8 + 16]     ; lines
    mov [rax + LN.ptr], rdi
    mov [rax + LN.len], rsi
    inc qword [rsp + 8 + 24]
    ret

; --------------------------------------------------------------- inline ----

; escape(rsi = ptr, rdx = len): text made safe for HTML
escape:
    push r12
    push r13
    sub rsp, 8
    mov r12, rsi
    lea r13, [rsi + rdx]
.next:
    cmp r12, r13
    jae .out
    movzx edi, byte [r12]
    call escape_byte
    inc r12
    jmp .next
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; escape_byte(dil)
escape_byte:
    cmp dil, '&'
    je .amp
    cmp dil, '<'
    je .lt
    cmp dil, '>'
    je .gt
    cmp dil, '"'
    je .quot
    mov esi, edi
    mov rdi, rbx
    jmp sb_putc
.amp:
    OUT "&amp;"
    ret
.lt:
    OUT "&lt;"
    ret
.gt:
    OUT "&gt;"
    ret
.quot:
    OUT "&quot;"
    ret

; alnum(al) -> ZF clear for a letter or digit          (clobbers ecx)
alnum:
    movzx ecx, al
    cmp ecx, 0x80
    jae .yes
    sub ecx, '0'
    cmp ecx, 9
    jbe .yes
    movzx ecx, al
    or ecx, 32
    sub ecx, 'a'
    cmp ecx, 25
    jbe .yes
    xor ecx, ecx
    ret
.yes:
    or ecx, 1
    ret

; entity_length(at, end) -> rax = the bytes of "&..;" at `at` that may be
; passed on | 0
entity_length:
    lea rdx, [rdi + 1]
    cmp rdx, rsi
    jae .no
    cmp byte [rdx], '#'
    je .number
    ; a name from the list
    mov rcx, rdx
.name:
    cmp rcx, rsi
    jae .no
    cmp byte [rcx], ';'
    je .named
    mov al, [rcx]
    call .alnum_al
    jz .no
    inc rcx
    mov rax, rcx
    sub rax, rdx
    cmp rax, 8
    jbe .name
    jmp .no
.named:
    sub rcx, rdx
    inc rcx                     ; with the ";"
    lea r8, [entity_names]
.entry:
    cmp byte [r8], 0
    je .no
    xor r9d, r9d
.compare:
    cmp r9, rcx
    jae .check_end
    mov al, [rdx + r9]
    cmp [r8 + r9], al
    jne .skip
    inc r9
    jmp .compare
.check_end:
    lea rax, [rcx + 1]
    ret
.skip:
    cmp byte [r8], ';'
    je .skipped
    inc r8
    jmp .skip
.skipped:
    inc r8
    jmp .entry
.number:
    inc rdx
    mov r8d, 10
    cmp rdx, rsi
    jae .no
    mov al, [rdx]
    or al, 32
    cmp al, 'x'
    jne .digits
    inc rdx
    mov r8d, 16
.digits:
    xor r9d, r9d
.digit:
    cmp rdx, rsi
    jae .no
    mov al, [rdx]
    cmp al, ';'
    je .digits_end
    sub al, '0'
    cmp al, 9
    jbe .digit_ok
    cmp r8d, 16
    jne .no
    mov al, [rdx]
    or al, 32
    sub al, 'a'
    cmp al, 5
    ja .no
.digit_ok:
    inc rdx
    inc r9d
    cmp r9d, 7
    jbe .digit
    jmp .no
.digits_end:
    test r9d, r9d
    jz .no
    inc rdx
    mov rax, rdx
    sub rax, rdi
    ret
.no:
    xor eax, eax
    ret
.alnum_al:
    push rcx
    call alnum
    pop rcx
    ret

; address(ptr, len) -> rax = the address with its character references read
; and control bytes gone, rdx = its length; rax = 0 for a script or a data URL
address:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    lea r13, [rdi + rsi]
    lea rdi, [rsi + 16]
    call ralloc
    mov r14, rax
    xor r15d, r15d
.next:
    cmp r12, r13
    jae .check
    movzx eax, byte [r12]
    cmp al, '&'
    jne .byte
    mov rdi, r12
    mov rsi, r13
    call entity_length
    test rax, rax
    jz .amp
    cmp byte [r12 + 1], '#'
    jne .named
    ; a number: what it stands for, when it is ASCII
    lea rcx, [r12 + 2]
    mov r8d, 10
    cmp byte [rcx], 'x'
    je .hex
    cmp byte [rcx], 'X'
    jne .value
.hex:
    inc rcx
    mov r8d, 16
.value:
    xor edx, edx
.digit:
    movzx r9d, byte [rcx]
    cmp r9d, ';'
    je .valued
    inc rcx
    sub r9d, '0'
    cmp r9d, 9
    jbe .add
    add r9d, '0'
    or r9d, 32
    sub r9d, 'a' - 10
.add:
    imul edx, r8d
    add edx, r9d
    jmp .digit
.valued:
    add r12, rax
    cmp edx, 0x20
    jbe .next
    cmp edx, 0x7f
    jae .next
    mov [r14 + r15], dl
    inc r15
    jmp .next
.named:
    cmp dword [r12 + 1], "amp;"
    jne .amp
    add r12, 5
    mov byte [r14 + r15], '&'
    inc r15
    jmp .next
.amp:
    movzx eax, byte [r12]
.byte:
    inc r12
    cmp al, ' '
    jb .next
    mov [r14 + r15], al
    inc r15
    jmp .next
.check:
    ; without its leading spaces
    xor ecx, ecx
.lead:
    cmp rcx, r15
    jae .lead_done
    cmp byte [r14 + rcx], ' '
    ja .lead_done
    inc rcx
    jmp .lead
.lead_done:
    add r14, rcx
    sub r15, rcx
    STRING rdi, esi, "javascript:"
    call .starts
    jnz .refused
    STRING rdi, esi, "vbscript:"
    call .starts
    jnz .refused
    STRING rdi, esi, "data:"
    call .starts
    jz .fine
    STRING rdi, esi, "data:image/"
    call .starts
    jz .refused
.fine:
    mov rax, r14
    mov rdx, r15
    jmp .out
.refused:
    xor eax, eax
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret
; starts(prefix, len) -> ZF clear when the address starts with it
.starts:
    xor eax, eax
    cmp r15, rsi
    jb .starts_out
    mov rdx, rdi
    mov rcx, rsi
    mov rdi, r14
    call mem_eq_nocase
.starts_out:
    test eax, eax
    ret

; attribute(name ptr, name len, value ptr, len): ` name="value"`, a space in an
; address as %20
link_attribute:
    push r12
    push r13
    sub rsp, 8
    mov r12, rdx
    lea r13, [rdx + rcx]
    mov rdx, rsi                ; the name
    mov rsi, rdi
    mov rdi, rbx
    call sb_put
    OUT `="`
.next:
    cmp r12, r13
    jae .end
    movzx edi, byte [r12]
    inc r12
    cmp dil, ' '
    je .space
    call escape_byte
    jmp .next
.space:
    OUT "%20"
    jmp .next
.end:
    OUT `"`
    add rsp, 8
    pop r13
    pop r12
    ret

; attribute(name ptr, len, value ptr, len): plain text
attribute:
    push r12
    push r13
    sub rsp, 8
    mov r12, rdx
    mov r13, rcx
    mov rdx, rsi                ; the name
    mov rsi, rdi
    mov rdi, rbx
    call sb_put
    OUT `="`
    mov rsi, r12
    mov rdx, r13
    call escape
    OUT `"`
    add rsp, 8
    pop r13
    pop r12
    ret

; span_end(at, end) -> rax = what follows the code span opened at `at` | 0
span_end:
    xor eax, eax
    xor ecx, ecx                ; the fence's length
.open:
    lea rdx, [rdi + rcx]
    cmp rdx, rsi
    jae .out
    cmp byte [rdx], '`'
    jne .opened
    inc rcx
    jmp .open
.opened:
    ; rdx: inside
.search:
    cmp rdx, rsi
    jae .out
    cmp byte [rdx], '`'
    jne .step
    xor r8d, r8d
.run:
    lea r9, [rdx + r8]
    cmp r9, rsi
    jae .ran
    cmp byte [r9], '`'
    jne .ran
    inc r8
    jmp .run
.ran:
    cmp r8, rcx
    je .found
    add rdx, r8
    jmp .search
.step:
    inc rdx
    jmp .search
.found:
    lea rax, [rdx + r8]
.out:
    ret

; bracket_end(at "[", end) -> rax = the "]" that closes it | 0
bracket_end:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    lea rax, [rdi + TEXT_LIMIT]
    cmp rax, r13
    cmovb r13, rax
    xor r14d, r14d              ; depth
.next:
    cmp r12, r13
    jae .no
    mov al, [r12]
    cmp al, '\'
    jne .code
    add r12, 2
    jmp .next
.code:
    cmp al, '`'
    jne .open
    mov rdi, r12
    mov rsi, r13
    call span_end
    test rax, rax
    jz .step
    mov r12, rax
    jmp .next
.open:
    cmp al, '['
    jne .close
    inc r14
    jmp .step
.close:
    cmp al, ']'
    jne .step
    dec r14
    jz .found
.step:
    inc r12
    jmp .next
.found:
    mov rax, r12
    jmp .out
.no:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop r12
    ret

; reference(label, len) -> rax = its REF | 0
reference:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    xor r14d, r14d
.next:
    cmp r14, [ref_count]
    jae .no
    imul rax, r14, REF_size
    lea rcx, [refs]
    mov rdi, [rcx + rax + REF.label]
    mov rsi, [rcx + rax + REF.label + 8]
    mov rdx, r12
    mov rcx, r13
    call mem_eq_nocase
    test eax, eax
    jnz .found
    inc r14
    jmp .next
.found:
    imul rax, r14, REF_size
    lea rcx, [refs]
    add rax, rcx
    jmp .out
.no:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop r12
    ret

; link(at, end, image) -> rax = what follows the link or image whose "[" is at
; `at`, written out | 0 when there is none
link:
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 80
%define K_TEXT_P  [rsp]
%define K_TEXT_L  [rsp + 8]
%define K_URL_P   [rsp + 16]
%define K_URL_L   [rsp + 24]
%define K_TITLE_P [rsp + 32]
%define K_TITLE_L [rsp + 40]
%define K_NEXT    [rsp + 48]
%define K_IMAGE   [rsp + 56]
    mov r12, rdi
    mov r13, rsi
    mov K_IMAGE, rdx
    mov qword K_TITLE_L, 0
    mov rdi, r12
    mov rsi, r13
    call bracket_end
    test rax, rax
    jz .no
    mov r14, rax                ; "]"
    lea rcx, [r12 + 1]
    mov K_TEXT_P, rcx
    sub rax, rcx
    mov K_TEXT_L, rax
    inc r14
    ; a footnote's mark
    cmp qword K_IMAGE, 0
    jne .destination
    cmp qword K_TEXT_L, 2
    jb .destination
    mov rax, K_TEXT_P
    cmp byte [rax], '^'
    jne .destination
    xor r15d, r15d
.note:
    cmp r15, [note_count]
    jae .destination
    imul rax, r15, REF_size
    lea rcx, [notes]
    mov rdi, [rcx + rax + REF.label]
    mov rsi, [rcx + rax + REF.label + 8]
    mov rdx, K_TEXT_P
    inc rdx
    mov rcx, K_TEXT_L
    dec rcx
    call mem_eq
    test eax, eax
    jnz .footnote
    inc r15
    jmp .note
.footnote:
    OUT `<a href="#`
    mov rsi, K_TEXT_P
    inc rsi
    mov rdx, K_TEXT_L
    dec rdx
    call escape
    OUT `" target="_blank"><sup>`
    mov rsi, K_TEXT_P
    inc rsi
    mov rdx, K_TEXT_L
    dec rdx
    call escape
    OUT "</sup></a>"
    mov rax, r14
    jmp .out

.destination:
    cmp r14, r13
    jae .shortcut
    cmp byte [r14], '['
    je .labelled
    cmp byte [r14], '('
    jne .shortcut
    ; (address "title")
    lea r15, [r14 + 1]
    lea rbp, [r15 + TEXT_LIMIT]
    cmp rbp, r13
    cmova rbp, r13              ; where to give up
.lead:
    cmp r15, rbp
    jae .shortcut
    cmp byte [r15], ' '
    ja .address
    inc r15
    jmp .lead
.address:
    cmp byte [r15], '<'
    jne .bare
    inc r15
    mov K_URL_P, r15
.angled:
    cmp r15, rbp
    jae .shortcut
    cmp byte [r15], '>'
    je .angled_end
    inc r15
    jmp .angled
.angled_end:
    mov rax, r15
    sub rax, K_URL_P
    mov K_URL_L, rax
    inc r15
    jmp .after_address
.bare:
    mov K_URL_P, r15
    xor ecx, ecx                ; parentheses open
.url:
    cmp r15, rbp
    jae .shortcut
    mov al, [r15]
    cmp al, ' '
    jbe .url_end
    cmp al, '('
    jne .url_close
    inc ecx
    jmp .url_step
.url_close:
    cmp al, ')'
    jne .url_step
    test ecx, ecx
    jz .url_end
    dec ecx
.url_step:
    inc r15
    jmp .url
.url_end:
    mov rax, r15
    sub rax, K_URL_P
    mov K_URL_L, rax
.after_address:
    cmp r15, rbp
    jae .shortcut
    mov al, [r15]
    cmp al, ')'
    je .closed
    cmp al, '"'
    je .title
    cmp al, "'"
    je .title
    cmp al, ' '
    ja .shortcut
    inc r15
    jmp .after_address
.title:
    inc r15
    mov K_TITLE_P, r15
.title_more:
    cmp r15, rbp
    jae .shortcut
    cmp [r15], al
    je .title_end
    inc r15
    jmp .title_more
.title_end:
    mov rax, r15
    sub rax, K_TITLE_P
    mov K_TITLE_L, rax
    inc r15
.title_close:
    cmp r15, rbp
    jae .shortcut
    cmp byte [r15], ')'
    je .closed
    cmp byte [r15], ' '
    ja .shortcut
    inc r15
    jmp .title_close
.closed:
    inc r15
    mov K_NEXT, r15
    jmp .emit

.labelled:
    ; [text][label]
    lea r15, [r14 + 1]
.label:
    cmp r15, r13
    jae .no
    cmp byte [r15], ']'
    je .label_end
    inc r15
    mov rax, r15
    sub rax, r14
    cmp rax, 200
    jb .label
    jmp .no
.label_end:
    lea rdi, [r14 + 1]
    mov rsi, r15
    sub rsi, rdi
    inc r15
    mov K_NEXT, r15
    test rsi, rsi
    jnz .lookup
    mov rdi, K_TEXT_P
    mov rsi, K_TEXT_L
    jmp .lookup
.shortcut:
    mov K_NEXT, r14
    mov rdi, K_TEXT_P
    mov rsi, K_TEXT_L
.lookup:
    call reference
    test rax, rax
    jz .no
    mov rcx, [rax + REF.url]
    mov K_URL_P, rcx
    mov rcx, [rax + REF.url + 8]
    mov K_URL_L, rcx
    mov rcx, [rax + REF.title]
    mov K_TITLE_P, rcx
    mov rcx, [rax + REF.title + 8]
    mov K_TITLE_L, rcx

.emit:
    mov rdi, K_URL_P
    mov rsi, K_URL_L
    call address
    mov K_URL_P, rax
    mov K_URL_L, rdx
    cmp qword K_IMAGE, 0
    je .anchor
    OUT "<img"
    ; the description, without the marks of its formatting
    mov rdi, K_TEXT_L
    add rdi, 8
    call ralloc
    mov r15, rax
    xor ecx, ecx
    xor edx, edx
    mov rsi, K_TEXT_P
.alt:
    cmp rcx, K_TEXT_L
    jae .alt_end
    mov al, [rsi + rcx]
    inc rcx
    cmp al, '*'
    je .alt
    cmp al, '`'
    je .alt
    mov [r15 + rdx], al
    inc rdx
    jmp .alt
.alt_end:
    mov rbp, rdx
    test rbp, rbp
    jz .no_alt
    STRING rdi, esi, " alt"
    mov rdx, r15
    mov rcx, rbp
    call attribute
.no_alt:
    cmp qword K_TITLE_L, 0
    je .no_title
    STRING rdi, esi, " title"
    mov rdx, K_TITLE_P
    mov rcx, K_TITLE_L
    call attribute
.no_title:
    cmp qword K_URL_P, 0
    je .no_src
    STRING rdi, esi, " src"
    mov rdx, K_URL_P
    mov rcx, K_URL_L
    call link_attribute
.no_src:
    OUT "/>"
    mov rax, K_NEXT
    jmp .out
.anchor:
    OUT "<a"
    cmp qword K_URL_P, 0
    je .no_href
    STRING rdi, esi, " href"
    mov rdx, K_URL_P
    mov rcx, K_URL_L
    call link_attribute
.no_href:
    cmp qword K_TITLE_L, 0
    je .untitled
    STRING rdi, esi, " title"
    mov rdx, K_TITLE_P
    mov rcx, K_TITLE_L
    call attribute
.untitled:
    OUT ` target="_blank">`
    inc qword [in_link]
    mov rdi, K_TEXT_P
    mov rsi, K_TEXT_L
    call inline
    dec qword [in_link]
    OUT "</a>"
    mov rax, K_NEXT
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 80
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; closer(from, end, char, size) -> rax = where the closing delimiter of that
; size starts | 0
closer:
    push r12
    push r13
    push r14
    push r15
    push rbp
    mov r12, rdi                ; cursor
    mov r13, rsi
    mov r14, rdx                ; the character
    mov r15, rcx                ; size
    mov rbp, rdi                ; where the content starts
.next:
    cmp r12, r13
    jae .no
    mov al, [r12]
    cmp al, '\'
    jne .code
    add r12, 2
    jmp .next
.code:
    cmp al, '`'
    jne .bracket
    mov rdi, r12
    mov rsi, r13
    call span_end
    test rax, rax
    jz .step
    mov r12, rax
    jmp .next
.bracket:
    cmp al, '['
    jne .delimiter
    mov rdi, r12
    mov rsi, r13
    call bracket_end
    test rax, rax
    jz .step
    mov r12, rax
    jmp .step
.delimiter:
    cmp al, r14b
    jne .step
    ; the run
    xor r8d, r8d
.run:
    lea rax, [r12 + r8]
    cmp rax, r13
    jae .ran
    cmp [rax], r14b
    jne .ran
    inc r8
    jmp .run
.ran:
    cmp r12, rbp
    je .skip
    mov al, [r12 - 1]
    cmp al, ' '
    jbe .skip                   ; after a space it opens nothing shut
    cmp r14b, '_'
    jne .sized
    lea rax, [r12 + r8]
    cmp rax, r13
    jae .sized
    mov al, [rax]
    call alnum
    jnz .skip
.sized:
    cmp r15, 1
    jne .longer
    cmp r8, 2
    je .skip                    ; a strong one's
.longer:
    cmp r8, r15
    jb .skip
    lea rax, [r12 + r8]
    sub rax, r15
    jmp .out
.skip:
    add r12, r8
    jmp .next
.step:
    inc r12
    jmp .next
.no:
    xor eax, eax
.out:
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; bare_address(at, end) -> rax = its length | 0: "http://..", "www..", at `at`
bare_address:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    lea r14, [schemes]
.scheme:
    cmp qword [r14], 0
    je .no
    mov rax, r13
    sub rax, r12
    cmp rax, [r14 + 8]
    jbe .next_scheme
    mov rdi, r12
    mov rsi, [r14 + 8]
    mov rdx, [r14]
    mov rcx, rsi
    call mem_eq_nocase
    test eax, eax
    jnz .matched
.next_scheme:
    add r14, 16
    jmp .scheme
.matched:
    mov rax, [r14 + 8]          ; length so far
    xor r14d, r14d              ; parentheses open
.more:
    lea rcx, [r12 + rax]
    cmp rcx, r13
    jae .end
    mov dl, [rcx]
    cmp dl, ' '
    jbe .end
    cmp dl, '<'
    je .end
    cmp dl, '"'
    je .end
    cmp dl, '('
    jne .paren
    inc r14d
.paren:
    cmp dl, ')'
    jne .take
    test r14d, r14d
    jz .end
    dec r14d
.take:
    inc rax
    jmp .more
.end:
    ; punctuation at the end belongs to the sentence
.strip:
    test rax, rax
    jz .no
    mov dl, [r12 + rax - 1]
    cmp dl, '.'
    je .stripped
    cmp dl, ','
    je .stripped
    cmp dl, ':'
    je .stripped
    cmp dl, ';'
    je .stripped
    cmp dl, '!'
    je .stripped
    cmp dl, '?'
    je .stripped
    cmp dl, "'"
    je .stripped
    cmp dl, '*'
    je .stripped
    cmp dl, '_'
    je .stripped
    cmp dl, '~'
    jne .out
.stripped:
    dec rax
    jmp .strip
.no:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop r12
    ret

; email(at, end) -> rax = the length of an address at `at` | 0
email:
    xor eax, eax
    xor ecx, ecx                ; length
.local:
    lea rdx, [rdi + rcx]
    cmp rdx, rsi
    jae .out
    mov r8b, [rdx]
    cmp r8b, '@'
    je .at
    call .word
    jz .out
    inc rcx
    cmp rcx, 100
    jb .local
    ret
.at:
    test rcx, rcx
    jz .out
    inc rcx
    xor r9d, r9d                ; dots with a name after them
    xor r10d, r10d              ; bytes in the current label
.domain:
    lea rdx, [rdi + rcx]
    cmp rdx, rsi
    jae .domain_end
    mov r8b, [rdx]
    cmp r8b, '.'
    je .dot
    cmp r8b, '_'
    je .domain_end
    cmp r8b, '+'
    je .domain_end
    call .word
    jz .domain_end
    inc r10d
    inc rcx
    cmp rcx, 254
    jb .domain
    jmp .out
.dot:
    test r10d, r10d
    jz .domain_end
    lea rdx, [rdi + rcx + 1]
    cmp rdx, rsi
    jae .domain_end
    mov r8b, [rdx]
    call .word
    jz .domain_end
    inc r9d
    xor r10d, r10d
    inc rcx
    jmp .domain
.domain_end:
    test r9d, r9d
    jz .out
    mov rax, rcx
.out:
    ret
.word:
    cmp r8b, '.'
    je .is
    cmp r8b, '_'
    je .is
    cmp r8b, '+'
    je .is
    cmp r8b, '-'
    je .is
    movzx r11d, r8b
    sub r11d, '0'
    cmp r11d, 9
    jbe .is
    movzx r11d, r8b
    or r11d, 32
    sub r11d, 'a'
    cmp r11d, 25
    jbe .is
    xor r11d, r11d
    ret
.is:
    or r11d, 1
    ret

; autolink(text ptr, len, prefix ptr, prefix len): <a href="prefix text">
autolink:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    OUT `<a href="`
    mov rsi, r14
    mov rdx, r15
    call escape
    mov rsi, r12
    mov rdx, r13
    call escape
    OUT `" target="_blank">`
    mov rsi, r12
    mov rdx, r13
    call escape
    OUT "</a>"
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; inline(ptr, len): the text of a block
inline:
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 32
%define I_START  [rsp]
%define I_FAILED [rsp + 8]      ; delimiters with no closer further on
%define I_SIZE   [rsp + 16]
    mov r14, rdi                ; cursor
    lea r13, [rdi + rsi]
    mov I_START, rdi
    mov qword I_FAILED, 0
    inc qword [i_depth]
    cmp qword [i_depth], INLINE_LIMIT
    ja .flat
.next:
    cmp r14, r13
    jae .done
    movzx eax, byte [r14]
    cmp al, '\'
    je .backslash
    cmp al, '`'
    je .code
    cmp al, '*'
    je .emphasis
    cmp al, '_'
    je .emphasis
    cmp al, '~'
    je .emphasis
    cmp al, '='
    je .emphasis
    cmp al, '['
    je .bracket
    cmp al, '!'
    je .bang
    cmp al, '<'
    je .angle
    cmp al, '&'
    je .entity
    cmp al, ' '
    je .space
    ; a bare address or an e-mail address starts a word
    cmp qword [in_link], 0
    jne .plain
    call alnum
    jz .plain
    cmp r14, I_START
    je .word_start
    mov al, [r14 - 1]
    call alnum
    jnz .plain
    cmp byte [r14 - 1], '.'
    je .plain
.word_start:
    mov rdi, r14
    mov rsi, r13
    call bare_address
    test rax, rax
    jz .mail
    mov r15, rax
    mov rdi, r14
    mov rsi, rax
    xor edx, edx
    xor ecx, ecx
    mov al, [r14]
    or al, 32
    cmp al, 'w'
    jne .linked
    lea rdx, [s_http]
    mov ecx, s_http_len
.linked:
    call autolink
    add r14, r15
    jmp .next
.mail:
    mov rdi, r14
    mov rsi, r13
    call email
    test rax, rax
    jz .word
    mov r15, rax
    mov rdi, r14
    mov rsi, rax
    STRING rdx, ecx, "mailto:"
    call autolink
    add r14, r15
    jmp .next
.word:
    ; the rest of the word is plain
    movzx edi, byte [r14]
    call escape_byte
    inc r14
    cmp r14, r13
    jae .done
    mov al, [r14]
    call alnum
    jnz .word
    jmp .next

.plain:
    movzx edi, byte [r14]
    call escape_byte
    inc r14
    jmp .next

; two spaces at the end of a line break it
.space:
    xor r15d, r15d
.spaces:
    lea rax, [r14 + r15]
    cmp rax, r13
    jae .spaces_end
    cmp byte [rax], ' '
    jne .spaces_end
    inc r15
    jmp .spaces
.spaces_end:
    lea rax, [r14 + r15]
    cmp rax, r13
    jae .put_spaces
    cmp byte [rax], 10
    jne .put_spaces
    add r14, r15
    cmp r15, 2
    jb .next
    inc r14
    OUT "<br/>"
    jmp .next
.put_spaces:
    mov esi, ' '
    mov rdi, rbx
    call sb_putc
    inc r14
    dec r15
    jnz .put_spaces
    jmp .next

.backslash:
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .plain
    movzx eax, byte [rax]
    cmp al, 10
    jne .escaped
    add r14, 2
    OUT "<br/>"
    jmp .next
.escaped:
    cmp al, '!'
    jb .plain
    cmp al, '~'
    ja .plain
    call alnum
    jnz .plain
    inc r14
    jmp .plain

.code:
    mov rdi, r14
    mov rsi, r13
    xor r15d, r15d              ; the fence's length
.fence:
    lea rax, [r14 + r15]
    cmp rax, r13
    jae .fenced
    cmp byte [rax], '`'
    jne .fenced
    inc r15
    jmp .fence
.fenced:
    cmp r15, RUN_MAX
    ja .literal_run
    mov rax, I_FAILED
    lea rcx, [r15 + 16]
    bt rax, rcx
    jc .literal_run
    call span_end
    test rax, rax
    jnz .span
    lea rcx, [r15 + 16]
    bts qword I_FAILED, rcx
    jmp .literal_run
.span:
    mov rbp, rax                ; past it
    lea r12, [r14 + r15]        ; content
    sub rax, r15
    sub rax, r12
    mov r15, rax                ; its length
    ; one space each side is the fence's
    cmp r15, 2
    jb .spanned
    cmp byte [r12], ' '
    jne .spanned
    cmp byte [r12 + r15 - 1], ' '
    jne .spanned
    inc r12
    sub r15, 2
.spanned:
    OUT "<code>"
    mov rsi, r12
    mov rdx, r15
    call escape
    OUT "</code>"
    mov r14, rbp
    jmp .next
.literal_run:
    movzx edi, byte [r14]
    call escape_byte
    inc r14
    dec r15
    jnz .literal_run
    jmp .next

.emphasis:
    mov r12, rax                ; the character
    xor r15d, r15d              ; the run
.run:
    lea rax, [r14 + r15]
    cmp rax, r13
    jae .ran
    cmp [rax], r12b
    jne .ran
    inc r15
    jmp .run
.ran:
    ; it opens before something that is not a space
    lea rax, [r14 + r15]
    cmp rax, r13
    jae .literal_run
    cmp byte [rax], ' '
    jbe .literal_run
    cmp r12b, '_'
    jne .opens
    cmp r14, I_START
    je .opens
    mov al, [r14 - 1]
    call alnum
    jnz .literal_run
.opens:
    cmp r12b, '~'
    je .pair
    cmp r12b, '='
    jne .sizes
.pair:
    cmp r15, 2
    jne .literal_run
.sizes:
    cmp r15, 3
    ja .one_literal
    mov I_SIZE, r15
    ; which bit remembers that this delimiter has no closer
    lea rbp, [r15 - 1]
    cmp r12b, '_'
    jne .not_underscore
    add rbp, 3
.not_underscore:
    cmp r12b, '~'
    jne .not_tilde
    add rbp, 6
.not_tilde:
    cmp r12b, '='
    jne .not_equals
    add rbp, 9
.not_equals:
    mov rax, I_FAILED
    bt rax, rbp
    jc .one_literal
    lea rdi, [r14 + r15]
    mov rsi, r13
    mov rdx, r12
    mov rcx, r15
    call closer
    test rax, rax
    jnz .emphasised
    bts qword I_FAILED, rbp
.one_literal:
    movzx edi, byte [r14]
    call escape_byte
    inc r14
    jmp .next
.emphasised:
    mov rbp, rax                ; the closer
    cmp r12b, '~'
    je .del
    cmp r12b, '='
    je .mark
    cmp qword I_SIZE, 2
    je .strong
    ja .both
    OUT "<em>"
    call .inner
    OUT "</em>"
    jmp .closed
.strong:
    OUT "<strong>"
    call .inner
    OUT "</strong>"
    jmp .closed
.both:
    OUT "<em><strong>"
    call .inner
    OUT "</strong></em>"
    jmp .closed
.del:
    OUT "<del>"
    call .inner
    OUT "</del>"
    jmp .closed
.mark:
    OUT "<mark>"
    call .inner
    OUT "</mark>"
.closed:
    mov r14, rbp
    add r14, I_SIZE
    jmp .next

.bracket:
    cmp qword [in_link], 0
    jne .plain
    mov rdi, r14
    mov rsi, r13
    xor edx, edx
    call link
    test rax, rax
    jz .plain
    mov r14, rax
    jmp .next
.bang:
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .plain
    cmp byte [rax], '['
    jne .plain
    mov rdi, rax
    mov rsi, r13
    mov edx, 1
    call link
    test rax, rax
    jz .plain
    mov r14, rax
    jmp .next

.angle:
    cmp qword [in_link], 0
    jne .plain
    ; <scheme:..> or <name@host>
    lea r15, [r14 + 1]
.angled:
    cmp r15, r13
    jae .plain
    cmp byte [r15], '>'
    je .angle_end
    cmp byte [r15], ' '
    jbe .plain
    cmp byte [r15], '<'
    je .plain
    inc r15
    mov rax, r15
    sub rax, r14
    cmp rax, 500
    jb .angled
    jmp .plain
.angle_end:
    lea r12, [r14 + 1]          ; inside
    mov rbp, r15
    sub rbp, r12
    mov rdi, r12
    mov rsi, r15
    call email
    cmp rax, rbp
    jne .scheme
    test rax, rax
    jz .plain
    mov rdi, r12
    mov rsi, rbp
    STRING rdx, ecx, "mailto:"
    call autolink
    lea r14, [r15 + 1]
    jmp .next
.scheme:
    mov rdi, r12
    mov rsi, r15
    call bare_address
    test rax, rax
    jz .plain
    cmp byte [r12], 'w'
    je .plain
    mov rdi, r12
    mov rsi, rbp
    call address
    test rax, rax
    jz .plain
    mov rdi, r12
    mov rsi, rbp
    xor edx, edx
    xor ecx, ecx
    call autolink
    lea r14, [r15 + 1]
    jmp .next

.entity:
    mov rdi, r14
    mov rsi, r13
    call entity_length
    test rax, rax
    jz .plain
    mov r15, rax
    mov rsi, r14
    mov rdx, rax
    mov rdi, rbx
    call sb_put
    add r14, r15
    jmp .next

; too deep: the rest as it is
.flat:
    mov rsi, r14
    mov rdx, r13
    sub rdx, r14
    call escape
.done:
    dec qword [i_depth]
    add rsp, 32
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    ret
; (called: the frame is 8 bytes further down) from the opening run to the closer
.inner:
    mov rdi, r14
    add rdi, [rsp + 8 + 16]
    mov rsi, rbp
    sub rsi, rdi
    jmp inline

section .data
align 8
schemes:
    dq s_http, s_http_len, s_https, s_https_len, s_ftp, s_ftp_len, s_www, s_www_len, 0
; the alerts: the name in "[!..]" and the class
alerts:
%macro ALERT 3
section .rodata
%%c: db %3
%%e:
section .data
    dq %1, %2, %%c, %%e - %%c
%endmacro
    ALERT n_note, n_note_len, "note"
    ALERT n_tip, n_tip_len, "tip"
    ALERT n_important, n_important_len, "important"
    ALERT n_warning, n_warning_len, "warning"
    ALERT n_caution, n_caution_len, "caution"
    dq 0

section .bss align=8
in_link: resq 1
section .text
