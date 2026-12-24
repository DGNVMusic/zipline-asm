; File names and types (src/lib/fs.ts, mimes.ts and uploader/formatFileName.ts).

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern mem_eq, mem_eq_nocase, mem_copy, ralloc, trim
extern sb_put, sb_putc, sb_put_u64, sb_put_pad, time_civil
extern random_chars, random_below, make_uuid
extern arena_init, json_parse, json_get
extern st_files_length, st_date_format, st_extensionless, st_words_num
extern st_words_sep, st_assume_mimetypes

section .rodata
; extensions that count as one although they have two dots
%macro DBL 1
    %strlen %%n %1
    db %%n, %1
%endmacro
double_exts:
    DBL ".tar.gz"
    DBL ".tar.xz"
    DBL ".tar.bz2"
    DBL ".tar.lz"
    DBL ".tar.lzma"
    DBL ".tar.Z"
    DBL ".tar.7z"
    DBL ".zip.gz"
    DBL ".zip.xz"
    DBL ".rar.gz"
    DBL ".log.gz"
    DBL ".csv.gz"
    DBL ".pdf.gz"
    db 0

LSTR f_date, "date"
LSTR f_uuid, "uuid"
LSTR f_name, "name"
LSTR f_gfycat, "gfycat"
LSTR f_words, "random-words"
LSTR k_ext, "ext"
LSTR k_mime, "mime"
LSTR octet_stream, "application/octet-stream"
month_names: db "January", 0, 0, "February", 0, "March", 0, 0, 0, 0, "April", 0, 0, 0, 0, "May", 0, 0, 0, 0, 0, 0
             db "June", 0, 0, 0, 0, 0, "July", 0, 0, 0, 0, 0, "August", 0, 0, 0, "September"
             db "October", 0, 0, "November", 0, "December", 0
day_names:   db "Sunday", 0, 0, 0, "Monday", 0, 0, 0, "Tuesday", 0, 0, "Wednesday"
             db "Thursday", 0, "Friday", 0, 0, 0, "Saturday", 0

adjectives: incbin "assets/words/adjectives.txt"
adjectives_len equ $ - adjectives
animals: incbin "assets/words/animals.txt"
animals_len equ $ - animals

mimes_json: incbin "assets/mimes.json"
mimes_json_len equ $ - mimes_json
global code_json, code_json_end
code_json: incbin "assets/code.json"
code_json_end:
code_json_len equ $ - code_json

section .bss align=16
mime_arena: resb ARENA_size
mimes_root: resq 1
code_root:  resq 1
dt:         resb DT_size

section .text

; naming_init(): parse the type tables once, when uploads will need them
FUNC naming_init
    sub rsp, 8
    cmp qword [st_assume_mimetypes], 0
    je .out
    cmp qword [code_root], 0        ; already parsed
    jne .out
    lea rdi, [mime_arena]
    mov esi, 4 << 20
    call arena_init
    test rax, rax
    js .out
    lea rdi, [mime_arena]
    lea rsi, [mimes_json]
    mov edx, mimes_json_len
    call json_parse
    test rax, rax
    js .out
    mov [mimes_root], rax
    lea rdi, [mime_arena]
    lea rsi, [code_json]
    mov edx, code_json_len
    call json_parse
    test rax, rax
    js .out
    mov [code_root], rax
.out:
    add rsp, 8
    ret

; sanitize_filename(ptr, len) -> 1 when it is a plain file name
FUNC sanitize_filename
    xor eax, eax
    test rsi, rsi
    jz .out
    cmp rsi, 2
    ja .scan
    cmp byte [rdi], '.'
    jne .scan
    cmp rsi, 1
    je .out
    cmp byte [rdi + 1], '.'
    je .out
.scan:
    xor ecx, ecx
.next:
    cmp rcx, rsi
    jae .yes
    movzx edx, byte [rdi + rcx]
    inc rcx
    test edx, edx
    jz .out
    cmp edx, '/'
    je .out
    cmp edx, '\'
    je .out
    jmp .next
.yes:
    mov eax, 1
.out:
    ret

