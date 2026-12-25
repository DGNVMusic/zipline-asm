#!/usr/bin/env python3
"""AV1's constant tables and one-dimensional inverse transforms, generated from
the text of the specification (https://github.com/AOMediaCodec/av1-spec).

    python3 -I scripts/av1_tables.py SPEC-DIRECTORY include/av1cdf.inc \
        src/media/av1tables.asm src/media/av1itx1d.asm
"""
import os
import re
import sys

spec = sys.argv[1]
sys.stdout = open(sys.argv[2], "w", newline="\n")
text = ""
for name in sorted(os.listdir(spec)):
    if re.match(r"\d\d\..*\.md$", name):
        with open(os.path.join(spec, name), encoding="utf-8") as f:
            text += f.read() + "\n"
text = text.replace("\\<", "<").replace("\\>", ">").replace("\\*", "*").replace("\\-", "-")
text = re.sub(r"//[^\n]*", "", text)
text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)

constants = {}
for m in re.finditer(r"^\|\s*`?([A-Z][A-Z0-9_]+)`?\s*\|\s*(-?\d+)\s*\|", text, re.M):
    constants.setdefault(m.group(1), int(m.group(2)))


def enum(names, start=0):
    for i, n in enumerate(names.split()):
        constants[n] = start + i


enum("""BLOCK_4X4 BLOCK_4X8 BLOCK_8X4 BLOCK_8X8 BLOCK_8X16 BLOCK_16X8 BLOCK_16X16 BLOCK_16X32
        BLOCK_32X16 BLOCK_32X32 BLOCK_32X64 BLOCK_64X32 BLOCK_64X64 BLOCK_64X128 BLOCK_128X64
        BLOCK_128X128 BLOCK_4X16 BLOCK_16X4 BLOCK_8X32 BLOCK_32X8 BLOCK_16X64 BLOCK_64X16""")
constants["BLOCK_INVALID"] = 22
constants.setdefault("SUPERRES_FILTER_SHIFTS", 64)
constants.setdefault("SUPERRES_FILTER_TAPS", 8)
enum("""TX_4X4 TX_8X8 TX_16X16 TX_32X32 TX_64X64 TX_4X8 TX_8X4 TX_8X16 TX_16X8 TX_16X32 TX_32X16
        TX_32X64 TX_64X32 TX_4X16 TX_16X4 TX_8X32 TX_32X8 TX_16X64 TX_64X16""")
enum("""DCT_DCT ADST_DCT DCT_ADST ADST_ADST FLIPADST_DCT DCT_FLIPADST FLIPADST_FLIPADST
        ADST_FLIPADST FLIPADST_ADST IDTX V_DCT H_DCT V_ADST H_ADST V_FLIPADST H_FLIPADST""")
enum("""DC_PRED V_PRED H_PRED D45_PRED D135_PRED D113_PRED D157_PRED D203_PRED D67_PRED SMOOTH_PRED
        SMOOTH_V_PRED SMOOTH_H_PRED PAETH_PRED UV_CFL_PRED""")
enum("RESTORE_NONE RESTORE_WIENER RESTORE_SGRPROJ RESTORE_SWITCHABLE")


def table(name):
    """the dimensions and the flat list of values of `name`"""
    for m in re.finditer(r"(?<![A-Za-z0-9_])" + name + r"\s*((?:\[[^\]\n]*\]\s*)+)=\s*\{", text):
        depth, i = 1, m.end()
        while depth:
            depth += {"{": 1, "}": -1}.get(text[i], 0)
            i += 1
        body = text[m.end():i - 1].replace("{", ",").replace("}", ",").replace("~", " ")
        dims = []
        for d in re.findall(r"\[([^\]]*)\]", m.group(1)):
            dims.append(int(eval(d.strip(), {}, constants)))
        values = [int(eval(v.strip(), {}, constants)) for v in re.split(r"[,\n]", body) if v.strip()]
        size = 1
        for d in dims:
            size *= d
        if len(values) != size:
            sys.exit(f"{name}: {len(values)} values for {dims}")
        return dims, values
    sys.exit(f"{name}: not found")


