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
    .extra_len resq 1           ; bytes of extra header lines in res_extra
    .file_fd   resq 1           ; >= 0: the body is a slice of this file
    .file_off  resq 1
    .file_len  resq 1
    .stream    resq 1           ; not 0: (socket, arg) -> 0 | -errno writes the
    .stream_arg resq 1          ; body, which is .file_len bytes long
endstruc

%define RES_EXTRA_MAX 8192
