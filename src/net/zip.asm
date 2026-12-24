; A ZIP archive written straight to the socket. Entries are stored, not
; compressed, so the length of the whole archive is known before it is sent.
; ZIP64 records are added where sizes, offsets or the entry count need them.
;
;   zip = zip_new(capacity)
;   zip_add(zip, path, name, name_len)      ; skipped when the file is not there
;   zip_has(zip, name, name_len)            ; is that name taken already?
;   zip_reply(zip)                          ; becomes the response body
;   zip_save(zip, fd)                       ; or is written to a file

%include "macros.inc"
%include "structs.inc"
%include "http.inc"

extern write_all
extern response, send_all, ralloc, time_now, time_civil, mem_eq

%define CHUNK       (64 * 1024)
%define LIMIT32     0xffffffff
%define LIMIT16     0xffff
%define UTF8_NAMES  0x0800
%define MADE_BY     0x031e          ; unix, version 3.0
%define ATTRIBUTES  (0o100644 << 16)
%define ST_MODE     24
%define ST_SIZE     48
%define STAT_SIZE   144

struc ZIP
    .count    resq 1
    .capacity resq 1
    .entries  resq 1
    .date     resq 1                ; MS-DOS time and date
    .longest  resq 1                ; name
    .names    resq 1                ; bytes of all names
    .cd_at    resq 1
    .buffer   resq 1
    .header   resq 1
endstruc

struc ENTRY
    .path   resq 1
    .name   resq 1
    .nlen   resq 1
    .size   resq 1
    .offset resq 1
    .crc    resq 1
endstruc

section .rodata
LSTR type_zip, "application/zip"

section .bss align=16
crc_table: resd 8 * 256
crc_ready: resq 1

section .bss align=8
to_file: resq 1             ; zip_send writes a file, not a socket

section .text

%macro W16 1
    mov word [rdi], %1
    add rdi, 2
%endmacro
%macro W32 1
    mov dword [rdi], %1
    add rdi, 4
%endmacro
%macro W64 1
    mov qword [rdi], %1
    add rdi, 8
%endmacro

crc_init:
    cmp qword [crc_ready], 0
    jne .out
    lea r8, [crc_table]
    xor ecx, ecx
.first:
    mov eax, ecx
    mov edx, 8
.bit:
    shr eax, 1
    jnc .even
    xor eax, 0xedb88320
.even:
    dec edx
    jnz .bit
    mov [r8 + rcx * 4], eax
    inc ecx
    cmp ecx, 256
    jb .first
    ; table k is table k-1 moved on by one byte of zeros
.other:
    mov eax, [r8 + rcx * 4 - 1024]
    movzx edx, al
    shr eax, 8
    xor eax, [r8 + rdx * 4]
    mov [r8 + rcx * 4], eax
    inc ecx
    cmp ecx, 8 * 256
    jb .other
    mov qword [crc_ready], 1
.out:
    ret

; TAKE table, register_byte: fold one table entry into r9d
%macro TAKE 2
    movzx ecx, %2
    xor r9d, [r8 + rcx * 4 + (%1) * 1024]
%endmacro

; crc32_update(crc, ptr, len) -> eax: the CRC-32 of ZIP, continued from crc
; (start with 0)
FUNC crc32_update
    push rdi
    push rsi
    push rdx
    call crc_init
    pop rdx
    pop rsi
    pop rdi
    lea r8, [crc_table]
    mov eax, edi
    not eax
.eight:
    cmp rdx, 8
    jb .one
    mov r10, [rsi]
    xor r9d, r9d
    xor eax, r10d
    TAKE 7, al
    TAKE 6, ah
    shr eax, 16
    TAKE 5, al
    TAKE 4, ah
    shr r10, 32
    mov eax, r10d
    TAKE 3, al
    TAKE 2, ah
    shr eax, 16
    TAKE 1, al
    TAKE 0, ah
    mov eax, r9d
    add rsi, 8
    sub rdx, 8
    jmp .eight
.one:
    test rdx, rdx
    jz .out
    movzx ecx, byte [rsi]
    xor cl, al
    shr eax, 8
    xor eax, [r8 + rcx * 4]
    inc rsi
    dec rdx
    jmp .one
.out:
    not eax
    ret