data = []


def emit(label, kind, values, per=16):
    global out
    if not label.startswith("."):
        print(f"global {label}")
    print(f"{label}:")
    for i in range(0, len(values), per):
        print(f"    {kind} " + ", ".join(str(v) for v in values[i:i + per]))


print("; Constant tables of AV1, generated from the text of the specification")
print("; (AV1 Bitstream & Decoding Process Specification, Alliance for Open Media).")
print("; Do not edit by hand.")
print()

# -- probability tables, stored inverted (32768 - cdf) as the decoder uses them --

def inverted(values, n):
    out = []
    for i in range(0, len(values), n + 1):
        group = values[i:i + n + 1]
        if group[n - 1] != 32768:
            sys.exit(f"bad distribution {group}")
        out += [32768 - v for v in group[:n]] + [0]
    return out


# label, table, copies
NONCOEFF = [
    ("Intra_Frame_Y_Mode", 1), ("Uv_Mode_Cfl_Not_Allowed", 1), ("Uv_Mode_Cfl_Allowed", 1),
    ("Angle_Delta", 1), ("Intrabc", 1),
    ("Partition_W8", 1), ("Partition_W16", 1), ("Partition_W32", 1), ("Partition_W64", 1), ("Partition_W128", 1),
    ("Segment_Id", 1), ("Tx_8x8", 1), ("Tx_16x16", 1), ("Tx_32x32", 1), ("Tx_64x64", 1),
    ("Filter_Intra_Mode", 1), ("Filter_Intra", 1), ("Skip", 1),
    ("Palette_Y_Mode", 1), ("Palette_Uv_Mode", 1), ("Palette_Y_Size", 1), ("Palette_Uv_Size", 1),
] + [(f"Palette_Size_{n}_{p}_Color", 1) for n in range(2, 9) for p in ("Y", "Uv")] + [
    ("Delta_Q", 1), ("Delta_Lf", 5), ("Intra_Tx_Type_Set1", 1), ("Intra_Tx_Type_Set2", 1),
    ("Cfl_Sign", 1), ("Cfl_Alpha", 1), ("Use_Wiener", 1), ("Use_Sgrproj", 1), ("Restoration_Type", 1),
    ("Mv_Joint", 1), ("Mv_Sign", 2), ("Mv_Class", 2), ("Mv_Class0_Bit", 2), ("Mv_Bit", 2),
    ("Txfm_Split", 1), ("Inter_Tx_Type_Set1", 1), ("Inter_Tx_Type_Set2", 1), ("Inter_Tx_Type_Set3", 1),
]
COEFF = ["Txb_Skip", "Eob_Pt_16", "Eob_Pt_32", "Eob_Pt_64", "Eob_Pt_128", "Eob_Pt_256", "Eob_Pt_512",
         "Eob_Pt_1024", "Eob_Extra", "Dc_Sign", "Coeff_Base_Eob", "Coeff_Base", "Coeff_Br"]

offset = 0
print("; byte offsets in the working set of distributions")
noncoeff_values = []
for name, copies in NONCOEFF:
    dims, values = table(f"Default_{name}_Cdf")
    n = dims[-1] - 1
    if name.startswith("Mv_Sign") or name.startswith("Mv_Class0_Bit"):
        pass
    if name.startswith("Mv_Class") and name != "Mv_Class0_Bit" and len(dims) == 2 and dims[0] == 2:
        values = values[:n + 1]          # one distribution, copied per component
    values = inverted(values, n) * copies
    print(f"%define CDF_{name.upper()} {offset}")
    offset += 2 * len(values)
    noncoeff_values += values
    print(f"%define CDF_{name.upper()}_STRIDE {2 * (n + 1)}")
