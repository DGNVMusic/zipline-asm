# Sample document

This file has the **usual** constructs: *emphasis*, ***both***, ~~struck~~, ==marked==,
`inline code`, a [link](https://example.com "Example") and a bare one: https://example.com/a_b.

## Lists

1. First
2. Second
   - nested
   - items
3. Third

- [x] done
- [ ] not yet

## A table

| Name | Count | Note |
|:-----|------:|:----:|
| `a|b` | 1 | **bold** |
| plain | 200 | ~~old~~ |

## Quotes and alerts

> A quote
> over two lines.
>
> > Nested.

> [!WARNING]
> Mind the gap.

## Code

```python
def greet(name: str) -> str:
    # a comment
    return f"Hello, {name}!"
```

    an indented block
    of code

---

Raw HTML stays text: <script>alert(1)</script> & <b>not bold</b>.

A footnote[^note] and a reference [link][ref].

Setext heading
--------------

Line one  
line two.

![An image](https://example.com/picture.png "Picture")

[ref]: https://example.com/reference "Reference"
[^note]: The note's text.