; get_extension(name, len) -> rax = its start (inside name), rdx = length
FUNC get_extension
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    lea rbx, [double_exts]
.double:
    movzx r14d, byte [rbx]
    test r14d, r14d
    jz .single
    cmp r13, r14
    jbe .next_double
    mov rdi, r12
    add rdi, r13
    sub rdi, r14
    mov rsi, r14
    lea rdx, [rbx + 1]
    mov rcx, r14
    call mem_eq_nocase
    test eax, eax
    jz .next_double
    mov rax, r12
    add rax, r13
    sub rax, r14
    mov rdx, r14
    jmp .out
.next_double:
    lea rbx, [rbx + r14 + 1]
    jmp .double
.single:
    ; the last '.', unless it leads the name
    mov rcx, r13
.back:
    cmp rcx, 1
    jbe .none
    dec rcx
    cmp byte [r12 + rcx], '.'
    jne .back
    lea rax, [r12 + rcx]
    mov rdx, r13
    sub rdx, rcx
    jmp .out
.none:
    lea rax, [r12 + r13]
    xor edx, edx
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; stem_len(name, len) -> length of the name up to the first '.', or all of it
FUNC stem_len
    xor eax, eax
.next:
    cmp rax, rsi
    jae .whole
    cmp byte [rdi + rax], '.'
    je .found
    inc rax
    jmp .next
.found:
    test rax, rax
    jnz .out
.whole:
    mov rax, rsi
.out:
    ret

; is_token(al) -> ZF clear when al may appear in a media type
is_token:
    movzx eax, al
    lea ecx, [rax - 'a']
    cmp ecx, 25
    jbe .yes
    lea ecx, [rax - 'A']
    cmp ecx, 25
    jbe .yes
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe .yes
%assign i 0
%rep 15
  %substr c "!#$%&'*+-.^_`|~" i + 1
    cmp al, c
    je .yes
  %assign i i + 1
%endrep
    xor eax, eax
    ret
.yes:
    mov eax, 1
    test eax, eax
    ret

; normalize_mime(ptr, len) -> rax = "type/subtype" in lower case | 0, rdx
; What `new MIMEType(x).essence` accepts.
FUNC normalize_mime
    push rbx
    push r12
    push r13
    push r14
    push r15
    call trim
    mov r12, rax
    mov r13, rdx
    cmp r13, 255
    mov eax, 255
    cmova r13, rax
    xor ebx, ebx                    ; cursor
    xor r14d, r14d                  ; '/' position
.type:
    cmp rbx, r13
    jae .bad
    mov al, [r12 + rbx]
    cmp al, '/'
    je .slash
    call is_token
    jz .bad
    inc rbx
    jmp .type
.slash:
    test rbx, rbx
    jz .bad
    mov r14, rbx
    inc rbx
.subtype:
    cmp rbx, r13
    jae .end
    mov al, [r12 + rbx]
    cmp al, ';'
    je .end
    cmp al, ' '
    je .trailing
    cmp al, 9
    je .trailing
    call is_token
    jz .bad
    inc rbx
    jmp .subtype
.trailing:                          ; spaces only, up to ';' or the end
    mov r15, rbx
.spaces:
    inc r15
    cmp r15, r13
    jae .end
    cmp byte [r12 + r15], ';'
    je .end
    cmp byte [r12 + r15], ' '
    je .spaces
    cmp byte [r12 + r15], 9
    je .spaces
    jmp .bad
.end:
    lea rax, [r14 + 1]
    cmp rbx, rax
    je .bad                         ; empty subtype
    lea rdi, [rbx + 16]
    call ralloc
    xor ecx, ecx
.lower:
    cmp rcx, rbx
    jae .done
    movzx edx, byte [r12 + rcx]
    lea esi, [rdx - 'A']
    cmp esi, 25
    ja .keep
    or edx, 32
.keep:
    mov [rax + rcx], dl
    inc rcx
    jmp .lower
.done:
    mov rdx, rbx
    jmp .out
.bad:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; mime_guess(extension, len) -> rax = type | 0, rdx
; mimes.json, with code.json filling in what it lacks or calls a byte stream.
FUNC mime_guess
    push rbx
    push r12
    push r13
    push r14
    push r15
    call trim
    mov r12, rax
    mov r13, rdx
    test r13, r13
    jz .none
    cmp byte [r12], '.'
    jne .lower_copy
    inc r12
    dec r13