print(f"%define CDF_NONCOEFF_BYTES {offset}")

coeff_blocks = [[], [], [], []]
start = offset
for name in COEFF:
    dims, values = table(f"Default_{name}_Cdf")
    n = dims[-1] - 1
    if dims[0] != 4:
        sys.exit(f"{name}: {dims}")
    per = len(values) // 4
    print(f"%define CDF_{name.upper()} {offset}")
    print(f"%define CDF_{name.upper()}_STRIDE {2 * (n + 1)}")
    for q in range(4):
        coeff_blocks[q] += inverted(values[q * per:(q + 1) * per], n)
    offset += 2 * per
print(f"%define CDF_COEFF_BYTES {offset - start}")
print(f"%define CDF_BYTES {offset}")
print()

sys.stdout = open(sys.argv[3], "w", newline="\n")
print("; Constant tables of AV1, generated from the text of the specification")
print("; (AV1 Bitstream & Decoding Process Specification, Alliance for Open Media).")
print("; Do not edit by hand.")
print("section .rodata")
print("align 32")
emit("av1_default_cdfs", "dw", noncoeff_values, 12)
print("align 32")
print("global av1_default_coeff_cdfs")
print("av1_default_coeff_cdfs:")
for q in range(4):
    emit(f".q{q}", "dw", coeff_blocks[q], 12)

# -- the rest: (table, type) --
SCANS = ["Default_Scan_" + s for s in
         "4x4 4x8 8x4 8x8 8x16 16x8 16x16 16x32 32x16 4x16 16x4 8x32 32x8 32x32".split()]
SCANS += [k + "_Scan_" + s for k in ("Mrow", "Mcol") for s in "4x4 4x8 8x4 8x8 8x16 16x8 16x16 4x16 16x4".split()]
PLAIN = [(s, "dw") for s in SCANS] + [
    ("Dc_Qlookup", "dw"), ("Ac_Qlookup", "dw"), ("Quantizer_Matrix", "db"), ("Qm_Offset", "dw"),
    ("Intra_Filter_Taps", "db"), ("Mode_To_Angle", "dw"), ("Dr_Intra_Derivative", "dw"),
    ("Tx_Type_Intra_Inv_Set1", "db"), ("Tx_Type_Intra_Inv_Set2", "db"), ("Tx_Type_Inter_Inv_Set1", "db"),
    ("Tx_Type_Inter_Inv_Set2", "db"), ("Tx_Type_Inter_Inv_Set3", "db"), ("Tx_Type_In_Set_Intra", "db"),
    ("Tx_Type_In_Set_Inter", "db"), ("Coeff_Base_Ctx_Offset", "db"), ("Mag_Ref_Offset_With_Tx_Class", "db"),
    ("Filter_Intra_Mode_To_Intra_Dir", "db"), ("Sm_Weights_Tx_4x4", "db"), ("Sm_Weights_Tx_8x8", "db"), ("Sm_Weights_Tx_16x16", "db"),
    ("Sm_Weights_Tx_32x32", "db"), ("Sm_Weights_Tx_64x64", "db"),
    ("Intra_Edge_Kernel", "db"), ("Cos128_Lookup", "dw"), ("Transform_Row_Shift", "db"),
    ("Mode_To_Txfm", "db"), ("Palette_Color_Context", "db"), ("Palette_Color_Hash_Multipliers", "db"),
    ("Sig_Ref_Diff_Offset", "db"), ("Adjusted_Tx_Size", "db"), ("Gaussian_Sequence", "dw"),
    ("Cdef_Uv_Dir", "db"), ("Div_Table", "dw"), ("Cdef_Pri_Taps", "db"), ("Cdef_Sec_Taps", "db"),
    ("Cdef_Directions", "db"), ("Sgr_Params", "dw"), ("Upscale_Filter", "dw"),
    ("Partition_Subsize", "db"), ("Subsampled_Size", "db"), ("Max_Tx_Size_Rect", "db"),
    ("Split_Tx_Size", "db"), ("Tx_Size_Sqr", "db"), ("Tx_Size_Sqr_Up", "db"), ("Tx_Width", "db"),
    ("Tx_Height", "db"), ("Tx_Width_Log2", "db"), ("Tx_Height_Log2", "db"), ("Max_Tx_Depth", "db"),
    ("Num_4x4_Blocks_Wide", "db"), ("Num_4x4_Blocks_High", "db"), ("Mi_Width_Log2", "db"),
    ("Mi_Height_Log2", "db"), ("Size_Group", "db"),
]
for name, kind in PLAIN:
    dims, values = table(name)
    print("align 4")
    emit("t_" + name, kind, values)


