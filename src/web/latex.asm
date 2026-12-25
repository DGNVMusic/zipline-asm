; LaTeX math to MathML, for .tex and .katex files: the part of what KaTeX takes
; that documents use, written the way KaTeX writes it (inline mode, one
; expression per file). Anything it does not know is an error, as with KaTeX's
; throwOnError.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern sb_put, sb_putc, sb_new, mem_eq, mem_copy, ralloc

%define DEPTH_LIMIT 60

; what a command is
%define K_MI       1            ; <mi>x</mi>
%define K_MIN      2            ; <mi mathvariant="normal">x</mi>
%define K_MO       3            ; <mo>x</mo>
%define K_MON      4            ; <mo mathvariant="normal">x</mo>
%define K_DELIM    5            ; <mo stretchy="false">x</mo>
%define K_BIGOP    6            ; a sum: limits above and below in display style
%define K_INTEGRAL 7
%define K_FUNC     8            ; sin
%define K_LIMFUNC  9            ; lim
%define K_RAW      10           ; a fixed piece of markup, one element
%define K_ACCENT   11
%define K_WIDE     12           ; a stretched accent over the argument
%define K_UNDER    13           ; and under it
%define K_BRACE    14           ; \overbrace
%define K_UBRACE   15
%define K_FONT     16
%define K_TEXT     17
%define K_FRAC     18
%define K_DFRAC    19
%define K_TFRAC    20
%define K_BINOM    21
%define K_SQRT     22
%define K_LEFT     23
%define K_BEGIN    24
%define K_OVERSET  25
%define K_UNDERSET 26
%define K_OPNAME   27
%define K_COLOR    28
%define K_BOXED    29
%define K_PHANTOM  30
%define K_SIZED    31           ; \big and friends: the text is the size
%define K_STYLE    32           ; \displaystyle and friends: the text is the tag
%define K_NOT      33
%define K_PMOD     34
%define K_BMOD     35
%define K_SUBSTACK 36
%define K_TEXTVAR  37           ; \textbf inside text
%define K_PADDED   38           ; an operator between thick spaces (\implies)

; flags of the atom just written
%define A_BIGOP    1            ; takes limits in display style
%define A_LIMITS   2            ; takes them now (\overbrace)

; CMD name, kind, text
%macro CMD 2-3 ""
%%n: db %%ne - %%n - 1, %1
%%ne:
    db %2
%%t: db %%te - %%t - 1, %3
%%te:
%endmacro

section .rodata

