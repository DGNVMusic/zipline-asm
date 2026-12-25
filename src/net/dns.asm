; Host names to IPv4 addresses: a literal address, /etc/hosts, then the name
; servers of /etc/resolv.conf over UDP (TCP when the answer is cut short), with
; its search list and ndots.

%include "macros.inc"

extern parse_ipv4, parse_u64, mem_eq_nocase, mem_copy, read_file, random_bytes, send_all

%define SERVERS_MAX  3
%define SEARCH_MAX   6
%define ATTEMPTS     2
%define TIMEOUT      2              ; seconds for each query
%define NAME_MAX     253
%define FILE_MAX     (64 << 10)
%define PACKET_MAX   4096

section .rodata
LSTR localhost, "localhost"
LSTR k_nameserver, "nameserver"
LSTR k_search, "search"
LSTR k_domain, "domain"
LSTR k_options, "options"
LSTR k_ndots, "ndots:"
default_hosts:  db "/etc/hosts", 0
default_resolv: db "/etc/resolv.conf", 0

section .data
align 8
; tests point these elsewhere
global dns_hosts_path, dns_resolv_path, dns_port
dns_hosts_path:  dq default_hosts
dns_resolv_path: dq default_resolv
dns_port:        dq 53

section .bss align=16
file:     resb FILE_MAX
servers:  resd SERVERS_MAX
nservers: resq 1
search:   resq 2 * SEARCH_MAX       ; slices into file
nsearch:  resq 1
ndots:    resq 1
candidate: resb 2 * NAME_MAX + 8
packet:   resb PACKET_MAX
query:    resb 320
query_len: resq 1

section .text

; next_word(rsi = position, rdx = end of line) -> rax = word, rcx = its
; length (0 at the end), rsi = after it
next_word:
.skip:
    cmp rsi, rdx
    jae .none
    cmp byte [rsi], ' '
    ja .start
    inc rsi
    jmp .skip
.start:
    mov rax, rsi
.word:
    inc rsi
    cmp rsi, rdx
    jae .end
    cmp byte [rsi], ' '
    ja .word
.end:
    mov rcx, rsi
    sub rcx, rax
    ret
.none:
    mov rax, rsi
    xor ecx, ecx
    ret

; next_line(r12 = position, r13 = end of file) -> rsi = line, rdx = its end
; before any comment, r12 = the next line; CF set at the end of the file
next_line:
    cmp r12, r13
    jae .none
    mov rsi, r12
    xor edx, edx                    ; where a comment starts
.scan:
    cmp r12, r13
    jae .end
    mov al, [r12]
    cmp al, 10
    je .newline
    cmp al, '#'
    je .comment
    cmp al, ';'
    je .comment
    inc r12
    jmp .scan
.comment:
    test rdx, rdx
    jnz .skip
    mov rdx, r12
.skip:
    inc r12
    jmp .scan
.newline:
    test rdx, rdx
    jnz .past
    mov rdx, r12
.past:
    inc r12
    clc
    ret
.end:
    test rdx, rdx
    jnz .done
    mov rdx, r12
.done:
    clc
    ret
.none:
    stc
    ret

; load(rdi = path) -> rax = length | 0
load:
    mov rsi, file
    mov edx, FILE_MAX
    call read_file
    test rax, rax
    jns .ok
    xor eax, eax
.ok:
    ret

; from_hosts(r14 = name, r15 = length) -> rax = address | -1
from_hosts:
    push rbx
    push r12
    push r13
    sub rsp, 32
    mov rdi, [dns_hosts_path]
    call load
    lea r12, [file]
    lea r13, [r12 + rax]
.line:
    call next_line
    jc .none
    mov [rsp], rdx                  ; end of line
    call next_word
    test rcx, rcx
    jz .line
    mov [rsp + 8], rsi
    mov rdi, rax
    mov rsi, rcx
    call parse_ipv4
    mov rsi, [rsp + 8]
    test rax, rax
    js .line
    mov rbx, rax                    ; address
.name:
    mov rdx, [rsp]
    call next_word
    test rcx, rcx
    jz .line
    mov [rsp + 8], rsi
    mov rdi, rax
    mov rsi, rcx
    mov rdx, r14
    mov rcx, r15
    call mem_eq_nocase
    mov rsi, [rsp + 8]
    test eax, eax
    jz .name
    mov rax, rbx
    jmp .out
.none:
    mov rax, -1
.out:
    add rsp, 32
    pop r13
    pop r12
    pop rbx
    ret

; resolv(): servers, search list and ndots. The list's slices stay valid until
; the file buffer is used again.
resolv:
    push rbx
    push r12
    push r13
    sub rsp, 32
    mov qword [nservers], 0
    mov qword [nsearch], 0
    mov qword [ndots], 1
    mov rdi, [dns_resolv_path]
    call load
    lea r12, [file]
    lea r13, [r12 + rax]