# -- the one-dimensional inverse transforms (7.13.2), as straight-line code ---

sys.stdout = open(sys.argv[4], "w", newline="\n")
COS = table("Cos128_Lookup")[1]


def cos128(angle):
    a = angle & 255
    if a <= 64:
        return COS[a]
    if a <= 128:
        return -COS[128 - a]
    if a <= 192:
        return -COS[a - 128]
    return COS[256 - a]


def brev(bits, x):
    return sum((x >> i & 1) << (bits - 1 - i) for i in range(bits))


def at(base, i):
    return f"[{base} + {4 * i}]" if i else f"[{base}]"


def B(base, a, b, angle, flip):
    """a butterfly rotation, then an exchange when flip"""
    c, s = cos128(angle), cos128(angle - 64)
    x, y = (b, a) if flip else (a, b)
    print(f"""    movsxd rax, dword {at(base, a)}
    movsxd rdx, dword {at(base, b)}
    imul rcx, rax, {c}
    imul r10, rdx, {s}
    sub rcx, r10
    imul rax, rax, {s}
    imul rdx, rdx, {c}
    add rax, rdx
    add rcx, 2048
    add rax, 2048
    sar rcx, 12
    sar rax, 12
    mov {at(base, x)}, ecx
    mov {at(base, y)}, eax""")


def H(base, a, b, flip):
    """a clamped sum and difference"""
    if flip:
        a, b = b, a
    print(f"""    mov eax, {at(base, a)}
    mov ecx, eax
    mov edx, {at(base, b)}
    add eax, edx
    sub ecx, edx
    cmp eax, r8d
    cmovg eax, r8d
    cmp eax, r9d
    cmovl eax, r9d
    cmp ecx, r8d
    cmovg ecx, r8d
    cmp ecx, r9d
    cmovl ecx, r9d
    mov {at(base, a)}, eax
    mov {at(base, b)}, ecx""")