commands:
    CMD "alpha", K_MI, "α"
    CMD "beta", K_MI, "β"
    CMD "gamma", K_MI, "γ"
    CMD "delta", K_MI, "δ"
    CMD "epsilon", K_MI, "ϵ"
    CMD "varepsilon", K_MI, "ε"
    CMD "zeta", K_MI, "ζ"
    CMD "eta", K_MI, "η"
    CMD "theta", K_MI, "θ"
    CMD "vartheta", K_MI, "ϑ"
    CMD "iota", K_MI, "ι"
    CMD "kappa", K_MI, "κ"
    CMD "varkappa", K_MIN, "ϰ"
    CMD "lambda", K_MI, "λ"
    CMD "mu", K_MI, "μ"
    CMD "nu", K_MI, "ν"
    CMD "xi", K_MI, "ξ"
    CMD "omicron", K_MI, "ο"
    CMD "pi", K_MI, "π"
    CMD "varpi", K_MI, "ϖ"
    CMD "rho", K_MI, "ρ"
    CMD "varrho", K_MI, "ϱ"
    CMD "sigma", K_MI, "σ"
    CMD "varsigma", K_MI, "ς"
    CMD "tau", K_MI, "τ"
    CMD "upsilon", K_MI, "υ"
    CMD "phi", K_MI, "ϕ"
    CMD "varphi", K_MI, "φ"
    CMD "chi", K_MI, "χ"
    CMD "psi", K_MI, "ψ"
    CMD "omega", K_MI, "ω"
    CMD "digamma", K_MIN, "ϝ"
    CMD "Gamma", K_MIN, "Γ"
    CMD "Delta", K_MIN, "Δ"
    CMD "Theta", K_MIN, "Θ"
    CMD "Lambda", K_MIN, "Λ"
    CMD "Xi", K_MIN, "Ξ"
    CMD "Pi", K_MIN, "Π"
    CMD "Sigma", K_MIN, "Σ"
    CMD "Upsilon", K_MIN, "Υ"
    CMD "Phi", K_MIN, "Φ"
    CMD "Psi", K_MIN, "Ψ"
    CMD "Omega", K_MIN, "Ω"

    CMD "infty", K_MIN, "∞"
    CMD "partial", K_MIN, "∂"
    CMD "nabla", K_MIN, "∇"
    CMD "forall", K_MIN, "∀"
    CMD "exists", K_MIN, "∃"
    CMD "nexists", K_MIN, "∄"
    CMD "emptyset", K_MIN, "∅"
    CMD "varnothing", K_MIN, "∅"
    CMD "aleph", K_MIN, "ℵ"
    CMD "hbar", K_MIN, "ℏ"
    CMD "ell", K_MIN, "ℓ"
    CMD "Re", K_MIN, "ℜ"
    CMD "Im", K_MIN, "ℑ"
    CMD "wp", K_MIN, "℘"
    CMD "imath", K_MIN, "ı"
    CMD "jmath", K_MIN, "ȷ"
    CMD "angle", K_MIN, "∠"
    CMD "triangle", K_MIN, "△"
    CMD "top", K_MIN, "⊤"
    CMD "bot", K_MIN, "⊥"
    CMD "neg", K_MIN, "¬"
    CMD "lnot", K_MIN, "¬"
    CMD "surd", K_MIN, "√"
    CMD "flat", K_MIN, "♭"
    CMD "sharp", K_MIN, "♯"
    CMD "natural", K_MIN, "♮"
    CMD "backslash", K_MIN, "\"
    CMD "vert", K_MIN, "∣"
    CMD "Vert", K_MIN, "∥"
    CMD "|", K_MIN, "∥"
    CMD "%", K_MIN, "%"
    CMD "$", K_MIN, "$"
    CMD "#", K_MIN, "#"
    CMD "&", K_MIN, "&amp;"
    CMD "_", K_MIN, "_"
    CMD "degree", K_MIN, "°"
    CMD "prime", K_MON, "′"
    CMD "neq", K_MON, "≠"
    CMD "ne", K_MON, "≠"
    CMD "notin", K_MON, "∉"

    CMD "{", K_DELIM, "{"
    CMD "}", K_DELIM, "}"
    CMD "lbrace", K_DELIM, "{"
    CMD "rbrace", K_DELIM, "}"
    CMD "lbrack", K_DELIM, "["
    CMD "rbrack", K_DELIM, "]"
    CMD "langle", K_DELIM, "⟨"
    CMD "rangle", K_DELIM, "⟩"
    CMD "lfloor", K_DELIM, "⌊"
    CMD "rfloor", K_DELIM, "⌋"
    CMD "lceil", K_DELIM, "⌈"
    CMD "rceil", K_DELIM, "⌉"
    CMD "lvert", K_DELIM, "∣"
    CMD "rvert", K_DELIM, "∣"
    CMD "lVert", K_DELIM, "∥"
    CMD "rVert", K_DELIM, "∥"

    CMD "cdot", K_MO, "⋅"
    CMD "times", K_MO, "×"
    CMD "div", K_MO, "÷"
    CMD "pm", K_MO, "±"
    CMD "mp", K_MO, "∓"
    CMD "circ", K_MO, "∘"
    CMD "bullet", K_MO, "∙"
    CMD "ast", K_MO, "∗"
    CMD "star", K_MO, "⋆"
    CMD "dagger", K_MO, "†"
    CMD "ddagger", K_MO, "‡"
    CMD "oplus", K_MO, "⊕"
    CMD "ominus", K_MO, "⊖"
    CMD "otimes", K_MO, "⊗"
    CMD "oslash", K_MO, "⊘"
    CMD "odot", K_MO, "⊙"
    CMD "setminus", K_MO, "∖"
    CMD "vee", K_MO, "∨"
    CMD "lor", K_MO, "∨"
    CMD "wedge", K_MO, "∧"
    CMD "land", K_MO, "∧"
    CMD "cup", K_MO, "∪"
    CMD "cap", K_MO, "∩"
    CMD "sqcup", K_MO, "⊔"
    CMD "sqcap", K_MO, "⊓"
    CMD "uplus", K_MO, "⊎"

    CMD "leq", K_MO, "≤"
    CMD "le", K_MO, "≤"
    CMD "geq", K_MO, "≥"
    CMD "ge", K_MO, "≥"
    CMD "ll", K_MO, "≪"
    CMD "gg", K_MO, "≫"
    CMD "approx", K_MO, "≈"
    CMD "equiv", K_MO, "≡"
    CMD "sim", K_MO, "∼"
    CMD "simeq", K_MO, "≃"
    CMD "cong", K_MO, "≅"
    CMD "doteq", K_MO, "≐"
    CMD "asymp", K_MO, "≍"
    CMD "propto", K_MO, "∝"
    CMD "in", K_MO, "∈"
    CMD "ni", K_MO, "∋"
    CMD "subset", K_MO, "⊂"
    CMD "supset", K_MO, "⊃"
    CMD "subseteq", K_MO, "⊆"
    CMD "supseteq", K_MO, "⊇"
    CMD "sqsubseteq", K_MO, "⊑"
    CMD "sqsupseteq", K_MO, "⊒"
    CMD "perp", K_MO, "⊥"
    CMD "parallel", K_MO, "∥"
    CMD "mid", K_MO, "∣"
    CMD "prec", K_MO, "≺"
    CMD "succ", K_MO, "≻"
    CMD "preceq", K_MO, "⪯"
    CMD "succeq", K_MO, "⪰"
    CMD "vdash", K_MO, "⊢"
    CMD "dashv", K_MO, "⊣"
    CMD "models", K_MO, "⊨"

    CMD "to", K_MO, "→"
    CMD "rightarrow", K_MO, "→"
    CMD "leftarrow", K_MO, "←"
    CMD "gets", K_MO, "←"
    CMD "leftrightarrow", K_MO, "↔"
    CMD "Rightarrow", K_MO, "⇒"
    CMD "Leftarrow", K_MO, "⇐"
    CMD "Leftrightarrow", K_MO, "⇔"
    CMD "longrightarrow", K_MO, "⟶"
    CMD "longleftarrow", K_MO, "⟵"
    CMD "longleftrightarrow", K_MO, "⟷"
    CMD "Longrightarrow", K_MO, "⟹"
    CMD "Longleftarrow", K_MO, "⟸"
    CMD "Longleftrightarrow", K_MO, "⟺"
    CMD "mapsto", K_MO, "↦"
    CMD "longmapsto", K_MO, "⟼"
    CMD "hookrightarrow", K_MO, "↪"
    CMD "uparrow", K_MO, "↑"
    CMD "downarrow", K_MO, "↓"
    CMD "updownarrow", K_MO, "↕"
    CMD "Uparrow", K_MO, "⇑"
    CMD "Downarrow", K_MO, "⇓"
    CMD "nearrow", K_MO, "↗"
    CMD "searrow", K_MO, "↘"
    CMD "implies", K_PADDED, "⟹"
    CMD "impliedby", K_PADDED, "⟸"
    CMD "iff", K_PADDED, "⟺"

    CMD "ldots", K_MO, "…"
    CMD "dots", K_MO, "…"
    CMD "cdots", K_MO, "⋯"
    CMD "vdots", K_MIN, "⋮"
    CMD "colon", K_MO, ":"
    CMD "ddots", K_MO, "⋱"

    CMD "sum", K_BIGOP, "∑"
    CMD "prod", K_BIGOP, "∏"
    CMD "coprod", K_BIGOP, "∐"
    CMD "bigcup", K_BIGOP, "⋃"
    CMD "bigcap", K_BIGOP, "⋂"
    CMD "bigoplus", K_BIGOP, "⨁"
    CMD "bigotimes", K_BIGOP, "⨂"
    CMD "bigvee", K_BIGOP, "⋁"
    CMD "bigwedge", K_BIGOP, "⋀"
    CMD "bigsqcup", K_BIGOP, "⨆"
    CMD "biguplus", K_BIGOP, "⨄"
    CMD "int", K_INTEGRAL, "∫"
    CMD "iint", K_INTEGRAL, "∬"
    CMD "iiint", K_INTEGRAL, "∭"
    CMD "oint", K_INTEGRAL, "∮"

    CMD "sin", K_FUNC, "sin"
    CMD "cos", K_FUNC, "cos"
    CMD "tan", K_FUNC, "tan"
    CMD "cot", K_FUNC, "cot"
    CMD "sec", K_FUNC, "sec"
    CMD "csc", K_FUNC, "csc"
    CMD "sinh", K_FUNC, "sinh"
    CMD "cosh", K_FUNC, "cosh"
    CMD "tanh", K_FUNC, "tanh"
    CMD "coth", K_FUNC, "coth"
    CMD "arcsin", K_FUNC, "arcsin"
    CMD "arccos", K_FUNC, "arccos"
    CMD "arctan", K_FUNC, "arctan"
    CMD "log", K_FUNC, "log"
    CMD "ln", K_FUNC, "ln"
    CMD "lg", K_FUNC, "lg"
    CMD "exp", K_FUNC, "exp"
    CMD "deg", K_FUNC, "deg"
    CMD "arg", K_FUNC, "arg"
    CMD "dim", K_FUNC, "dim"
    CMD "ker", K_FUNC, "ker"
    CMD "hom", K_FUNC, "hom"
    CMD "lim", K_LIMFUNC, "lim"
    CMD "max", K_LIMFUNC, "max"
    CMD "min", K_LIMFUNC, "min"
    CMD "sup", K_LIMFUNC, "sup"
    CMD "inf", K_LIMFUNC, "inf"
    CMD "det", K_LIMFUNC, "det"
    CMD "gcd", K_LIMFUNC, "gcd"
    CMD "Pr", K_LIMFUNC, "Pr"
    CMD "liminf", K_LIMFUNC, `lim\xE2\x80\x89inf`
    CMD "limsup", K_LIMFUNC, `lim\xE2\x80\x89sup`

    CMD ",", K_RAW, `<mtext>\xE2\x80\x89</mtext>`
    CMD "thinspace", K_RAW, `<mtext>\xE2\x80\x89</mtext>`
    CMD ":", K_RAW, `<mtext>\xE2\x80\x85</mtext>`
    CMD ">", K_RAW, `<mtext>\xE2\x80\x85</mtext>`
    CMD "medspace", K_RAW, `<mtext>\xE2\x80\x85</mtext>`
    CMD ";", K_RAW, `<mtext>\xE2\x80\x85\xE2\x80\x8A</mtext>`
    CMD "thickspace", K_RAW, `<mtext>\xE2\x80\x85\xE2\x80\x8A</mtext>`
    CMD "!", K_RAW, `<mtext>\xE2\x80\x89\xE2\x81\xA3</mtext>`
    CMD " ", K_RAW, `<mtext>\xC2\xA0</mtext>`
    CMD "space", K_RAW, `<mtext>\xC2\xA0</mtext>`
    CMD "quad", K_RAW, `<mspace width="1em"/>`
    CMD "qquad", K_RAW, `<mspace width="2em"/>`
    CMD "enspace", K_RAW, `<mspace width="0.5em"/>`

    CMD "hat", K_ACCENT, "^"
    CMD "bar", K_ACCENT, "ˉ"
    CMD "vec", K_ACCENT, `\xE2\x83\x97`
    CMD "tilde", K_ACCENT, "~"
    CMD "dot", K_ACCENT, "˙"
    CMD "ddot", K_ACCENT, "¨"
    CMD "check", K_ACCENT, "ˇ"
    CMD "breve", K_ACCENT, "˘"
    CMD "acute", K_ACCENT, "ˊ"
    CMD "grave", K_ACCENT, "ˋ"
    CMD "mathring", K_ACCENT, "˚"
    CMD "overline", K_WIDE, "‾"
    CMD "widehat", K_WIDE, "^"
    CMD "widetilde", K_WIDE, "~"
    CMD "overrightarrow", K_WIDE, "→"
    CMD "overleftarrow", K_WIDE, "←"
    CMD "overleftrightarrow", K_WIDE, "↔"
    CMD "underline", K_UNDER, "‾"
    CMD "overbrace", K_BRACE, "⏞"
    CMD "underbrace", K_UBRACE, "⏟"

    CMD "mathrm", K_FONT, "normal"
    CMD "mathbf", K_FONT, "bold"
    CMD "mathit", K_FONT, ""
    CMD "mathnormal", K_FONT, ""
    CMD "mathbb", K_FONT, "double-struck"
    CMD "mathcal", K_FONT, "script"
    CMD "mathscr", K_FONT, "script"
    CMD "mathfrak", K_FONT, "fraktur"
    CMD "mathsf", K_FONT, "sans-serif"
    CMD "mathtt", K_FONT, "monospace"
    CMD "boldsymbol", K_FONT, "bold-italic"
    CMD "bm", K_FONT, "bold-italic"

    CMD "text", K_TEXT, ""
    CMD "textrm", K_TEXT, ""
    CMD "textnormal", K_TEXT, ""
    CMD "mbox", K_TEXT, ""
    CMD "textbf", K_TEXT, "bold"
    CMD "textit", K_TEXT, "italic"
    CMD "emph", K_TEXT, "italic"
    CMD "textsf", K_TEXT, "sans-serif"
    CMD "texttt", K_TEXT, "monospace"

    CMD "frac", K_FRAC
    CMD "dfrac", K_DFRAC
    CMD "cfrac", K_DFRAC
    CMD "tfrac", K_TFRAC
    CMD "binom", K_BINOM
    CMD "sqrt", K_SQRT
    CMD "left", K_LEFT
    CMD "begin", K_BEGIN
    CMD "overset", K_OVERSET
    CMD "stackrel", K_OVERSET
    CMD "underset", K_UNDERSET
    CMD "operatorname", K_OPNAME
    CMD "color", K_COLOR
    CMD "textcolor", K_COLOR
    CMD "boxed", K_BOXED
    CMD "phantom", K_PHANTOM
    CMD "not", K_NOT
    CMD "pmod", K_PMOD
    CMD "bmod", K_BMOD
    CMD "substack", K_SUBSTACK
    CMD "big", K_SIZED, "1.2em"
    CMD "bigl", K_SIZED, "1.2em"
    CMD "bigr", K_SIZED, "1.2em"
    CMD "bigm", K_SIZED, "1.2em"
    CMD "Big", K_SIZED, "1.8em"
    CMD "Bigl", K_SIZED, "1.8em"
    CMD "Bigr", K_SIZED, "1.8em"
    CMD "Bigm", K_SIZED, "1.8em"
    CMD "bigg", K_SIZED, "2.4em"
    CMD "biggl", K_SIZED, "2.4em"
    CMD "biggr", K_SIZED, "2.4em"
    CMD "biggm", K_SIZED, "2.4em"
    CMD "Bigg", K_SIZED, "3em"
    CMD "Biggl", K_SIZED, "3em"
    CMD "Biggr", K_SIZED, "3em"
    CMD "Biggm", K_SIZED, "3em"
    CMD "displaystyle", K_STYLE, `scriptlevel="0" displaystyle="true"`
    CMD "textstyle", K_STYLE, `scriptlevel="0" displaystyle="false"`
    CMD "scriptstyle", K_STYLE, `scriptlevel="1" displaystyle="false"`
    CMD "tiny", K_STYLE, `mathsize="0.5em"`
    CMD "scriptsize", K_STYLE, `mathsize="0.7em"`
    CMD "footnotesize", K_STYLE, `mathsize="0.8em"`
    CMD "small", K_STYLE, `mathsize="0.9em"`
    CMD "normalsize", K_STYLE, `mathsize="1em"`
    CMD "large", K_STYLE, `mathsize="1.2em"`
    CMD "Large", K_STYLE, `mathsize="1.44em"`
    CMD "LARGE", K_STYLE, `mathsize="1.728em"`
    CMD "huge", K_STYLE, `mathsize="2.074em"`
    CMD "Huge", K_STYLE, `mathsize="2.488em"`
    db 0xff

