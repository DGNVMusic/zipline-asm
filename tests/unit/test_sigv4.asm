; AWS Signature Version 4 against the worked examples of the S3 documentation
; ("Signature Calculations for the Authorization Header").

%include "macros.inc"
%include "s3.inc"
%include "test.inc"

extern sigv4_sign

section .rodata
LSTR secret, "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
LSTR region, "us-east-1"
LSTR service, "s3"
date: db "20130524T000000Z"
LSTR get, "GET"
LSTR put, "PUT"
LSTR root, "/"
LSTR object, "/test.txt"
LSTR dollar, "/test%24file.text"
LSTR no_query, ""
LSTR lifecycle, "lifecycle="
LSTR listing, "max-keys=2&prefix=J"
LSTR empty_hash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
LSTR body_hash, "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072"
LSTR range_headers, "host:examplebucket.s3.amazonaws.com", 10, "range:bytes=0-9", 10, \
    "x-amz-content-sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", 10, \
    "x-amz-date:20130524T000000Z", 10
LSTR range_signed, "host;range;x-amz-content-sha256;x-amz-date"
LSTR put_headers, "date:Fri, 24 May 2013 00:00:00 GMT", 10, "host:examplebucket.s3.amazonaws.com", 10, \
    "x-amz-content-sha256:44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072", 10, \
    "x-amz-date:20130524T000000Z", 10, "x-amz-storage-class:REDUCED_REDUNDANCY", 10
LSTR put_signed, "date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class"
LSTR plain_headers, "host:examplebucket.s3.amazonaws.com", 10, \
    "x-amz-content-sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", 10, \
    "x-amz-date:20130524T000000Z", 10
LSTR plain_signed, "host;x-amz-content-sha256;x-amz-date"

section .bss align=8
request:   resb SIGV4_size
signature: resb 64

section .text

%macro SET 2
    lea rax, [%2]
    mov [request + SIGV4.%1], rax
    mov qword [request + SIGV4.%1_len], %2_len
%endmacro

; SIGNS method, path, query, headers, signed, payload, "signature"
%macro SIGNS 7
    SET method, %1
    SET path, %2
    SET query, %3
    SET headers, %4
    SET signed, %5
    SET payload, %6
    lea rdi, [request]
    lea rsi, [signature]
    call sigv4_sign
    CHECK_EQ rax, 0
    lea rax, [signature]
    mov r8d, 64
    CHECK_BYTES rax, r8, %7
%endmacro

FUNC test_sigv4
    sub rsp, 8
    lea rax, [date]
    mov [request + SIGV4.date], rax
    SET region, region
    SET service, service
    SET secret, secret
    SIGNS get, object, no_query, range_headers, range_signed, empty_hash, \
        "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
    SIGNS put, dollar, no_query, put_headers, put_signed, body_hash, \
        "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd"
    SIGNS get, root, lifecycle, plain_headers, plain_signed, empty_hash, \
        "fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543"
    SIGNS get, root, listing, plain_headers, plain_signed, empty_hash, \
        "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"
    add rsp, 8
    ret