def dct(n):
    size = 1 << n
    print(f"FUNC av1_idct{size}")
    for i in range(size):
        print(f"    mov eax, {at('rsi', brev(n, i))}\n    mov {at('rdi', i)}, eax")
    T = "rdi"
    two, four = range(2), range(4)
    if n == 6:
        for i in range(16):
            B(T, 32 + i, 63 - i, 63 - 4 * brev(4, i), 0)
    if n >= 5:
        for i in range(8):
            B(T, 16 + i, 31 - i, 6 + (brev(3, 7 - i) << 3), 0)
    if n == 6:
        for i in range(16):
            H(T, 32 + i * 2, 33 + i * 2, i & 1)
    if n >= 4:
        for i in four:
            B(T, 8 + i, 15 - i, 12 + (brev(2, 3 - i) << 4), 0)
    if n >= 5:
        for i in range(8):
            H(T, 16 + 2 * i, 17 + 2 * i, i & 1)
    if n == 6:
        for i in four:
            for j in two:
                B(T, 62 - i * 4 - j, 33 + i * 4 + j, 60 - 16 * brev(2, i) + 64 * j, 1)
    if n >= 3:
        for i in two:
            B(T, 4 + i, 7 - i, 56 - 32 * i, 0)
    if n >= 4:
        for i in four:
            H(T, 8 + 2 * i, 9 + 2 * i, i & 1)
    if n >= 5:
        for i in two:
            for j in two:
                B(T, 30 - 4 * i - j, 17 + 4 * i + j, 24 + (j << 6) + ((1 - i) << 5), 1)
    if n == 6:
        for i in range(8):
            for j in two:
                H(T, 32 + i * 4 + j, 35 + i * 4 - j, i & 1)
    for i in two:
        B(T, 2 * i, 2 * i + 1, 32 + 16 * i, 1 - i)
    if n >= 3:
        for i in two:
            H(T, 4 + 2 * i, 5 + 2 * i, i)
    if n >= 4:
        for i in two:
            B(T, 14 - i, 9 + i, 48 + 64 * i, 1)
    if n >= 5:
        for i in four:
            for j in two:
                H(T, 16 + 4 * i + j, 19 + 4 * i - j, i & 1)
    if n == 6:
        for i in two:
            for j in four:
                B(T, 61 - i * 8 - j, 34 + i * 8 + j, 56 - i * 32 + (j >> 1) * 64, 1)
    for i in two:
        H(T, i, 3 - i, 0)
    if n >= 3:
        B(T, 6, 5, 32, 1)
    if n >= 4:
        for i in two:
            for j in two:
                H(T, 8 + 4 * i + j, 11 + 4 * i - j, i)
    if n >= 5:
        for i in four:
            B(T, 29 - i, 18 + i, 48 + (i >> 1) * 64, 1)
    if n == 6:
        for i in four:
            for j in four:
                H(T, 32 + 8 * i + j, 39 + 8 * i - j, i & 1)
    if n >= 3:
        for i in four:
            H(T, i, 7 - i, 0)
    if n >= 4:
        for i in two:
            B(T, 13 - i, 10 + i, 32, 1)
    if n >= 5:
        for i in two:
            for j in four:
                H(T, 16 + i * 8 + j, 23 + i * 8 - j, i)
    if n == 6:
        for i in range(8):
            B(T, 59 - i, 36 + i, 48 if i < 4 else 112, 1)
    if n >= 4:
        for i in range(8):
            H(T, i, 15 - i, 0)
    if n >= 5:
        for i in four:
            B(T, 27 - i, 20 + i, 32, 1)
    if n == 6:
        for i in range(8):
            H(T, 32 + i, 47 - i, 0)
            H(T, 48 + i, 63 - i, 1)
    if n >= 5:
        for i in range(16):
            H(T, i, 31 - i, 0)
    if n == 6:
        for i in range(8):
            B(T, 55 - i, 40 + i, 32, 1)
        for i in range(32):
            H(T, i, 63 - i, 0)
    print("    ret\n")


