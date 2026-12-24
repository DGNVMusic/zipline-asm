; String builder over a fixed buffer. Appends that do not fit are dropped
; whole and set .overflow.
struc SB
    .ptr      resq 1
    .len      resq 1
    .cap      resq 1
    .overflow resq 1
endstruc

struc ARENA
    .base resq 1
    .cur  resq 1
    .end  resq 1
endstruc

; Broken-down UTC time.
struc DT
    .year  resq 1
    .month resq 1          ; 1-12
    .day   resq 1          ; 1-31
    .hour  resq 1
    .min   resq 1
    .sec   resq 1
    .wday  resq 1          ; 0 = Sunday
endstruc

; A parsed JSON value.
struc JSON
    .type    resq 1        ; J_*
    .ptr     resq 1        ; string bytes (unescaped) or number text
    .len     resq 1        ; their length; for arrays and objects, the count
    .key     resq 1        ; member name, inside an object
    .key_len resq 1
    .child   resq 1        ; first element or member, 0 if none
    .next    resq 1        ; next sibling, 0 if last
endstruc

%define J_NULL   0
%define J_FALSE  1
%define J_TRUE   2
%define J_NUMBER 3
%define J_STRING 4
%define J_ARRAY  5
%define J_OBJECT 6
