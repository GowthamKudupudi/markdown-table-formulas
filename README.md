<h1>markdown-table-formulas 
<span style="position: absolute;top:2mm;right:2mm;" align="absmiddle">&nbsp;
<a href="https://github.com/GowthamKudupudi/markdown-table-formulas">
	<img src="https://raw.githubusercontent.com/GowthamKudupudi/Texject/refs/heads/master/img/github.svg" style="height:10mm;" align="absmiddle"/></a>
<a href="https://www.reddit.com/r/emacs/s/FpgoUahrEE">
	<img src="https://raw.githubusercontent.com/GowthamKudupudi/Texject/refs/heads/master/img/reddit.svg" style="height:10mm;" align="absmiddle"/></a>
</span></h1>

Evaluate Elisp formulas in Markdown pipe tables in place using fenced
`elisp` code blocks, without converting to Org mode.

## Installation

```elisp
(add-to-list 'load-path "~/path/to/markdown-table-formulas")
(require 'markdown-table-formulas)
(add-hook 'markdown-mode-hook #'markdown-table-formulas-mode)
(add-hook 'gfm-mode-hook #'markdown-table-formulas-mode)
(add-hook 'markdown-ts-mode-hook #'markdown-table-formulas-mode)
```

## Usage

Put an `elisp` fenced code block under a `#### TBLFM` heading after a Markdown table:

````markdown
### Ledger
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 |    10 |       |
| Gadget |   3 |    20 |       |

#### TBLFM
```elisp
(sett @@4 (* @@2 @@3))
```
````

The table body excluding the header is treated as a 2D matrix, with
rows and columns numbered from 1. The delimiter row and header are not
part of the matrix.

References use `@` notation:

- `@6` — current row, column 6 (requires a row context)
- `@2@6` — current table, body row 2, column 6
- `@2@` — entire body row 2
- `@@6` — entire column 6 of the current table
- `@@` — entire current table body matrix
- `@Ledger@2@6` — row 2, column 6 of the table under the nearest heading `Ledger`
- `@Ledger@@` — entire body matrix of the `Ledger` table
- `@Ledger@2@` — row 2 of `Ledger`
- `@Ledger@@6` — column 6 of `Ledger`
- `@@@6` — column 6 of all tables in the document, flattened in document order
- Dynamic row/column references: `@row@col` and `@row@3` evaluate Elisp variables as body row/column indices; a literal column number works without binding `col`
- Relative references: signed integers are offsets from a `sett` target cell, so `(sett @2@3 @-1@+1)` sets cell `@2@3` to the value of cell `@1@4`, and errors if the referenced cell is out of range

Table names come from the nearest heading above each table. All tables
in the buffer participate in references, including cross-table reads
and writes.

Numeric cells become numbers, other non-empty cells strings, and empty
cells `0`. Slices and matrices are vectors; `@@` is row-major.

Dynamic references use variables in the enclosing Elisp evaluation:

```elisp
(let ((row 3) (col 2))
  (sett @row@col 3))        ; sets @3@2 to 3
(let ((row 2))
  (sett @row@3 99))         ; sets @2@3 to 99

(sett @2@3 @-1@+1)          ; sets @2@3 from @1@4
```

If a table has the same name as the first field in `@name@3`, the named
table reference takes precedence (table `name`, current row, column 3);
use a different variable name to avoid that collision.

Use `(sett TARGET VALUE)` to write table values or assign calculation
variables:

```elisp
(sett @1@4 (* @1@2 @1@3))       ; one cell
(sett @@4 (* @@2 @@3))          ; whole column
(sett @2@ (reverse @2@))        ; whole row
(sett @@ (list 1 2 3 4))        ; whole matrix
(sett @Ledger@1@4 42)           ; cell in another table
(sett col3 @@3)                 ; independent copy of column 3
```

A row, column, matrix, or plane target accepts a vector/list of the
right length, or broadcasts a scalar. A non-reference symbol target
creates a lexical variable bound to a copy of the value, so it can be
modified with `aset` or iterated over without changing the table until
the result is written back with another `sett`. `sett` replaces `setq`
for table references.

For example, FIFO profit over trades can copy the columns into
variables and iterate the rows:

```elisp
(sett profit (make-vector (length @@4) 0))
(dotimes (i (length @@4))
  (aset profit i 0))     ; compute using @@2, @@4, @@5 directly
(sett @@7 profit)
```