; the delimiters \left, \right, \middle and \big take: what is written after the
; backslash or alone, and what stands for it
delimiters:
%macro DELIM 2
    CMD %1, 0, %2
%endmacro
    DELIM "(", "("
    DELIM ")", ")"
    DELIM "[", "["
    DELIM "]", "]"
    DELIM "|", "|"
    DELIM "/", "/"
    DELIM "<", "&lt;"
    DELIM ">", "&gt;"
    DELIM ".", ""
    DELIM "\{", "{"
    DELIM "\}", "}"
    DELIM "\|", "∥"
    DELIM "\lbrace", "{"
    DELIM "\rbrace", "}"
    DELIM "\lbrack", "["
    DELIM "\rbrack", "]"
    DELIM "\vert", "|"
    DELIM "\lvert", "|"
    DELIM "\rvert", "|"
    DELIM "\Vert", "∥"
    DELIM "\lVert", "∥"
    DELIM "\rVert", "∥"
    DELIM "\langle", "⟨"
    DELIM "\rangle", "⟩"
    DELIM "\lfloor", "⌊"
    DELIM "\rfloor", "⌋"
    DELIM "\lceil", "⌈"
    DELIM "\rceil", "⌉"
    DELIM "\backslash", "\"
    DELIM "\uparrow", "↑"
    DELIM "\downarrow", "↓"
    DELIM "\Uparrow", "⇑"
    DELIM "\Downarrow", "⇓"
    db 0xff

; a character outside \ { } ^ _ & and what it is written as
punctuation:
%macro PUNCT 3
    CMD %1, %2, %3
%endmacro
    PUNCT "+", K_MO, "+"
    PUNCT "-", K_MO, "−"
    PUNCT "*", K_MO, "∗"
    PUNCT "=", K_MO, "="
    PUNCT "<", K_MO, "&lt;"
    PUNCT ">", K_MO, "&gt;"
    PUNCT ":", K_MO, ":"
    PUNCT ",", K_RAW, `<mo separator="true">,</mo>`
    PUNCT ";", K_RAW, `<mo separator="true">;</mo>`
    PUNCT "(", K_DELIM, "("
    PUNCT ")", K_DELIM, ")"
    PUNCT "[", K_DELIM, "["
    PUNCT "]", K_DELIM, "]"
    PUNCT "!", K_DELIM, "!"
    PUNCT "?", K_DELIM, "?"
    PUNCT "|", K_MIN, "∣"
    PUNCT "/", K_MIN, "/"
    PUNCT ".", K_MIN, "."
    PUNCT "@", K_MIN, "@"
    PUNCT `"`, K_MIN, "&quot;"
    PUNCT "`", K_MIN, "‘"
    db 0xff

; environments: name, fences, alignment, row spacing
%define E_CENTER  0
%define E_LEFT    1             ; cases
%define E_ALIGNED 2             ; right, left, right, ..
%define E_ARRAY   3             ; as the argument says

%macro ENV 6
    CMD %1, 0, ""
%%o: db %%oe - %%o - 1, %2
%%oe:
%%c: db %%ce - %%c - 1, %3
%%ce:
%%r: db %%re - %%r - 1, %5
%%re:
    db %4, %6
%endmacro

environments:
    ENV "matrix", "", "", E_CENTER, "0.16em", 0
    ENV "pmatrix", "(", ")", E_CENTER, "0.16em", 0
    ENV "bmatrix", "[", "]", E_CENTER, "0.16em", 0
    ENV "Bmatrix", "{", "}", E_CENTER, "0.16em", 0
    ENV "vmatrix", "∣", "∣", E_CENTER, "0.16em", 0
    ENV "Vmatrix", "∥", "∥", E_CENTER, "0.16em", 0
    ENV "smallmatrix", "", "", E_CENTER, "0.1em", 0
    ENV "cases", "{", "", E_LEFT, "0.36em", 0
    ENV "aligned", "", "", E_ALIGNED, "0.25em", 1
    ENV "split", "", "", E_ALIGNED, "0.25em", 1
    ENV "gathered", "", "", E_CENTER, "0.25em", 1
    ENV "array", "", "", E_ARRAY, "0.16em", 0
    db 0xff

LSTR m_undefined, "Undefined control sequence: \"
LSTR m_group, "Expected group"
LSTR m_brace, "Expected '}'"
LSTR m_eof, "Unexpected character"
LSTR m_double_sup, "Double superscript"
LSTR m_double_sub, "Double subscript"
LSTR m_deep, "Too many nested groups"
LSTR m_long, "The expression is too long"
LSTR m_right, "Expected '\right'"
LSTR m_delim, "Invalid delimiter"
LSTR m_env, "No such environment"
LSTR m_mismatch, "Mismatched \begin and \end"
LSTR m_limits, "Limit controls must follow a math operator"

LSTR x_mrow, "<mrow>"
LSTR x_mrow_end, "</mrow>"
LSTR x_msub, "<msub>"
LSTR x_msup, "<msup>"
LSTR x_msubsup, "<msubsup>"
LSTR x_munder, "<munder>"
LSTR x_mover, "<mover>"
LSTR x_munderover, "<munderover>"
LSTR x_empty_row, "<mrow></mrow>"

section .bss align=8
t_rsp:       resq 1             ; where an error unwinds to
t_error:     resq 2             ; message
t_name:      resq 2             ; the command it names, or 0
t_depth:     resq 1
t_display:   resq 1             ; display style
t_variant:   resq 2             ; mathvariant of letters, pointer 0: none
t_stop_row:  resq 1             ; "\\" ends the list
t_stop_br:   resq 1             ; "]" ends the list
t_atom:      resq 1             ; A_* of the atom just written
t_over:      resq 1             ; the list already had its \over

section .text

%macro OUT 1+
    mov rdi, rbx
    SBL %1
%endmacro

%macro OUTM 2
    mov rdi, rbx
    SBM %1, %2
%endmacro

; tex_render(sb, ptr, len) -> rax = 0, or a message and rdx its length;
; rcx/r8 = the command it names (r8 = 0: none)
; Appends <math>..</math>. On an error the builder holds a partial expression.
FUNC tex_render
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov r14, rsi
    mov r15, rdx
    mov [t_rsp], rsp
    mov qword [t_depth], 0
    mov qword [t_display], 0
    mov qword [t_variant], 0
    mov qword [t_stop_row], 0
    mov qword [t_stop_br], 0
    mov qword [t_name + 8], 0
    OUT `<math xmlns="http://www.w3.org/1998/Math/MathML"><semantics>`
    mov r14, [rbx + SB.len]
    call parse_list
    cmp r12, r13
    jb .stray
    ; a lone <mrow> or <mtable> stands as it is
    cmp rax, 1
    jne .wrap
    mov rsi, [rbx + SB.ptr]
    add rsi, r14
    cmp dword [rsi], "<mro"
    je .annotate
    cmp dword [rsi], "<mta"
    je .annotate
.wrap:
    mov rdi, r14
    lea rsi, [x_mrow]
    mov edx, x_mrow_len
    call insert
    OUT "</mrow>"
.annotate:
    OUT `<annotation encoding="application/x-tex">`
    mov r12, r13
    sub r12, r15
.source:
    cmp r12, r13
    jae .close
    movzx edi, byte [r12]
    call put_escaped
    inc r12
    jmp .source
.close:
    OUT "</annotation></semantics></math>"
    cmp qword [rbx + SB.overflow], 0
    jne .too_long
    xor eax, eax
    xor edx, edx
.out:
    mov rsp, [t_rsp]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.stray:
    lea rdi, [m_eof]
    mov esi, m_eof_len
    jmp fail
.too_long:
    lea rdi, [m_long]
    mov esi, m_long_len
    jmp fail

; fail(message, len): give up on the whole expression
fail:
    mov rsp, [t_rsp]
    mov rax, rdi
    mov rdx, rsi
    mov rcx, [t_name]
    mov r8, [t_name + 8]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro FAIL 1
    lea rdi, [%1]
    mov esi, %1_len
    jmp fail
%endmacro

; put_escaped(dil): one byte, made safe for HTML
put_escaped:
    cmp dil, '&'
    je .amp
    cmp dil, '<'
    je .lt
    cmp dil, '>'
    je .gt
    cmp dil, '"'
    je .quot
    mov esi, edi
    mov rdi, rbx
    jmp sb_putc
.amp:
    OUT "&amp;"
    ret
.lt:
    OUT "&lt;"
    ret
.gt:
    OUT "&gt;"
    ret
.quot:
    OUT "&quot;"
    ret

; insert(offset, ptr, len): put bytes before what was written from offset on
insert:
    mov rax, [rbx + SB.len]
    lea rcx, [rax + rdx]
    cmp rcx, [rbx + SB.cap]
    ja .full
    mov [rbx + SB.len], rcx
    mov r8, rsi                 ; the bytes
    mov r9, rdx
    mov r10, [rbx + SB.ptr]
    mov rcx, rax
    sub rcx, rdi                ; how many move up
    jz .copy
    lea rsi, [r10 + rax - 1]
    lea rax, [rsi + r9]
    push rdi
    mov rdi, rax
    std
    rep movsb
    cld
    pop rdi
.copy:
    add rdi, r10
    mov rsi, r8
    mov rcx, r9
    rep movsb
    ret