; zip_new(capacity) -> an empty archive for at most that many entries
FUNC zip_new
    push rbx
    push r12
    sub rsp, DT_size + 8
    mov r12, rdi
    mov edi, ZIP_size
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov ecx, ZIP_size / 8
    xor eax, eax
    rep stosq
    mov [rbx + ZIP.capacity], r12
    imul rdi, r12, ENTRY_size
    add rdi, 16
    call ralloc
    mov [rbx + ZIP.entries], rax
    ; every entry is dated now
    call time_now
    mov rdi, rax
    mov rsi, rsp
    call time_civil
    mov rax, [rsp + DT.year]
    sub rax, 1980
    shl rax, 4
    or rax, [rsp + DT.month]
    shl rax, 5
    or rax, [rsp + DT.day]
    shl rax, 5
    or rax, [rsp + DT.hour]
    shl rax, 6
    or rax, [rsp + DT.min]
    shl rax, 5
    mov rcx, [rsp + DT.sec]
    shr rcx, 1
    or rax, rcx
    mov [rbx + ZIP.date], rax
    mov rax, rbx
    add rsp, DT_size + 8
    pop r12
    pop rbx
    ret

; zip_count(zip) -> entries added
FUNC zip_count
    mov rax, [rdi + ZIP.count]
    ret

; zip_add(zip, path, name, name_len) -> 1 | 0 when the path is not a file
; The path (a C string) and the name must last until the reply is sent.
FUNC zip_add
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, STAT_SIZE + 16
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rax, [rbx + ZIP.count]
    cmp rax, [rbx + ZIP.capacity]
    jae .no
    cmp r14, LIMIT16
    jae .no
    mov edi, AT_FDCWD
    mov rsi, r12
    mov rdx, rsp
    xor r10d, r10d
    SYSCALL SYS_newfstatat
    test rax, rax
    jnz .no
    mov eax, [rsp + ST_MODE]
    and eax, 0xf000
    cmp eax, 0x8000
    jne .no
    mov rax, [rbx + ZIP.count]
    imul r15, rax, ENTRY_size
    add r15, [rbx + ZIP.entries]
    mov [r15 + ENTRY.path], r12
    mov [r15 + ENTRY.name], r13
    mov [r15 + ENTRY.nlen], r14
    mov rax, [rsp + ST_SIZE]
    mov [r15 + ENTRY.size], rax
    inc qword [rbx + ZIP.count]
    add [rbx + ZIP.names], r14
    cmp r14, [rbx + ZIP.longest]
    jbe .yes
    mov [rbx + ZIP.longest], r14
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, STAT_SIZE + 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; zip_has(zip, name, len) -> 1 when an entry has that name
FUNC zip_has
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13, rdx
    mov r14, [rdi + ZIP.entries]
    mov r15, [rdi + ZIP.count]
.entry:
    xor eax, eax
    test r15, r15
    jz .out
    mov rdi, [r14 + ENTRY.name]
    mov rsi, [r14 + ENTRY.nlen]
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    jnz .out
    add r14, ENTRY_size
    dec r15
    jmp .entry
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; a size from here on needs ZIP64 (clobbers rax)
%macro WIDE_SIZE 1
    mov eax, LIMIT32
    cmp %1, rax
%endmacro

; directory(zip, out) -> rax = the bytes written: the central directory and
; the records that end the archive
directory:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov rdi, rsi                    ; cursor
    mov r15, rsi                    ; start
    mov r12, [rbx + ZIP.entries]
    xor r13d, r13d
.entry:
    cmp r13, [rbx + ZIP.count]
    jae .end
    ; how many 8-byte values go in the ZIP64 field
    xor r14d, r14d
    WIDE_SIZE [r12 + ENTRY.size]
    jb .offset_counted
    mov r14d, 2
.offset_counted:
    WIDE_SIZE [r12 + ENTRY.offset]
    jb .counted
    inc r14d
.counted:
    W32 0x02014b50
    W16 MADE_BY
    mov eax, 20
    mov ecx, 45
    test r14d, r14d
    cmovnz eax, ecx
    W16 ax
    W16 UTF8_NAMES
    W16 0                           ; stored
    mov eax, [rbx + ZIP.date]
    W32 eax
    mov eax, [r12 + ENTRY.crc]
    W32 eax
    mov eax, LIMIT32
    mov rcx, [r12 + ENTRY.size]
    cmp rcx, rax
    cmovb rax, rcx
    W32 eax
    W32 eax
    mov rax, [r12 + ENTRY.nlen]
    W16 ax
    xor eax, eax
    test r14d, r14d
    jz .extra_known
    lea eax, [r14 * 8 + 4]
