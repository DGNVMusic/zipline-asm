; The HTTP client.

; A whole request and response, for http_fetch.
struc FETCH
    .method      resq 1
    .method_len  resq 1
    .url         resq 1
    .url_len     resq 1
    .headers     resq 1         ; "Name: value\r\n" lines, without CR or LF in values
    .headers_len resq 1
    .body        resq 1         ; 0 for none
    .body_len    resq 1
    .out         resq 1         ; where the response body goes
    .out_cap     resq 1
    .out_len     resq 1         ; set by the call
    .timeout     resq 1         ; seconds, for connecting and for each read
    .redirects   resq 1         ; how many to follow
    .type_len    resq 1         ; set by the call: the Content-Type of the answer
    .type        resb 120       ; (cut off when longer)
endstruc
