; Syntax colouring for code files and fenced blocks. A table says how each
; language comments, quotes and which words it reserves; one scanner does the
; rest. Upstream colours with shiki's grammars, so this agrees with it on
; comments, strings and keywords, not on every shade.
;
; Each line is a <span class="line">, numbered by the style sheet; the tokens in
; it are <span class="c|s|k|n|f|t|v">.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern sb_put, sb_putc, sb_put_u64, mem_eq, mem_eq_nocase

%define F_TRIPLE   1            ; """ and '''
%define F_PRE      2            ; "#include" lines
%define F_NOCASE   4            ; keywords in any case
%define F_MARKUP   8
%define F_DIFF     16
%define F_CSS      32
%define F_JSON     64
%define F_RUST     128          ; ' is a character only when it closes at once
%define F_DASH     256          ; "-" is part of a word
%define F_MULTI    512          ; strings run over lines
%define F_SPACED   1024         ; a line comment needs a space before it
%define F_TYPES    2048         ; Capitalised words are types

struc LANG
    .names    resq 1            ; " js javascript "
    .flags    resq 1
    .line     resq 1            ; up to two comment starts, or ""
    .line2    resq 1
    .open     resq 1            ; a block comment
    .close    resq 1
    .quotes   resq 1
    .keywords resq 1            ; " if else "
endstruc

; LANGUAGE names, flags, line, line2, open, close, quotes, keywords
%macro LANGUAGE 8
section .rodata
%%n: db " ", %1, " ", 0
%%l: db %3, 0
%%m: db %4, 0
%%o: db %5, 0
%%c: db %6, 0
%%q: db %7, 0
%%k: db " ", %8, " ", 0
section .data
    dq %%n, %2, %%l, %%m, %%o, %%c, %%q, %%k
%endmacro

%define JS_WORDS "abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace never new null number of package private protected public readonly return set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield"

section .data
align 8
languages:
    LANGUAGE "js javascript jsx mjs cjs ts typescript tsx", F_MULTI * 0 | F_TYPES, "//", "", "/*", "*/", `"'\``, JS_WORDS
    LANGUAGE "json jsonc json5", F_JSON, "//", "", "/*", "*/", `"`, "true false null"
    LANGUAGE "c h", F_PRE, "//", "", "/*", "*/", `"'`, "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL size_t"
    LANGUAGE "cpp c++ cc cxx hpp", F_PRE | F_TYPES, "//", "", "/*", "*/", `"'`, "alignas alignof and auto bool break case catch char class concept const consteval constexpr constinit const_cast continue co_await co_return co_yield decltype default delete do double dynamic_cast else enum explicit export extern false float for friend goto if inline int long mutable namespace new noexcept not nullptr operator or private protected public register reinterpret_cast requires return short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef typeid typename union unsigned using virtual void volatile wchar_t while override final size_t"
    LANGUAGE "java", F_TYPES, "//", "", "/*", "*/", `"'`, "abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for goto if implements import instanceof int interface long native new null package private protected public record return short static strictfp super switch synchronized this throw throws transient true false try var void volatile while yield"
    LANGUAGE "cs csharp", F_TYPES | F_PRE, "//", "", "/*", "*/", `"'`, "abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double else enum event explicit extern false finally fixed float for foreach goto if implicit in int interface internal is lock long namespace new null object operator out override params private protected public readonly record ref return sbyte sealed short sizeof stackalloc static string struct switch this throw true try typeof uint ulong unchecked unsafe ushort using var virtual void volatile while"
    LANGUAGE "go golang", F_TYPES, "//", "", "/*", "*/", `"'\``, "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var true false nil iota int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 complex64 complex128 byte rune string bool error any"
    LANGUAGE "rs rust", F_RUST | F_TYPES | F_MULTI, "//", "", "/*", "*/", `"'`, "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str"
    LANGUAGE "swift", F_TYPES, "//", "", "/*", "*/", `"`, "actor as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate for func guard if import in init inout internal is let nil open operator private protocol public repeat rethrows return self Self static struct subscript super switch throw throws true try typealias var where while"
    LANGUAGE "kt kotlin", F_TYPES | F_TRIPLE, "//", "", "/*", "*/", `"'`, "abstract actual annotation as break by catch class companion const constructor continue crossinline data do dynamic else enum expect external false final finally for fun get if import in infix init inline inner interface internal is lateinit noinline null object open operator out override package private protected public reified return sealed set super suspend tailrec this throw true try typealias val var vararg when where while"
    LANGUAGE "scala sc", F_TYPES | F_TRIPLE, "//", "", "/*", "*/", `"'`, "abstract case catch class def do else enum export extends false final finally for forSome given if implicit import lazy match new null object override package private protected return sealed super then this throw trait true try type val var while with yield"
    LANGUAGE "groovy gradle", F_TYPES | F_TRIPLE, "//", "", "/*", "*/", `"'`, "abstract as assert boolean break byte case catch char class const continue def default do double else enum extends false final finally float for goto if implements import in instanceof int interface long native new null package private protected public return short static super switch synchronized this throw throws trait true try var void volatile while"
    LANGUAGE "php", F_TYPES | F_MULTI, "//", "#", "/*", "*/", `"'`, "abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while xor yield true false null"
    LANGUAGE "dart", F_TYPES | F_TRIPLE, "//", "", "/*", "*/", `"'`, "abstract as assert async await break case catch class const continue covariant default deferred do dynamic else enum export extends extension external factory false final finally for get hide if implements import in interface is late library mixin new null on operator part required rethrow return set show static super switch sync this throw true try typedef var void while with yield int double String bool"
    LANGUAGE "d", F_TYPES, "//", "", "/*", "*/", `"'\``, "alias align asm assert auto body bool break byte case cast catch char class const continue dchar debug default delegate delete deprecated do double else enum export extern false final finally float for foreach function goto if immutable import in inout int interface invariant is lazy long mixin module new nothrow null out override package pragma private protected public pure ref return scope shared short static struct super switch synchronized template this throw true try typeid typeof ubyte uint ulong union unittest ushort version void volatile wchar while with"
    LANGUAGE "proto protobuf", F_TYPES, "//", "", "/*", "*/", `"'`, "bool bytes double enum extend extensions fixed32 fixed64 float import int32 int64 map message oneof option optional package public repeated required reserved returns rpc service sfixed32 sfixed64 sint32 sint64 stream string syntax to true false uint32 uint64"
    LANGUAGE "v verilog sv", 0, "//", "", "/*", "*/", `"`, "always assign automatic begin case casex casez deassign default defparam else end endcase endfunction endmodule endtask for forever function generate genvar if initial inout input integer localparam logic module negedge output parameter posedge reg repeat return signed task wait while wire"
    LANGUAGE "py python", F_TRIPLE, "#", "", "", "", `"'`, "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield"
    LANGUAGE "rb ruby", F_SPACED | F_MULTI | F_TYPES, "#", "", "=begin", "=end", `"'`, "alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo require require_relative rescue retry return self super then true undef unless until when while yield attr_accessor attr_reader puts"
    LANGUAGE "sh bash shell zsh shellscript", F_SPACED | F_MULTI | F_DASH, "#", "", "", "", `"'`, "if then else elif fi case esac for select while until do done in function time coproc echo printf read cd exit export local return shift source set unset trap test eval exec declare readonly"
    LANGUAGE "ps1 powershell", F_NOCASE | F_DASH | F_MULTI, "#", "", "<#", "#>", `"'`, "begin break catch class continue data define do dynamicparam else elseif end enum exit filter finally for foreach from function if in param process return switch throw trap try until using var while"
    LANGUAGE "sql", F_NOCASE | F_MULTI, "--", "", "/*", "*/", `"'\``, "add all alter and any as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end exists foreign from full function grant group having if in index inner insert into is join key left like limit not null offset on or order outer primary references returning revoke right rollback select set table then to trigger truncate union unique update using values view when where with int integer text varchar boolean timestamp serial bigint numeric date uuid jsonb json true false"
    LANGUAGE "lua", 0, "--", "", "--[[", "]]", `"'`, "and break do else elseif end false for function goto if in local nil not or repeat return then true until while"
    LANGUAGE "hs haskell", F_TYPES, "--", "", "{-", "-}", `"'`, "case class data default deriving do else family forall foreign if import in infix infixl infixr instance let module newtype of qualified then type where"
    LANGUAGE "elm", F_TYPES, "--", "", "{-", "-}", `"'`, "alias as case else exposing if import in let module of port then type where"
    LANGUAGE "yaml yml", F_SPACED | F_DASH | F_JSON, "#", "", "", "", `"'`, "true false null yes no on off"
    LANGUAGE "toml", F_TRIPLE | F_DASH, "#", "", "", "", `"'`, "true false"
    LANGUAGE "ini conf nginx cfg properties", F_SPACED | F_DASH, "#", ";", "", "", `"'`, "true false on off server location listen root index return include upstream http events worker_processes proxy_pass"
    LANGUAGE "dockerfile docker", F_SPACED | F_NOCASE, "#", "", "", "", `"'`, "from as run cmd label maintainer expose env add copy entrypoint volume user workdir arg onbuild stopsignal healthcheck shell"
    LANGUAGE "mk make makefile", F_SPACED | F_DASH, "#", "", "", "", `"'`, "ifeq ifneq ifdef ifndef else endif include define endef export override"
    LANGUAGE "cmake", F_NOCASE, "#", "", "", "", `"`, "add_executable add_library cmake_minimum_required else elseif endforeach endfunction endif endmacro endwhile find_package foreach function if include install macro message option project set target_include_directories target_link_libraries while"
    LANGUAGE "pl perl", F_SPACED | F_MULTI, "#", "", "", "", `"'`, "if elsif else unless while until for foreach do sub my our local use require package return last next redo die print printf say and or not eq ne lt gt le ge cmp"
    LANGUAGE "r", 0, "#", "", "", "", `"'`, "if else for while repeat function return next break in TRUE FALSE NULL NA Inf NaN library require"
    LANGUAGE "ex elixir exs erlex", F_TRIPLE | F_TYPES, "#", "", "", "", `"'`, "after alias and case catch cond def defp defmodule defmacro defprotocol defimpl defstruct do else end false fn for if import in nil not or quote raise receive require rescue true try unless unquote use when with"
    LANGUAGE "coffee coffeescript", F_SPACED | F_TRIPLE, "#", "", "###", "###", `"'`, "and break by catch class continue delete do else extends false finally for if in instanceof is isnt loop new no not null of off on or return super switch then this throw true try typeof undefined unless until when while yes yield"
    LANGUAGE "nix", F_DASH, "#", "", "/*", "*/", `"`, "assert else if in inherit let or rec then with true false null import"
    LANGUAGE "hcl tf terraform", F_DASH, "#", "//", "/*", "*/", `"`, "resource variable output module provider data terraform locals for in if true false null"
    LANGUAGE "graphql gql", F_TYPES, "#", "", "", "", `"`, "query mutation subscription fragment on type interface union enum input extend schema scalar directive implements true false null"
    LANGUAGE "clj clojure", F_DASH, ";", "", "", "", `"`, "def defn defn- defmacro fn let if do cond case when loop recur for doseq ns require use import nil true false quote var try catch finally throw"
    LANGUAGE "lisp elisp scheme", F_DASH, ";", "", "#|", "|#", `"`, "defun defvar defmacro defparameter lambda let let* if cond case when unless progn setq setf loop do dolist quote function nil t define"
    LANGUAGE "erl erlang", F_TYPES, "%", "", "", "", `"'`, "after and andalso band begin bnot bor case catch cond div end fun if let not of or orelse receive rem try when xor module export true false"
    LANGUAGE "tex latex katex", 0, "%", "", "", "", "", ""
    LANGUAGE "m matlab", 0, "%", "#", "%{", "%}", `"`, "break case catch classdef continue else elseif end for function global if otherwise parfor persistent return spmd switch try while"
    LANGUAGE "ml ocaml", F_TYPES | F_RUST, "", "", "(*", "*)", `"'`, "and as assert begin class constraint do done downto else end exception external false for fun function functor if in include inherit initializer lazy let match method module mutable new nonrec object of open or private rec sig struct then to true try type val virtual when while with"
    LANGUAGE "fs fsharp", F_TYPES | F_RUST | F_TRIPLE, "//", "", "(*", "*)", `"'`, "abstract and as assert base begin class default delegate do done downcast downto elif else end exception extern false finally fixed for fun function global if in inherit inline interface internal lazy let match member module mutable namespace new not null of open or override private public rec return select sig static struct then to true try type upcast use val void when while with yield"
    LANGUAGE "pas pascal", F_NOCASE, "//", "", "{", "}", `'`, "and array as begin case class const constructor destructor div do downto else end except file finally for function goto if implementation in inherited interface is label mod nil not object of on or packed procedure program property raise record repeat set shl shr string then to try type unit until uses var while with xor true false integer boolean"
    LANGUAGE "f90 fortran f95", F_NOCASE, "!", "", "", "", `"'`, "allocatable allocate call case character complex contains cycle deallocate dimension do else elseif end enddo endif exit function if implicit integer intent interface logical module none print program real return select stop subroutine then type use where while write read"
    LANGUAGE "vb vbs", F_NOCASE, "'", "", "", "", `"`, "and as boolean byref byval call case class const dim do each else elseif end enum exit false for friend function get if imports in inherits integer interface is loop me module namespace new next not nothing of on option optional or private property protected public readonly redim return select set shared static step string structure sub then throw to true try until wend while with"
    LANGUAGE "bat cmd batch", F_NOCASE | F_SPACED, "rem ", "::", "", "", `"`, "call cd choice cls copy del dir echo else endlocal equ errorlevel exist exit for goto if in mkdir move neq not pause popd pushd ren set setlocal shift start title type"
    LANGUAGE "vim viml", F_DASH, "", "", "", "", `"'`, "let set if else elseif endif for endfor while endwhile function endfunction return call execute autocmd augroup syntax highlight nnoremap inoremap vnoremap noremap map command silent"
    LANGUAGE "http", F_DASH, "#", "", "", "", `"`, "GET POST PUT PATCH DELETE HEAD OPTIONS HTTP"
    LANGUAGE "html xml svg htm vue hbs handlebars", F_MARKUP, "", "", "<!--", "-->", `"'`, ""
    LANGUAGE "css", F_CSS | F_DASH, "", "", "/*", "*/", `"'`, ""
    LANGUAGE "scss less sass", F_CSS | F_DASH, "//", "", "/*", "*/", `"'`, ""
    LANGUAGE "diff patch", F_DIFF, "", "", "", "", "", ""
    dq 0

section .bss align=8
h_class: resq 1                 ; the open span's letter, 0: none
h_lang:  resq 1

section .text

%macro OUT 1+
    mov rdi, rbx
    SBL %1
%endmacro

; hl_block(sb, code, len, language, language_len)
FUNC hl_block
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov r14, rcx                ; language
    mov r15, r8
    mov qword [h_class], 0
    OUT `<div class="code`
    ; how many lines: long blocks are folded
    mov rax, r12
    mov ebp, 1
.count:
    cmp rax, r13
    jae .counted
    cmp byte [rax], 10
    jne .count_on
    inc ebp
.count_on:
    inc rax
    jmp .count
.counted:
    cmp ebp, 50
    jbe .short
    OUT " long"
.short:
    OUT `" data-lang="`
    ; the language's name, when it is a plain word
    test r15, r15
    jz .text_name
    cmp r15, 32
    ja .text_name
    xor ecx, ecx
.name:
    movzx eax, byte [r14 + rcx]
    cmp al, '"'
    je .text_name
    cmp al, '<'
    je .text_name
    cmp al, '>'
    je .text_name
    cmp al, '&'
    je .text_name
    inc rcx
    cmp rcx, r15
    jb .name
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call sb_put
    jmp .named
.text_name:
    OUT "text"
.named:
    OUT `"><button type="button" class="copy">Copy</button><pre><code><span class="line">`
    mov rdi, r14
    mov rsi, r15
    call language               ; rax = its row | 0
    mov [h_lang], rax
    test rax, rax
    jz .plain
    test qword [rax + LANG.flags], F_MARKUP
    jnz .markup
    test qword [rax + LANG.flags], F_DIFF
    jnz .diff
    call scan
    jmp .end
.markup:
    call scan_markup
    jmp .end
.diff:
    call scan_diff
    jmp .end
.plain:
    mov rsi, r12
    mov rdx, r13
    xor edi, edi
    call token
.end:
    OUT "</span></code></pre>"
    cmp ebp, 50
    jbe .close
    OUT `<label class="showmore"><input type="checkbox"> Show `
    lea esi, [ebp - 50]
    mov rdi, rbx
    call sb_put_u64
    OUT " more lines</label>"
.close:
    OUT "</div>"
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; language(name, len) -> rax = the row naming it | 0
language:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    lea r14, [languages]
    test r13, r13
    jz .none
.row:
    mov rax, [r14 + LANG.names]
    test rax, rax
    jz .none
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    xor ecx, ecx
    inc ecx                     ; in any case
    call listed
    test eax, eax
    jnz .found
    add r14, LANG_size
    jmp .row
.found:
    mov rax, r14
    jmp .out
.none:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop r12
    ret

; listed(list, word, len, nocase) -> eax = 1 when " word " is in the list
listed:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    test r14, r14
    jz .no
.entry:
    ; past the spaces to a word
    mov al, [r12]
    test al, al
    jz .no
    cmp al, ' '
    jne .word
    inc r12
    jmp .entry
.word:
    xor ecx, ecx
.length:
    mov al, [r12 + rcx]
    cmp al, ' '
    je .measured
    test al, al
    jz .measured
    inc rcx
    jmp .length
.measured:
    cmp rcx, r14
    jne .next
    mov rdi, r12
    mov rsi, rcx
    mov rdx, r13
    push rcx
    push rcx
    test r15, r15
    jz .exact
    call mem_eq_nocase
    jmp .compared
.exact:
    call mem_eq
.compared:
    pop rcx
    pop rcx
    test eax, eax
    jnz .out
.next:
    add r12, rcx
    jmp .entry
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; token(class in dil, from, to): the bytes, in a span of that class; a span
; does not cross a line
token:
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdx
    movzx r14d, dil
    cmp r12, r13
    jae .out
    call .open
.next:
    cmp r12, r13
    jae .close
    movzx eax, byte [r12]
    inc r12
    cmp al, 10
    je .newline
    cmp al, 13
    je .next
    mov rdi, rbx
    cmp al, '&'
    je .amp
    cmp al, '<'
    je .lt
    cmp al, '>'
    je .gt
    mov esi, eax
    call sb_putc
    jmp .next
.amp:
    OUT "&amp;"
    jmp .next
.lt:
    OUT "&lt;"
    jmp .next
.gt:
    OUT "&gt;"
    jmp .next
.newline:
    call .shut
    OUT `</span>\n<span class="line">`
    call .open
    jmp .next
.close:
    call .shut
.out:
    pop r14
    pop r13
    pop r12
    ret
.open:
    test r14d, r14d
    jz .opened
    OUT `<span class="`
    mov rdi, rbx
    mov esi, r14d
    call sb_putc
    OUT `">`
.opened:
    ret
.shut:
    test r14d, r14d
    jz .shut_done
    OUT "</span>"
.shut_done:
    ret

; TOKEN class, from, to
%macro TOKEN 3
    mov rsi, %2
    mov rdx, %3
    mov edi, %1
    call token
%endmacro

; starts(at, prefix) -> rax = the prefix's length when the input has it here,
; else 0 (and 0 for an empty prefix)
starts:
    xor eax, eax
.next:
    mov cl, [rsi + rax]
    test cl, cl
    jz .done
    lea rdx, [rdi + rax]
    cmp rdx, r13
    jae .no
    mov ch, [rdx]
    ; REM in any case
    cmp ch, 'A'
    jb .compare
    cmp ch, 'Z'
    ja .compare
    or ch, 32
.compare:
    cmp ch, cl
    jne .exact
    inc rax
    jmp .next
.exact:
    cmp [rdx], cl
    jne .no
    inc rax
    jmp .next
.done:
    ret
.no:
    xor eax, eax
    ret

; find(from, needle) -> rax = just past its first occurrence, or the end
find:
    push r12
    push r14
    push r15
    mov r12, rdi
    mov r14, rsi
.next:
    cmp r12, r13
    jae .end
    mov rdi, r12
    mov rsi, r14
    call starts
    test rax, rax
    jnz .found
    inc r12
    jmp .next
.found:
    add rax, r12
    jmp .out
.end:
    mov rax, r13
.out:
    pop r15
    pop r14
    pop r12
    ret

; line_end(from) -> rax
line_end:
    mov rax, rdi
.next:
    cmp rax, r13
    jae .out
    cmp byte [rax], 10
    je .out
    inc rax
    jmp .next
.out:
    ret

; word_byte(al) -> ZF clear for a byte of a word          (clobbers ecx)
word_byte:
    movzx ecx, al
    cmp ecx, '_'
    je .yes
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
    cmp al, '-'
    jne .no
    mov rcx, [h_lang]
    test qword [rcx + LANG.flags], F_DASH
    jnz .yes
.no:
    xor ecx, ecx
    ret
.yes:
    or ecx, 1
    ret

; scan(): the whole of r12..r13 in the language at [h_lang]
scan:
    push rbp
    push r14
    push r15
    sub rsp, 32
%define H_PLAIN [rsp]           ; where the text not yet written starts
%define H_DEPTH [rsp + 8]       ; braces, for style sheets
    mov r14, r12                ; cursor
    mov H_PLAIN, r12
    mov qword H_DEPTH, 0
    mov r15, [h_lang]
.next:
    cmp r14, r13
    jae .done
    ; a block comment (before a line comment: "--[[" and "###")
    mov rdi, r14
    mov rsi, [r15 + LANG.open]
    call starts
    test rax, rax
    jz .line
    lea rdi, [r14 + rax]
    mov rsi, [r15 + LANG.close]
    call find
    mov bpl, 'c'
    jmp .emit
.line:
    mov rsi, [r15 + LANG.line]
    call .comment_here
    jnz .to_end
    mov rsi, [r15 + LANG.line2]
    call .comment_here
    jnz .to_end
    test qword [r15 + LANG.flags], F_PRE
    jz .quotes
    cmp byte [r14], '#'
    jne .quotes
    ; "#include", "#define": the word after "#" at a line's start
    mov rax, r14
.before:
    cmp rax, r12
    je .directive
    dec rax
    cmp byte [rax], ' '
    je .before
    cmp byte [rax], 9
    je .before
    cmp byte [rax], 10
    jne .quotes
.directive:
    lea rax, [r14 + 1]
.directive_word:
    cmp rax, r13
    jae .directive_end
    mov dl, [rax]
    or dl, 32
    sub dl, 'a'
    cmp dl, 25
    ja .directive_end
    inc rax
    jmp .directive_word
.directive_end:
    ; "#include <file>": the name is a string
    mov rdx, rax
    mov rcx, rax
    sub rcx, r14
    cmp rcx, 8
    jne .keyword
    cmp dword [r14 + 1], "incl"
    jne .keyword
.to_angle:
    cmp rdx, r13
    jae .keyword
    cmp byte [rdx], ' '
    jne .angle
    inc rdx
    jmp .to_angle
.angle:
    cmp byte [rdx], '<'
    jne .keyword
    mov [rsp + 16], rdx
    mov [rsp + 24], rax
    TOKEN 0, H_PLAIN, r14
    TOKEN 'k', r14, [rsp + 24]
    TOKEN 0, [rsp + 24], [rsp + 16]
    mov rax, [rsp + 16]
.close_angle:
    inc rax
    cmp rax, r13
    jae .angled
    cmp byte [rax], 10
    je .angled
    cmp byte [rax], '>'
    jne .close_angle
    inc rax
.angled:
    mov [rsp + 24], rax
    TOKEN 's', [rsp + 16], [rsp + 24]
    mov r14, [rsp + 24]
    mov H_PLAIN, r14
    jmp .next
.keyword:
    mov bpl, 'k'
    jmp .emit

.quotes:
    mov al, [r14]
    mov rcx, [r15 + LANG.quotes]
.quote_of:
    cmp byte [rcx], 0
    je .number
    cmp [rcx], al
    je .string
    inc rcx
    jmp .quote_of
.string:
    test qword [r15 + LANG.flags], F_RUST
    jz .triple
    cmp al, "'"
    jne .triple
    ; 'a' and '\n' are characters; 'a alone is a lifetime
    lea rdx, [r14 + 2]
    cmp rdx, r13
    jae .number
    cmp byte [r14 + 1], '\'
    je .triple
    cmp [rdx], al
    jne .number
.triple:
    test qword [r15 + LANG.flags], F_TRIPLE
    jz .single
    lea rdx, [r14 + 2]
    cmp rdx, r13
    jae .single
    cmp [r14 + 1], al
    jne .single
    cmp [r14 + 2], al
    jne .single
    lea rdx, [r14 + 3]
.triple_more:
    lea rcx, [rdx + 2]
    cmp rcx, r13
    jae .unclosed
    cmp [rdx], al
    jne .triple_step
    cmp [rdx + 1], al
    jne .triple_step
    cmp [rdx + 2], al
    jne .triple_step
    lea rax, [rdx + 3]
    jmp .stringed
.triple_step:
    inc rdx
    jmp .triple_more
.unclosed:
    mov rax, r13
    jmp .stringed
.single:
    lea rdx, [r14 + 1]
.single_more:
    cmp rdx, r13
    jae .unclosed
    mov cl, [rdx]
    cmp cl, al
    je .single_end
    cmp cl, '\'
    jne .single_line
    add rdx, 2
    jmp .single_more
.single_line:
    cmp cl, 10
    jne .single_step
    ; a template string, or a language whose strings run on
    cmp al, '`'
    je .single_step
    test qword [r15 + LANG.flags], F_MULTI
    jnz .single_step
    mov rax, rdx
    jmp .stringed
.single_step:
    inc rdx
    jmp .single_more
.single_end:
    lea rax, [rdx + 1]
.stringed:
    cmp rax, r13
    cmova rax, r13
    mov bpl, 's'
    ; an object's key is not a string
    test qword [r15 + LANG.flags], F_JSON
    jz .emit
    mov rdx, rax
.key:
    cmp rdx, r13
    jae .emit
    cmp byte [rdx], ' '
    jne .keyed
    inc rdx
    jmp .key
.keyed:
    cmp byte [rdx], ':'
    jne .emit
    mov bpl, 't'
    jmp .emit

.number:
    mov al, [r14]
    lea ecx, [rax - '0']
    cmp cl, 9
    ja .word
    lea rax, [r14 + 1]
.digits:
    cmp rax, r13
    jae .numbered
    mov dl, [rax]
    cmp dl, '.'
    jne .digit_byte
    ; "1..5" keeps its dots
    lea rcx, [rax + 1]
    cmp rcx, r13
    jae .digit_next
    cmp byte [rcx], '.'
    je .numbered
    jmp .digit_next
.digit_byte:
    push rax
    mov al, dl
    call word_byte
    pop rax
    jz .numbered
.digit_next:
    inc rax
    jmp .digits
.numbered:
    mov bpl, 'n'
    jmp .emit

.word:
    mov al, [r14]
    cmp al, '$'
    je .variable
    cmp al, '@'
    je .decorator
    call word_byte
    jz .punctuation
    cmp al, '-'
    je .punctuation
    mov rax, r14
.more:
    inc rax
    cmp rax, r13
    jae .worded
    push rax
    mov al, [rax]
    call word_byte
    pop rax
    jnz .more
    cmp byte [rax], '?'         ; ruby's "defined?"
    je .more
.worded:
    mov [rsp + 16], rax
    mov rdi, [r15 + LANG.keywords]
    mov rsi, r14
    mov rdx, rax
    sub rdx, r14
    mov rcx, [r15 + LANG.flags]
    and rcx, F_NOCASE
    call listed
    mov rdx, [rsp + 16]
    mov bpl, 'k'
    test eax, eax
    mov rax, rdx
    jnz .emit
    test qword [r15 + LANG.flags], F_CSS
    jnz .css_word
    ; a call
    cmp rax, r13
    jae .capital
    cmp byte [rax], '('
    mov bpl, 'f'
    je .emit
.capital:
    test qword [r15 + LANG.flags], F_TYPES
    jz .skip_word
    mov cl, [r14]
    sub cl, 'A'
    cmp cl, 25
    mov bpl, 't'
    jbe .emit
.skip_word:
    mov r14, rax
    jmp .next
.css_word:
    ; in braces "name:" is a property; outside, a selector
    cmp qword H_DEPTH, 0
    je .selector
    cmp rax, r13
    jae .skip_word
    cmp byte [rax], ':'
    mov bpl, 'n'
    je .emit
    jmp .skip_word
.selector:
    mov bpl, 't'
    jmp .emit

.variable:
    ; $name and ${name}
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .punctuation
    cmp byte [rax], '{'
    jne .named
    inc rax
.named:
    cmp rax, r13
    jae .variabled
    push rax
    mov al, [rax]
    call word_byte
    pop rax
    jz .closing
    inc rax
    jmp .named
.closing:
    cmp byte [rax], '}'
    jne .variabled
    inc rax
.variabled:
    mov bpl, 'v'
    jmp .emit
.decorator:
    lea rax, [r14 + 1]
.at_word:
    cmp rax, r13
    jae .at_end
    push rax
    mov al, [rax]
    call word_byte
    pop rax
    jz .at_end
    inc rax
    jmp .at_word
.at_end:
    mov bpl, 'f'
    test qword [r15 + LANG.flags], F_CSS
    jz .emit
    mov bpl, 'k'
    jmp .emit

.punctuation:
    cmp al, '{'
    jne .brace_close
    inc qword H_DEPTH
.brace_close:
    cmp al, '}'
    jne .step
    cmp qword H_DEPTH, 0
    je .step
    dec qword H_DEPTH
.step:
    inc r14
    jmp .next

.to_end:
    mov rdi, r14
    call line_end
    mov bpl, 'c'
.emit:
    ; write what came before, then the token
    mov [rsp + 16], rax
    TOKEN 0, H_PLAIN, r14
    mov rax, [rsp + 16]
    movzx edi, bpl
    mov rsi, r14
    mov rdx, rax
    call token
    mov r14, [rsp + 16]
    mov H_PLAIN, r14
    jmp .next
.done:
    TOKEN 0, H_PLAIN, r13
    add rsp, 32
    pop r15
    pop r14
    pop rbp
    ret
; (called: the frame is 8 bytes further down) comment_here(prefix) -> ZF clear
; when a line comment starts at the cursor
.comment_here:
    mov rdi, r14
    call starts
    test rax, rax
    jz .not_here
    test qword [r15 + LANG.flags], F_SPACED
    jz .here
    cmp r14, r12
    je .here
    mov al, [r14 - 1]
    cmp al, ' '
    jbe .here
    cmp al, ';'
    je .here
.not_here:
    xor eax, eax
    test eax, eax
    ret
.here:
    mov eax, 1
    test eax, eax
    ret

; scan_markup(): comments, tags with their attributes, entities
scan_markup:
    push rbp
    push r14
    push r15
    sub rsp, 16
    mov r14, r12
    mov [rsp], r12              ; not yet written
.next:
    cmp r14, r13
    jae .done
    mov al, [r14]
    cmp al, '&'
    je .entity
    cmp al, '<'
    jne .step
    mov rdi, r14
    STRING rsi, edx, `<!--\0`
    call starts
    test rax, rax
    jz .tag
    lea rdi, [r14 + rax]
    STRING rsi, edx, `-->\0`
    call find
    mov bpl, 'c'
    call .emit
    jmp .next
.tag:
    lea r15, [r14 + 1]
    cmp r15, r13
    jae .step
    cmp byte [r15], '/'
    je .slash
    cmp byte [r15], '!'
    je .slash
    cmp byte [r15], '?'
    jne .name_start
.slash:
    inc r15
.name_start:
    cmp r15, r13
    jae .step
    mov al, [r15]
    or al, 32
    sub al, 'a'
    cmp al, 25
    ja .step
    mov r14, r15
    call .name
    mov bpl, 't'
    call .emit
.attributes:
    cmp r14, r13
    jae .done
    mov al, [r14]
    cmp al, '>'
    je .step
    cmp al, '<'
    je .next
    cmp al, '"'
    je .value
    cmp al, "'"
    je .value
    cmp al, ' '
    jbe .attribute_step
    cmp al, '='
    je .attribute_step
    cmp al, '/'
    je .attribute_step
    call .name
    cmp rax, r14
    je .attribute_step
    mov bpl, 'v'
    call .emit
    jmp .attributes
.attribute_step:
    inc r14
    jmp .attributes
.value:
    mov dl, al
    lea rax, [r14 + 1]
.value_more:
    cmp rax, r13
    jae .valued
    cmp [rax], dl
    je .value_end
    inc rax
    jmp .value_more
.value_end:
    inc rax
.valued:
    mov bpl, 's'
    call .emit
    jmp .attributes
.entity:
    lea rax, [r14 + 1]
.entity_more:
    cmp rax, r13
    jae .step
    mov dl, [rax]
    cmp dl, ';'
    je .entity_end
    cmp dl, ' '
    jbe .step
    inc rax
    mov rdx, rax
    sub rdx, r14
    cmp rdx, 10
    jb .entity_more
    jmp .step
.entity_end:
    inc rax
    mov bpl, 'n'
    call .emit
    jmp .next
.step:
    inc r14
    jmp .next
.done:
    TOKEN 0, [rsp], r13
    add rsp, 16
    pop r15
    pop r14
    pop rbp
    ret
; (called: the frame is 8 bytes further down)
; name() -> rax = past the name at r14
.name:
    mov rax, r14
.name_more:
    cmp rax, r13
    jae .name_done
    mov dl, [rax]
    cmp dl, ' '
    jbe .name_done
    cmp dl, '>'
    je .name_done
    cmp dl, '='
    je .name_done
    cmp dl, '/'
    je .name_done
    cmp dl, '<'
    je .name_done
    cmp dl, '"'
    je .name_done
    inc rax
    jmp .name_more
.name_done:
    ret
; emit(): what came before, then r14..rax in class bpl; r14 = rax
.emit:
    push rax
    TOKEN 0, [rsp + 16], r14
    mov rdx, [rsp]
    mov rsi, r14
    movzx edi, bpl
    call token
    pop r14
    mov [rsp + 8], r14
    ret

; scan_diff(): each line by its first character
scan_diff:
    push r14
    push r15
    sub rsp, 8
    mov r14, r12
.line:
    cmp r14, r13
    jae .done
    mov rdi, r14
    call line_end
    mov r15, rax
    mov al, [r14]
    xor edi, edi
    cmp al, '+'
    mov ecx, 't'
    cmove edi, ecx
    cmp al, '-'
    mov ecx, 'v'
    cmove edi, ecx
    cmp al, '@'
    mov ecx, 'f'
    cmove edi, ecx
    mov rsi, r14
    mov rdx, r15
    call token
    lea r14, [r15 + 1]
    cmp r15, r13
    jae .done
    TOKEN 0, r15, r14
    jmp .line
.done:
    add rsp, 8
    pop r15
    pop r14
    ret