def adst(n):
    size = 1 << n
    T = "scratch"
    print(f"FUNC av1_iadst{size}")
    for i in range(size):
        idx = i - 1 if i & 1 else size - i - 1
        print(f"    mov eax, {at('rsi', idx)}\n    mov {at(T, i)}, eax")
    two, four = range(2), range(4)
    if n == 3:
        for i in four:
            B(T, 2 * i, 2 * i + 1, 60 - 16 * i, 1)
        for i in four:
            H(T, i, 4 + i, 0)
        for i in two:
            B(T, 4 + 3 * i, 5 + i, 48 - 32 * i, 1)
        for i in two:
            for j in two:
                H(T, 4 * j + i, 2 + 4 * j + i, 0)
        for i in two:
            B(T, 2 + 4 * i, 3 + 4 * i, 32, 1)
    else:
        for i in range(8):
            B(T, 2 * i, 2 * i + 1, 62 - 8 * i, 1)
        for i in range(8):
            H(T, i, 8 + i, 0)
        for i in two:
            B(T, 8 + 2 * i, 9 + 2 * i, 56 - 32 * i, 1)
            B(T, 13 + 2 * i, 12 + 2 * i, 8 + 32 * i, 1)
        for i in four:
            for j in two:
                H(T, 8 * j + i, 4 + 8 * j + i, 0)
        for i in two:
            for j in two:
                B(T, 4 + 8 * j + 3 * i, 5 + 8 * j + i, 48 - 32 * i, 1)
        for i in two:
            for j in four:
                H(T, 4 * j + i, 2 + 4 * j + i, 0)
        for i in four:
            B(T, 2 + 4 * i, 3 + 4 * i, 32, 1)
    for i in range(size):
        a = i >> 3 & 1
        b = (i >> 2 & 1) ^ (i >> 3 & 1)
        c = (i >> 1 & 1) ^ (i >> 2 & 1)
        d = (i & 1) ^ (i >> 1 & 1)
        idx = (d << 3 | c << 2 | b << 1 | a) >> (4 - n)
        print(f"    mov eax, {at(T, idx)}")
        if i & 1:
            print("    neg eax")
        print(f"    mov {at('rdi', i)}, eax")
    print("    ret\n")


def adst4():
    print("""FUNC av1_iadst4
    movsxd rax, dword [rsi]         ; T0
    movsxd rcx, dword [rsi + 4]     ; T1
    movsxd rdx, dword [rsi + 8]     ; T2
    movsxd r10, dword [rsi + 12]    ; T3
    ; x2 = SINPI_3_9 * (T0 - T2 + T3)
    mov r11, rax
    sub r11, rdx
    add r11, r10
    imul r11, r11, 3344
    add r11, 2048
    sar r11, 12
    mov [rdi + 8], r11d
    imul rcx, rcx, 3344             ; s3
    push rcx
    imul rcx, rax, 1321             ; s0 = S1 T0 + S4 T2 + S2 T3
    imul rax, rax, 2482             ; s1 = S2 T0 - S1 T2 - S4 T3
    imul r11, rdx, 3803
    add rcx, r11
    imul r11, rdx, 1321
    sub rax, r11
    imul r11, r10, 2482
    add rcx, r11
    imul r11, r10, 3803
    sub rax, r11
    pop r11
    mov rdx, rcx                    ; x3 = s0 + s1 - s3
    add rdx, rax
    sub rdx, r11
    add rcx, r11                    ; x0 = s0 + s3
    add rax, r11                    ; x1 = s1 + s3
    add rcx, 2048
    add rax, 2048
    add rdx, 2048
    sar rcx, 12
    sar rax, 12
    sar rdx, 12
    mov [rdi], ecx
    mov [rdi + 4], eax
    mov [rdi + 12], edx
    ret
""")


def identity(n):
    size = 1 << n
    print(f"FUNC av1_iidentity{size}")
    for i in range(size):
        print(f"    movsxd rax, dword {at('rsi', i)}")
        if n == 2:
            print("    imul rax, rax, 5793\n    add rax, 2048\n    sar rax, 12")
        elif n == 3:
            print("    add rax, rax")
        elif n == 4:
            print("    imul rax, rax, 11586\n    add rax, 2048\n    sar rax, 12")
        else:
            print("    shl rax, 2")
        print(f"    mov {at('rdi', i)}, eax")
    print("    ret\n")


print("""; AV1's one-dimensional inverse transforms (specification 7.13.2), generated by
; scripts/av1_tables.py. Do not edit by hand.
;
; All take rsi = the input, rdi = the output (not the same place), dwords, and
; r8d, r9d = the range sums are clamped to. They change rax, rcx, rdx, r10, r11.

%include "macros.inc"

section .bss align=16
scratch:        resd 16

section .text
""")
adst4()
for n in (2, 3, 4, 5, 6):
    dct(n)
for n in (3, 4):
    adst(n)
for n in (2, 3, 4, 5):
    identity(n)
