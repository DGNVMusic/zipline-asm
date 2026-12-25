; HTML sanitizer for the view page's custom content, in the spirit of
; DOMPurify's "html" profile.
;
; The output is rebuilt from what is recognised, never copied through: only
; listed elements and attributes are written, values are quoted and have no
; "<" in them, and text has no "<" at all. So however a browser reads the
; result, it holds no element that is not on the list. The one raw part is the
; text of <style>, which is dropped when it contains anything like a tag.
; Elements are closed in order, and where a browser would close one by itself
; or ignore one (inside <select>) this does the same, so the content cannot
; leave its container.
; As DOMPurify does, a <style> before anything that belongs in a body is
; dropped: it parses into the document's head.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern sb_put, sb_putc, ralloc

%define NAME_MAX    40
%define SCHEME_MAX  16
%define DEPTH_MAX   256

section .rodata
allowed_tags:
    db "a",0,"abbr",0,"acronym",0,"address",0,"area",0,"article",0,"aside",0,"audio",0,"b",0
    db "bdi",0,"bdo",0,"big",0,"blink",0,"blockquote",0,"br",0,"button",0,"canvas",0,"caption",0
    db "center",0,"cite",0,"code",0,"col",0,"colgroup",0,"data",0,"datalist",0,"dd",0,"del",0
    db "details",0,"dfn",0,"dialog",0,"dir",0,"div",0,"dl",0,"dt",0,"em",0,"fieldset",0
    db "figcaption",0,"figure",0,"font",0,"footer",0,"form",0,"h1",0,"h2",0,"h3",0,"h4",0,"h5",0
    db "h6",0,"header",0,"hgroup",0,"hr",0,"i",0,"img",0,"input",0,"ins",0,"kbd",0,"label",0
    db "legend",0,"li",0,"main",0,"map",0,"mark",0,"marquee",0,"menu",0,"meter",0,"nav",0
    db "nobr",0,"ol",0,"optgroup",0,"option",0,"output",0,"p",0,"picture",0,"pre",0,"progress",0
    db "q",0,"rp",0,"rt",0,"ruby",0,"s",0,"samp",0,"search",0,"section",0,"select",0,"small",0
    db "source",0,"span",0,"strike",0,"strong",0,"style",0,"sub",0,"summary",0,"sup",0,"table",0
    db "tbody",0,"td",0,"textarea",0,"tfoot",0,"th",0,"thead",0,"time",0,"tr",0,"track",0,"tt",0
    db "u",0,"ul",0,"var",0,"video",0,"wbr",0,0
void_tags:
    db "area",0,"br",0,"col",0,"hr",0,"img",0,"input",0,"source",0,"track",0,"wbr",0,0
; their content is text up to the matching end tag
raw_tags:
    db "script",0,"style",0,"textarea",0,"title",0,"iframe",0,"noembed",0,"noframes",0
    db "noscript",0,"xmp",0,"plaintext",0,0
%define RAW_STYLE     2
%define RAW_TEXTAREA  3
%define RAW_PLAINTEXT 10
; dropped with everything inside them
foreign_tags:
    db "svg",0,"math",0,0
allowed_attrs:
    db "accept",0,"action",0,"align",0,"alt",0,"autocapitalize",0,"autocomplete",0
    db "autopictureinpicture",0,"autoplay",0,"background",0,"bgcolor",0,"border",0,"capture",0
    db "cellpadding",0,"cellspacing",0,"checked",0,"cite",0,"class",0,"clear",0,"color",0
    db "cols",0,"colspan",0,"controls",0,"controlslist",0,"coords",0,"crossorigin",0
    db "datetime",0,"decoding",0,"default",0,"dir",0,"disabled",0,"disablepictureinpicture",0
    db "disableremoteplayback",0,"download",0,"draggable",0,"enctype",0,"enterkeyhint",0
    db "face",0,"for",0,"headers",0,"height",0,"hidden",0,"high",0,"href",0,"hreflang",0,"id",0
    db "inputmode",0,"integrity",0,"ismap",0,"kind",0,"label",0,"lang",0,"list",0,"loading",0
    db "loop",0,"low",0,"max",0,"maxlength",0,"media",0,"method",0,"min",0,"minlength",0
    db "multiple",0,"muted",0,"name",0,"nonce",0,"noshade",0,"novalidate",0,"nowrap",0,"open",0
    db "optimum",0,"pattern",0,"placeholder",0,"playsinline",0,"popover",0,"popovertarget",0
    db "popovertargetaction",0,"poster",0,"preload",0,"pubdate",0,"radiogroup",0,"readonly",0
    db "rel",0,"required",0,"rev",0,"reversed",0,"role",0,"rows",0,"rowspan",0,"spellcheck",0
    db "scope",0,"selected",0,"shape",0,"size",0,"sizes",0,"span",0,"srclang",0,"start",0
    db "src",0,"srcset",0,"step",0,"style",0,"summary",0,"tabindex",0,"title",0,"translate",0
    db "type",0,"usemap",0,"valign",0,"value",0,"width",0,"wrap",0,"xmlns",0,"slot",0,0