.lower_copy:
    cmp r13, 64
    ja .none
    lea rdi, [r13 + 16]
    call ralloc
    mov rbx, rax
    xor ecx, ecx
.lower:
    cmp rcx, r13
    jae .lowered
    movzx edx, byte [r12 + rcx]
    lea esi, [rdx - 'A']
    cmp esi, 25
    ja .store
    or edx, 32
.store:
    mov [rbx + rcx], dl
    inc rcx
    jmp .lower
.lowered:
    xor r14d, r14d                  ; type node
    mov rax, [mimes_root]
    test rax, rax
    jz .none
    mov r15, [rax + JSON.child]     ; [ext, [types]]
.mimes:
    test r15, r15
    jz .code
    mov rax, [r15 + JSON.child]
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    mov rdx, rbx
    mov rcx, r13
    call mem_eq
    test eax, eax
    jz .next_mime
    mov rax, [r15 + JSON.child]
    mov rax, [rax + JSON.next]      ; the array of types
    mov r14, [rax + JSON.child]     ; the last entry for an extension wins
.next_mime:
    mov r15, [r15 + JSON.next]
    jmp .mimes
.code:
    test r14, r14
    jz .search_code
    mov rdi, [r14 + JSON.ptr]
    mov rsi, [r14 + JSON.len]
    lea rdx, [octet_stream]
    mov ecx, octet_stream_len
    call mem_eq
    test eax, eax
    jz .result
.search_code:
    mov rax, [code_root]
    test rax, rax
    jz .result
    mov r15, [rax + JSON.child]
.codes:
    test r15, r15
    jz .result
    mov rdi, r15
    lea rsi, [k_ext]
    mov edx, k_ext_len
    call json_get
    test rax, rax
    jz .next_code
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    mov rdx, rbx
    mov rcx, r13
    call mem_eq
    test eax, eax
    jz .next_code
    mov rdi, r15
    lea rsi, [k_mime]
    mov edx, k_mime_len
    call json_get
    test rax, rax
    jz .result
    mov r14, rax
    jmp .result
.next_code:
    mov r15, [r15 + JSON.next]
    jmp .codes
.result:
    test r14, r14
    jz .none
    mov rax, [r14 + JSON.ptr]
    mov rdx, [r14 + JSON.len]
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; random_word(sb, list, len): one line of a newline separated list
random_word:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi                    ; list
    lea r13, [rsi + rdx]            ; end
    mov r14d, 1                     ; lines
    mov rax, r12
.count:
    cmp rax, r13
    jae .counted
    cmp byte [rax], 10
    jne .count_next
    inc r14
.count_next:
    inc rax
    jmp .count
.counted:
    mov rdi, r14
    call random_below
    test rax, rax
    js .out
    mov rcx, rax                    ; line wanted
.skip:
    test rcx, rcx
    jz .found
.to_newline:
    cmp byte [r12], 10
    lea r12, [r12 + 1]
    jne .to_newline
    dec rcx
    jmp .skip
.found:
    mov rax, r12
.scan:
    cmp rax, r13
    jae .put
    cmp byte [rax], 10
    je .put
    inc rax
    jmp .scan
.put:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    sub rdx, r12
    call sb_put
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; name_field(sb, value, width)
%macro PAD 2
    mov rdi, rbx
    mov rsi, [%1]
    mov edx, %2
    call sb_put_pad
%endmacro
%macro NUMBER 1
    mov rdi, rbx
    mov rsi, %1
    call sb_put_u64
%endmacro

; TOKEN "text", label: take the token when the pattern continues with it
%macro TOKEN 2
    mov rax, r13
    sub rax, r12
    %strlen %%n %1
    cmp rax, %%n
    jb %%no
  %assign %%i 0
  %rep %%n
    %substr %%c %1 %%i + 1
    cmp byte [r12 + %%i], %%c
    jne %%no
    %assign %%i %%i + 1
  %endrep
    add r12, %%n
    jmp %2
%%no:
%endmacro

; format_date(sb, epoch_seconds, millis): st_date_format, the dayjs tokens, UTC
format_date:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r15, rdx                    ; milliseconds
    mov rdi, rsi
    lea rsi, [dt]
    call time_civil
    mov r12, [st_date_format]
    mov r13, r12
    add r13, [st_date_format + 8]