.full:
    mov qword [rbx + SB.overflow], 1
    FAIL m_long

; wrap_row(offset, count): put <mrow> around what was written from offset on,
; unless it is one element
wrap_row:
    cmp rsi, 1
    je .out
    lea rsi, [x_mrow]
    mov edx, x_mrow_len
    call insert
    OUT "</mrow>"
.out:
    ret

; skip_space(): white space and "%" comments
skip_space:
.next:
    cmp r12, r13
    jae .out
    mov al, [r12]
    cmp al, ' '
    je .step
    cmp al, 9
    je .step
    cmp al, 10
    je .step
    cmp al, 13
    je .step
    cmp al, '%'
    jne .out
.comment:
    inc r12
    cmp r12, r13
    jae .out
    cmp byte [r12], 10
    jne .comment
.step:
    inc r12
    jmp .next
.out:
    ret

; command_at(at) -> rax = the name after the "\" at `at`, rdx = its length
; (letters, or one other character; 0 at the end of the input)
command_at:
    lea rax, [rdi + 1]
    xor edx, edx
    cmp rax, r13
    jae .out
.letter:
    lea rcx, [rax + rdx]
    cmp rcx, r13
    jae .letters_end
    movzx ecx, byte [rcx]
    or ecx, 32
    sub ecx, 'a'
    cmp ecx, 25
    ja .letters_end
    inc rdx
    jmp .letter
.letters_end:
    test rdx, rdx
    jnz .out
    mov edx, 1
    ; a whole UTF-8 sequence
.more:
    lea rcx, [rax + rdx]
    cmp rcx, r13
    jae .out
    mov cl, [rcx]
    and cl, 0xc0
    cmp cl, 0x80
    jne .out
    inc rdx
    jmp .more
.out:
    ret

; at_command(name, len) -> eax = 1 when the input is at "\name"
at_command:
    xor eax, eax
    cmp r12, r13
    jae .out
    cmp byte [r12], '\'
    jne .out
    push rdi
    push rsi
    mov rdi, r12
    call command_at
    pop rcx
    pop rsi
    mov rdi, rax
    xchg rsi, rdx               ; (name, len) against (literal, len)
    jmp mem_eq
.out:
    ret

%macro AT_COMMAND 1
    STRING rdi, esi, %1
    call at_command
    test eax, eax
%endmacro

; skip_command(): step over "\name"
skip_command:
    mov rdi, r12
    call command_at
    lea r12, [rax + rdx]
    ret

; lookup(table, name, len) -> rax = the entry after its name (kind, text) | 0
lookup:
    push r14
    push r15
    mov r14, rsi
    mov r15, rdx
    mov r8, rdi
.entry:
    movzx ecx, byte [r8]
    cmp ecx, 0xff
    je .none
    inc r8
    cmp rcx, r15
    jne .skip
    mov rdi, r8
    mov rsi, rcx
    mov rdx, r14
    push rcx
    push r8
    call mem_eq
    pop r8
    pop rcx
    test eax, eax
    jnz .found
.skip:
    add r8, rcx
    inc r8                      ; the kind
    movzx ecx, byte [r8]
    lea r8, [r8 + rcx + 1]
    lea rax, [environments]
    cmp r8, rax
    jb .entry
    ; an environment has three more texts and two bytes
    lea rax, [m_undefined]
    cmp r8, rax
    jae .entry
    mov eax, 3
.field:
    movzx ecx, byte [r8]
    lea r8, [r8 + rcx + 1]
    dec eax
    jnz .field
    add r8, 2
    jmp .entry
.found:
    lea rax, [r8 + rcx]
    jmp .out
.none:
    xor eax, eax
.out:
    pop r15
    pop r14
    ret

; element(open, open_len, text, text_len, close, close_len)
element:
    push r8
    push r9
    push rdx
    push rcx
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rbx
    call sb_put
    pop rdx
    pop rsi
    mov rdi, rbx
    call sb_put
    pop rdx
    pop rsi
    mov rdi, rbx
    jmp sb_put

; ELEMENT "open", ptr, len, "close"
%macro ELEMENT 4
    mov rcx, %3
    mov rdx, %2
    STRING rdi, esi, %1
    STRING r8, r9d, %4
    call element
%endmacro

; ---------------------------------------------------------------- lists ----

; parse_list() -> rax = the number of elements written. Stops at the end, "}",
; "&", "\end", "\right", and at "\\" or "]" when those end the list.
parse_list:
    push r14
    push r15
    push rbp
    push qword [t_atom]
    inc qword [t_depth]
    cmp qword [t_depth], DEPTH_LIMIT
    ja .deep
    mov r14, [rbx + SB.len]     ; where the list starts
    xor r15d, r15d              ; elements
    xor ebp, ebp                ; 1: an \over splits it
.next:
    call skip_space
    cmp r12, r13
    jae .done
    mov al, [r12]
    cmp al, '}'
    je .done
    cmp al, '&'
    je .done
    cmp al, '$'                 ; ends the math inside \text
    je .done
    cmp al, ']'
    jne .not_bracket
    cmp qword [t_stop_br], 0
    jne .done
.not_bracket:
    cmp al, '\'
    jne .atom
    AT_COMMAND "end"
    jnz .done
    AT_COMMAND "right"
    jnz .done
    AT_COMMAND "\"
    jz .not_row
    cmp qword [t_stop_row], 0
    jne .done
    add r12, 2
    OUT `<mspace linebreak="newline"></mspace>`
    inc r15
    jmp .next
.not_row:
    AT_COMMAND "middle"
    jz .not_middle
    add r12, 7
    call delimiter
    ELEMENT `<mo fence="true" lspace="0.05em" rspace="0.05em">`, rax, rdx, "</mo>"
    inc r15
    jmp .next
.not_middle:
    AT_COMMAND "over"
    jz .not_over
    test ebp, ebp
    jnz .stray
    add r12, 5
    mov ebp, 1
    ; what is there becomes the numerator
    mov rdi, r14
    mov rsi, r15
    call wrap_row
    mov rdi, r14
    STRING rsi, edx, "<mfrac>"
    call insert
    mov r14, [rbx + SB.len]
    xor r15d, r15d
    jmp .next
.not_over:
    ; \displaystyle and the like hold for the rest of the list
    mov rdi, r12
    call command_at
    mov rsi, rax
    lea rdi, [commands]
    call lookup
    test rax, rax
    jz .atom
    cmp byte [rax], K_STYLE
    jne .atom
    movzx edx, byte [rax + 1]
    lea rsi, [rax + 2]
    push rsi
    push rdx
    call skip_command
    OUT "<mstyle "
    pop rdx
    pop rsi
    push qword [t_display]
    ; the style's own word on display style
    cmp rdx, 33
    jb .keep_display
    cmp byte [rsi + rdx - 5], 't'       ; ..="true"
    sete al
    movzx eax, al
    mov [t_display], rax
.keep_display:
    mov rdi, rbx
    call sb_put
    OUT ">"
    call parse_list
    OUT "</mstyle>"
    pop qword [t_display]
    inc r15
    jmp .done
.atom:
    call parse_scripted
    add r15, rax
    jmp .next
.done:
    test ebp, ebp
    jz .plain
    mov rdi, r14
    mov rsi, r15
    call wrap_row
    OUT "</mfrac>"
    mov r15d, 1
.plain:
    dec qword [t_depth]
    mov rax, r15
    pop qword [t_atom]
    pop rbp
    pop r15
    pop r14
    ret
.deep:
    FAIL m_deep
.stray:
    FAIL m_eof

; parse_scripted() -> rax = elements: an atom with its "^", "_" and "'"
parse_scripted:
    push rbp
    push r14
    push r15
    sub rsp, 64
%define S_START  [rsp]
%define S_BASE   [rsp + 8]      ; where the base ends
%define S_SUP    [rsp + 16]     ; where each script starts and ends
%define S_SUP_E  [rsp + 24]
%define S_SUB    [rsp + 32]
%define S_SUB_E  [rsp + 40]
%define S_FLAGS  [rsp + 48]
%define S_COUNT  [rsp + 56]
    mov rax, [rbx + SB.len]
    mov S_START, rax
    mov qword S_SUP, -1
    mov qword S_SUB, -1
    mov qword S_FLAGS, 0
    mov al, [r12]
    cmp al, '^'
    je .bare
    cmp al, '_'
    je .bare
    cmp al, "'"
    je .bare
    mov qword [t_atom], 0
    call parse_nucleus          ; rax = elements
    mov S_COUNT, rax
    mov rax, [t_atom]
    mov S_FLAGS, rax
    jmp .postfix
.bare:
    OUT "<mrow></mrow>"
    mov qword S_COUNT, 1
.postfix:
    mov rax, [rbx + SB.len]
    mov S_BASE, rax
.again:
    call skip_space
    cmp r12, r13
    jae .scripts_done
    mov al, [r12]
    cmp al, '^'
    je .sup
    cmp al, '_'
    je .sub
    cmp al, "'"
    je .prime
    cmp al, '\'
    jne .scripts_done
    AT_COMMAND "limits"
    jz .not_limits
    test qword S_FLAGS, A_BIGOP | A_LIMITS | 4
    jz .bad_limits
    or qword S_FLAGS, A_LIMITS
    add r12, 7
    jmp .again
.not_limits:
    AT_COMMAND "nolimits"
    jz .scripts_done
    test qword S_FLAGS, A_BIGOP | A_LIMITS | 4
    jz .bad_limits
    and qword S_FLAGS, ~(A_BIGOP | A_LIMITS)
    or qword S_FLAGS, 4
    add r12, 9
    jmp .again
.sup:
    cmp qword S_SUP, -1
    jne .double_sup
    inc r12
    mov rax, [rbx + SB.len]
    mov S_SUP, rax
    call parse_argument
    mov rax, [rbx + SB.len]
    mov S_SUP_E, rax
    jmp .again