.line:
    call next_line
    jc .done
    mov [rsp], rdx
    call next_word
    test rcx, rcx
    jz .line
    mov [rsp + 8], rsi
    mov [rsp + 16], rax
    mov [rsp + 24], rcx
%macro KEYWORD 2                    ; word, label
    mov rdi, [rsp + 16]
    mov rsi, [rsp + 24]
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq_nocase
    test eax, eax
    jnz %2
%endmacro
    KEYWORD k_nameserver, .nameserver
    KEYWORD k_search, .search
    KEYWORD k_domain, .search
    KEYWORD k_options, .options
    jmp .line
.nameserver:
    mov rsi, [rsp + 8]
    mov rdx, [rsp]
    call next_word
    mov rdi, rax
    mov rsi, rcx
    call parse_ipv4
    test rax, rax
    js .line                        ; an IPv6 server: not used
    mov rcx, [nservers]
    cmp rcx, SERVERS_MAX
    jae .line
    lea rdx, [servers]
    mov [rdx + 4 * rcx], eax
    inc qword [nservers]
    jmp .line
.search:                            ; the last such line wins
    mov qword [nsearch], 0
    mov rsi, [rsp + 8]
.domain:
    mov rdx, [rsp]
    call next_word
    test rcx, rcx
    jz .line
    mov rbx, [nsearch]
    cmp rbx, SEARCH_MAX
    jae .line
    cmp byte [rax + rcx - 1], '.'
    jne .keep
    dec rcx
    jz .domain
.keep:
    shl rbx, 4
    lea rdx, [search]
    mov [rdx + rbx], rax
    mov [rdx + rbx + 8], rcx
    inc qword [nsearch]
    jmp .domain
.options:
    mov rsi, [rsp + 8]
.option:
    mov rdx, [rsp]
    call next_word
    test rcx, rcx
    jz .line
    cmp rcx, k_ndots_len
    jbe .option
    mov [rsp + 8], rsi
    mov rbx, rax
    mov [rsp + 24], rcx
    mov rdi, rax
    mov esi, k_ndots_len
    lea rdx, [k_ndots]
    mov ecx, k_ndots_len
    call mem_eq_nocase
    mov rsi, [rsp + 8]
    test eax, eax
    jz .option
    lea rdi, [rbx + k_ndots_len]
    mov rsi, [rsp + 24]
    sub rsi, k_ndots_len
    call parse_u64
    mov rsi, [rsp + 8]
    test rax, rax
    js .option
    mov [ndots], rax
    jmp .option
.done:
    cmp qword [nservers], 0
    jne .out
    mov dword [servers], 0x0100007f ; as libc: the local machine
    mov qword [nservers], 1
.out:
    add rsp, 32
    pop r13
    pop r12
    pop rbx
    ret

; encode(rdi = name, rsi = length) -> 0 | -EINVAL: a query for its A records in
; query, with a fresh id
encode:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    test r12, r12
    jz .bad
    cmp r12, NAME_MAX
    ja .bad
    lea rdi, [query]
    mov esi, 2
    call random_bytes
    mov dword [query + 2], 0x01000001   ; recursion desired, one question
    mov dword [query + 6], 0
    mov word [query + 10], 0
    lea rdi, [query + 12]
    xor ecx, ecx                    ; position in the name
.label:
    mov r13, rdi                    ; the length byte
    inc rdi
    xor edx, edx
.char:
    cmp rcx, r12
    jae .end_label
    mov al, [rbx + rcx]
    inc rcx
    cmp al, '.'
    je .end_label
    cmp al, '-'
    je .keep
    cmp al, '_'
    je .keep
    cmp al, '0'
    jb .bad
    cmp al, '9'
    jbe .keep
    mov r8b, al
    or r8b, 32
    cmp r8b, 'a'
    jb .bad
    cmp r8b, 'z'
    ja .bad
.keep:
    mov [rdi], al
    inc rdi
    inc edx
    cmp edx, 63
    ja .bad
    jmp .char
.end_label:
    test edx, edx
    jz .bad
    mov [r13], dl
    cmp rcx, r12
    jb .label
    mov byte [rdi], 0
    mov dword [rdi + 1], 0x01000100     ; type A, class IN
    add rdi, 5
    lea rax, [query]
    sub rdi, rax
    mov [query_len], rdi
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop r13
    pop r12
    pop rbx
    ret

; skip_name(rsi = position, rdx = end) -> rsi past it, CF when it runs out
skip_name:
    cmp rsi, rdx
    jae .bad
    movzx eax, byte [rsi]
    test al, al
    jz .root
    cmp al, 0xc0
    jae .pointer
    lea rsi, [rsi + rax + 1]
    jmp skip_name
.pointer:
    add rsi, 2
    jmp .check