.next:
    cmp r12, r13
    jae .out
    cmp byte [r12], '['
    je .literal
    TOKEN "YYYY", .year
    TOKEN "YY", .year2
    TOKEN "MMMM", .month_name
    TOKEN "MMM", .month_short
    TOKEN "MM", .month2
    TOKEN "M", .month
    TOKEN "DD", .day2
    TOKEN "D", .day
    TOKEN "dddd", .weekday
    TOKEN "ddd", .weekday3
    TOKEN "dd", .weekday2
    TOKEN "d", .weekday_number
    TOKEN "HH", .hour2
    TOKEN "H", .hour
    TOKEN "hh", .twelve2
    TOKEN "h", .twelve
    TOKEN "mm", .minute2
    TOKEN "m", .minute
    TOKEN "ss", .second2
    TOKEN "s", .second
    TOKEN "SSS", .millis
    TOKEN "ZZ", .zone_short
    TOKEN "Z", .zone
    TOKEN "A", .meridiem_upper
    TOKEN "a", .meridiem
    mov rdi, rbx
    movzx esi, byte [r12]
    call sb_putc
    inc r12
    jmp .next
.literal:
    ; "[...]" is copied; without a closing bracket, "[" is just a character
    mov r14, r12
.close:
    inc r14
    cmp r14, r13
    jae .unclosed
    cmp byte [r14], ']'
    jne .close
    mov rdi, rbx
    lea rsi, [r12 + 1]
    mov rdx, r14
    sub rdx, rsi
    call sb_put
    lea r12, [r14 + 1]
    jmp .next
.unclosed:
    mov rdi, rbx
    mov esi, '['
    call sb_putc
    inc r12
    jmp .next
.year:
    PAD dt + DT.year, 4
    jmp .next
.year2:
    mov rax, [dt + DT.year]
    xor edx, edx
    mov ecx, 100
    div rcx
    mov rdi, rbx
    mov rsi, rdx
    mov edx, 2
    call sb_put_pad
    jmp .next
.month_name:
    mov r14d, 9
    jmp .month_text
.month_short:
    mov r14d, 3
.month_text:
    imul rsi, [dt + DT.month], 9
    lea rax, [month_names - 9]
    add rsi, rax
    jmp .text
.weekday:
    mov r14d, 9
    jmp .weekday_text
.weekday3:
    mov r14d, 3
    jmp .weekday_text
.weekday2:
    mov r14d, 2
.weekday_text:
    imul rsi, [dt + DT.wday], 9
    lea rax, [day_names]
    add rsi, rax
.text:                              ; up to r14 bytes, stopping at a NUL
    xor edx, edx
.measure:
    cmp rdx, r14
    jae .measured
    cmp byte [rsi + rdx], 0
    je .measured
    inc rdx
    jmp .measure
.measured:
    mov rdi, rbx
    call sb_put
    jmp .next
.month2:
    PAD dt + DT.month, 2
    jmp .next
.month:
    NUMBER [dt + DT.month]
    jmp .next
.day2:
    PAD dt + DT.day, 2
    jmp .next
.day:
    NUMBER [dt + DT.day]
    jmp .next
.weekday_number:
    NUMBER [dt + DT.wday]
    jmp .next
.hour2:
    PAD dt + DT.hour, 2
    jmp .next
.hour:
    NUMBER [dt + DT.hour]
    jmp .next
.twelve2:
    mov r14d, 2
    jmp .twelve_hour
.twelve:
    mov r14d, 1
.twelve_hour:
    mov rax, [dt + DT.hour]
    xor edx, edx
    mov ecx, 12
    div rcx
    test rdx, rdx
    cmovz rdx, rcx
    mov rdi, rbx
    mov rsi, rdx
    mov rdx, r14
    call sb_put_pad
    jmp .next
.minute2:
    PAD dt + DT.min, 2
    jmp .next
.minute:
    NUMBER [dt + DT.min]
    jmp .next
.second2:
    PAD dt + DT.sec, 2
    jmp .next
.second:
    NUMBER [dt + DT.sec]
    jmp .next
.millis:
    mov rdi, rbx
    mov rsi, r15
    mov edx, 3
    call sb_put_pad
    jmp .next
.zone:
    mov rdi, rbx
    SBL "+00:00"
    jmp .next
