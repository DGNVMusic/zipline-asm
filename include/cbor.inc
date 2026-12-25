; A decoded CBOR item (core/cbor.asm). An array's children are its elements; a
; map's alternate between key and value.

struc CB
    .type   resq 1          ; CB_*
    .val    resq 1          ; integers: the signed value; strings: the length;
                            ; arrays: elements; maps: pairs
    .ptr    resq 1          ; strings: their bytes, in the input
    .child  resq 1
    .next   resq 1
endstruc

%define CB_INT   0
%define CB_BYTES 2
%define CB_TEXT  3
%define CB_ARRAY 4
%define CB_MAP   5
%define CB_FALSE 6
%define CB_TRUE  7
%define CB_NULL  8
%define CB_OTHER 9          ; undefined, floats and other simple values

%define CB_DEPTH_MAX 16
