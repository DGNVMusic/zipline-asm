; Image work: the codecs and the metadata stripper.
;
; A job reads bytes and writes bytes. It runs in a child process of its own that
; holds no descriptors and may only read, write and exit (seccomp's strict
; mode), so a decoder gone wrong on a hostile file can do no more than fail.
; That child never returns from the job: a malformed input ends it with
; `jmp m_fail`, so decoders need no error paths.

%define MEDIA_OUT_MAX    (256 << 20)
%define MEDIA_ARENA_MAX  (1536 << 20)
%define MEDIA_PIXELS_MAX (16383 * 16383) ; width * height over all frames: sharp's limit
%define MEDIA_SIDE_MAX   65535
%define MEDIA_SECONDS    60

; what media_run returns in eax
%define MEDIA_OK       0
%define MEDIA_REJECTED 1                ; the input is not what it claims to be
%define MEDIA_CRASHED  2                ; the job was killed: a bug, or out of time
%define MEDIA_NOJOB    3                ; no child or no memory

; the shared mapping: a header, then the output
struc MRES
    .status resq 1                      ; 1: the job finished
    .len    resq 1
    .flags  resq 1
    .extra  resq 5
endstruc

; formats, as m_sniff names them
%define FMT_NONE 0
%define FMT_JPEG 1
%define FMT_PNG  2
%define FMT_WEBP 3
%define FMT_GIF  4
%define FMT_TIFF 5
%define FMT_JXL  6
%define FMT_AVIF 7
%define FMT_HEIC 8

; a decoded picture: 8-bit RGBA, frames one after another
struc PIC
    .width    resq 1
    .height   resq 1
    .frames   resq 1                    ; at least 1
    .pixels   resq 1                    ; width * height * 4 * frames bytes
    .delays   resq 1                    ; dword per frame, milliseconds, or 0
    .loops    resq 1                    ; 0: forever
    .alpha    resq 1                    ; 1: some pixel is not opaque
    .gray     resq 1                    ; 1: every pixel has r = g = b
    .icc      resq 1                    ; colour profile, or 0
    .icc_len  resq 1
    .exif     resq 1                    ; a TIFF block, or 0
    .exif_len resq 1
endstruc
