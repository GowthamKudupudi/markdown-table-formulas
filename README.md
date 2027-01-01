<h1>markdown-table-formulas 
<span style="position: absolute;top:2mm;right:2mm;" align="absmiddle">&nbsp;
<a href="https://github.com/GowthamKudupudi/markdown-table-formulas">
	<img src="https://raw.githubusercontent.com/GowthamKudupudi/Texject/refs/heads/master/img/github.svg" style="height:10mm;" align="absmiddle"/></a>
<a href="https://www.reddit.com/r/emacs/s/FpgoUahrEE">
	<img src="https://raw.githubusercontent.com/GowthamKudupudi/Texject/refs/heads/master/img/reddit.svg" style="height:10mm;" align="absmiddle"/></a>
</span></h1>

Evaluate formulas in Markdown pipe tables in place using fenced
`elisp`, `a1-tblfm`, and `org-tblfm` code blocks or `TBLFM` HTML
comments, without converting to Org mode.

## Installation

```elisp
(add-to-list 'load-path "~/path/to/markdown-table-formulas")
(require 'markdown-table-formulas)
(add-hook 'markdown-mode-hook #'mtf-mode)
(add-hook 'gfm-mode-hook #'mtf-mode)
(add-hook 'markdown-ts-mode-hook #'mtf-mode)
```

The `mtf-` prefix is short for **Markdown Table Formulas**.

## A1 and Org-style formulas

`a1-tblfm` blocks use spreadsheet A1 references and ranges, while
`org-tblfm` blocks use Org table references and ranges. Both support
formulas separated by `;`, `::`, or separate lines.

````markdown
### Inventory
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 |    10 |       |
| Gadget |   3 |    20 |       |
| Total  |     |       |       |
<!--TBLFM:
D2=B2*C2;
D3=B3*C3;
D4=SUM(D2:D3)
-->
````

The equivalent Org-style block can use column or explicit references:

````markdown
<!--TBLFM: $4=$2*$3-->
````

References and destinations include:

- A1-style: `B2`, ranges `B2:B4`, and range destinations `C2:D3=A2+B2`
- Org-style: `@2$3`, `@2$3..@4$4`, `@2$3..+2+1`, `@<$1`, `@>$5`, `$2`, `@+0`, `@-1`
- Column-only destinations such as `$4=$2*$3`
- Variables and ranges:

````markdown
```org-tblfm
varQty=$2
varRange=@2$3..@4$4
@2$5=sum(varQty)
@3$5=rows(varRange)
@4$5=cols(varRange)
```
````

In a variable expression `$2` is the whole body column; use `@+0$2`
for the current row's cell.

Remote tables are named by the nearest preceding heading:

````markdown
#### TBLFM
```org-tblfm
@2$2=vsum(remote(Ledger, @2$5..@>$5))
```
````

Functions include `SUM`, `VSUM`, `AVERAGE`, `MIN`, `MAX`, `COUNT`,
`ROUND`, `ABS`, `IF`, `IFERROR`, `IFS`, `SWITCH`, `AND`, `OR`, `NOT`,
`ROWS`, `COLS`, `INDEX`, `TRANSPOSE`, `CUMSUM`, `CONCAT`, `LEN`,
`UPPER`, `LOWER`, and `TRIM`.

A table may combine several fences, including `elisp` fences. With
`(setq mtf-elisp-enabled t)`:

````markdown
#### TBLFM
```org-tblfm
@2$3=@2$1+@2$2
```

```elisp
(sett @1@4 (* @1@3 10))
```
````

Each fence runs in definition order, so the `elisp` block sees the
value written by the preceding `org-tblfm` block. While
`mtf-elisp-enabled` is nil, `elisp` fences are skipped.

## elisp TBLFM

