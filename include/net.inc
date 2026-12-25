; Outgoing connections, plain or TLS.

struc NET
    .fd   resq 1                ; -1 when closed
    .tls  resq 1                ; the TLS state, 0 for a plain connection
endstruc

struc TLSOPT
    .name     resq 1            ; the host asked for: SNI and certificate check
    .name_len resq 1
    .verify   resq 1            ; TLS_VERIFY_*
    .store    resq 1            ; trusted roots, 0 for the system's
    .alpn     resq 1            ; one protocol name to offer, 0 for none
    .alpn_len resq 1
endstruc

%define TLS_VERIFY_NONE 0       ; anyone will do
%define TLS_VERIFY_CA   1       ; a trusted chain, for whatever name
%define TLS_VERIFY_FULL 2       ; a trusted chain for this host
