; One WebAuthn ceremony to check (app/webauthn.asm). Strings are (pointer,
; length); the outputs live in the arena or point into the inputs.

struc WA
    .arena      resq 1
    .response   resq 1      ; the browser's credential, a JSON node
    .challenge  resq 2      ; as sent out, base64url
    .rpid       resq 2
    .origin     resq 2
    .key        resq 2      ; signing in: the stored COSE key, decoded from base64
    .counter    resq 1      ; signing in: the stored signature counter
    ; filled in
    .id         resq 2      ; registering: the credential id, base64url
    .pubkey     resq 2      ; registering: the COSE key as it came
    .new_counter resq 1
    .multi      resq 1      ; 1: the credential may be backed up
    .backed     resq 1      ; 1: it is
    .transports resq 1      ; registering: the JSON node | 0
endstruc

%define WA_OK       0
%define WA_REFUSED  1       ; the signature does not verify
%define WA_ERROR   -1       ; anything else: upstream's library would throw