.root:
    inc rsi
.check:
    cmp rsi, rdx
    ja .bad
    clc
    ret
.bad:
    stc
    ret

; answer(rsi = length of packet) -> rax = address | -ENOENT no such name or no
; address | -EAGAIN cut short | -EBADMSG not an answer to this query | -EIO
answer:
    cmp rsi, [query_len]
    jb .not_ours
    lea rdx, [packet + rsi]         ; end
    movzx eax, word [query]
    cmp [packet], ax
    jne .not_ours
    test byte [packet + 2], 0x80    ; a response
    jz .not_ours
    cmp word [packet + 4], 0x0100   ; one question
    jne .not_ours
    push rsi
    push rdx
    lea rdi, [packet + 12]
    mov rsi, [query_len]
    sub rsi, 12
    mov rcx, rsi
    push rdx
    lea rdx, [query + 12]
    call mem_eq_nocase              ; the question, as asked
    pop rdx
    mov ecx, eax
    pop rdx
    pop rsi
    test ecx, ecx
    jz .not_ours
    test byte [packet + 2], 0x02    ; truncated
    jnz .short
    mov al, [packet + 3]
    and al, 0x0f
    cmp al, 3
    je .none
    test al, al
    jnz .failed
    movzx ecx, word [packet + 6]
    xchg cl, ch                     ; answers
    lea rsi, [packet]
    add rsi, [query_len]
.record:
    test ecx, ecx
    jz .none
    dec ecx
    call skip_name
    jc .failed
    lea rax, [rsi + 10]
    cmp rax, rdx
    ja .failed
    movzx r8d, word [rsi + 8]       ; data length
    ror r8w, 8
    lea rax, [rsi + 10 + r8]
    cmp rax, rdx
    ja .failed
    cmp dword [rsi], 0x01000100     ; type A, class IN
    jne .next
    cmp r8d, 4
    jne .next
    mov eax, [rsi + 10]
    ret
.next:
    lea rsi, [rsi + 10 + r8]
    jmp .record
.none:
    mov rax, -ENOENT
    ret
.short:
    mov rax, -EAGAIN
    ret
.not_ours:
    mov rax, -EBADMSG
    ret
.failed:
    mov rax, -EIO
    ret

; open_to(rdi = server, rsi = socket type) -> fd | -errno: connected, with a
; time limit
open_to:
    push rbx
    push r12
    push r13
    sub rsp, 32
    mov r12, rdi
    mov r13, rsi
    mov edi, AF_INET
    mov rsi, r13
    or rsi, SOCK_CLOEXEC
    xor edx, edx
    SYSCALL SYS_socket
    test rax, rax
    js .out
    mov rbx, rax
    mov qword [rsp], TIMEOUT
    mov qword [rsp + 8], 0
%macro LIMIT 1
    mov rdi, rbx
    mov esi, SOL_SOCKET
    mov edx, %1
    mov r10, rsp
    mov r8d, 16
    SYSCALL SYS_setsockopt
%endmacro
    LIMIT SO_RCVTIMEO
    LIMIT SO_SNDTIMEO
    mov word [rsp], AF_INET
    mov rax, [dns_port]
    xchg al, ah
    mov [rsp + 2], ax
    mov [rsp + 4], r12d
    mov qword [rsp + 8], 0
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 16
    SYSCALL SYS_connect
    test rax, rax
    js .close
    mov rax, rbx
    jmp .out
.close:
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    add rsp, 32
    pop r13
    pop r12
    pop rbx
    ret

; over_udp(rdi = server) -> as answer, or -ETIMEDOUT
over_udp:
    push rbx
    push r12
    push r13
    mov esi, SOCK_DGRAM
    call open_to
    test rax, rax
    js .out
    mov rbx, rax
    mov rdi, rbx
    lea rsi, [query]
    mov rdx, [query_len]
    xor ecx, ecx
    call send_all
    mov r13d, 8                     ; strays that do not match the query
.receive:
    mov r12, -ETIMEDOUT
    dec r13d
    js .close
    mov rdi, rbx
    lea rsi, [packet]
    mov edx, PACKET_MAX
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    SYSCALL SYS_recvfrom
    cmp rax, -EINTR
    je .receive
    test rax, rax
    js .close
    mov rsi, rax
    call answer
    cmp rax, -EBADMSG
    je .receive
    mov r12, rax
.close:
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    pop r13
    pop r12
    pop rbx
    ret

; receive(rdi = fd, rsi = buffer, rdx = exactly this many) -> 0 | -errno
receive:
    mov r8, rsi
    mov r9, rdx
.more:
    test r9, r9
    jz .done
    mov rsi, r8
    mov rdx, r9
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .more
    test rax, rax
    jle .fail
    add r8, rax
    sub r9, rax
    jmp .more
.done:
    xor eax, eax
    ret