url_attrs:
    db "src",0,"href",0,"action",0,"cite",0,"poster",0,"background",0,"srcset",0,0
%define URL_SRC 1
data_tags:
    db "img",0,"video",0,"audio",0,"source",0,"track",0,0
unnamed_tags:                       ; no name="": it would shadow document.*
    db "img",0,"form",0,0
schemes:
    db "http",0,"https",0,"mailto",0,"tel",0,"ftp",0,"ftps",0,"callto",0,"sms",0,"cid",0
    db "xmpp",0,"matrix",0,0
attr_name:  db "name", 0, 0
attr_value: db "value", 0, 0
word_select: db "select", 0, 0
word_p:     db "p", 0, 0
; inside a <select> a browser keeps only these, and these end it
in_select:  db "option",0,"optgroup",0,"hr",0,0
ends_select: db "input",0,"textarea",0,0
select_ends: db "option",0,"optgroup",0,"select",0,"template",0,0

; start tags that close an open element: the new tags, the elements closed,
; and those that stop the search for one
closes_p:
    db "address",0,"article",0,"aside",0,"blockquote",0,"center",0,"details",0,"dialog",0
    db "dir",0,"div",0,"dl",0,"dd",0,"dt",0,"fieldset",0,"figcaption",0,"figure",0,"footer",0
    db "form",0,"h1",0,"h2",0,"h3",0,"h4",0,"h5",0,"h6",0,"header",0,"hgroup",0,"hr",0,"li",0
    db "main",0,"menu",0,"nav",0,"ol",0,"p",0,"pre",0,"search",0,"section",0,"summary",0
    db "table",0,"ul",0,0
scope:      db "button",0,"table",0,"td",0,"th",0,"caption",0,"marquee",0,"template",0,0
new_li:     db "li",0,0
list_scope: db "ul",0,"ol",0,"menu",0,"table",0,"td",0,"th",0,"template",0,0
new_dd:     db "dd",0,"dt",0,0
dl_scope:   db "dl",0,"table",0,"td",0,"th",0,"template",0,0
new_option: db "option",0,0
new_optgroup: db "optgroup",0,0
select_scope: db "select",0,"datalist",0,0
new_tr:     db "tr",0,0
row_scope:  db "table",0,"tbody",0,"thead",0,"tfoot",0,"template",0,0
new_cell:   db "td",0,"th",0,0
cell_scope: db "tr",0,"table",0,"template",0,0
new_group:  db "tbody",0,"thead",0,"tfoot",0,0
table_scope: db "table",0,"template",0,0
new_a:      db "a",0,0
a_scope:    db "table",0,"td",0,"th",0,"caption",0,"template",0,0
new_button: db "button",0,0
heading:    db "h1",0,"h2",0,"h3",0,"h4",0,"h5",0,"h6",0,0
align 8
rules:
    dq closes_p, word_p, scope
    dq new_li, new_li, list_scope
    dq new_dd, new_dd, dl_scope
    dq new_optgroup, new_option, select_scope
    dq new_optgroup, new_optgroup, select_scope
    dq new_option, new_option, select_scope
    dq new_tr, new_tr, row_scope
    dq new_cell, new_cell, cell_scope
    dq new_group, new_group, table_scope
    dq new_a, new_a, a_scope
    dq new_button, new_button, table_scope
    dq 0
; these do not begin the body
head_tags:
    db "html",0,"head",0,"style",0,"script",0,"template",0,"title",0,"meta",0,"link",0
    db "base",0,"basefont",0,"bgsound",0,"noscript",0,"noframes",0,0
word_data:  db "data", 0, 0
word_br:    db "br", 0, 0
entities:                           ; name, then the character it stands for
    db "amp;", 0, "&", "lt;", 0, "<", "gt;", 0, ">", "quot;", 0, '"', "apos;", 0, "'", 0

section .bss align=8
tag_buf:    resb NAME_MAX + 1
attr_buf:   resb NAME_MAX + 1
scheme_buf: resb SCHEME_MAX + 1
tag_len:    resq 1
attr_len:   resq 1
tag_index:  resq 1              ; in allowed_tags, 0: not written
tag_mark:   resq 1              ; the length of the output before the tag
selfclose:  resq 1
in_body:    resq 1
value_ptr:  resq 1              ; 0: the attribute has none
value_len:  resq 1
depth:      resq 1
open_tags:  resw DEPTH_MAX

section .text

; lookup(list, name, len) -> eax = 1-based index | 0
lookup:
    mov eax, 1
.next:
    cmp byte [rdi], 0
    je .none
    xor ecx, ecx
.cmp:
    movzx r8d, byte [rdi + rcx]
    test r8d, r8d
    jz .end_word
    cmp rcx, rdx
    jae .skip
    cmp r8b, [rsi + rcx]
    jne .skip
    inc rcx
    jmp .cmp