Read-only references need no copy: `@@4` is bound once per evaluation.
Create a variable only for temporary mutable state (`profit`, FIFO lot
queues, accumulators), not merely to rename a column.

Arithmetic and comparison operators (`+`, `-`, `*`, `/`, `%`, `1+`,
`1-`, `abs`, `sqrt`, `expt`, `floor`, `ceiling`, `round`, `truncate`,
`min`, `max`, `<`, `>`, `<=`, `>=`, `=`, `/=`) are
vectorized in formula blocks: vectors operate elementwise, with scalar
broadcasting. For example, `(+ @@2 (* @@3 @@4))` produces a vector the
length of the column and is written directly by `(sett @@5 ...)`.
Ordinary Elisp helpers (`if`, `cl-loop`, `mapcar`, etc.) remain
available, and explicit vectors use standard `aref`/`length`.

While `markdown-table-formulas-mode` is active, `elisp` code blocks
attached to tables are folded to `...` and fontified using
`emacs-lisp-mode` syntax highlighting (via markdown-mode's native code
block fontification). `sett` is highlighted like `setq`. `TAB` on the
table, `TBLFM` heading, or block toggles folding.

Run `C-c C-c` (`markdown-table-formulas-evaluate`) to evaluate the table
at point, or run the standard `eval-region` inside the fenced block. Both
write results back into all modified tables, align them, and apply any
sorting.

Commands and keys:

- `C-c C-c` (`markdown-table-formulas-evaluate`) — evaluate the table at point and sort it
- `C-S-c C-S-c` (`markdown-table-formulas-evaluate-buffer`) — evaluate all tables in the buffer
- `eval-region` — evaluate the formula block and update its table
- `TAB` — remove stray sort markers and cycle/fold markdown headings

## Sorting

Sorting uses quicksort and runs after formulas are evaluated. Sort
directives use `deftsort` in the same fenced `elisp` block.
Put `^` (ascending) or `v` (descending) in a column's delimiter cell to
mark the sort column; sorting keeps the header and delimiter rows fixed
and preserves the original order for ties.

````markdown
| Item   | Qty |
|--------|---^:|
| Gadget |   4 |
| Widget |   5 |
| Bolt   |  10 |

#### TBLFM
```elisp
(deftsort @@2 (cell)
  (string-to-number cell))
```
````

Here `^` on the `Qty` column marks ascending sort. To sort descending
on another column, put `v` on that column:

````markdown
| Item   | Qty |
|-------v|----:|
| Widget |   5 |
| Gadget |   4 |
| Bolt   |  10 |

#### TBLFM
```elisp
(deftsort @@1 (cell)
  (string-to-char cell))
```
````

The function name selects what to sort:

- `(deftsort @@COL (cell) ...)` sorts body rows by column `COL`.
- `(deftsort @ROW@ (cell) ...)` sorts columns by body row `ROW`.
- `(deftsort @@COL@ROW (cell) ...)` sorts body rows from row `ROW` onward by column `COL`.
- `(deftsort @ROW@@COL (cell) ...)` sorts columns from column `COL` onward by body row `ROW`.

The function takes the raw cell string and must return a number. For
date sorting, use `sscan` inside a normal function body:

```elisp
(deftsort @@1 (cell)
  (let ((v (sscan "%d/%d/%d" cell)))
    (+ (nth 0 v) (* 31 (nth 1 v)) (* 12 31 (nth 2 v)))))
```

`sscan` parses C-style conversions such as `%d` and returns a list of
values, or `nil` when parsing fails.

Only one column sort marker is kept at a time: marking another column
replaces the previous marker, and `TAB` removes extra markers.

<img src="https://assets.nano.org/img/badge-blue.svg" style="width:7mm;position:relative;bottom:-1mm"/> XNO
[nano_3i6jsqrbeyr35yxr1htdhkpfksz7amx77589h13waj3reaziwxrjsk75z8q7](img/xno.jpg)

<img src="https://www.getmonero.org/img/logo-list.svg" style="width:7mm;position:relative;bottom:-1mm"/> XMR
[8BRRsGD6HVU24VfRgAUgKYE8xfktLyuQFSqQkSaPp9EJTDJPLaDJUXR2TEqYLRNtQ39URBKjpcUhKVPRHvn3xeGULip7kfw](img/xmr.jpg)
