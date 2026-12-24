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