.fail:
    mov rax, -ETIMEDOUT
    ret

; over_tcp(rdi = server) -> as answer
over_tcp:
    push rbx
    push r12
    sub rsp, 8
    mov esi, SOCK_STREAM
    call open_to
    test rax, rax
    js .out
    mov rbx, rax
    mov rax, [query_len]
    xchg al, ah
    mov [rsp], ax
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 2
    mov ecx, MSG_MORE
    call send_all
    mov rdi, rbx
    lea rsi, [query]
    mov rdx, [query_len]
    xor ecx, ecx
    call send_all
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 2
    call receive
    test rax, rax
    mov r12, rax
    jnz .close
    movzx eax, word [rsp]
    xchg al, ah
    mov r12, -EBADMSG
    cmp eax, PACKET_MAX
    ja .close
    mov [rsp], rax
    mov rdi, rbx
    lea rsi, [packet]
    mov rdx, rax
    call receive
    mov r12, rax
    test rax, rax
    jnz .close
    mov rsi, [rsp]
    call answer
    mov r12, rax
.close:
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; ask(rdi = name, rsi = length) -> rax = address | -errno: every server,
; twice over, until one answers
ask:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    call encode
    test rax, rax
    jnz .out
    mov r14, -ETIMEDOUT
    xor r12d, r12d                  ; attempt
.attempt:
    cmp r12d, ATTEMPTS
    jae .failed
    xor r13d, r13d                  ; server
.server:
    cmp r13, [nservers]
    jae .next_attempt
    lea rax, [servers]
    mov ebx, [rax + 4 * r13]
    mov rdi, rbx
    call over_udp
    cmp rax, -EAGAIN
    jne .got
    mov rdi, rbx
    call over_tcp
.got:
    test rax, rax
    jns .out
    cmp rax, -ENOENT
    je .out
    mov r14, rax
    inc r13
    jmp .server
.next_attempt:
    inc r12d
    jmp .attempt
.failed:
    mov rax, r14
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; dns_resolve(name, len) -> rax = IPv4 address in network byte order | -errno
; -ENOENT: there is no such host.
FUNC dns_resolve
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r14, rdi
    mov r15, rsi
    call parse_ipv4                 ; (rdi, rsi)
    test rax, rax
    jns .out
    test r15, r15
    jz .invalid
    xor ebp, ebp                    ; 1 when the name ends in a dot
    cmp byte [r14 + r15 - 1], '.'
    jne .hosts
    dec r15
    jz .invalid
    mov ebp, 1
.hosts:
    cmp r15, NAME_MAX
    ja .invalid
    call from_hosts
    cmp rax, -1
    jne .out
    mov rdi, r14
    mov rsi, r15
    lea rdx, [localhost]
    mov ecx, localhost_len
    call mem_eq_nocase
    test eax, eax
    jz .servers
    mov eax, 0x0100007f
    jmp .out
.servers:
    call resolv
    xor ecx, ecx                    ; dots
    xor eax, eax
.count:
    cmp rcx, r15
    jae .counted
    cmp byte [r14 + rcx], '.'
    sete dl
    movzx edx, dl
    add rax, rdx
    inc rcx
    jmp .count
.counted:
    ; r12 walks the candidates: -1 is the name as it is, 0.. are with suffixes
    xor r13d, r13d                  ; 1: try the bare name first
    test ebp, ebp
    jnz .bare_only
    cmp rax, [ndots]
    setae r13b
    xor r12d, r12d
    test r13d, r13d
    jz .suffixed
    mov rdi, r14
    mov rsi, r15
    call ask
    cmp rax, -ENOENT
    jne .out
.suffixed:
    cmp r12, [nsearch]
    jae .after
    mov rcx, r12
    shl rcx, 4
    lea rax, [search]
    cmp qword [rax + rcx + 8], NAME_MAX
    jbe .fits
    inc r12
    jmp .suffixed
.fits:
    lea rdi, [candidate]
    mov rsi, r14
    mov rdx, r15
    call mem_copy
    mov byte [rax], '.'
    lea rdi, [rax + 1]
    mov rcx, r12
    shl rcx, 4
    lea rax, [search]
    mov rsi, [rax + rcx]
    mov rdx, [rax + rcx + 8]
    mov rbx, rdx
    call mem_copy
    lea rsi, [r15 + rbx + 1]
    inc r12
    cmp rsi, NAME_MAX
    ja .suffixed
    lea rdi, [candidate]
    call ask
    cmp rax, -ENOENT
    jne .out
    jmp .suffixed
.after:
    test r13d, r13d
    jnz .none
.bare_only:
    mov rdi, r14
    mov rsi, r15
    call ask
    jmp .out
.none:
    mov rax, -ENOENT
    jmp .out
.invalid:
    mov rax, -EINVAL
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