.sub:
    cmp qword S_SUB, -1
    jne .double_sub
    inc r12
    mov rax, [rbx + SB.len]
    mov S_SUB, rax
    call parse_argument
    mov rax, [rbx + SB.len]
    mov S_SUB_E, rax
    jmp .again
.prime:
    cmp qword S_SUP, -1
    jne .double_sup
    mov r14, [rbx + SB.len]
    mov S_SUP, r14
    xor r15d, r15d
.primes:
    inc r15
    inc r12
    cmp r12, r13
    jae .primes_done
    cmp byte [r12], "'"
    je .primes
.primes_done:
    mov rbp, r15                ; how many
.put_prime:
    OUT `<mo mathvariant="normal">′</mo>`
    dec r15
    jnz .put_prime
    ; a superscript right after joins the primes
    cmp r12, r13
    jae .prime_end
    cmp byte [r12], '^'
    jne .prime_end
    inc r12
    call parse_argument
    inc rbp
.prime_end:
    cmp rbp, 1
    jne .prime_row
    ; one prime alone is set tight
    mov rax, S_SUP
    mov [rbx + SB.len], rax
    OUT `<mo mathvariant="normal" lspace="0em" rspace="0em">′</mo>`
    jmp .prime_placed
.prime_row:
    mov rdi, r14
    mov rsi, rbp
    call wrap_row
.prime_placed:
    mov rax, [rbx + SB.len]
    mov S_SUP_E, rax
    jmp .again
.scripts_done:
    cmp qword S_SUP, -1
    jne .wrap
    cmp qword S_SUB, -1
    jne .wrap
    mov rax, S_COUNT
    jmp .out
.wrap:
    ; a base of several elements (a function and its operator) is one group
    cmp qword S_COUNT, 1
    je .order
    mov r14, [rbx + SB.len]
    mov rdi, S_START
    lea rsi, [x_mrow]
    mov edx, x_mrow_len
    call insert
    ; its end goes where the base ended
    mov rdi, S_BASE
    add rdi, x_mrow_len
    lea rsi, [x_mrow_end]
    mov edx, x_mrow_end_len
    call insert
    mov rax, x_mrow_len + x_mrow_end_len
    cmp qword S_SUP, -1
    je .no_sup_shift
    add S_SUP, rax
    add S_SUP_E, rax
.no_sup_shift:
    cmp qword S_SUB, -1
    je .order
    add S_SUB, rax
    add S_SUB_E, rax
.order:
    ; MathML wants the subscript first
    cmp qword S_SUP, -1
    je .choose
    cmp qword S_SUB, -1
    je .choose
    mov rax, S_SUP
    cmp rax, S_SUB
    ja .choose
    mov r14, S_SUP_E
    sub r14, rax                ; the superscript's length
    mov rdi, r14
    call ralloc
    mov r15, rax
    mov rdi, rax
    mov rsi, [rbx + SB.ptr]
    add rsi, S_SUP
    mov rdx, r14
    call mem_copy
    mov rsi, [rbx + SB.ptr]
    add rsi, S_SUB
    mov rdx, S_SUB_E
    sub rdx, S_SUB
    mov rdi, [rbx + SB.ptr]
    add rdi, S_SUP
    call mem_copy
    mov rdi, rax
    mov rsi, r15
    mov rdx, r14
    call mem_copy
.choose:
    ; limits go above and below: \limits, or a sum in display style
    xor r14d, r14d
    test qword S_FLAGS, A_LIMITS
    jnz .limits
    test qword S_FLAGS, A_BIGOP
    jz .tag
    cmp qword [t_display], 0
    je .tag
.limits:
    mov r14d, 1
.tag:
    cmp qword S_SUP, -1
    je .only_sub
    cmp qword S_SUB, -1
    je .only_sup
    lea rsi, [x_msubsup]
    mov edx, x_msubsup_len
    test r14d, r14d
    jz .open
    lea rsi, [x_munderover]
    mov edx, x_munderover_len
    jmp .open
.only_sub:
    lea rsi, [x_msub]
    mov edx, x_msub_len
    test r14d, r14d
    jz .open
    lea rsi, [x_munder]
    mov edx, x_munder_len
    jmp .open
.only_sup:
    lea rsi, [x_msup]
    mov edx, x_msup_len
    test r14d, r14d
    jz .open
    lea rsi, [x_mover]
    mov edx, x_mover_len
.open:
    mov r15, rsi
    mov r14, rdx
    mov rdi, S_START
    call insert
    OUT "</"
    lea rsi, [r15 + 1]
    lea rdx, [r14 - 1]
    mov rdi, rbx
    call sb_put
    mov eax, 1
.out:
    add rsp, 64
    pop r15
    pop r14
    pop rbp
    ret
.double_sup:
    FAIL m_double_sup
.double_sub:
    FAIL m_double_sub
.bad_limits:
    FAIL m_limits

; parse_argument(): what a command or script takes, written as one element
parse_argument:
    push r14
    push qword [t_stop_row]
    push qword [t_stop_br]
    push qword [t_atom]
    mov qword [t_stop_row], 0
    mov qword [t_stop_br], 0
    call skip_space
    cmp r12, r13
    jae .missing
    mov al, [r12]
    cmp al, '}'
    je .missing
    cmp al, '&'
    je .missing
    cmp al, '^'
    je .missing
    cmp al, '_'
    je .missing
    mov r14, [rbx + SB.len]
    lea ecx, [rax - '0']
    cmp cl, 9
    ja .nucleus
    ; a single digit
    ELEMENT "<mn>", r12, 1, "</mn>"
    inc r12
    jmp .out
.nucleus:
    call parse_nucleus
    mov rsi, rax
    mov rdi, r14
    call wrap_row
.out:
    pop qword [t_atom]
    pop qword [t_stop_br]
    pop qword [t_stop_row]
    pop r14
    ret
.missing:
    FAIL m_group

; group(): the "{..}" at the input, written as one element
group:
    push r14
    push qword [t_stop_row]
    push qword [t_stop_br]
    mov qword [t_stop_row], 0
    mov qword [t_stop_br], 0
    inc r12
    mov r14, [rbx + SB.len]
    call parse_list
    cmp r12, r13
    jae .open
    cmp byte [r12], '}'
    jne .open
    inc r12
    mov rsi, rax
    mov rdi, r14
    call wrap_row
    pop qword [t_stop_br]
    pop qword [t_stop_row]
    pop r14
    ret
.open:
    FAIL m_brace

; parse_nucleus() -> rax = elements
parse_nucleus:
    push r14
    push r15
    push rbp
    mov al, [r12]
    cmp al, '{'
    je .group
    cmp al, '\'
    je .command
    cmp al, '~'
    je .tie
    lea ecx, [rax - '0']
    cmp cl, 9
    jbe .number
    mov ecx, eax
    or cl, 32
    sub cl, 'a'
    cmp cl, 25
    jbe .letter
    cmp al, 0x80
    jae .unicode
    cmp al, '.'
    jne .punctuation
    lea rcx, [r12 + 1]
    cmp rcx, r13
    jae .punctuation
    mov cl, [rcx]
    sub cl, '0'
    cmp cl, 9
    jbe .number
.punctuation:
    lea rdi, [punctuation]
    mov rsi, r12
    mov edx, 1
    call lookup
    test rax, rax
    jz .bad
    inc r12
    jmp .symbol
.bad:
    FAIL m_eof
.group:
    call group
    mov eax, 1
    jmp .out
.tie:
    inc r12
    OUT `<mtext>\xC2\xA0</mtext>`
    mov eax, 1
    jmp .out
.number:
    mov r14, r12
.digit:
    inc r12
    cmp r12, r13
    jae .number_end
    mov al, [r12]
    lea ecx, [rax - '0']
    cmp cl, 9
    jbe .digit
    cmp al, '.'
    jne .number_end
    lea rcx, [r12 + 1]
    cmp rcx, r13
    jae .number_end
    mov cl, [rcx]
    sub cl, '0'
    cmp cl, 9
    jbe .digit
.number_end:
    mov r15, r12
    sub r15, r14
    ; \mathbf and the like, though not \mathrm
    OUT "<mn"
    cmp qword [t_variant], 0
    je .number_plain
    mov rax, [t_variant]
    cmp dword [rax], "norm"
    je .number_plain
    call put_variant
.number_plain:
    OUT ">"
    OUTM r14, r15
    OUT "</mn>"
    mov eax, 1
    jmp .out
.letter:
    mov r14, r12
    mov r15d, 1
    inc r12
    jmp .identifier
.unicode:
    mov r14, r12
    inc r12
.continuation:
    cmp r12, r13
    jae .unicode_end
    mov al, [r12]
    and al, 0xc0
    cmp al, 0x80
    jne .unicode_end
    inc r12
    jmp .continuation
.unicode_end:
    mov r15, r12
    sub r15, r14
.identifier:
    OUT "<mi"
    cmp qword [t_variant], 0
    je .no_variant
    call put_variant
.no_variant:
    OUT ">"
    OUTM r14, r15
    OUT "</mi>"
    mov eax, 1
    jmp .out

.command:
    mov rdi, r12
    call command_at
    mov r14, rax
    mov r15, rdx
    lea r12, [rax + rdx]
    lea rdi, [commands]
    mov rsi, rax
    call lookup
    test rax, rax
    jz .undefined
.symbol:
    ; rax: the entry's kind and text
    movzx ecx, byte [rax]
    movzx ebp, byte [rax + 1]
    lea r14, [rax + 2]          ; text
    mov r15, rbp                ; its length
    jmp [kinds + rcx * 8]
.undefined:
    mov [t_name], r14
    mov [t_name + 8], r15
    FAIL m_undefined

.k_mi:
    cmp qword [t_variant], 0
    je .k_mi_plain
    mov rax, [t_variant]
    cmp dword [rax], "bold"
    je .identifier              ; \boldsymbol reaches the symbols
