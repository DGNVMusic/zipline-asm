%define HTTP_MAX_HEAD    16384
%define HTTP_MAX_HEADERS 100

struc HDR
    .name_ptr resq 1
    .name_len resq 1
    .val_ptr  resq 1
    .val_len  resq 1
endstruc

struc REQ
    .method_ptr     resq 1
    .method_len     resq 1
    .target_ptr     resq 1
    .target_len     resq 1
    .path_len       resq 1      ; target up to '?'
    .minor          resq 1      ; HTTP/1.<minor>
    .content_length resq 1      ; -1 when absent
    .keep_alive     resq 1
    .header_count   resq 1
    .headers        resb HTTP_MAX_HEADERS * HDR_size
endstruc

struc RES
    .status    resq 1
    .ctype_ptr resq 1
    .ctype_len resq 1
    .body_ptr  resq 1
    .body_len  resq 1
    .head_only resq 1
    .close     resq 1
endstruc