````markdown
### Inventory
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 |    10 |       |
| Gadget |   3 |    20 |       |
````
Put an `elisp` fenced code block under a `#### TBLFM` heading after a Markdown
table and do `C-c C-c`:
````markdown
### Inventory
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 |    10 |    20 |
| Gadget |   3 |    20 |    60 |
#### TBLFM
```elisp
(sett @-1 (* @2 @3))
```
````

Formula fences after a table may be `elisp`, `a1-tblfm`, or
`org-tblfm`. Put them under a `#### TBLFM` heading so they fold; a
fence without a heading still evaluates but remains unfolded. If
several fences or comments follow a table they run in definition
order, so a later block sees cells written by an earlier block.

- `elisp` blocks contain arbitrary Elisp with the `@` references and
  `sett` described below. They are **disabled by default**; don't run them in
  untrusted markdown. Do `(setq mtf-elisp-enabled t)` to evaluate them.
- `a1-tblfm` and `org-tblfm` blocks and `TBLFM` HTML comments contain
  spreadsheet-style formulas that are always evaluated.

The `@` reference model below applies to `elisp` blocks. The table
body excluding the header is treated as a 2D matrix, with
rows and columns numbered from 1. The delimiter row and header are not
part of the matrix. A completely empty bottom row beneath populated
rows is exempt: it is not included in references, formulas, or sorting,
and remains blank at the bottom.

References use `@` notation:

- `@2@6` — current table, body row 2, column 6
- `@2@` — entire body row 2
- `@6` — entire column 6 of the current table
- `@@6` — same as `@6`
- `@` — entire current table body matrix
- `@@` — same as `@`
- `@Ledger@2@6` — row 2, column 6 of the table under the nearest heading `Ledger`
- `@Ledger@@` — entire body matrix of the `Ledger` table
- `@Ledger@2@` — row 2 of `Ledger`
- `@Ledger@@6` — column 6 of `Ledger`
- `@@@6` — column 6 of all tables in the document, flattened in document order
- Dynamic row/column references: `@row@col` and `@row@3` evaluate Elisp variables as body row/column indices; a literal column number works without binding `col`
- Signed indices: positive numbers (with or without `+`) count from the top/left, while negative numbers count from the bottom/right; `@-2@1` is row 2 from the bottom, column 1, and `@2@-1` is row 2, last column

The default table has two dimensions: columns are dimension 1 and rows
are dimension 2. For the current table, a leading empty row dimension
may be omitted, so `@6` is the same as `@@6` and refers to the whole
column. A trailing `@` is required for a row (`@2@`) so it is not
confused with a column index.

A named table is an explicit higher (third) dimension, so all lower
dimensions must be written even when one is a wildcard: use
`@Ledger@@6` for column 6, not `@Ledger@6`, which is an error.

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

(sett @-1@1 @+1@+1)         ; sets last row, column 1 to first row, column 1
```

If a table has the same name as the first field in `@name@3`, the named
table form takes precedence but is missing its lower dimensions, so it
is an error; use `@name@@3` for column 3 of that table. Otherwise
`@name@3` is a dynamic cell reference using row variable `name` and
column 3. Use a different variable name to avoid that collision.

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

While `mtf-mode` is active, formula code blocks attached to tables
(`elisp`, `a1-tblfm`, and `org-tblfm`) are folded with built-in
hideshow (`hs-minor-mode`) when they belong to a `#### TBLFM` heading
and fontified using syntax highlighting (via markdown-mode's native
code block fontification). `TBLFM` comments are fontified as well.
`sett` is highlighted like `setq`. `TBLFM` comments are folded on mode
start with hideshow even when they have no `#### TBLFM` heading; `TAB`
anywhere in a comment toggles it. `TAB` on a `TBLFM` heading toggles
all formula blocks under that heading, including following blocks that
have no heading of their own. Fenced blocks with no `TBLFM` heading
remain unfolded.

Run `C-c C-c` (`mtf-evaluate`) to evaluate the formula blocks for the
table at point, or run the standard `eval-region` inside a formula
block or comment. Both write results back into all modified tables,
align them, and apply any sorting. Formula, sort, and syntax errors
report the failing line in the block, e.g. `TBLFM line 2: ...`.
Evaluating an `elisp` block is an error or a no-op while
`mtf-elisp-enabled` is nil.