.k_mi_plain:
    ELEMENT "<mi>", r14, r15, "</mi>"
    jmp .one
.k_min:
    ELEMENT `<mi mathvariant="normal">`, r14, r15, "</mi>"
    jmp .one
.k_mo:
    ELEMENT "<mo>", r14, r15, "</mo>"
    jmp .one
.k_mon:
    ELEMENT `<mo mathvariant="normal">`, r14, r15, "</mo>"
    jmp .one
.k_delim:
    ELEMENT `<mo stretchy="false">`, r14, r15, "</mo>"
    jmp .one
.k_bigop:
    mov qword [t_atom], A_BIGOP
    jmp .k_mo
.k_integral:
    mov qword [t_atom], 4       ; takes \limits
    jmp .k_mo
.k_func:
    mov qword [t_atom], 4
    jmp .function
.k_limfunc:
    mov qword [t_atom], A_BIGOP
.function:
    cmp r15, 6                  ; "lim inf" and "lim sup" are upright text
    jbe .plain_function
    ELEMENT `<mi mathvariant="normal">`, r14, r15, `</mi><mo>\xE2\x81\xA1</mo>`
    jmp .two
.plain_function:
    ELEMENT "<mi>", r14, r15, `</mi><mo>\xE2\x81\xA1</mo>`
.two:
    mov eax, 2
    jmp .out
.k_raw:
    OUTM r14, r15
    jmp .one
.k_padded:
    OUT `<mtext>\xE2\x80\x85\xE2\x80\x8A</mtext>`
    ELEMENT "<mo>", r14, r15, "</mo>"
    OUT `<mtext>\xE2\x80\x85\xE2\x80\x8A</mtext>`
    mov eax, 3
    jmp .out

.k_accent:
    OUT `<mover accent="true">`
    call parse_argument
    ELEMENT "<mo>", r14, r15, "</mo></mover>"
    jmp .one
.k_wide:
    OUT `<mover accent="true">`
    call parse_argument
    ELEMENT `<mo stretchy="true">`, r14, r15, "</mo></mover>"
    jmp .one
.k_under:
    OUT `<munder accentunder="true">`
    call parse_argument
    ELEMENT `<mo stretchy="true">`, r14, r15, "</mo></munder>"
    jmp .one
.k_brace:
    OUT "<mover>"
    call parse_argument
    ELEMENT `<mo stretchy="true">`, r14, r15, "</mo></mover>"
    mov qword [t_atom], A_LIMITS
    jmp .one
.k_ubrace:
    OUT "<munder>"
    call parse_argument
    ELEMENT `<mo stretchy="true">`, r14, r15, "</mo></munder>"
    mov qword [t_atom], A_LIMITS
    jmp .one

.k_font:
    push qword [t_variant]
    push qword [t_variant + 8]
    mov [t_variant + 8], r15
    xor eax, eax
    test r15, r15
    cmovnz rax, r14
    mov [t_variant], rax
    call parse_argument
    pop qword [t_variant + 8]
    pop qword [t_variant]
    jmp .one

.k_text:
    mov rdi, r14
    mov rsi, r15
    call text_argument          ; rax = elements
    jmp .out

.k_frac:
    OUT "<mfrac>"
    call parse_argument
    call parse_argument
    OUT "</mfrac>"
    jmp .one
.k_dfrac:
    OUT `<mstyle scriptlevel="0" displaystyle="true">`
    mov r15d, 1
    jmp .styled_frac
.k_tfrac:
    OUT `<mstyle scriptlevel="0" displaystyle="false">`
    xor r15d, r15d
.styled_frac:
    push qword [t_display]
    mov [t_display], r15
    OUT "<mfrac>"
    call parse_argument
    call parse_argument
    OUT "</mfrac></mstyle>"
    pop qword [t_display]
    jmp .one
.k_binom:
    OUT `<mrow><mo fence="true">(</mo><mfrac linethickness="0px">`
    call parse_argument
    call parse_argument
    OUT `</mfrac><mo fence="true">)</mo></mrow>`
    jmp .one

.k_sqrt:
    call skip_space
    cmp r12, r13
    jae .sqrt_plain
    cmp byte [r12], '['
    jne .sqrt_plain
    ; the index comes first in the source and last in MathML
    inc r12
    mov r14, [rbx + SB.len]
    push qword [t_stop_br]
    mov qword [t_stop_br], 1
    call parse_list
    pop qword [t_stop_br]
    cmp r12, r13
    jae .sqrt_open
    cmp byte [r12], ']'
    jne .sqrt_open
    inc r12
    mov rsi, rax
    mov rdi, r14
    call wrap_row
    ; take the index aside, write the radicand, put the index back
    mov r15, [rbx + SB.len]
    sub r15, r14
    mov rdi, r15
    call ralloc
    mov rbp, rax
    mov rdi, rax
    mov rsi, [rbx + SB.ptr]
    add rsi, r14
    mov rdx, r15
    call mem_copy
    mov [rbx + SB.len], r14
    OUT "<mroot>"
    call parse_argument
    OUTM rbp, r15
    OUT "</mroot>"
    jmp .one
.sqrt_open:
    FAIL m_brace
.sqrt_plain:
    OUT "<msqrt>"
    call parse_argument
    OUT "</msqrt>"
    jmp .one

.k_left:
    OUT "<mrow>"
    call delimiter
    test rdx, rdx
    jz .left_open
    ELEMENT `<mo fence="true">`, rax, rdx, "</mo>"
.left_open:
    push qword [t_stop_row]
    push qword [t_stop_br]
    mov qword [t_stop_row], 0
    mov qword [t_stop_br], 0
    call parse_list
    pop qword [t_stop_br]
    pop qword [t_stop_row]
    AT_COMMAND "right"
    jz .no_right
    add r12, 6
    call delimiter
    test rdx, rdx
    jz .right_open
    ELEMENT `<mo fence="true">`, rax, rdx, "</mo>"
.right_open:
    OUT "</mrow>"
    jmp .one
.no_right:
    FAIL m_right

.k_sized:
    call delimiter
    mov rbp, rax
    push rdx
    OUT `<mo fence="false" stretchy="true" minsize="`
    OUTM r14, r15
    OUT `" maxsize="`
    OUTM r14, r15
    OUT `">`
    pop rdx
    OUTM rbp, rdx
    OUT "</mo>"
    jmp .one

.k_overset:
    mov r15d, 'o'
    jmp .stacked
.k_underset:
    mov r15d, 'u'
.stacked:
    ; the annotation comes first in the source and last in MathML
    mov r14, [rbx + SB.len]
    call parse_argument
    mov rbp, [rbx + SB.len]
    sub rbp, r14
    mov rdi, rbp
    call ralloc
    push rax
    mov rdi, rax
    mov rsi, [rbx + SB.ptr]
    add rsi, r14
    mov rdx, rbp
    call mem_copy
    mov [rbx + SB.len], r14
    cmp r15d, 'o'
    jne .under
    OUT "<mover>"
    jmp .stacked_base
.under:
    OUT "<munder>"
.stacked_base:
    call parse_argument
    pop rsi
    OUTM rsi, rbp
    cmp r15d, 'o'
    jne .under_end
    OUT "</mover>"
    jmp .one
.under_end:
    OUT "</munder>"
    jmp .one

.k_opname:
    xor ebp, ebp
    cmp r12, r13
    jae .opname
    cmp byte [r12], '*'
    jne .opname
    inc r12
    mov ebp, 1
.opname:
    call word_argument          ; rax, rdx
    ELEMENT `<mi mathvariant="normal">`, rax, rdx, `</mi><mo>\xE2\x81\xA1</mo>`
    mov qword [t_atom], 4
    test ebp, ebp
    jz .two
    mov qword [t_atom], A_BIGOP
    jmp .two

.k_color:
    call word_argument
    mov r14, rax
    mov r15, rdx
    OUT `<mstyle mathcolor="`
    OUTM r14, r15
    OUT `">`
    call parse_argument
    OUT "</mstyle>"
    jmp .one

.k_boxed:
    OUT `<menclose notation="box"><mstyle scriptlevel="0" displaystyle="false"><mstyle scriptlevel="0" displaystyle="false"><mstyle scriptlevel="0" displaystyle="true">`
    push qword [t_display]
    mov qword [t_display], 1
    call parse_argument
    pop qword [t_display]
    OUT "</mstyle></mstyle></mstyle></menclose>"
    jmp .one
.k_phantom:
    OUT "<mphantom>"
    call parse_argument
    OUT "</mphantom>"
    jmp .one

.k_not:
    call skip_space
    cmp r12, r13
    jae .not_missing
    ; any other symbol, struck through (U+0338 before its closing tag)
    call parse_argument
    mov rax, [rbx + SB.len]
    cmp rax, 5
    jb .one
    add rax, [rbx + SB.ptr]
    cmp dword [rax - 5], "</mo"
    je .strike_mo
    cmp dword [rax - 5], "</mi"
    jne .one
    sub qword [rbx + SB.len], 5
    OUT `\xCC\xB8</mi>`
    jmp .one
.strike_mo:
    sub qword [rbx + SB.len], 5
    OUT `\xCC\xB8</mo>`
    jmp .one
.not_missing:
    FAIL m_group

.k_bmod:
    OUT `<mtext>\xE2\x80\x8A</mtext><mo lspace="0.22em" rspace="0.22em"><mrow><mi mathvariant="normal">m</mi><mi mathvariant="normal">o</mi><mi mathvariant="normal">d</mi></mrow></mo><mtext>\xE2\x80\x8A</mtext>`
    mov eax, 3
    jmp .out
.k_pmod:
    OUT `<mspace></mspace><mspace width="0.4444em"/><mo stretchy="false">(</mo><mrow><mi mathvariant="normal">m</mi><mi mathvariant="normal">o</mi><mi mathvariant="normal">d</mi></mrow><mspace width="0.3333em"/>`
    call parse_argument
    OUT `<mo stretchy="false">)</mo>`
    mov eax, 7
    jmp .out

