; AWS Signature Version 4.

; A request to sign. The parts of the canonical request are given as they
; appear in it.
struc SIGV4
    .method      resq 1
    .method_len  resq 1
    .path        resq 1        ; URI-encoded once
    .path_len    resq 1
    .query       resq 1        ; encoded, sorted by name, name=value&..
    .query_len   resq 1
    .headers     resq 1        ; "name:value\n" lines, sorted
    .headers_len resq 1
    .signed      resq 1        ; "name;name"
    .signed_len  resq 1
    .payload     resq 1        ; hex SHA-256 of the body, or UNSIGNED-PAYLOAD
    .payload_len resq 1
    .date        resq 1        ; 16 bytes, YYYYMMDDTHHMMSSZ
    .region      resq 1
    .region_len  resq 1
    .service     resq 1
    .service_len resq 1
    .secret      resq 1
    .secret_len  resq 1        ; at most SIGV4_SECRET_MAX
endstruc

%define SIGV4_SECRET_MAX 256