Commands and keys:

- `C-c C-c` (`mtf-evaluate`) — evaluate the table at point and sort it
- `C-S-c C-S-c` (`mtf-evaluate-buffer`) — evaluate all tables in the buffer
- `eval-region` — evaluate the formula block or comment and update its table
- `TAB` — toggle formula blocks on a `TBLFM` heading, remove stray sort markers, and cycle/fold markdown headings

## Sorting

Sorting uses quicksort and runs after formulas are evaluated. Sort
directives use `def-tsort-lt` in a fenced `elisp` block and require
`mtf-elisp-enabled` to be non-nil.
Put `^` (ascending) or `v` (descending) in a column's delimiter cell to
mark the sort column; sorting keeps the header and delimiter rows fixed
and preserves the original order for ties.

```markdown
| Item   | Qty |
|--------|---^:|
| Gadget |   4 |
| Widget |   5 |
| Bolt   |  10 |
```

Here `^` on the `Qty` column marks ascending sort. To sort descending
on another column, put `v` on that column:

```markdown
| Item   | Qty |
|-------v|----:|
| Widget |   5 |
| Gadget |   4 |
| Bolt   |  10 |
```

### Custom comparator with def-tsort-lt
````markdown
| Item   | Qty | date     |
|--------|----:|---------^|
| Bolt   |  10 | 1/1/27   |
| Widget |   5 | 1/2/26   |
| Gadget |   4 | 31/12/26 |
````
notice the sort by date column wrongly sorted; `def-tsort-lt` rescues!
````markdown
| Item   | Qty | date     |
|--------|----:|---------^|
| Widget |   5 | 1/2/26   |
| Gadget |   4 | 31/12/26 |
| Bolt   |  10 | 1/1/27   |
#### TBLFM
```elisp
(def-tsort-lt 3 (tcell bcell)
  (let ((a (sscan "%d/%d/%d" tcell))
        (b (sscan "%d/%d/%d" bcell)))
    (< (+ (nth 0 a) (* 31 (nth 1 a)) (* 12 31 (nth 2 a)))
       (+ (nth 0 b) (* 31 (nth 1 b)) (* 12 31 (nth 2 b))))))
```
````
The comparator receives the raw cell strings as `tcell` and `bcell` and
must return non-nil when `tcell` should sort before `bcell`. A `v`
delimiter marker reverses the comparator order.

For date sorting, use `sscan` inside the comparator body:

```elisp
(def-tsort-lt 1 (tcell bcell)
  (let ((a (sscan "%d/%d/%d" tcell))
        (b (sscan "%d/%d/%d" bcell)))
    (< (+ (nth 0 a) (* 31 (nth 1 a)) (* 12 31 (nth 2 a)))
       (+ (nth 0 b) (* 31 (nth 1 b)) (* 12 31 (nth 2 b))))))
```

`sscan` parses C-style conversions such as `%d` and returns a list of
values, or `nil` when parsing fails.

Only one column sort marker is kept at a time: marking another column
replaces the previous marker, and `TAB` removes extra markers.

<img src="https://assets.nano.org/img/badge-blue.svg" style="width:7mm;position:relative;bottom:-1mm"/> XNO
[nano_3i6jsqrbeyr35yxr1htdhkpfksz7amx77589h13waj3reaziwxrjsk75z8q7](img/xno.jpg)

<img src="https://www.getmonero.org/img/logo-list.svg" style="width:7mm;position:relative;bottom:-1mm"/> XMR
[8BRRsGD6HVU24VfRgAUgKYE8xfktLyuQFSqQkSaPp9EJTDJPLaDJUXR2TEqYLRNtQ39URBKjpcUhKVPRHvn3xeGULip7kfw](img/xmr.jpg)