.end_word:
    cmp rcx, rdx
    je .found
.skip:
    cmp byte [rdi], 0
    lea rdi, [rdi + 1]
    jne .skip
    inc eax
    jmp .next
.found:
    ret
.none:
    xor eax, eax
    ret

; nth(list, index) -> rsi, rdx: the word with that 1-based index
nth:
.skip:
    dec eax
    jz .here
.over:
    cmp byte [rdi], 0
    lea rdi, [rdi + 1]
    jne .over
    jmp .skip
.here:
    mov rsi, rdi
    xor edx, edx
.len:
    cmp byte [rsi + rdx], 0
    je .done
    inc rdx
    jmp .len
.done:
    ret

; is_space(al): ZF set for HTML white space
%macro JSPACE 2                 ; reg8, target
    cmp %1, ' '
    je %2
    cmp %1, 9
    je %2
    cmp %1, 10
    je %2
    cmp %1, 12
    je %2
    cmp %1, 13
    je %2
%endmacro

; read_name(buffer, stop_at_equals) -> rax = length, NAME_MAX + 1 if longer
; Reads the name at r12, lowercased.
read_name:
    xor edx, edx
.next:
    cmp r12, r13
    jae .done
    movzx eax, byte [r12]
    JSPACE al, .done
    cmp al, '/'
    je .done
    cmp al, '>'
    je .done
    cmp al, '='
    jne .take
    test esi, esi
    jz .take
    test rdx, rdx               ; a leading "=" is part of the name
    jnz .done
.take:
    cmp al, 'A'
    jb .store
    cmp al, 'Z'
    ja .store
    or al, 0x20
.store:
    cmp rdx, NAME_MAX
    jae .long
    mov [rdi + rdx], al
    inc rdx
    inc r12
    jmp .next
.long:
    mov edx, NAME_MAX + 1
    inc r12
    jmp .next
.done:
    mov rax, rdx
    ret

skip_spaces:
.next:
    cmp r12, r13
    jae .done
    mov al, [r12]
    JSPACE al, .skip
.done:
    ret
.skip:
    inc r12
    jmp .next

; skip_past(char): r12 goes after the next one, or to the end
skip_past:
.next:
    cmp r12, r13
    jae .done
    mov al, [r12]
    inc r12
    cmp al, dil
    jne .next
.done:
    ret

; entity_at(ptr, end) -> eax = 1 if "&" at ptr starts a character reference
entity_at:
    lea rsi, [rdi + 1]
    mov rdx, rsi
    xor eax, eax
    cmp rdx, r8
    jae .no
    cmp byte [rdx], '#'
    jne .named
    inc rdx
    cmp rdx, r8
    jae .no
    movzx ecx, byte [rdx]
    or ecx, 0x20
    cmp ecx, 'x'
    jne .named
    inc rdx
.named:
    mov rsi, rdx
.chars:
    cmp rdx, r8
    jae .no
    movzx ecx, byte [rdx]
    cmp ecx, ';'
    je .end
    inc rdx
    lea r9, [rdx - 34]
    cmp r9, rsi
    ja .no
    cmp ecx, '0'
    jb .no
    cmp ecx, '9'
    jbe .chars
    or ecx, 0x20
    cmp ecx, 'a'
    jb .no
    cmp ecx, 'z'
    jbe .chars
.no:
    ret
.end:
    cmp rdx, rsi
    je .no
    mov eax, 1
    ret

; escape(ptr, end, all_ampersands): write text, or an attribute's value
escape:
    push r12
    push r14
    push r15
    mov r12, rdi
    mov r14, rsi
    mov r15, rdx
.next:
    cmp r12, r14
    jae .out
    movzx esi, byte [r12]
    mov rdi, rbx
    cmp sil, '<'
    je .lt
    cmp sil, '>'
    je .gt
    cmp sil, '"'
    je .quot
    cmp sil, '&'
    je .amp
    test sil, sil
    jz .step
    call sb_putc
.step:
    inc r12
    jmp .next
.lt:
    SBL "&lt;"
    jmp .step
.gt:
    SBL "&gt;"
    jmp .step
.quot:
    SBL "&#34;"
    jmp .step
.amp:
    test r15, r15
    jnz .escaped
    mov rdi, r12
    mov r8, r14
    call entity_at
    mov rdi, rbx
    test eax, eax
    jz .escaped
    mov esi, '&'
    call sb_putc
    jmp .step
.escaped:
    SBL "&amp;"
    jmp .step
.out:
    pop r15
    pop r14
    pop r12
    ret

; decode(ptr, len, out) -> rax = length: the character references a URL may
; use. Others stay as written, and every "&" is escaped again afterwards.
decode:
    push r12
    push r14
    push r15
    mov r12, rdi
    lea r14, [rdi + rsi]
    mov r15, rdx
    mov r9, rdx