.k_substack:
    call skip_space
    cmp r12, r13
    jae .substack_bad
    cmp byte [r12], '{'
    jne .substack_bad
    inc r12
    OUT `<mstyle scriptlevel="1"><mtable rowspacing="0.1em" columnalign="center" columnspacing="1em">`
.substack_row:
    OUT `<mtr><mtd><mstyle scriptlevel="1" displaystyle="false">`
    mov r14, [rbx + SB.len]
    push qword [t_stop_row]
    mov qword [t_stop_row], 1
    call parse_list
    pop qword [t_stop_row]
    mov rsi, rax
    mov rdi, r14
    call wrap_row
    OUT "</mstyle></mtd></mtr>"
    AT_COMMAND "\"
    jz .substack_end
    add r12, 2
    jmp .substack_row
.substack_end:
    cmp r12, r13
    jae .substack_bad
    cmp byte [r12], '}'
    jne .substack_bad
    inc r12
    OUT "</mtable></mstyle>"
    jmp .one
.substack_bad:
    FAIL m_brace

.k_begin:
    call environment            ; rax = elements
    jmp .out

.k_style:
    ; reached only as an argument: nothing to hold for
    xor eax, eax
    jmp .out

.one:
    mov eax, 1
.out:
    pop rbp
    pop r15
    pop r14
    ret

section .data
align 8
kinds:
    dq 0, parse_nucleus.k_mi, parse_nucleus.k_min, parse_nucleus.k_mo, parse_nucleus.k_mon
    dq parse_nucleus.k_delim, parse_nucleus.k_bigop, parse_nucleus.k_integral, parse_nucleus.k_func
    dq parse_nucleus.k_limfunc, parse_nucleus.k_raw, parse_nucleus.k_accent, parse_nucleus.k_wide
    dq parse_nucleus.k_under, parse_nucleus.k_brace, parse_nucleus.k_ubrace, parse_nucleus.k_font
    dq parse_nucleus.k_text, parse_nucleus.k_frac, parse_nucleus.k_dfrac, parse_nucleus.k_tfrac
    dq parse_nucleus.k_binom, parse_nucleus.k_sqrt, parse_nucleus.k_left, parse_nucleus.k_begin
    dq parse_nucleus.k_overset, parse_nucleus.k_underset, parse_nucleus.k_opname, parse_nucleus.k_color
    dq parse_nucleus.k_boxed, parse_nucleus.k_phantom, parse_nucleus.k_sized, parse_nucleus.k_style
    dq parse_nucleus.k_not, parse_nucleus.k_pmod, parse_nucleus.k_bmod, parse_nucleus.k_substack
    dq parse_nucleus.undefined, parse_nucleus.k_padded

section .text

; put_variant(): ` mathvariant="..."`
put_variant:
    OUT ` mathvariant="`
    OUTM [t_variant], [t_variant + 8]
    OUT `"`
    ret

; delimiter() -> rax = what the delimiter at the input is written as, rdx =
; its length (0 for ".")
delimiter:
    call skip_space
    cmp r12, r13
    jae .bad
    mov rsi, r12
    mov edx, 1
    cmp byte [r12], '\'
    jne .find
    mov rdi, r12
    call command_at
    add rdx, 1                  ; with its backslash
    mov rsi, r12
.find:
    lea r12, [rsi + rdx]
    lea rdi, [delimiters]
    call lookup
    test rax, rax
    jz .bad
    movzx edx, byte [rax + 1]
    add rax, 2
    ret
.bad:
    FAIL m_delim

; word_argument() -> rax, rdx: "{name}" of letters, digits, "#" and spaces
word_argument:
    call skip_space
    cmp r12, r13
    jae .bad
    cmp byte [r12], '{'
    jne .bad
    inc r12
    mov rax, r12
.next:
    cmp r12, r13
    jae .bad
    mov cl, [r12]
    cmp cl, '}'
    je .done
    cmp cl, ' '
    je .step
    cmp cl, '#'
    je .step
    mov ch, cl
    sub ch, '0'
    cmp ch, 9
    jbe .step
    or cl, 32
    sub cl, 'a'
    cmp cl, 25
    ja .bad
.step:
    inc r12
    jmp .next
.done:
    mov rdx, r12
    sub rdx, rax
    inc r12
    ret
.bad:
    FAIL m_group

; ----------------------------------------------------------------- text ----

; text_argument(variant, len) -> rax = elements written by "\text{..}"
text_argument:
    push r14
    push r15
    push rbp
    sub rsp, 32
%define T_COUNT   [rsp]
%define T_OPEN    [rsp + 8]     ; an <mtext> is open
%define T_BRACES  [rsp + 16]
    mov r14, rdi                ; variant
    mov r15, rsi
    mov qword T_COUNT, 0
    mov qword T_OPEN, 0
    mov qword T_BRACES, 0
    call skip_space
    cmp r12, r13
    jae .missing
    cmp byte [r12], '{'
    je .enter
    ; a single character
    call .open
    movzx edi, byte [r12]
    call put_escaped
    inc r12
    jmp .finish
.enter:
    inc r12
.next:
    cmp r12, r13
    jae .missing
    mov al, [r12]
    cmp al, '}'
    je .brace_close
    cmp al, '{'
    je .brace_open
    cmp al, '$'
    je .math
    cmp al, '\'
    je .escape
    cmp al, '~'
    je .space
    cmp al, ' '
    jbe .spaces
    cmp al, '^'
    je .bad
    cmp al, '_'
    je .bad
    cmp al, '#'
    je .bad
    cmp al, '&'
    je .bad
    cmp al, '%'
    je .comment
    cmp al, "'"
    je .apostrophe
    cmp al, '`'
    je .quote
    call .open
    movzx edi, byte [r12]
    call put_escaped
    inc r12
    jmp .next
.apostrophe:
    call .open
    OUT "’"
    inc r12
    jmp .next
.quote:
    call .open
    OUT "‘"
    inc r12
    jmp .next
.comment:
    inc r12
    cmp r12, r13
    jae .next
    cmp byte [r12 - 1], 10
    jne .comment
    jmp .next
.spaces:
    inc r12
    cmp r12, r13
    jae .space_put
    cmp byte [r12], ' '
    jbe .spaces
.space_put:
    dec r12
.space:
    call .open
    OUT `\xC2\xA0`
    inc r12
    jmp .next
.brace_open:
    inc qword T_BRACES
    inc r12
    jmp .next
.brace_close:
    inc r12
    cmp qword T_BRACES, 0
    je .finish
    dec qword T_BRACES
    jmp .next
.escape:
    mov rdi, r12
    call command_at
    test rdx, rdx
    jz .bad
    lea r12, [rax + rdx]
    cmp rdx, 1
    jne .nested
    mov cl, [rax]
    cmp cl, ' '
    je .escaped_space
    cmp cl, '&'
    je .literal
    cmp cl, '%'
    je .literal
    cmp cl, '_'
    je .literal
    cmp cl, '#'
    je .literal
    cmp cl, '$'
    je .literal
    cmp cl, '{'
    je .literal
    cmp cl, '}'
    je .literal
    jmp .bad
.escaped_space:
    call .open
    OUT `\xC2\xA0`
    jmp .next
.literal:
    mov rbp, rax
    call .open
    movzx edi, byte [rbp]
    call put_escaped
    jmp .next
.nested:
    ; \textbf{..} and the like inside text
    mov rsi, rax
    lea rdi, [commands]
    call lookup
    test rax, rax
    jz .bad
    cmp byte [rax], K_TEXT
    jne .bad
    call .close
    movzx esi, byte [rax + 1]
    lea rdi, [rax + 2]
    call text_argument
    add T_COUNT, rax
    jmp .next
.math:
    inc r12
    call .close
    OUT `<mstyle scriptlevel="0" displaystyle="false">`
    call parse_list
    OUT "</mstyle>"
    cmp r12, r13
    jae .bad
    cmp byte [r12], '$'
    jne .bad
    inc r12
    inc qword T_COUNT
    jmp .next
.finish:
    call .close
    mov rax, T_COUNT
    add rsp, 32
    pop rbp
    pop r15
    pop r14
    ret
; (called: the frame is 8 bytes further down)
.open:
    cmp qword [rsp + 8 + 8], 0
    jne .opened
    mov qword [rsp + 8 + 8], 1
    inc qword [rsp + 8]
    OUT "<mtext"
    test r15, r15
    jz .no_variant
    OUT ` mathvariant="`
    OUTM r14, r15
    OUT `"`
.no_variant:
    OUT ">"
.opened:
    ret
.close:
    cmp qword [rsp + 8 + 8], 0
    je .closed
    mov qword [rsp + 8 + 8], 0
    push rax
    OUT "</mtext>"
    pop rax
.closed:
    ret
.missing:
    FAIL m_brace
.bad:
    FAIL m_eof

; --------------------------------------------------------- environments ----

; environment() -> rax = elements: "{name} .. \end{name}" after "\begin"
environment:
    push r14
    push r15
    push rbp
    sub rsp, 112