.zone_short:
    mov rdi, rbx
    SBL "+0000"
    jmp .next
.meridiem_upper:
    mov r14, "AMPM"
    jmp .which_half
.meridiem:
    mov r14, "ampm"
.which_half:
    cmp qword [dt + DT.hour], 12
    jb .put_half
    shr r14, 16
.put_half:
    push r14
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 2
    call sb_put
    pop r14
    jmp .next
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

struc FN
    .sb     resq 1
    .format resq 2
    .orig   resq 2
    .count  resq 1
endstruc

; format_name(sb, format, format_len, original, original_len, attempt,
;             now_ms [stack]) -> 1 | 0 when no name can be made
; attempt > 0 only matters for dates, which get a "-N" suffix.
FUNC format_name
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, FN_size
    mov rbx, rdi                    ; sb
    mov [rsp + FN.format], rsi
    mov [rsp + FN.format + 8], rdx
    mov [rsp + FN.orig], rcx
    mov [rsp + FN.orig + 8], r8
    mov [rsp + FN.count], r9
%macro FORMAT_IS 2
    mov rdi, [rsp + FN.format]
    mov rsi, [rsp + FN.format + 8]
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz %2
%endmacro
    FORMAT_IS f_date, .date
    FORMAT_IS f_uuid, .uuid
    FORMAT_IS f_name, .name
    FORMAT_IS f_words, .words
    FORMAT_IS f_gfycat, .words

    ; random characters
    mov r12, [st_files_length]
    mov eax, 200                    ; a file name cannot be longer anyway
    cmp r12, rax
    cmova r12, rax
    test r12, r12
    jz .no
    lea rdi, [r12 + 8]
    call ralloc
    mov r13, rax
    mov rdi, rax
    mov rsi, r12
    call random_chars
    test rax, rax
    jnz .no
    mov rdi, rbx
    SBM r13, r12
    jmp .yes
.uuid:
    mov edi, 48
    call ralloc
    mov r13, rax
    mov rdi, rax
    call make_uuid
    mov rdi, rbx
    SBM r13, 36
    jmp .yes
.words:
    mov r12, [st_words_num]
    cmp r12, 16
    ja .no
.adjective:
    test r12, r12
    jz .animal
    mov rdi, rbx
    lea rsi, [adjectives]
    mov edx, adjectives_len
    call random_word
    mov rdi, rbx
    SBM [st_words_sep], [st_words_sep + 8]
    dec r12
    jmp .adjective
.animal:
    mov rdi, rbx
    lea rsi, [animals]
    mov edx, animals_len
    call random_word
    jmp .yes
.name:
    mov r12, [rsp + FN.orig]
    mov r13, [rsp + FN.orig + 8]
    mov rdi, r12
    mov rsi, r13
    call sanitize_filename
    test eax, eax
    jz .no
    mov rdi, r12
    mov rsi, r13
    call get_extension
    sub r13, rdx
    jz .no
    mov rdi, rbx
    SBM r12, r13
    jmp .yes
.date:
    mov rax, [rsp + FN_size + 48]   ; now_ms
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov r12, rax                    ; seconds
    mov r13, rdx                    ; milliseconds
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call format_date
    cmp qword [rsp + FN.count], 0
    je .yes
    ; "-N" goes before the extension-like tail when URLs can drop it
    mov r14, [rbx + SB.len]         ; end of the stem
    cmp qword [st_extensionless], 0
    je .suffix
    mov rdi, [rbx + SB.ptr]
    mov rsi, r14
    call stem_len
    mov r14, rax
.suffix:
    mov r15, [rbx + SB.len]
    sub r15, r14                    ; tail length
    lea rdi, [r15 + 16]
    call ralloc
    mov r13, rax
    mov rdi, rax
    mov rsi, [rbx + SB.ptr]
    add rsi, r14
    mov rdx, r15
    call mem_copy
    mov [rbx + SB.len], r14
    mov rdi, rbx
    SBL "-"
    mov rsi, [rsp + FN.count]
    call sb_put_u64
    SBM r13, r15
.yes:
    mov eax, 1
    cmp qword [rbx + SB.overflow], 0
    je .out
.no:
    xor eax, eax
.out:
    add rsp, FN_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