.next:
    cmp r12, r14
    jae .done
    movzx eax, byte [r12]
    inc r12
    cmp al, '&'
    je .reference
    test al, al
    jz .next
.plain:
    mov [r9], al
    inc r9
    jmp .next

.reference:
    cmp r12, r14
    jae .plain
    cmp byte [r12], '#'
    je .number
    lea rdi, [entities]
.entry:
    cmp byte [rdi], 0
    je .literal
    mov rsi, r12
.match:
    mov cl, [rdi]
    test cl, cl
    jz .matched
    cmp rsi, r14
    jae .other
    cmp [rsi], cl
    jne .other
    inc rdi
    inc rsi
    jmp .match
.other:
    cmp byte [rdi], 0
    lea rdi, [rdi + 1]
    jne .other
    inc rdi                     ; the character
    jmp .entry
.matched:
    mov r12, rsi
    mov al, [rdi + 1]
    jmp .plain
.literal:
    mov al, '&'
    jmp .plain

.number:
    lea rsi, [r12 + 1]
    mov r8d, 10
    cmp rsi, r14
    jae .literal
    mov cl, [rsi]
    or cl, 0x20
    cmp cl, 'x'
    jne .digits
    mov r8d, 16
    inc rsi
.digits:
    xor edx, edx                ; the code point
    mov r10, rsi
.digit:
    cmp rsi, r14
    jae .number_end
    movzx ecx, byte [rsi]
    cmp ecx, '0'
    jb .number_end
    cmp ecx, '9'
    jbe .decimal
    cmp r8d, 16
    jne .number_end
    or ecx, 0x20
    cmp ecx, 'a'
    jb .number_end
    cmp ecx, 'f'
    ja .number_end
    sub ecx, 'a' - 10
    jmp .add
.decimal:
    sub ecx, '0'
.add:
    imul edx, r8d
    add edx, ecx
    cmp edx, 0x10ffff
    jbe .more
    mov edx, 0x110000           ; stays out of range
.more:
    inc rsi
    jmp .digit
.number_end:
    cmp rsi, r10
    je .literal
    cmp rsi, r14
    jae .emit
    cmp byte [rsi], ';'
    jne .emit
    inc rsi
.emit:
    mov r12, rsi
    test edx, edx
    jz .replacement
    cmp edx, 0x110000
    jae .replacement
    jmp .utf8
.replacement:
    mov edx, 0xfffd
.utf8:
    cmp edx, 0x80
    jae .two
    mov [r9], dl
    inc r9
    jmp .next
.two:
    cmp edx, 0x800
    jae .three
    mov ecx, edx
    shr ecx, 6
    or ecx, 0xc0
    mov [r9], cl
    inc r9
    jmp .last
.three:
    cmp edx, 0x10000
    jae .four
    mov ecx, edx
    shr ecx, 12
    or ecx, 0xe0
    mov [r9], cl
    inc r9
    jmp .middle
.four:
    mov ecx, edx
    shr ecx, 18
    or ecx, 0xf0
    mov [r9], cl
    mov ecx, edx
    shr ecx, 12
    and ecx, 0x3f
    or ecx, 0x80
    mov [r9 + 1], cl
    add r9, 2
.middle:
    mov ecx, edx
    shr ecx, 6
    and ecx, 0x3f
    or ecx, 0x80
    mov [r9], cl
    inc r9
.last:
    and edx, 0x3f
    or edx, 0x80
    mov [r9], dl
    inc r9
    jmp .next
.done:
    mov rax, r9
    sub rax, r15
    pop r15
    pop r14
    pop r12
    ret

; url_ok(ptr, len, attribute) -> eax = 1 if the URL's scheme may be used.
; A browser drops white space and control characters while reading it.
url_ok:
    push r12
    push r14
    mov r12, rdx                ; the index in url_attrs
    xor edx, edx                ; the length of the scheme
    lea r14, [rdi + rsi]
.next:
    cmp rdi, r14
    jae .relative
    movzx eax, byte [rdi]
    inc rdi
    cmp al, ' '
    jbe .next
    cmp al, ':'
    je .scheme
    mov ecx, eax
    or ecx, 0x20
    cmp ecx, 'a'
    jb .other
    cmp ecx, 'z'
    ja .other
    mov eax, ecx
    jmp .keep
.other:
    test rdx, rdx               ; a scheme starts with a letter
    jz .relative
    cmp al, '+'
    je .keep
    cmp al, '-'
    je .keep
    cmp al, '.'
    je .keep
    cmp al, '0'
    jb .relative
    cmp al, '9'
    ja .relative
.keep:
    cmp rdx, SCHEME_MAX
    jae .long
    lea rcx, [scheme_buf]
    mov [rcx + rdx], al
.long:
    inc rdx
    jmp .next
