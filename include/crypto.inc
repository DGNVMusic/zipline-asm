; Structures shared by the crypto units.

; A Merkle-Damgard hash: what the generic code needs to know about it.
struc HASHDESC
    .block    resq 1          ; block bytes (64 or 128)
    .digest   resq 1          ; output bytes
    .state    resq 1          ; chaining state bytes
    .word     resq 1          ; word bytes (4 or 8)
    .iv       resq 1          ; initial state
    .compress resq 1          ; compress(state, block)
endstruc

%define HASH_MAX_DIGEST 64
%define HASH_MAX_BLOCK  128

struc HASHCTX
    .desc  resq 1
    .total resq 1             ; bytes hashed so far
    .state resb 64
    .buf   resb HASH_MAX_BLOCK
endstruc

struc HMACCTX
    .inner resb HASHCTX_size
    .outer resb HASHCTX_size
endstruc

struc PBKDF2
    .desc     resq 1
    .pass     resq 1
    .pass_len resq 1
    .salt     resq 1
    .salt_len resq 1
    .iter     resq 1          ; >= 1
    .out      resq 1
    .out_len  resq 1
endstruc

struc GCMKEY
    .rk resb 240              ; 15 AES-256 round keys
    .h  resb 16               ; GHASH key, byte-reversed
endstruc

; One AES-256-GCM operation with a 96-bit IV.
struc GCM
    .key     resq 1           ; GCMKEY*
    .iv      resq 1           ; 12 bytes
    .aad     resq 1
    .aad_len resq 1
    .in      resq 1
    .len     resq 1
    .out     resq 1           ; may equal .in
    .tag     resq 1           ; 16 bytes: written by seal, checked by open
endstruc

struc BLAKE2B
    .h      resq 8
    .t      resq 1            ; bytes compressed
    .fill   resq 1            ; bytes waiting in .buf
    .outlen resq 1
    .buf    resb 128
endstruc

struc ARGON2
    .t          resq 1        ; passes
    .m          resq 1        ; memory in KiB
    .p          resq 1        ; lanes
    .pass       resq 1
    .pass_len   resq 1
    .salt       resq 1
    .salt_len   resq 1
    .secret     resq 1
    .secret_len resq 1
    .ad         resq 1
    .ad_len     resq 1
    .out        resq 1
    .out_len    resq 1
endstruc

; Largest cost accepted from a stored hash or a caller.
%define ARGON2_MAX_M (1 << 20)
%define ARGON2_MAX_T 32
%define ARGON2_MAX_P 64

; The largest number bignum.asm handles: 8192 bits.
%define BN_MAX 128

; An odd modulus prepared for Montgomery multiplication.
struc MONT
    .m  resq 1                ; the modulus, .n limbs
    .n  resq 1
    .rr resq 1                ; 2^(128 n) mod m, .n limbs
    .n0 resq 1                ; -1 / m mod 2^64
endstruc

; A signature to check. Which fields are used depends on the algorithm.
struc SIGCHECK
    .key      resq 1          ; ECDSA: the point 04 X Y; RSA: the modulus
    .key_len  resq 1
    .exp      resq 1          ; RSA: the public exponent
    .exp_len  resq 1
    .desc     resq 1          ; the hash that made .hash
    .hash     resq 1          ; .desc's digest of the message
    .sig      resq 1          ; ECDSA: DER; RSA: the raw value
    .sig_len  resq 1
    .salt_len resq 1          ; RSA-PSS
endstruc

; base64 flags
%define B64_URL   1
%define B64_NOPAD 2