%define V_NAME    [rsp]
%define V_NLEN    [rsp + 8]
%define V_ENTRY   [rsp + 16]
%define V_START   [rsp + 24]
%define V_COLS    [rsp + 32]    ; the most cells in a row
%define V_COL     [rsp + 40]
%define V_SPEC    [rsp + 48]    ; array: the column specification
%define V_SPEC_L  [rsp + 56]
%define V_LINES   [rsp + 64]    ; bit n: a line above row n
%define V_ROW     [rsp + 72]
%define V_KIND    [rsp + 80]
%define V_DISPLAY [rsp + 88]
%define V_ROWAT   [rsp + 96]    ; where the last row starts
    call word_argument
    mov V_NAME, rax
    mov V_NLEN, rdx
    mov rsi, rax
    lea rdi, [environments]
    call lookup
    test rax, rax
    jz .unknown
    ; kind, text, fences, row spacing, alignment, display
    add rax, 2
    mov V_ENTRY, rax
    movzx ecx, byte [rax]
    lea rax, [rax + rcx + 1]    ; past the opening fence
    movzx ecx, byte [rax]
    lea rax, [rax + rcx + 1]
    movzx ecx, byte [rax]
    lea rax, [rax + rcx + 1]
    movzx ecx, byte [rax]
    mov V_KIND, rcx
    movzx ecx, byte [rax + 1]
    mov V_DISPLAY, rcx
    mov qword V_SPEC_L, 0
    cmp qword V_KIND, E_ARRAY
    jne .fences
    call skip_space
    cmp r12, r13
    jae .unknown
    cmp byte [r12], '{'
    jne .unknown
    inc r12
    mov V_SPEC, r12
.spec:
    cmp r12, r13
    jae .unknown
    mov al, [r12]
    inc r12
    cmp al, '}'
    je .spec_done
    cmp al, 'l'
    je .spec
    cmp al, 'c'
    je .spec
    cmp al, 'r'
    je .spec
    cmp al, '|'
    je .spec
    cmp al, ':'
    je .spec
    cmp al, ' '
    je .spec
    jmp .unknown
.spec_done:
    mov rax, r12
    dec rax
    sub rax, V_SPEC
    mov V_SPEC_L, rax
.fences:
    ; with fences the table sits in a group of its own
    mov rsi, V_ENTRY
    movzx edx, byte [rsi]
    lea rcx, [rsi + rdx + 1]
    movzx eax, byte [rcx]
    or eax, edx
    jz .table
    push rsi
    push rdx
    OUT "<mrow>"
    pop rdx
    pop rsi
    test rdx, rdx
    jz .table
    inc rsi
    ELEMENT `<mo fence="true">`, rsi, rdx, "</mo>"
.table:
    mov rax, [rbx + SB.len]
    mov V_START, rax
    mov qword V_COLS, 0
    mov qword V_LINES, 0
    mov qword V_ROW, 0
    push qword [t_display]
    push qword [t_stop_row]
    push qword [t_stop_br]
%define V(x) [rsp + 24 + x]
    mov rax, V(88)
    mov [t_display], rax
    mov qword [t_stop_row], 1
    mov qword [t_stop_br], 0
.row:
    ; \hline before a row
    call skip_space
    AT_COMMAND "hline"
    jnz .hline
    AT_COMMAND "hdashline"
    jz .row_start
.hline:
    call skip_command
    mov rcx, V(72)
    cmp rcx, 63
    ja .row
    mov rax, 1
    shl rax, cl
    or V(64), rax
    jmp .row
.row_start:
    AT_COMMAND "end"
    jnz .end
    cmp r12, r13
    jae .open_env
    mov rax, [rbx + SB.len]
    mov V(96), rax
    OUT "<mtr>"
    mov qword V(40), 0
.cell:
    OUT `<mtd><mstyle scriptlevel="0" displaystyle="`
    cmp qword V(88), 0
    je .inline_cell
    OUT "true"
    jmp .cell_open
.inline_cell:
    OUT "false"
.cell_open:
    OUT `">`
    mov r14, [rbx + SB.len]
    xor r15d, r15d
    ; every second cell of "aligned" starts with an empty group
    cmp qword V(80), E_ALIGNED
    jne .content
    test qword V(40), 1
    jz .content
    OUT "<mrow></mrow>"
    mov r15d, 1
.content:
    call parse_list
    add r15, rax
    mov rdi, r14
    mov rsi, r15
    call wrap_row
    OUT "</mstyle></mtd>"
    inc qword V(40)
    mov rax, V(40)
    cmp rax, V(32)
    jbe .counted
    mov V(32), rax
.counted:
    cmp r12, r13
    jae .open_env
    cmp byte [r12], '&'
    jne .row_end
    inc r12
    jmp .cell
.row_end:
    OUT "</mtr>"
    inc qword V(72)
    AT_COMMAND "\"
    jz .last_row
    add r12, 2
    ; an optional [length]
    cmp r12, r13
    jae .row
    cmp byte [r12], '['
    jne .row
.length:
    inc r12
    cmp r12, r13
    jae .open_env
    cmp byte [r12], ']'
    jne .length
    inc r12
    jmp .row
.last_row:
    AT_COMMAND "end"
    jz .open_env
.end:
    add r12, 4
    call word_argument
    mov rdi, rax
    mov rsi, rdx
    mov rdx, V(0)
    mov rcx, V(8)
    call mem_eq
    test eax, eax
    jz .mismatch
    pop qword [t_stop_br]
    pop qword [t_stop_row]
    pop qword [t_display]
    OUT "</mtable>"
    ; now the number of columns is known: the opening tag
    mov rdi, 2048
    mov rax, V_COLS
    imul rax, rax, 16
    add rdi, rax
    add rdi, V_SPEC_L
    imul rax, qword V_ROW, 8
    add rdi, rax
    call sb_new
    mov rbp, rax
    mov rdi, rbp
    SBL `<mtable rowspacing="`
    mov rsi, V_ENTRY
    movzx eax, byte [rsi]
    lea rsi, [rsi + rax + 1]
    movzx eax, byte [rsi]
    lea rsi, [rsi + rax + 1]
    movzx edx, byte [rsi]
    inc rsi
    mov rdi, rbp
    call sb_put
    SBL `" columnalign="`
    cmp qword V_KIND, E_ARRAY
    je .array_align
    xor r14d, r14d
.align:
    cmp r14, V_COLS
    jae .aligned
    mov rdi, rbp
    test r14, r14
    jz .first
    SBL " "
.first:
    cmp qword V_KIND, E_LEFT
    je .left
    cmp qword V_KIND, E_ALIGNED
    jne .center
    test r14, 1
    jnz .left
    SBL "right"
    jmp .placed
.left:
    SBL "left"
    jmp .placed
.center:
    SBL "center"
.placed:
    inc r14
    jmp .align
.array_align:
    xor r14d, r14d
    xor r15d, r15d              ; columns written
.spec_align:
    cmp r14, V_SPEC_L
    jae .column_lines
    mov rax, V_SPEC
    mov al, [rax + r14]
    inc r14
    cmp al, 'l'
    je .spec_left
    cmp al, 'c'
    je .spec_center
    cmp al, 'r'
    je .spec_right
    jmp .spec_align
.spec_left:
    call .space_between
    SBL "left"
    jmp .spec_align
.spec_center:
    call .space_between
    SBL "center"
    jmp .spec_align
.spec_right:
    call .space_between
    SBL "right"
    jmp .spec_align
.space_between:
    mov rdi, rbp
    test r15, r15
    jz .no_space
    SBL " "
.no_space:
    inc r15
    ret
.column_lines:
    ; "solid" or "none" between each pair of columns
    mov rsi, V_SPEC
    mov rcx, V_SPEC_L
.any_bar:
    test rcx, rcx
    jz .aligned
    dec rcx
    cmp byte [rsi + rcx], '|'
    je .bars
    cmp byte [rsi + rcx], ':'
    jne .any_bar
.bars:
    mov rdi, rbp
    SBL `" columnlines="`
    xor r14d, r14d
    xor r15d, r15d              ; columns seen
    mov qword V_COL, 0          ; 1: solid, 2: dashed, since the last one
.bar:
    cmp r14, V_SPEC_L
    jae .aligned
    mov rax, V_SPEC
    mov al, [rax + r14]
    inc r14
    cmp al, '|'
    jne .not_solid
    mov qword V_COL, 1
    jmp .bar
.not_solid:
    cmp al, ':'
    jne .not_dashed
    mov qword V_COL, 2
    jmp .bar
.not_dashed:
    cmp al, ' '
    je .bar
    test r15, r15
    jz .first_column
    mov rdi, rbp
    cmp r15, 1
    je .first_gap
    SBL " "
.first_gap:
    cmp qword V_COL, 1
    je .solid
    cmp qword V_COL, 2
    je .dashed
    SBL "none"
    jmp .first_column
.solid:
    SBL "solid"
    jmp .first_column
.dashed:
    SBL "dashed"
.first_column:
    inc r15
    mov qword V_COL, 0
    jmp .bar
.aligned:
    mov rdi, rbp
    SBL `" columnspacing="`
    cmp qword V_KIND, E_ALIGNED
    je .tight
    SBL "1em"
    jmp .spaced
.tight:
    SBL "0em"
.spaced:
    SBL `"`
    cmp qword V_LINES, 0
    je .no_lines
    SBL ` rowlines="`
    mov r14d, 1
.line:
    cmp r14, V_ROW
    jae .lines_done
    cmp r14, 63
    ja .lines_done
    mov rdi, rbp
    cmp r14, 1
    je .first_line
    SBL " "
.first_line:
    mov rax, V_LINES
    bt rax, r14
    jc .line_solid
    SBL "none"
    jmp .line_next
.line_solid:
    SBL "solid"
.line_next:
    inc r14
    jmp .line
.lines_done:
    mov rdi, rbp
    SBL `"`
.no_lines:
    mov rdi, rbp
    SBL ">"
    mov rdi, V_START
    mov rsi, [rbp + SB.ptr]
    mov rdx, [rbp + SB.len]
    call insert
    ; the closing fence
    mov rsi, V_ENTRY
    movzx edx, byte [rsi]
    lea rsi, [rsi + rdx + 1]
    movzx ecx, byte [rsi]
    or edx, ecx
    jz .done
    test ecx, ecx
    jz .close_group
    inc rsi
    mov edx, ecx
    ELEMENT `<mo fence="true">`, rsi, rdx, "</mo>"
.close_group:
    OUT "</mrow>"
.done:
    mov eax, 1
    add rsp, 112
    pop rbp
    pop r15
    pop r14
    ret
.unknown:
    FAIL m_env
.open_env:
.mismatch:
    FAIL m_mismatch
