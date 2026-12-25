; Reading DER: a cursor over bytes, advanced one element at a time.

struc DER
    .p   resq 1
    .end resq 1
endstruc

%define DER_BOOLEAN     0x01
%define DER_INTEGER     0x02
%define DER_BITSTRING   0x03
%define DER_OCTETSTRING 0x04
%define DER_NULL        0x05
%define DER_OID         0x06
%define DER_UTCTIME     0x17
%define DER_GENTIME     0x18
%define DER_SEQUENCE    0x30
%define DER_SET         0x31
