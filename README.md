# markdown-table-formulas

Spreadsheet-style formulas for Markdown pipe tables in Emacs.

Evaluate formulas in place using `<!-- TBLFM: ... -->` comments, without
converting your tables to Org mode. Results are written back into the
table and the columns are realigned automatically.

## Features

- In-place evaluation of Markdown pipe tables (including headerless tables)
- A1-style references (`B2`, `B2:C4`) and Org-style references (`@2$3`, `@2$3..@4$4`)
- Column-only destinations (`$4=$2*$3`) and range destinations (`D2:D3=B2*C2`)
- Multi-line `TBLFM` comments with `;` or `::` formula separators
- Relative references (`@+0`, `@-1`, `@>$5`, `$2`)
- Matrix variables (`var1=$2`, `var2=@2$3..+2+1`) and elementwise matrix operations
- `REMOTE(TABLE, RANGE)` for referencing another table by its preceding heading
- Common spreadsheet functions, including `SUM`, `VSUM`, `AVERAGE`, `MIN`,
  `MAX`, `COUNT`, `ROUND`, `ABS`, `IF`, `IFERROR`, `IFS`, `SWITCH`,
  `AND`, `OR`, `NOT`, `ROWS`, `COLS`, `INDEX`, `TRANSPOSE`, `CUMSUM`,
  and text functions such as `CONCAT`, `LEN`, `UPPER`, `LOWER`, `TRIM`
- Interactive commands for evaluating one table or every table in a buffer

## Installation

Clone this repository and add it to your `load-path`:

```elisp
(add-to-list 'load-path "~/path/to/markdown-table-formulas")
(require 'markdown-table-formulas)

(add-hook 'markdown-mode-hook #'markdown-table-formulas-mode)
(add-hook 'gfm-mode-hook #'markdown-table-formulas-mode)
(add-hook 'markdown-ts-mode-hook #'markdown-table-formulas-mode)
```

If installed as an Emacs package, the autoloaded commands are available
without the explicit `require`:

```elisp
(with-eval-after-load 'markdown-mode
  (require 'markdown-table-formulas)
  (add-hook 'markdown-mode-hook #'markdown-table-formulas-mode))
```

## Usage

Place a `TBLFM` HTML comment immediately after a Markdown table and fill
the formula cells with formula destinations:

```markdown
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 | 10.00 |       |
| Gadget |   3 | 20.00 |       |
| Total  |     |       |       |
<!-- TBLFM: D2=B2*C2; D3=B3*C3; D4=SUM(D2:D3) -->
```

Run one of:

- `M-x markdown-table-formulas-evaluate` (`C-c C-x f` in the minor mode)
  to evaluate the table at point.
- `M-x markdown-table-formulas-evaluate-buffer` (`C-c C-x F`) to evaluate
  every table with a `TBLFM` comment in the buffer.

The result becomes:

```markdown
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 | 10.00 |    20 |
| Gadget |   3 | 20.00 |    60 |
| Total  |     |       |    80 |
```

## TBLFM syntax

Formulas are separated by `;` or `::`. A `TBLFM` comment can span multiple
lines:

```markdown
<!-- TBLFM:
$4=$2*$3;
$5=if($4>50, "big", "small")
-->
```

### References

A1 references count the header row as row 1 and do not count the delimiter
row:

- `B2` — cell in column B, row 2
- `B2:B4` — range
- `D2:D3=B2*C2` — range destination with relative fill

Org-style references are also supported:

- `@2$3` — row 2, column 3
- `@2$3..@4$4` — rectangle range
- `@2$3..+2+1` — start at `@2$3`, offset 2 rows and 1 column
- `@<$1` / `@>$5` — first/last row
- `$2` — current row's column 2 in a cell formula
- `@+0` — current row; `@-1` — previous row

### Matrix variables

A variable on the left of `=` creates a matrix or scalar that other formulas
can use. A bare column reference produces the body rows of that column as an
N-by-1 matrix:

```markdown
<!-- TBLFM:
varQty=$2
varRange=@2$3..@4$4
@2$5=sum(varQty)
@3$5=rows(varRange)
@4$5=cols(varRange)
-->
```

In a variable expression a bare column reference like `$2` is the whole body
column; use `@+0$2` to refer to the current row's cell.

### Remote tables

`REMOTE(TABLE, RANGE)` reads cells from another table whose name is the
nearest Markdown heading above it:

```markdown
<!-- TBLFM:
@2$2=vsum(remote(Ledger, @2$5..@>$5))
-->
```

### Conditional and aggregate formulas

```markdown
<!-- TBLFM:
$6=$5+$4*$3;
$7=if($4<0, $5, 0)
-->
```

Functions such as `SUM`, `AVERAGE`, `MIN`, `MAX`, `COUNT`, `IF`, `IFS`,
`SWITCH`, `AND`, `OR`, `NOT`, `ROWS`, `COLS`, `INDEX`, `TRANSPOSE`, and
`CUMSUM` accept scalar or matrix/range arguments.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