.extra_known:
    W16 ax
    W16 0                           ; comment
    W16 0                           ; disk
    W16 0                           ; internal attributes
    W32 ATTRIBUTES
    mov eax, LIMIT32
    mov rcx, [r12 + ENTRY.offset]
    cmp rcx, rax
    cmovb rax, rcx
    W32 eax
    mov rsi, [r12 + ENTRY.name]
    mov rcx, [r12 + ENTRY.nlen]
    rep movsb
    test r14d, r14d
    jz .next
    W16 1
    lea eax, [r14 * 8]
    W16 ax
    mov rax, [r12 + ENTRY.size]
    mov ecx, LIMIT32
    cmp rax, rcx
    jb .wide_offset
    W64 rax
    W64 rax
.wide_offset:
    mov rax, [r12 + ENTRY.offset]
    cmp rax, rcx
    jb .next
    W64 rax
.next:
    add r12, ENTRY_size
    inc r13
    jmp .entry
.end:
    mov r12, rdi
    sub r12, r15                    ; the directory's size
    mov r13, [rbx + ZIP.cd_at]
    mov r14, [rbx + ZIP.count]
    cmp r14, LIMIT16
    jae .zip64
    mov eax, LIMIT32
    cmp r13, rax
    jae .zip64
    cmp r12, rax
    jb .plain
.zip64:
    W32 0x06064b50
    W64 44
    W16 MADE_BY
    W16 45
    W32 0
    W32 0
    W64 r14
    W64 r14
    W64 r12
    W64 r13
    W32 0x07064b50                  ; where that record is
    W32 0
    lea rax, [r13 + r12]
    W64 rax
    W32 1
.plain:
    W32 0x06054b50
    W16 0
    W16 0
    mov eax, LIMIT16
    cmp r14, rax
    cmovb rax, r14
    W16 ax
    W16 ax
    mov eax, LIMIT32
    cmp r12, rax
    cmovb rax, r12
    W32 eax
    mov eax, LIMIT32
    cmp r13, rax
    cmovb rax, r13
    W32 eax
    W16 0
    mov rax, rdi
    sub rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; put(fd, ptr, len, send flags) -> 0 | -errno: to a socket or to a file
put:
    cmp qword [to_file], 0
    je send_all
    jmp write_all

; layout(zip) -> rax = the length of the whole archive
layout:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    ; where every entry and the directory begin
    mov r12, [rbx + ZIP.entries]
    xor r13d, r13d                  ; offset
    xor ecx, ecx
.entry:
    cmp rcx, [rbx + ZIP.count]
    jae .placed
    mov [r12 + ENTRY.offset], r13
    add r13, 30
    add r13, [r12 + ENTRY.nlen]
    add r13, [r12 + ENTRY.size]
    WIDE_SIZE [r12 + ENTRY.size]
    jb .next
    add r13, 20
.next:
    add r12, ENTRY_size
    inc rcx
    jmp .entry
.placed:
    mov [rbx + ZIP.cd_at], r13

    mov rax, [rbx + ZIP.count]
    imul rdi, rax, 46 + 28
    add rdi, [rbx + ZIP.names]
    add rdi, 128
    call ralloc
    mov [rbx + ZIP.buffer], rax
    mov rdi, [rbx + ZIP.longest]
    add rdi, 64
    call ralloc
    mov [rbx + ZIP.header], rax
    ; the directory's length does not depend on the checksums, still unknown
    mov rdi, rbx
    mov rsi, [rbx + ZIP.buffer]
    call directory
    add rax, r13
    pop r13
    pop r12
    pop rbx
    ret

; zip_reply(zip): the response becomes this archive
FUNC zip_reply
    push rbx
    mov rbx, rdi
    call layout
    mov qword [response + RES.status], 200
    lea rcx, [type_zip]
    mov [response + RES.ctype_ptr], rcx
    mov qword [response + RES.ctype_len], type_zip_len
    mov [response + RES.file_len], rax
    lea rcx, [zip_send]
    mov [response + RES.stream], rcx
    mov [response + RES.stream_arg], rbx
    pop rbx
    ret

; zip_save(zip, fd) -> rax = 0 | -errno, rdx = the archive's length
FUNC zip_save
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    call layout
    mov r13, rax
    mov qword [to_file], 1
    mov rdi, r12
    mov rsi, rbx
    call zip_send
    mov qword [to_file], 0
    mov rdx, r13
    pop r13
    pop r12
    pop rbx
    ret

