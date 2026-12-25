; Decoding a picture and encoding it again. No format has a codec here yet, so
; every conversion goes to ffmpeg.

%include "macros.inc"
%include "media.inc"

extern m_fail

section .text

; convert_handles(from, to) -> eax = 1 when convert_job can do it
FUNC convert_handles
    xor eax, eax
    ret

; convert_job(in, len, format, quality)
FUNC convert_job
    jmp m_fail
