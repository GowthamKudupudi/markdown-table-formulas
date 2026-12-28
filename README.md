<h1>markdown-table-formulas 
<span style="position: absolute;top:2mm;right:2mm;" align="absmiddle">&nbsp;
<a href="https://github.com/GowthamKudupudi/markdown-table-formulas">
	<img src="https://raw.githubusercontent.com/GowthamKudupudi/Texject/refs/heads/master/img/github.svg" style="height:10mm;" align="absmiddle"/></a>
<a href="https://www.reddit.com/r/emacs/s/FpgoUahrEE">
	<img src="https://raw.githubusercontent.com/GowthamKudupudi/Texject/refs/heads/master/img/reddit.svg" style="height:10mm;" align="absmiddle"/></a>
</span></h1>

Evaluate spreadsheet-style formulas in Markdown pipe tables in place using `TBLFM` comments, without converting to Org mode.

## Installation

```elisp
(add-to-list 'load-path "~/path/to/markdown-table-formulas")
(require 'markdown-table-formulas)
(add-hook 'markdown-mode-hook #'markdown-table-formulas-mode)
(add-hook 'gfm-mode-hook #'markdown-table-formulas-mode)
(add-hook 'markdown-ts-mode-hook #'markdown-table-formulas-mode)
```

## Usage

Add a `TBLFM` HTML comment immediately after a table, then evaluate it:

```markdown
### Ledger

| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 | 10.00 |       |
| Gadget |   3 | 20.00 |       |
| Total  |     |       |       |
<!-- TBLFM: D2=B2*C2; D3=B3*C3; D4=SUM(D2:D3) -->
```

```markdown
| Item   | Qty | Price | Total |
|--------|----:|------:|------:|
| Widget |   2 | 10.00 |    20 |
| Gadget |   3 | 20.00 |    60 |
| Total  |     |       |    80 |
```

Commands:

- `M-x markdown-table-formulas-evaluate` (`C-c C-c`) — evaluate table at point
- `M-x markdown-table-formulas-evaluate-buffer` (`S-C-c S-C-c`) — evaluate all tables in buffer

Hideshow (`hs-minor-mode`) treats all HTML comments as foldable. When `markdown-table-formulas-mode` is enabled, multi-line TBLFM comments are folded automatically, and TBLFM formulas are syntax-highlighted. Press `TAB` on an HTML comment to collapse or expand it.

## Syntax

Formulas are separated by `;` or `::`. Multi-line comments are supported:

```markdown
<!-- TBLFM:
$4=$2*$3;
$5=if($4>50, "big", "small")
-->
```

References:

- A1-style: `B2`, `B2:B4`, range destinations `D2:D3=B2*C2`
- Org-style: `@2$3`, `@2$3..@4$4`, `@2$3..+2+1`, `@<$1`, `@>$5`, `$2`, `@+0`, `@-1`
- Column-only destination: `$4=$2*$3`

Variables:

```markdown
<!-- TBLFM:
varQty=$2
varRange=@2$3..@4$4
@2$5=sum(varQty)
@3$5=rows(varRange)
@4$5=cols(varRange)
-->
```

In a variable expression, `$2` is the whole body column; use `@+0$2` for the current row's cell.

Remote tables (named by the nearest preceding heading):

```markdown
<!-- TBLFM:
@2$2=vsum(remote(Ledger, @2$5..@>$5))
-->
```

Functions include `SUM`, `VSUM`, `AVERAGE`, `MIN`, `MAX`, `COUNT`, `ROUND`, `ABS`, `IF`, `IFERROR`, `IFS`, `SWITCH`, `AND`, `OR`, `NOT`, `ROWS`, `COLS`, `INDEX`, `TRANSPOSE`, `CUMSUM`, `CONCAT`, `LEN`, `UPPER`, `LOWER`, and `TRIM`.

<img src="https://assets.nano.org/img/badge-blue.svg" style="width:7mm;position:relative;bottom:-1mm"/> XNO
[nano_3i6jsqrbeyr35yxr1htdhkpfksz7amx77589h13waj3reaziwxrjsk75z8q7](img/xno.jpg)

<img src="https://www.getmonero.org/img/logo-list.svg" style="width:7mm;position:relative;bottom:-1mm"/> XMR
[8BRRsGD6HVU24VfRgAUgKYE8xfktLyuQFSqQkSaPp9EJTDJPLaDJUXR2TEqYLRNtQ39URBKjpcUhKVPRHvn3xeGULip7kfw](img/xmr.jpg)