.scheme:
    test rdx, rdx
    jz .relative
    cmp rdx, SCHEME_MAX
    ja .refused
    mov r14, rdx
    lea rdi, [schemes]
    lea rsi, [scheme_buf]
    call lookup
    test eax, eax
    jnz .relative
    ; data: only for the source of a picture, sound or video
    lea rdi, [word_data]
    lea rsi, [scheme_buf]
    mov rdx, r14
    call lookup
    test eax, eax
    jz .refused
    cmp r12, URL_SRC
    jne .refused
    lea rdi, [data_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jnz .relative
.refused:
    xor eax, eax
    jmp .out
.relative:
    mov eax, 1
.out:
    pop r14
    pop r12
    ret

; attribute(): write the one in attr_buf and value_ptr if it is allowed
attribute:
    push r12
    push r14
    push r15
    mov r14, [attr_len]
    test r14, r14
    jz .out
    cmp r14, NAME_MAX
    ja .out
    xor ecx, ecx
    lea rsi, [attr_buf]
.check:
    mov al, [rsi + rcx]
    cmp al, '-'
    je .fine
    cmp al, '_'
    je .fine
    cmp al, '.'
    je .fine
    cmp al, ':'
    je .fine
    cmp al, '0'
    jb .out
    cmp al, '9'
    jbe .fine
    cmp al, 'a'
    jb .out
    cmp al, 'z'
    ja .out
.fine:
    inc rcx
    cmp rcx, r14
    jb .check

    cmp r14, 5
    jbe .listed
    cmp dword [rsi], 'data'
    jne .aria
    cmp byte [rsi + 4], '-'
    je .allowed
.aria:
    cmp dword [rsi], 'aria'
    jne .listed
    cmp byte [rsi + 4], '-'
    je .allowed
.listed:
    lea rdi, [allowed_attrs]
    mov rdx, r14
    call lookup
    test eax, eax
    jz .out
    lea rdi, [attr_name]
    lea rsi, [attr_buf]
    mov rdx, r14
    call lookup
    test eax, eax
    jz .allowed
    lea rdi, [unnamed_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jnz .out

.allowed:
    lea rdi, [attr_value]
    lea rsi, [attr_buf]
    mov rdx, r14
    call lookup
    test eax, eax
    jnz .trimmed
    mov rsi, [value_ptr]
    mov rdx, [value_len]
.left:
    test rdx, rdx
    jz .done_trim
    mov al, [rsi]
    cmp al, ' '
    ja .right
    inc rsi
    dec rdx
    jmp .left
.right:
    cmp byte [rsi + rdx - 1], ' '
    ja .done_trim
    dec rdx
    jnz .right
.done_trim:
    mov [value_ptr], rsi
    mov [value_len], rdx
.trimmed:
    xor r15d, r15d              ; 1: a decoded URL
    mov r12, [value_ptr]
    lea rdi, [url_attrs]
    lea rsi, [attr_buf]
    mov rdx, r14
    call lookup
    test eax, eax
    jz .write
    test r12, r12
    jz .write
    mov r15d, eax
    mov rdi, [value_len]
    add rdi, 8
    call ralloc
    mov rdi, r12
    mov rsi, [value_len]
    mov rdx, rax
    mov r12, rax
    call decode
    mov [value_len], rax
    mov rdi, r12
    mov rsi, rax
    mov rdx, r15
    call url_ok
    test eax, eax
    jz .out
    mov r15d, 1
.write:
    mov rdi, rbx
    mov esi, ' '
    call sb_putc
    lea rsi, [attr_buf]
    mov rdx, r14
    call sb_put
    test r12, r12
    jz .out
    SBL '="'
    mov rdi, r12
    mov rsi, r12
    add rsi, [value_len]
    mov rdx, r15
    call escape
    mov rdi, rbx
    mov esi, '"'
    call sb_putc
.out:
    pop r15
    pop r14
    pop r12
    ret

; end_tag_at(ptr) -> eax = 1 if "</tag" and a delimiter start at ptr
; (name in tag_buf); r13 is the end of the input
end_tag_at:
    mov rax, [tag_len]
    lea rcx, [rdi + rax + 2]
    cmp rcx, r13
    ja .no
    cmp word [rdi], '</'
    jne .no
    add rdi, 2
    lea rsi, [tag_buf]
.next:
    mov al, [rdi]
    cmp al, 'A'
    jb .compare
    cmp al, 'Z'
    ja .compare
    or al, 0x20
.compare:
    cmp al, [rsi]
    jne .no
    inc rdi
    inc rsi
    cmp rdi, rcx
    jb .next
    cmp rdi, r13
    jae .yes
    mov al, [rdi]
    cmp al, '/'
    je .yes
    cmp al, '>'
    je .yes
    JSPACE al, .yes
.no:
    xor eax, eax
    ret
.yes:
    mov eax, 1
    ret

; raw_end() -> rax = where the text of a raw element ends; r12 goes past its
; end tag
raw_end:
    push r14
    mov r14, r12
.next:
    cmp r14, r13
    jae .unclosed
    cmp byte [r14], '<'
    jne .step
    mov rdi, r14
    call end_tag_at
    test eax, eax
    jnz .found
.step:
    inc r14
    jmp .next
.unclosed:
    mov r12, r13
    mov rax, r13
    pop r14
    ret
.found:
    mov r12, r14
    mov edi, '>'
    call skip_past
    mov rax, r14
    pop r14
    ret

; skip_foreign(): past the end of the <svg> or <math> just opened
skip_foreign:
    push r14
    push r15
    mov r15d, 1
.next:
    cmp r12, r13
    jae .out
    cmp byte [r12], '<'
    jne .step
    mov rdi, r12
    call end_tag_at
    test eax, eax
    jz .opening
    mov edi, '>'
    call skip_past
    dec r15d
    jnz .next
    jmp .out
.opening:
    ; "<name" nests
    mov rax, [tag_len]
    lea rcx, [r12 + rax + 1]
    cmp rcx, r13
    jae .step
    lea rsi, [tag_buf]
    lea rdi, [r12 + 1]
.compare:
    mov al, [rdi]
    or al, 0x20
    cmp al, [rsi]
    jne .step
    inc rdi
    inc rsi
    cmp rdi, rcx
    jb .compare
    mov al, [rdi]
    cmp al, '>'
    je .nested
    JSPACE al, .nested
    jmp .step
.nested:
    inc r15d
    mov r12, rdi
.step:
    inc r12
    jmp .next
.out:
    pop r15
    pop r14
    ret

; close_one(): write the end tag of the innermost open element
close_one:
    sub rsp, 8
    mov rax, [depth]
    dec rax
    mov [depth], rax
    lea rcx, [open_tags]
    movzx eax, word [rcx + rax * 2]
    lea rdi, [allowed_tags]
    call nth
    push rsi
    push rdx
    mov rdi, rbx
    SBL "</"
    pop rdx
    pop rsi
    call sb_put
    mov esi, '>'
    call sb_putc
    add rsp, 8
    ret

; comment(): r12 is at "<!--"
comment:
    add r12, 4
    cmp r12, r13
    jae .done
    cmp byte [r12], '>'         ; "<!-->"
    je .one
    lea rax, [r12 + 2]
    cmp rax, r13
    ja .scan
    cmp word [r12], '->'        ; "<!--->"
    jne .scan
    add r12, 2
    ret
.scan:
    lea rax, [r12 + 3]
    cmp rax, r13
    ja .rest
    cmp word [r12], '--'
    jne .step
    cmp byte [r12 + 2], '>'
    je .three
    lea rax, [r12 + 4]
    cmp rax, r13
    ja .step
    cmp word [r12 + 2], '!>'
    jne .step
    add r12, 4
    ret
.step:
    inc r12
    jmp .scan
.three:
    add r12, 3
    ret
.one:
    inc r12
    ret
.rest:
    mov r12, r13
.done:
    ret

; in_list(list) -> eax != 0 if the tag in tag_buf is in it
tag_in:
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    xor eax, eax
    cmp rdx, NAME_MAX
    ja .out
    jmp lookup
.out:
    ret

; open_within(targets, stops) -> rax = the depth of the innermost open
; element in targets | -1 if one of stops, or the start, comes first
open_within:
    push r12
    push r14
    push r15
    mov r12, rdi
    mov r14, rsi
    mov r15, [depth]
.next:
    test r15, r15
    jz .none
    dec r15
    lea rcx, [open_tags]
    movzx eax, word [rcx + r15 * 2]
    lea rdi, [allowed_tags]
    call nth
    mov rdi, r12
    call lookup
    test eax, eax
    jnz .found
    test r14, r14
    jz .next
    mov rdi, r14
    call lookup
    test eax, eax
    jz .next
.none:
    mov rax, -1
    jmp .out
.found:
    mov rax, r15
.out:
    pop r15
    pop r14
    pop r12
    ret

; close_to(depth): close the elements opened from that depth on
close_to:
    push r12
    mov r12, rdi
.next:
    cmp [depth], r12
    jbe .out
    call close_one
    jmp .next
.out:
    pop r12
    ret

; before_open(): what a browser does to the open elements when the tag in
; tag_buf begins. eax = 0 if it would ignore the tag.
before_open:
    push r12
    lea rdi, [word_select]
    xor esi, esi
    call open_within
    cmp rax, -1
    je .rules
    mov r12, rax
    lea rdi, [word_select]
    call tag_in
    test eax, eax
    jz .not_select
    mov rdi, r12                ; a second <select> ends the first
    call close_to
    jmp .ignored
.not_select:
    lea rdi, [ends_select]
    call tag_in
    test eax, eax
    jz .inside
    mov rdi, r12
    call close_to
    jmp .rules
.inside:
    lea rdi, [in_select]
    call tag_in
    test eax, eax
    jz .ignored

.rules:
    lea r12, [rules]
.rule:
    mov rdi, [r12]
    test rdi, rdi
    jz .headings
    call tag_in
    test eax, eax
    jz .rule_next
    mov rdi, [r12 + 8]
    mov rsi, [r12 + 16]
    call open_within
    cmp rax, -1
    je .rule_next
    mov rdi, rax
    call close_to
.rule_next:
    add r12, 24
    jmp .rule
.headings:
    ; a heading directly inside a heading ends it
    lea rdi, [heading]
    call tag_in
    test eax, eax
    jz .kept
    mov r12, [depth]
    test r12, r12
    jz .kept
    lea rcx, [open_tags]
    movzx eax, word [rcx + r12 * 2 - 2]
    lea rdi, [allowed_tags]
    call nth
    lea rdi, [heading]
    call lookup
    test eax, eax
    jz .kept
    call close_one
.kept:
    mov eax, 1
    pop r12
    ret
.ignored:
    xor eax, eax
    pop r12
    ret

; start_tag(): r12 is at "<" and a letter; r14 != 0 refuses <style>
start_tag:
    push r15
    inc r12
    lea rdi, [tag_buf]
    xor esi, esi
    call read_name
    mov [tag_len], rax
    mov qword [selfclose], 0
    call before_open
    xor r15d, r15d
    test eax, eax
    mov rax, [rbx + SB.len]
    mov [tag_mark], rax
    jz .opened
    lea rdi, [allowed_tags]
    call tag_in
    mov r15d, eax
.opened:
    mov [tag_index], r15
    lea rdi, [head_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    cmp rdx, NAME_MAX
    ja .in_body
    call lookup
    test eax, eax
    jnz .in_head
.in_body:
    mov qword [in_body], 1
.in_head:
    test r15, r15
    jz .attributes
    mov rdi, rbx
    mov esi, '<'
    call sb_putc
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call sb_put

.attributes:
    call skip_spaces
    cmp r12, r13
    jae .unfinished
    mov al, [r12]
    cmp al, '>'
    je .closed
    cmp al, '/'
    jne .name
    inc r12
    cmp r12, r13
    jae .unfinished
    cmp byte [r12], '>'
    jne .attributes
    mov qword [selfclose], 1
    jmp .closed
.name:
    lea rdi, [attr_buf]
    mov esi, 1
    call read_name
    mov [attr_len], rax
    mov qword [value_ptr], 0
    mov qword [value_len], 0
    call skip_spaces
    cmp r12, r13
    jae .unfinished
    cmp byte [r12], '='
    jne .have
    inc r12
    call skip_spaces
    cmp r12, r13
    jae .unfinished
    movzx edi, byte [r12]
    cmp dil, '"'
    je .quoted
    cmp dil, "'"
    je .quoted
    mov [value_ptr], r12
.unquoted:
    cmp r12, r13
    jae .unfinished
    mov al, [r12]
    cmp al, '>'
    je .measured
    JSPACE al, .measured
    inc r12
    jmp .unquoted
.measured:
    mov rax, r12
    sub rax, [value_ptr]
    mov [value_len], rax
    jmp .have
.quoted:
    inc r12
    mov [value_ptr], r12
    call skip_past
    mov al, [r12 - 1]
    cmp al, dil
    jne .unfinished
    mov rax, r12
    cmp rax, [value_ptr]
    je .unfinished
    dec rax
    sub rax, [value_ptr]
    mov [value_len], rax
.have:
    cmp qword [tag_index], 0
    je .attributes
    call attribute
    jmp .attributes

.unfinished:
    ; a tag the input ends inside is not a tag
    mov r12, r13
    mov rax, [tag_mark]
    mov [rbx + SB.len], rax
    jmp .out

.closed:
    inc r12
    cmp qword [tag_index], 0
    je .content
    mov rdi, rbx
    mov esi, '>'
    call sb_putc
.content:
    cmp qword [tag_len], NAME_MAX
    ja .out
    lea rdi, [raw_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jnz .raw
    lea rdi, [foreign_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jz .element
    cmp qword [selfclose], 0
    jne .out
    call skip_foreign
    jmp .out

.element:
    cmp qword [tag_index], 0
    je .out
    lea rdi, [void_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jnz .out
    mov rax, [depth]
    cmp rax, DEPTH_MAX
    jae .too_deep
    lea rcx, [open_tags]
    mov rdx, [tag_index]
    mov [rcx + rax * 2], dx
    inc qword [depth]
    jmp .out
.too_deep:
    ; closed at once, so that the elements stay balanced
    mov rdi, rbx
    SBL "</"
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call sb_put
    mov esi, '>'
    call sb_putc
    jmp .out

.raw:
    cmp eax, RAW_PLAINTEXT
    je .plaintext
    mov r15d, eax
    push r12
    push r12
    call raw_end
    pop rsi
    pop rsi                     ; the text is [rsi, rax)
    cmp r15d, RAW_TEXTAREA
    je .textarea
    cmp r15d, RAW_STYLE
    jne .out                    ; its text goes with it
    test r14, r14
    jnz .drop
    cmp qword [tag_index], 0
    je .drop
    cmp qword [in_body], 0
    je .drop
    ; anything that could be read as a tag drops the whole sheet
    mov rdx, rsi
.sheet:
    lea rcx, [rdx + 1]
    cmp rcx, rax
    jae .keep
    cmp byte [rdx], '<'
    jne .sheet_next
    mov cl, [rdx + 1]
    cmp cl, '/'
    je .drop
    cmp cl, '!'
    je .drop
    cmp cl, '?'
    je .drop
    or cl, 0x20
    sub cl, 'a'
    cmp cl, 26
    jb .drop
.sheet_next:
    inc rdx
    jmp .sheet
.keep:
    mov rdx, rax
    sub rdx, rsi
    mov rdi, rbx
    call sb_put
    SBL "</style>"
    jmp .out
.drop:
    mov rax, [tag_mark]
    mov [rbx + SB.len], rax
    jmp .out
.textarea:
    cmp qword [tag_index], 0
    je .out
    mov rdi, rsi
    mov rsi, rax
    xor edx, edx
    call escape
    mov rdi, rbx
    SBL "</textarea>"
    jmp .out
.plaintext:
    mov r12, r13
.out:
    pop r15
    ret

; end_tag(): r12 is at "</" and a letter
end_tag:
    push r14
    push r15
    add r12, 2
    lea rdi, [tag_buf]
    xor esi, esi
    call read_name
    mov [tag_len], rax
    mov edi, '>'
    call skip_past
    cmp qword [tag_len], NAME_MAX
    ja .out
    lea rdi, [word_br]          ; a browser reads "</br>" as "<br>"
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jz .find
    mov rdi, rbx
    SBL "<br>"
    jmp .out
.find:
    ; inside a <select> a browser ignores the end tags of other elements
    lea rdi, [word_select]
    xor esi, esi
    call open_within
    cmp rax, -1
    je .outside
    lea rdi, [select_ends]
    call tag_in
    test eax, eax
    jz .out
.outside:
    lea rdi, [allowed_tags]
    lea rsi, [tag_buf]
    mov rdx, [tag_len]
    call lookup
    test eax, eax
    jz .out
    mov rcx, [depth]
    lea rdx, [open_tags]
.search:
    test rcx, rcx
    jz .stray                   ; nothing to close
    dec rcx
    cmp [rdx + rcx * 2], ax
    jne .search
    mov r15, rcx
.close:
    call close_one
    cmp [depth], r15
    ja .close
    jmp .out
.stray:
    lea rdi, [word_p]           ; a browser makes an empty paragraph of "</p>"
    call tag_in
    test eax, eax
    jz .out
    mov rdi, rbx
    SBL "<p></p>"
.out:
    pop r15
    pop r14
    ret

; html_sanitize(sb, ptr, len, no_style)
FUNC html_sanitize
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov r14, rcx
    mov qword [depth], 0
    mov qword [in_body], 0
.next:
    cmp r12, r13
    jae .finish
    cmp byte [r12], '<'
    je .angle
    mov rdi, r12
.run:
    inc rdi
    cmp rdi, r13
    jae .text
    cmp byte [rdi], '<'
    jne .run
.text:
    mov rsi, r12
.blank:
    cmp rsi, rdi
    jae .run_of_spaces
    mov al, [rsi]
    inc rsi
    cmp al, ' '
    jbe .blank
    mov qword [in_body], 1
.run_of_spaces:
    mov r15, rdi
    mov rsi, rdi
    mov rdi, r12
    xor edx, edx
    call escape
    mov r12, r15
    jmp .next

.angle:
    lea rax, [r12 + 1]
    cmp rax, r13
    jae .literal
    movzx eax, byte [r12 + 1]
    cmp al, '!'
    je .declaration
    cmp al, '?'
    je .bogus
    cmp al, '/'
    je .slash
    or al, 0x20
    sub al, 'a'
    cmp al, 26
    jae .literal
    call start_tag
    jmp .next
.slash:
    lea rax, [r12 + 2]
    cmp rax, r13
    jae .literal
    movzx eax, byte [r12 + 2]
    cmp al, '>'
    je .empty
    or al, 0x20
    sub al, 'a'
    cmp al, 26
    jae .bogus
    call end_tag
    jmp .next
.empty:
    add r12, 3
    jmp .next
.declaration:
    lea rax, [r12 + 4]
    cmp rax, r13
    ja .bogus
    cmp word [r12 + 2], '--'
    jne .bogus
    call comment
    jmp .next
.bogus:
    mov edi, '>'
    call skip_past
    jmp .next
.literal:
    mov qword [in_body], 1
    mov rdi, rbx
    SBL "&lt;"
    inc r12
    jmp .next

.finish:
    cmp qword [depth], 0
    je .out
    call close_one
    jmp .finish
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
