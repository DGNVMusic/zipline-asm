; A certificate, as far as verifying a server needs to know it. Pointers lead
; into the DER it was parsed from.

struc CERT
    .der        resq 1
    .der_len    resq 1
    .tbs        resq 1          ; the signed part, header included
    .tbs_len    resq 1
    .sig_alg    resq 1          ; SA_*
    .sig_desc   resq 1          ; its hash
    .salt_len   resq 1          ; RSA-PSS
    .sig        resq 1
    .sig_len    resq 1
    .issuer     resq 1          ; Name, without its header
    .issuer_len resq 1
    .subject    resq 1
    .subject_len resq 1
    .not_before resq 1          ; seconds since 1970
    .not_after  resq 1
    .key_type   resq 1          ; KEY_*
    .key        resq 1          ; RSA modulus, or the EC point
    .key_len    resq 1
    .exp        resq 1          ; RSA public exponent
    .exp_len    resq 1
    .flags      resq 1          ; CF_*
    .path_len   resq 1          ; -1 when unconstrained
    .key_usage  resq 1          ; the first byte of the bit string
    .san        resq 1          ; GeneralNames
    .san_len    resq 1
    .nc         resq 1          ; NameConstraints
    .nc_len     resq 1
endstruc

%define SA_UNKNOWN 0
%define SA_PKCS1   1
%define SA_PSS     2
%define SA_ECDSA   3

%define KEY_OTHER  0
%define KEY_RSA    1
%define KEY_P256   2
%define KEY_P384   3

%define CF_BC       1           ; basicConstraints present
%define CF_CA       2
%define CF_KU       4           ; keyUsage present
%define CF_EKU      8           ; extKeyUsage present
%define CF_SERVER   16          ; which allows server authentication
%define CF_CRITICAL 32          ; a critical extension that is not understood
%define CF_SAN      64

%define KU_SIGN     0x80
%define KU_CERTSIGN 0x04

; Why a chain was refused. Larger numbers say more about what went wrong.
%define XE_OK        0
%define XE_UNTRUSTED 1
%define XE_SIGNATURE 2
%define XE_NOT_CA    3
%define XE_PURPOSE   4
%define XE_CRITICAL  5
%define XE_NAMES     6
%define XE_EARLY     7
%define XE_EXPIRED   8
%define XE_HOST      9
%define XE_PARSE     10

; The trusted roots: up to STORE_MAX certificates.
%define STORE_MAX 1024
struc STORE
    .count   resq 1
    .used    resq 1             ; bytes of .data taken
    .entries resq 4 * STORE_MAX ; der, length, subject, subject length
    .data    resb 1
endstruc
%define STORE_BYTES (4 << 20)

; A certificate as the server sent it.
struc DERREF
    .ptr resq 1
    .len resq 1
endstruc
%define CHAIN_MAX 16

; What x509_verify_chain is asked.
%define VC_ANY_HOST -1
struc VC
    .chain    resq 1            ; DERREF[], the server's first
    .count    resq 1
    .store    resq 1
    .host     resq 1
    .host_len resq 1            ; VC_ANY_HOST to check the chain alone
    .now      resq 1            ; seconds since 1970
endstruc