; checksum(fd, size, buffer) -> rax = the CRC-32 | -errno
checksum:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi                    ; size
    mov r13, rdx                    ; buffer
    xor r14d, r14d                  ; read
    xor r15d, r15d                  ; crc
.more:
    cmp r14, r12
    jae .done
    mov rdx, r12
    sub rdx, r14
    mov eax, CHUNK
    cmp rdx, rax
    cmova rdx, rax
    mov rdi, rbx
    mov rsi, r13
    mov r10, r14
    SYSCALL SYS_pread64
    cmp rax, -EINTR
    je .more
    test rax, rax
    js .out
    jz .short
    add r14, rax
    mov edi, r15d
    mov rsi, r13
    mov rdx, rax
    call crc32_update
    mov r15d, eax
    jmp .more
.short:
    mov rax, -EIO                   ; shorter than it was
    jmp .out
.done:
    mov eax, r15d
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; send_entry(sock, zip, entry, fd) -> 0 | -errno: its local header and bytes
send_entry:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16                     ; [0] the offset sendfile keeps
    mov rbx, rdi                    ; socket
    mov r12, rsi                    ; zip
    mov r13, rdx                    ; entry
    mov r14, rcx                    ; file
    mov rdx, [r12 + ZIP.buffer]
    mov rdi, r14
    mov rsi, [r13 + ENTRY.size]
    call checksum
    test rax, rax
    js .out
    mov [r13 + ENTRY.crc], rax

    mov rdi, [r12 + ZIP.header]
    xor r15d, r15d                  ; ZIP64?
    WIDE_SIZE [r13 + ENTRY.size]
    setae r15b
    W32 0x04034b50
    mov eax, 20
    mov ecx, 45
    test r15d, r15d
    cmovnz eax, ecx
    W16 ax
    W16 UTF8_NAMES
    W16 0
    mov eax, [r12 + ZIP.date]
    W32 eax
    mov eax, [r13 + ENTRY.crc]
    W32 eax
    mov eax, LIMIT32
    mov rcx, [r13 + ENTRY.size]
    cmp rcx, rax
    cmovb rax, rcx
    W32 eax
    W32 eax
    mov rax, [r13 + ENTRY.nlen]
    W16 ax
    imul eax, r15d, 20
    W16 ax
    mov rsi, [r13 + ENTRY.name]
    mov rcx, [r13 + ENTRY.nlen]
    rep movsb
    test r15d, r15d
    jz .written
    W16 1
    W16 16
    mov rax, [r13 + ENTRY.size]
    W64 rax
    W64 rax
.written:
    mov rdx, rdi
    mov rsi, [r12 + ZIP.header]
    sub rdx, rsi
    mov rdi, rbx
    mov ecx, MSG_MORE
    call put
    test rax, rax
    js .out

    mov qword [rsp], 0
    mov r15, [r13 + ENTRY.size]     ; left to send
.body:
    test r15, r15
    jz .done
    mov rdi, rbx
    mov rsi, r14
    mov rdx, rsp
    mov r10, r15
    SYSCALL SYS_sendfile
    cmp rax, -EINTR
    je .body
    test rax, rax
    js .out
    jz .short
    sub r15, rax
    jmp .body
.short:
    mov rax, -EIO
    jmp .out
.done:
    xor eax, eax
.out:
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; zip_send(sock, zip) -> 0 | -errno: the connection is dropped on an error
zip_send:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    ; checksums are read into the start of a buffer big enough for both uses
    mov r15, [r12 + ZIP.buffer]
    mov edi, CHUNK
    call ralloc
    mov [r12 + ZIP.buffer], rax
    mov r13, [r12 + ZIP.entries]
    xor r14d, r14d
.entry:
    cmp r14, [r12 + ZIP.count]
    jae .end
    mov edi, AT_FDCWD
    mov rsi, [r13 + ENTRY.path]
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .out
    push rax
    push rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov rcx, rax
    call send_entry
    pop rdi
    pop rcx
    push rax
    push rax
    SYSCALL SYS_close
    pop rax
    pop rax
    test rax, rax
    js .out
    add r13, ENTRY_size
    inc r14
    jmp .entry
.end:
    mov [r12 + ZIP.buffer], r15
    mov rdi, r12
    mov rsi, r15
    call directory
    mov rdx, rax
    mov rdi, rbx
    mov rsi, r15
    xor ecx, ecx
    call put
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
