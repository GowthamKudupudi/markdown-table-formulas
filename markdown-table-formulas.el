;;; markdown-table-formulas.el --- Evaluate formulas in Markdown pipe tables -*- lexical-binding: t; -*-

;; Author: Gowtham Kudupudi <gowtham@ferryfair.com>
;; Assisted-by: OpenCode:deepseek-v4.1-flash-free
;; URL: https://github.com/GowthamKudupudi/markdown-table-formulas
;; Version: 0.1.0
;; Keywords: markdown, tables, spreadsheet, convenience
;; Package-Requires: ((emacs "27.1"))
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;;
;; Evaluate Elisp formulas in GitHub-flavored Markdown pipe tables
;; without converting them to Org tables.  The `mtf-' prefix is short
;; for Markdown Table Formulas.
;;
;; Put an Elisp fenced code block under a `#### TBLFM' heading after the table:
;;
;;   | Item   | Qty | Price | Total |
;;   |--------|----:|------:|------:|
;;   | Widget |   2 | 10    |       |
;;   | Gadget |   3 | 20    |       |
;;
;;   #### TBLFM
;;   ```elisp
;;   (sett @@4 (* @@2 @@3))
;;   ```
;;
;; The table body excluding the header is treated as a 2D matrix with
;; rows and columns numbered from 1.  References use `@' notation:
;;
;;   @2@6            body row 2, column 6 of the current table
;;   @-2@1           body row 2 from the bottom, column 1
;;   @2@-1           body row 2, column 1 from the right
;;   @2@             entire body row 2
;;   @6              entire column 6 of the current table
;;   @@6             same as @6
;;   @               entire current table body matrix
;;   @@              same as @
;;   @Ledger@2@6     row 2, column 6 of the table under heading Ledger
;;   @Ledger@@6      entire column 6 of the Ledger table
;;   @Ledger@2@      entire row 2 of the Ledger table
;;   @Ledger@@       entire body matrix of the Ledger table
;;   @@@6            column 6 of all tables, flattened in document order
;;
;; The default table is the current table with two dimensions: columns
;; are dimension 1 and rows are dimension 2.  A leading empty row
;; dimension may be omitted for the current table: `@6' is the same as
;; `@@6', and `@' is the same as `@@'.  Use `@2@' (with the trailing @)
;; for an entire row.  An explicit named table is a higher (third)
;; dimension, so all lower dimensions must be written: `@Ledger@@6', not
;; `@Ledger@6'.  Positive row and column numbers count from the top or
;; left; negative numbers count from the bottom or right.  References
;; may be dynamic: `@row@col' and `@row@3' evaluate symbols row/col as
;; indices.  If a table has the same name as the first field, the named
;; table form takes precedence.
;;
;; Cells are numbers when numeric, strings otherwise, and empty cells
;; are 0.  `sett' is the assignment form: `(sett REF VALUE)' writes to
;; a table reference, and `(sett VAR VALUE)' assigns an independent
;; Elisp variable copy for calculations, e.g. `(sett col1 @@3)'.
;; Assigning a cell writes one cell; assigning a row, column, matrix,
;; or plane accepts a vector/list of the right length (or broadcasts a
;; scalar).  Cross-table references work in both directions, including
;; writes.
;;
;; Arithmetic and comparison operators (`+', `-', `*', `/', `%', `1+',
;; `1-', `abs', `sqrt', `expt', `floor', `ceiling', `round',
;; `truncate', `min', `max', `<', `>', `<=', `>=', `=', `/=) are
;; vectorized inside formula blocks: vectors operate elementwise with
;; scalar broadcasting.  Other Elisp still works normally.  Evaluate a
;; table with `mtf-evaluate' or evaluate its code
;; block with standard `eval-region'; both update the table.
;;
;; Sorting: put `^' (ascending) or `v' (descending) in a delimiter cell
;; to sort rows by that column, and define a one-argument function with
;; `(deftsort COL (cell) ...)'.  `deftsort 1' sorts body rows by
;; column 1.
;; The function receives the raw cell string and must return a number.
;; Sorting uses quicksort, keeps the header and delimiter rows fixed,
;; and preserves original order for ties.  Example:
;;
;;   #### TBLFM
;;   ```elisp
;;   (deftsort 1 (cell)
;;     (let ((v (sscan "%d/%d/%d" cell)))
;;       (+ (nth 0 v) (* 31 (nth 1 v)) (* 12 31 (nth 2 v)))))
;;   ```
;;
;; `sscan' supports C-style %d, %i, %u, %f, %e, %g, %s, %c, and %% and
;; can also be called directly as `(sscan FORMAT STRING)'.
;;
;; Commands:
;;   M-x mtf-evaluate
;;   M-x mtf-evaluate-buffer
;;   M-x mtf-toggle
;;   M-x mtf-mode
;;
;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar markdown-fontify-code-blocks-natively)
(defvar mtf-mode)
(defvar markdown-code-lang-modes)

(defgroup markdown-table-formulas nil
  "Formulas in Markdown pipe tables."
  :group 'markdown)

(defcustom mtf-number-format "%.10g"
  "Format string used for numeric formula results."
  :type 'string)

(define-error 'mtf-error "Markdown table formula error")

(defmacro mtf--save-cursor (&rest body)
  "Execute BODY and restore point to its original line and column."
  (declare (indent 0) (debug t))
  (let ((saved (make-symbol "--mtf-cursor")))
    `(let ((,saved (cons (line-number-at-pos)
                         (- (point) (line-beginning-position)))))
       (unwind-protect
           (progn ,@body)
         (goto-char (point-min))
         (forward-line (1- (car ,saved)))
         (forward-char
          (min (cdr ,saved)
               (- (line-end-position) (line-beginning-position))))))))

(defvar mtf--error-line nil
  "Current 1-based TBLFM line for error reporting, or nil.")

(defun mtf--error (fmt &rest args)
  "Signal a `mtf-error' using FMT and ARGS.
Prefix the message with the current TBLFM line when available."
  (let ((msg (apply #'format fmt args)))
    (when (and mtf--error-line
               (not (string-match-p "\\`TBLFM line [0-9]+:" msg)))
      (setq msg (format "TBLFM line %d: %s" mtf--error-line msg)))
    (signal 'mtf-error (list msg))))

(defun mtf--rethrow-error (err)
  "Re-signal ERR as `mtf-error' with current TBLFM line context."
  (if (eq (car err) 'mtf-error)
      (mtf--error "%s" (cadr err))
    (mtf--error "%s" (error-message-string err))))

(defun mtf--line-string (n)
  "Return line N (1-based) of the current buffer without its newline."
  (save-excursion
    (goto-char (point-min))
    (forward-line (1- n))
    (buffer-substring-no-properties (line-beginning-position)
                                    (line-end-position))))

(defun mtf--line-count ()
  "Return the number of lines in the current buffer."
  (save-excursion
    (goto-char (point-max))
    (line-number-at-pos)))

(defun mtf--goto-line (n)
  "Move point to the beginning of line N."
  (goto-char (point-min))
  (forward-line (1- n)))

(defun mtf--escaped-p (s i)
  "Return non-nil if character at index I in S is backslash-escaped."
  (let ((n 0) (j (1- i)))
    (while (and (>= j 0) (eq (aref s j) ?\\))
      (setq n (1+ n) j (1- j)))
    (cl-oddp n)))

(defun mtf--split-row (line)
  "Split a Markdown pipe-table row LINE into trimmed cell strings."
  (let* ((s (string-trim line))
         (len (length s)))
    (when (and (> len 0) (eq (aref s 0) ?|))
      (setq s (substring s 1) len (length s)))
    (when (and (> len 0) (eq (aref s (1- len)) ?|)
               (not (mtf--escaped-p s (1- len))))
      (setq s (substring s 0 (1- len)) len (length s)))
    (let ((i 0) (start 0) cells)
      (while (< i len)
        (when (and (eq (aref s i) ?|) (not (mtf--escaped-p s i)))
          (push (string-trim (substring s start i)) cells)
          (setq start (1+ i)))
        (setq i (1+ i)))
      (push (string-trim (substring s start)) cells)
      (nreverse cells))))

(defun mtf--delimiter-cell (cell)
  "Parse delimiter CELL into (ALIGN . SORT), or return nil if invalid.
A sort marker `^' or `v' may appear anywhere in CELL.  SORT is nil
or (DIRECTION), where DIRECTION is `asc' or `desc'."
  (let* ((marker-pos (string-match "[v^]" cell))
         (marker (and marker-pos (aref cell marker-pos)))
         (base (if marker-pos
                   (concat (substring cell 0 marker-pos)
                           (substring cell (1+ marker-pos)))
                 cell)))
    (when (and (string-match "\\`:\?[-]+:\?\\'" base)
               (not (and marker-pos (string-match-p "[v^]" base))))
      (cons (cond ((and (string-prefix-p ":" base) (string-suffix-p ":" base)) 'c)
                  ((string-prefix-p ":" base) 'l)
                  ((string-suffix-p ":" base) 'r)
                  (t 'd))
            (when marker
              (list (if (equal marker ?^) 'asc 'desc)))))))

(defun mtf--delimiter-row-p (line)
  "Return non-nil if LINE is a Markdown table delimiter row."
  (let ((cells (mtf--split-row line)))
    (and cells
         (cl-every #'mtf--delimiter-cell cells))))

(defun mtf--sorting-delimiter-p (line)
  "Return non-nil if delimiter row LINE has a sort marker."
  (let ((cells (mtf--split-row line)))
    (and cells
         (cl-some (lambda (c)
                    (cdr (mtf--delimiter-cell c)))
                  cells))))

(defun mtf--table-line-p (line)
  "Return non-nil if LINE looks like a pipe-table line."
  (and (not (string-blank-p line))
       (string-match-p "|" line)
       (not (string-match-p "\\`[ \t]*<!--" line))))

(defun mtf--elisp-fence-open-p (line)
  "Return non-nil if LINE opens a fenced elisp code block."
  (string-match-p
   "\\`[ \t]*```+[ \t]*\\(?:elisp\\|emacs-lisp\\|lisp\\)[ \t]*\\'" line))

(defun mtf--tblfm-heading-p (line)
  "Return non-nil if LINE is an ATX `TBLFM' heading."
  (string-match-p
   "\\`[ \t]*#\\{1,6\\}[ \t]+TBLFM[ \t]*#*[ \t]*\\'" line))

(defun mtf--elisp-fence-close-p (line)
  "Return non-nil if LINE closes a fenced code block."
  (string-match-p "\\`[ \t]*```+[ \t]*\\'" line))

(defun mtf--read-elisp-block (start n)
  "Read an elisp fenced code block after line START, up to line N.
Skip blank lines before the opening fence.  Return a plist with
`:open', `:close', `:lines', and `:next', or nil if no fence starts
after the table.  Signal an error if the fence is unterminated."
  (let ((line start)
        (heading nil))
    (while (and (<= line n)
                (string-blank-p (mtf--line-string line)))
      (setq line (1+ line)))
    (when (and (<= line n)
               (mtf--tblfm-heading-p
                (mtf--line-string line)))
      (setq heading line
            line (1+ line))
      (while (and (<= line n)
                  (string-blank-p (mtf--line-string line)))
        (setq line (1+ line))))
    (when (and (<= line n)
               (mtf--elisp-fence-open-p
                (mtf--line-string line)))
      (let ((open line)
            (lines nil)
            (closed nil))
        (setq line (1+ line))
        (while (and (<= line n) (not closed))
          (let ((s (mtf--line-string line)))
            (if (mtf--elisp-fence-close-p s)
                (setq closed t)
              (push s lines)))
          (setq line (1+ line)))
        (unless closed
          (mtf--error "Unterminated elisp code block"))
        (list :open open
              :close (1- line)
              :heading heading
              :lines (nreverse lines)
              :next line)))))

(defun mtf--alignments (delimiter-cells)
  "Return column alignments parsed from DELIMITER-CELLS."
  (mapcar (lambda (c)
            (car (mtf--delimiter-cell c)))
          delimiter-cells))

(defun mtf--sort-specs (delimiter-cells)
  "Return vector of sort specs parsed from DELIMITER-CELLS.
Only the last marked column is kept: marking another column replaces
the previous sort column."
  (let* ((specs (vconcat
                 (mapcar (lambda (c)
                           (cdr (mtf--delimiter-cell c)))
                         delimiter-cells)))
         (last nil))
    (cl-loop for i below (length specs)
             when (aref specs i) do (setq last i))
    (when last
      (cl-loop for i below (length specs)
               unless (= i last) do (aset specs i nil)))
    specs))

(defun mtf--table-info (top delim bottom)
  "Return the table info for table delimited by TOP..BOTTOM and DELIM."
  (let* ((headerless (= top delim))
         (header (unless headerless (1- delim)))
         (n (mtf--line-count))
         (block (condition-case nil
                    (mtf--read-elisp-block
                     (1+ bottom) n)
                  (error nil)))
         (name (mtf--table-name-above top))
         (indent (save-excursion
                   (mtf--goto-line
                    (or header delim))
                   (if (looking-at "[ \t]*")
                       (match-string 0) ""))))
    (list :header header
          :headerless headerless
          :delimiter delim
          :body-start (1+ delim)
          :body-end bottom
          :formula-lines (plist-get block :lines)
          :formula-open (plist-get block :open)
          :formula-close (plist-get block :close)
          :formula-heading (plist-get block :heading)
          :indent indent
          :name name)))

(defun mtf--table-evaluable-p (table)
  "Return non-nil if TABLE has a formula block or sort marker."
  (let* ((info (plist-get table :info))
         (lines (plist-get info :formula-lines))
         (delim (plist-get info :delimiter)))
    (or (cl-some (lambda (s)
                   (not (string-blank-p s)))
                 lines)
        (and delim
             (mtf--sorting-delimiter-p
              (mtf--line-string delim))))))

(defun mtf--table-range-p (info line)
  "Return non-nil if LINE is in the table described by INFO."
  (let ((start (or (plist-get info :header)
                   (plist-get info :delimiter)))
        (end (plist-get info :body-end)))
    (and start end (<= start line end))))

(defun mtf--formula-block-range-p (info line)
  "Return non-nil if LINE is inside the formula block described by INFO.
The range includes the TBLFM heading, opening fence, content, and
closing fence."
  (let ((start (or (plist-get info :formula-heading)
                   (plist-get info :formula-open)))
        (end (plist-get info :formula-close)))
    (and start end (<= start line) (<= line end))))

(defun mtf--find-table-at-point ()
  "Find the Markdown table at point and its following elisp code block.
If point is inside a table's TBLFM formula block, return that table's
info rather than the nearest table.  Otherwise return the table
containing point, or the nearest evaluable table to point."
  (let* ((tables (mtf--collect-all-tables))
         (ln (line-number-at-pos))
         (inside (cl-find-if (lambda (table)
                               (mtf--table-range-p
                                (plist-get table :info) ln))
                             tables)))
    (when (and inside
               (not (mtf--table-evaluable-p inside)))
      (mtf--error
       "No elisp code block after table"))
    (let ((in-formula (cl-find-if
                       (lambda (table)
                         (mtf--formula-block-range-p
                          (plist-get table :info) ln))
                       tables)))
      (when in-formula
        (unless (mtf--table-evaluable-p in-formula)
          (mtf--error
           "No elisp code block after table"))
        (setq inside in-formula)))
    (let ((table
           (or inside
               (cl-reduce (lambda (best table)
                            (if (or (null best)
                                    (< (abs (- (plist-get (plist-get table :info)
                                                          :delimiter)
                                               ln))
                                       (abs (- (plist-get (plist-get best :info)
                                                          :delimiter)
                                               ln))))
                                table
                              best))
                          (cl-remove-if-not
                           #'mtf--table-evaluable-p tables)
                          :initial-value nil))))
      (unless table
        (mtf--error "No table at point"))
      (plist-get table :info))))

(defun mtf--heading-name (line)
  "Return the text of ATX heading LINE, or nil."
  (when (string-match "\\`[ \t]*#+[ \t]+\\(.*?\\)[ \t]*#*[ \t]*\\'" line)
    (let ((name (string-trim (match-string 1 line))))
      (unless (string-empty-p name) name))))

(defun mtf--table-name-above (top-line)
  "Return the nearest non-TBLFM heading name above TOP-LINE, or nil."
  (let ((i (1- top-line)) name)
    (while (and (>= i 1) (not name))
      (setq name (mtf--heading-name
                  (mtf--line-string i)))
      (when (equal name "TBLFM")
        (setq name nil))
      (setq i (1- i)))
    name))

(defun mtf--empty-row-p (row)
  "Return non-nil if every cell in ROW is blank."
  (cl-every (lambda (cell) (string-blank-p (or cell ""))) row))

(defun mtf--read-table (info)
  "Read the table described by INFO into a plist.
The header is stored separately in :header-cells.  The table body is
stored as a flat row-major vector in :cells and treated as a 2D matrix
excluding the header.  Trailing completely empty body rows are kept
in :exempt-rows and excluded from :cells, references, formulas, and
sorting."
  (let* ((header-line (plist-get info :header))
         (header-cells (and header-line
                            (mtf--split-row
                             (mtf--line-string
                              header-line))))
         (delim (mtf--split-row
                 (mtf--line-string
                  (plist-get info :delimiter))))
         (aligns (vconcat (mtf--alignments delim)))
         (sorts (mtf--sort-specs delim))
         (body (cl-loop for ln from (plist-get info :body-start)
                        to (plist-get info :body-end)
                        collect (mtf--split-row
                                 (mtf--line-string ln))))
         (all (if header-cells (cons header-cells body) body))
         (ncols (apply #'max 1 (mapcar #'length (cons delim all))))
         (pad (lambda (row)
                (append row (make-list (- ncols (length row)) ""))))
         (header-vector (and header-cells
                             (vconcat (funcall pad header-cells))))
         (body-rows (mapcar pad body))
         (total (length body-rows))
         (last-nonempty 0))
    (cl-loop for row in body-rows
             for i from 1
             unless (mtf--empty-row-p row)
             do (setq last-nonempty i))
    (let* ((active (if (> last-nonempty 0) last-nonempty total))
           (active-rows (cl-subseq body-rows 0 active))
           (exempt-rows (cl-subseq body-rows active))
           (cells (vconcat (apply #'append active-rows)))
           (aligns (vconcat (append aligns
                                    (make-list (- ncols (length aligns)) 'd))))
           (sorts (vconcat (append sorts
                                   (make-list (- ncols (length sorts)) nil)))))
      (list :header-cells header-vector
            :cells cells
            :nrows active
            :ncols ncols
            :aligns aligns
            :sorts sorts
            :exempt-rows exempt-rows
            :name (plist-get info :name)
            :dirty nil
            :info info))))

(defun mtf--table-cell (table r c)
  "Return the raw cell string at body row R, column C in TABLE."
  (let ((nrows (plist-get table :nrows))
        (ncols (plist-get table :ncols)))
    (unless (and (>= r 1) (<= r nrows)
                 (>= c 1) (<= c ncols))
      (mtf--error
       "Cell reference out of range: row %d, column %d" r c))
    (aref (plist-get table :cells)
          (+ (* (1- r) ncols) (1- c)))))

(defun mtf--set-table-cell (table r c value)
  "Set body row R, column C of TABLE to VALUE."
  (let ((ncols (plist-get table :ncols)))
    (aset (plist-get table :cells)
          (+ (* (1- r) ncols) (1- c))
          value)))

;;; Elisp formula engine

(defun mtf--parse-number (s)
  "Parse string S as a number, or return nil."
  (let ((trimmed (string-trim s)))
    (when (and (not (string-empty-p trimmed))
               (string-match-p
                "\\`[+-]?\\(?:[0-9][0-9,]*\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][+-]?[0-9]+\\)?\\'"
                trimmed))
      (string-to-number (replace-regexp-in-string "," "" trimmed)))))

(defun mtf--format-number (x)
  "Format number X using the configured number format."
  (let ((s (format mtf-number-format x)))
    (if (equal s "-0") "0" s)))

(defun mtf--to-string (v)
  "Coerce value V to a display string."
  (cond ((null v) "")
        ((numberp v) (mtf--format-number v))
        ((stringp v) v)
        ((eq v t) "t")
        (t (format "%s" v))))

(defun mtf--raw-to-value (s)
  "Convert raw cell string S to a number or string."
  (let ((raw (replace-regexp-in-string (regexp-quote "\\|") "|" s)))
    (cond ((string-empty-p (string-trim raw)) 0)
          ((mtf--parse-number raw))
          (t raw))))

(defun mtf--table-cell-value (table r c)
  "Return the value at body row R, column C of TABLE."
  (mtf--raw-to-value
   (mtf--table-cell table r c)))

(defun mtf--row-values (table row)
  "Return a vector of values in body ROW of TABLE."
  (let ((ncols (plist-get table :ncols)))
    (vconcat
     (cl-loop for col from 1 to ncols
              collect (mtf--table-cell-value
                       table row col)))))

(defun mtf--column-values (table col)
  "Return a vector of values in body COLUMN COL of TABLE."
  (let ((nrows (plist-get table :nrows)))
    (vconcat
     (cl-loop for row from 1 to nrows
              collect (mtf--table-cell-value
                       table row col)))))

(defun mtf--collect-all-tables ()
  "Read every Markdown pipe table in the current buffer.
Return table plists in document order, each with :name, :info, and
:dirty fields."
  (let ((n (mtf--line-count))
        (i 1)
        tables)
    (while (<= i n)
      (if (mtf--delimiter-row-p
           (mtf--line-string i))
          (let ((delim i))
            (let ((top i)
                  (bottom i))
              (while (and (> top 1)
                          (mtf--table-line-p
                           (mtf--line-string (1- top))))
                (setq top (1- top)))
              (while (and (< bottom n)
                          (mtf--table-line-p
                           (mtf--line-string (1+ bottom))))
                (setq bottom (1+ bottom)))
              (let* ((info (mtf--table-info
                            top delim bottom))
                     (table (mtf--read-table info)))
                (plist-put table :name (plist-get info :name))
                (plist-put table :dirty nil)
                (push table tables))
              (setq i (1+ bottom))))
        (setq i (1+ i))))
    (nreverse tables)))

(defun mtf--write-dirty-tables (tables)
  "Align and write back all dirty tables in TABLES."
  (let ((dirty (cl-remove-if-not (lambda (tbl) (plist-get tbl :dirty))
                                 tables)))
    (dolist (table (sort dirty
                         (lambda (a b)
                           (> (plist-get (plist-get a :info) :delimiter)
                              (plist-get (plist-get b :info) :delimiter)))))
      (mtf--replace-table-lines
       (plist-get table :info)
       (mtf--align-table table))
      (plist-put table :dirty nil))))

(defun mtf--matrix-values (table)
  "Return the body of TABLE as a flat row-major vector of values."
  (vconcat (mapcar #'mtf--raw-to-value
                   (plist-get table :cells))))

(defun mtf--reference-integer-p (string)
  "Return non-nil if STRING is a signed decimal integer."
  (and (stringp string)
       (string-match-p "\\`[+-]?[0-9]+\\'" string)))

(defun mtf--reference-index (string)
  "Return STRING as a non-zero integer, or nil.
Positive values index from the top or left; negative values index from
the bottom or right."
  (when (mtf--reference-integer-p string)
    (let ((n (string-to-number string)))
      (unless (= n 0) n))))

(defun mtf--parse-reference (sym)
  "Parse SYM as an @-style table reference.
Return a plist describing the reference, or nil if SYM is not a table
reference.  The optional table and row parts follow the notation
`[@table][@row]@column'.  A bare `@column' is the current table's whole
column (the same as `@@column'); a bare `@' is the current table's
full body matrix (the same as `@@').  `@@@column' is the column across
all tables; `@row@column' is an explicit body cell; `@row@' is a whole
row; `@table@@column' is a named table's whole column; and `@table@@'
is a named table's full body matrix.  When a named table is given, all
lower dimensions must be written explicitly.  Positive row and column
numbers count from the top or left; negative numbers count from the
bottom or right, so `@-2@1' is the first cell of the second row from
the bottom."
  (when (and (symbolp sym)
             (let ((name (symbol-name sym)))
               (and (>= (length name) 1)
                    (eq (aref name 0) ?@))))
    (let* ((body (substring (symbol-name sym) 1))
           (parts (split-string body "@"))
           (len (length parts)))
      (pcase len
        (1
         (if (string-empty-p (nth 0 parts))
             (list :table nil :all-tables nil
                   :row nil :col nil :shape 'matrix)
           (let ((col (mtf--reference-index (nth 0 parts))))
             (when col
               (list :table nil :all-tables nil
                     :row nil :col col :shape 'column)))))
        (2
         (let ((a (nth 0 parts))
               (b (nth 1 parts)))
           (cond
            ((or (string-empty-p a)
                 (mtf--reference-integer-p a))
             (let ((row (unless (string-empty-p a)
                          (mtf--reference-index a)))
                   (col (unless (string-empty-p b)
                          (mtf--reference-index b))))
               (cond
                ((and (not (string-empty-p a)) (null row)) nil)
                ((and (not (string-empty-p b)) (null col)) nil)
                ((and (null row) (null col))
                 (list :table nil :all-tables nil
                       :row nil :col nil :shape 'matrix))
                ((null col)
                 (list :table nil :all-tables nil
                       :row row :col nil :shape 'row))
                ((null row)
                 (list :table nil :all-tables nil
                       :row nil :col col :shape 'column))
                (t
                 (list :table nil :all-tables nil
                       :row row :col col :shape 'cell)))))
            (t nil))))
        (3
         (let* ((tbl (nth 0 parts))
                (rstr (nth 1 parts))
                (cstr (nth 2 parts))
                (col (unless (string-empty-p cstr)
                       (mtf--reference-index cstr)))
                (row (cond
                      ((string-empty-p rstr) nil)
                      ((mtf--reference-integer-p rstr)
                       (or (mtf--reference-index rstr) 'invalid))
                      (t 'invalid))))
           (cond
            ((eq row 'invalid) nil)
            ((and (not (string-empty-p cstr)) (null col)) nil)
            ((string-empty-p tbl)
             ;; Leading empty table field: all tables in the buffer.
             (when (and (null row) col)
               (list :table nil :all-tables t
                     :row nil :col col :shape 'plane-column)))
            ((not (string-empty-p tbl))
             (cond
              ((and row col)
               (list :table tbl :all-tables nil
                     :row row :col col :shape 'cell))
              ((and row (null col))
               (list :table tbl :all-tables nil
                     :row row :col nil :shape 'row))
              ((and (null row) col)
               (list :table tbl :all-tables nil
                     :row nil :col col :shape 'column))
              ((and (null row) (null col))
               (list :table tbl :all-tables nil
                     :row nil :col nil :shape 'matrix))
              (t nil)))
            (t nil))))
        (_ nil)))))

(defun mtf--dynamic-reference-spec (sym)
  "Return a normalized spec for dynamic reference SYM, or nil.
SYM must begin with @ and not be a static reference.  Fields may be
empty, signed integers, or names whose values are evaluated while the
surrounding expression is evaluated."
  (when (and (symbolp sym)
             (let ((name (symbol-name sym)))
               (and (>= (length name) 2)
                    (eq (aref name 0) ?@)))
             (not (mtf--parse-reference sym)))
    (let* ((name (symbol-name sym))
           (body (substring name 1))
           (parts (split-string body "@"))
           (len (length parts)))
      (when (and (>= len 1) (<= len 3))
        (let (fields ok)
          (dolist (part parts (setq ok t))
            (cond
             ((string-empty-p part)
              (push (cons :empty nil) fields))
             ((string-match-p "\\`[+-]?[0-9]+\\'" part)
              (push (cons :abs (string-to-number part)) fields))
             ((string-match "\\`[A-Za-z_.][A-Za-z0-9_.-]*\\'" part)
              (push (cons :name (intern part)) fields))
             (t (setq ok nil))))
          (when ok
            (list :length len :fields (nreverse fields))))))))

(defun mtf--table-name-exists-p (ctx name)
  "Return non-nil if context CTX has a table NAME."
  (cl-some (lambda (table)
             (equal name (plist-get table :name)))
           (plist-get ctx :tables)))

(defun mtf--field-point (field kind ctx)
  "Resolve dynamic FIELD for KIND in context CTX.
KIND is `row', `col' or `table'."
  (pcase kind
    ('table
     (pcase (car field)
       (:empty nil)
       (:abs nil)
       (:name
        (mtf--error
         "Table name must be a literal table heading"))
       (:table
        (let ((sym (cdr field)))
          (if (mtf--table-name-exists-p
               ctx (symbol-name sym))
              (symbol-name sym)
            (mtf--error
             "Unknown table reference: @%s" sym))))
       (_ (mtf--error
           "Unknown dynamic reference field: %S" field))))
    (_
     (pcase (car field)
       (:empty nil)
       (:abs (cdr field))
       (:name
        (let ((value (cdr field)))
          (unless (integerp value)
            (mtf--error
             "Reference field must evaluate to an integer"))
          value))
       (:table
        (mtf--error
         "Table name field may not be used as a row or column index"))
       (_ (mtf--error
           "Unknown dynamic reference field: %S" field))))))

(defun mtf--check-index (value what)
  "Return VALUE if it is a non-zero integer, else signal an error."
  (if (and (integerp value) (/= value 0))
      value
    (mtf--error
     "%s index must be a non-zero integer, got %S" what value)))

(defun mtf--dynamic-reference (ctx spec)
  "Resolve dynamic reference SPEC in evaluation context CTX."
  (let* ((len (plist-get spec :length))
         (fields (plist-get spec :fields)))
    (pcase len
      (1
       (let ((col (mtf--field-point
                   (nth 0 fields) 'col ctx)))
         (list :table nil :all-tables nil
               :row nil
               :col (mtf--check-index col "Column")
               :shape 'column)))
      (2
       (let* ((a (nth 0 fields))
              (b (nth 1 fields)))
         (if (eq (car a) :table)
             ;; A named table explicitly specifies the highest dimension,
             ;; so every lower dimension (row and column) must be written.
             (mtf--error
              "Named table reference must specify row and column dimensions (use @Table@@column or @Table@row@column)")
           (let ((row (mtf--field-point a 'row ctx))
                 (col (mtf--field-point b 'col ctx)))
             (cond
              ((and (null row) (null col))
               (list :table nil :all-tables nil
                     :row nil :col nil :shape 'matrix))
              ((null col)
               (list :table nil :all-tables nil
                     :row (mtf--check-index row "Row")
                     :col nil :shape 'row))
              ((null row)
               (list :table nil :all-tables nil
                     :row nil
                     :col (mtf--check-index col "Column")
                     :shape 'column))
              (t
               (list :table nil :all-tables nil
                     :row (mtf--check-index row "Row")
                     :col (mtf--check-index col "Column")
                     :shape 'cell)))))))
      (3
       (let* ((table (mtf--field-point
                      (nth 0 fields) 'table ctx)))
         (if (null table)
             ;; Leading empty table field: all tables in the buffer.
             (let ((row (mtf--field-point
                         (nth 1 fields) 'row ctx))
                   (col (mtf--field-point
                         (nth 2 fields) 'col ctx)))
               (unless (and (null row) col)
                 (mtf--error
                  "All-tables reference must be a column plane"))
               (list :table nil :all-tables t
                     :row nil
                     :col (mtf--check-index col "Column")
                     :shape 'plane-column))
           (let* ((row (mtf--field-point
                        (nth 1 fields) 'row ctx))
                  (col (mtf--field-point
                        (nth 2 fields) 'col ctx)))
             (cond
              ((and (null row) (null col))
               (list :table table :all-tables nil
                     :row nil :col nil :shape 'matrix))
              ((null col)
               (list :table table :all-tables nil
                     :row (mtf--check-index row "Row")
                     :col nil :shape 'row))
              ((null row)
               (list :table table :all-tables nil
                     :row nil
                     :col (mtf--check-index col "Column")
                     :shape 'column))
              (t
               (list :table table :all-tables nil
                     :row (mtf--check-index row "Row")
                     :col (mtf--check-index col "Column")
                     :shape 'cell))))))))))

(defun mtf--transform-dynamic-reference-value
    (ctxvar spec)
  "Return code resolving dynamic reference SPEC to a value."
  (list 'mtf--resolve-reference
        ctxvar
        (mtf--transform-dynamic-reference ctxvar spec)))

(defun mtf--transform-dynamic-reference
    (ctxvar spec)
  "Return code resolving dynamic reference SPEC in CTXVAR."
  (let* ((len (plist-get spec :length))
         (fields (plist-get spec :fields))
         (field-code
          (cl-loop for field in fields
                   for i from 0
                   collect
                   (pcase (car field)
                     (:empty `(cons :empty nil))
                     (:abs `(cons :abs ,(cdr field)))
                     (:name
                      (cond
                       ((and (= len 3) (= i 0))
                        `(cons :table ',(cdr field)))
                       ((and (= len 2) (= i 0))
                        `(if (mtf--table-name-exists-p
                              ,ctxvar ,(symbol-name (cdr field)))
                             (cons :table ',(cdr field))
                           (cons :name ,(cdr field))))
                       (t
                        `(cons :name ,(cdr field)))))
                     (_ (error "Invalid dynamic reference field: %S" field))))))
    (list 'mtf--dynamic-reference
          ctxvar
          (list 'list
                :length
                len
                :fields
                (cons 'list field-code)))))

(defun mtf--find-table-by-name (tables name)
  "Return the table in TABLES named NAME, or signal an error."
  (let ((found (cl-find name tables
                        :key (lambda (tbl) (plist-get tbl :name))
                        :test #'equal)))
    (unless found
      (mtf--error "Unknown table reference: @%s" name))
    found))

(defun mtf--find-table-by-delimiter (tables delimiter)
  "Return the table in TABLES whose delimiter line is DELIMITER."
  (cl-find delimiter tables
           :key (lambda (tbl)
                  (plist-get (plist-get tbl :info) :delimiter))
           :test #'=))

(defun mtf--resolve-index (index size what)
  "Resolve signed INDEX against dimension SIZE for WHAT.
Positive indexes count from the top or left.  Negative indexes count
from the bottom or right, so -1 is the last slot and -2 is the second
last.  Positive out-of-range values are checked by table accessors."
  (if (< index 0)
      (let ((resolved (+ size index 1)))
        (if (< resolved 1)
            (mtf--error "%s index out of range: %d" what index)
          resolved))
    index))

(defun mtf--plane-column-entries (tables col)
  "Return (TABLE . COLUMN) pairs for COL in TABLES.
Negative COL counts from the right of each table."
  (let (entries)
    (dolist (table tables)
      (let* ((ncols (plist-get table :ncols))
             (resolved (if (< col 0)
                           (+ ncols col 1)
                         col)))
        (when (and (>= resolved 1) (<= resolved ncols))
          (push (cons table resolved) entries))))
    (nreverse entries)))

(defun mtf--resolve-plane-column (tables col)
  "Return column COL from every table in TABLES as one flattened vector.
Negative COL counts from the right of each table."
  (let* ((entries (mtf--plane-column-entries tables col))
         (columns (mapcar (lambda (entry)
                            (mtf--column-values
                             (car entry) (cdr entry)))
                          entries)))
    (unless entries
      (mtf--error
       "No table has column %d" col))
    (apply #'vconcat columns)))

(defun mtf--reference-target (ctx ref)
  "Return (TABLE . ROW) resolved for REF in evaluation context CTX.
TABLE is nil for all-tables references.  Signed ROW values are resolved
against the target table's body height."
  (let* ((table (if (plist-get ref :all-tables)
                    nil
                  (if (plist-get ref :table)
                      (mtf--find-table-by-name
                       (plist-get ctx :tables)
                       (plist-get ref :table))
                    (plist-get ctx :current))))
         (row (plist-get ref :row)))
    (when (and table (integerp row))
      (setq row (mtf--resolve-index
                 row (plist-get table :nrows) "Row")))
    (cons table row)))

(defun mtf--resolve-reference (ctx ref)
  "Resolve reference REF in evaluation context CTX to a value."
  (let* ((shape (plist-get ref :shape))
         (col (plist-get ref :col))
         (target (mtf--reference-target ctx ref))
         (table (car target))
         (row (cdr target)))
    (when (and table (integerp col))
      (setq col (mtf--resolve-index
                 col (plist-get table :ncols) "Column")))
    (pcase shape
      ('plane-column
       (mtf--resolve-plane-column
        (plist-get ctx :tables) (plist-get ref :col)))
      ('cell
       (mtf--table-cell-value table row col))
      ('row
       (mtf--row-values table row))
      ('column
       (mtf--column-values table col))
      ('matrix
       (mtf--matrix-values table))
      (_
       (mtf--error "Unknown reference shape: %S" shape)))))

(defun mtf--assignment-values (value expected what)
  "Coerce assignment VALUE to a list of EXPECTED values for WHAT.
A vector/list must have exactly EXPECTED elements.  A scalar is
broadcast to all EXPECTED elements."
  (cond
   ((vectorp value)
    (unless (= (length value) expected)
      (mtf--error
       "%s assignment must have length %d, got %d"
       what expected (length value)))
    (append value nil))
   ((consp value)
    (unless (= (length value) expected)
      (mtf--error
       "%s assignment must have length %d, got %d"
       what expected (length value)))
    (copy-sequence value))
   ((or (numberp value) (stringp value) (null value) (eq value t))
    (make-list expected value))
   (t
    (mtf--error
     "Cannot assign value %S to %s" value what))))

(defun mtf--store-table-cell (table row col value)
  "Store VALUE in body ROW, COL of TABLE and mark TABLE dirty."
  (let ((nrows (plist-get table :nrows))
        (ncols (plist-get table :ncols)))
    (unless (and (>= row 1) (<= row nrows)
                 (>= col 1) (<= col ncols))
      (mtf--error
       "Cell reference out of range: row %d, column %d" row col))
    (mtf--set-table-cell
     table row col
     (mtf--escape-cell
      (mtf--to-string value)))
    (plist-put table :dirty t)
    1))

(defun mtf--store-reference (ctx ref value)
  "Store VALUE at reference REF in context CTX.  Return cells stored."
  (let* ((shape (plist-get ref :shape))
         (col (plist-get ref :col))
         (tables (plist-get ctx :tables))
         (target (mtf--reference-target ctx ref))
         (table (car target))
         (row (cdr target)))
    (when (and table (integerp col))
      (setq col (mtf--resolve-index
                 col (plist-get table :ncols) "Column")))
    (pcase shape
      ('plane-column
       (let ((entries (mtf--plane-column-entries
                       tables (plist-get ref :col))))
         (unless entries
           (mtf--error
            "No table has column %d" (plist-get ref :col)))
         (let* ((total (cl-loop for entry in entries
                                sum (plist-get (car entry) :nrows)))
                (vals (mtf--assignment-values
                       value total "Plane column"))
                (remaining vals))
           (dolist (entry entries)
             (let ((tbl (car entry))
                   (tbl-col (cdr entry)))
               (cl-loop for r from 1 to (plist-get tbl :nrows) do
                        (mtf--store-table-cell
                         tbl r tbl-col (pop remaining)))))
           total)))
      ('cell
       (mtf--store-table-cell table row col value))
      ('row
       (let* ((ncols (plist-get table :ncols))
              (vals (mtf--assignment-values
                     value ncols "Row")))
         (cl-loop for c from 1 for v in vals do
                  (mtf--store-table-cell
                   table row c v))
         ncols))
      ('column
       (let* ((nrows (plist-get table :nrows))
              (vals (mtf--assignment-values
                     value nrows "Column")))
         (cl-loop for r from 1 for v in vals do
                  (mtf--store-table-cell
                   table r col v))
         nrows))
      ('matrix
       (let* ((nrows (plist-get table :nrows))
              (ncols (plist-get table :ncols))
              (vals (mtf--assignment-values
                     value (* nrows ncols) "Matrix"))
              (idx 0))
         (cl-loop for r from 1 to nrows do
                  (cl-loop for c from 1 to ncols do
                           (mtf--store-table-cell
                            table r c (nth idx vals))
                           (setq idx (1+ idx))))
         (* nrows ncols)))
      (_
       (mtf--error
        "Cannot assign to reference shape: %S" shape)))))

(defun mtf--sscan (format string)
  "Parse STRING according to scanf-like FORMAT and return a list of values.
Supported conversions are %d, %i, %u, %f, %e, %g, %s, %c and %%."
  (let ((i 0) (len (length format))
        (re "") kinds)
    (while (< i len)
      (let ((c (aref format i)))
        (cond
         ((eq c ?%)
          (setq i (1+ i))
          (when (>= i len)
            (mtf--error "Trailing %% in sscan format"))
          (let ((spec (aref format i)))
            (pcase spec
              (?% (setq re (concat re "%")))
              ((or ?d ?i)
               (setq re (concat re "\\([-+]?[0-9]+\\)"))
               (push 'number kinds))
              (?u
               (setq re (concat re "\\([0-9]+\\)"))
               (push 'number kinds))
              ((or ?f ?e ?g ?E ?G)
               (setq re (concat re "\\([-+]?\\(?:[0-9]+\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][-+]?[0-9]+\\)?\\)"))
               (push 'number kinds))
              (?s
               (setq re (concat re "\\([^ \t\n\r]+\\)"))
               (push 'string kinds))
              (?c
               (setq re (concat re "\\(.\\)"))
               (push 'string kinds))
              (_ (mtf--error
                  "Unsupported sscan conversion: %%%c" spec))))
          (setq i (1+ i)))
         ((memq c '(?\s ?\t ?\n ?\r))
          (while (and (< i len)
                      (memq (aref format i) '(?\s ?\t ?\n ?\r)))
            (setq i (1+ i)))
          (setq re (concat re "[ \t\n\r]*")))
         (t
          (setq re (concat re (regexp-quote (char-to-string c))))
          (setq i (1+ i))))))
    (let ((s (string-trim string)))
      (when (string-match (concat "\\`" re) s)
        (let ((idx 1))
          (mapcar (lambda (kind)
                    (prog1
                        (if (eq kind 'number)
                            (string-to-number (match-string idx s))
                          (match-string idx s))
                      (setq idx (1+ idx))))
                  (nreverse kinds)))))))

(defalias 'mtf-sscan #'mtf--sscan)
(defalias 'sscan #'mtf--sscan)

(defun mtf--parse-sort-directive (form)
  "Parse FORM as a `deftsort' directive, or return nil.
A directive is `(deftsort COL (cell) BODY...)' where COL is a positive
integer column number."
  (when (and (consp form) (eq (car form) 'deftsort))
    (let ((col (cadr form))
          (args (caddr form))
          (body (cdddr form)))
      (unless (and (integerp col) (> col 0))
        (mtf--error
         "Sort column must be a positive integer: %S" col))
      (unless (and (consp args) (null (cdr args)) (symbolp (car args)))
        (mtf--error
         "Sort declaration %d must take one argument" col))
      (list :col col
            :function (eval `(lambda ,args ,@body) t)))))

(defun mtf--skip-formula-space (text pos)
  "Return position after whitespace and line comments in TEXT at POS."
  (let ((len (length text)) done)
    (while (and (< pos len) (not done))
      (let ((c (aref text pos)))
        (cond
         ((memq c '(?\s ?\t ?\n ?\r ?\f))
          (setq pos (1+ pos)))
         ((eq c ?\;)
          (let ((nl (string-match "\n" text pos)))
            (setq pos (if nl nl len))))
         (t (setq done t)))))
    pos))

(defun mtf--read-forms-with-lines (text &optional line-offset)
  "Read all Elisp forms from TEXT with their 1-based line numbers.
LINE-OFFSET is added to the line numbers.  Return a list of
\(FORM . LINE) pairs."
  (let* ((offset (or line-offset 0))
         (pos 0)
         (len (length text))
         entries done)
    (while (not done)
      (setq pos (mtf--skip-formula-space text pos))
      (if (>= pos len)
          (setq done t)
        (let ((line (+ offset 1
                        (cl-count ?\n text :start 0 :end pos))))
          (let ((mtf--error-line line))
            (condition-case err
                (let ((res (read-from-string text pos)))
                  (push (cons (car res) line) entries)
                  (setq pos (cdr res)))
              (end-of-file (setq done t))
              (error
               (mtf--error
                "Invalid Elisp in table code block: %s"
                (if (eq (car err) 'mtf-error)
                    (cadr err)
                  (error-message-string err)))))))))
    (nreverse entries)))

(defun mtf--read-forms (text)
  "Read all Elisp forms from TEXT."
  (mapcar #'car (mtf--read-forms-with-lines text)))

(defun mtf--parse-tblfm (formula-lines &optional line-offset)
  "Parse FORMULA-LINES into a plist with :forms and :sort-directives.
LINE-OFFSET is added to reported TBLFM line numbers.  Sort directives
use `(deftsort COL (cell) ...)' with COL a positive integer column
number."
  (let ((directives nil)
        (forms nil)
        (form-lines nil))
    (dolist (entry (mtf--read-forms-with-lines
                    (mapconcat #'identity formula-lines "\n")
                    line-offset))
      (let* ((form (car entry))
             (line (cdr entry))
             (directive
              (let ((mtf--error-line line))
                (condition-case err
                    (mtf--parse-sort-directive form)
                  (error
                   (mtf--rethrow-error err))))))
        (if directive
            (push (plist-put directive :line line) directives)
          (push form forms)
          (push line form-lines))))
    (list :sort-directives (nreverse directives)
          :forms (nreverse forms)
          :form-lines (nreverse form-lines))))

(defun mtf--apply-sort-directives (table dirs ncols)
  "Apply sort directives DIRS to TABLE.
NCOLS is the table's number of columns."
  (let* ((sorts (copy-sequence (or (plist-get table :sorts) [])))
         (sorts (if (< (length sorts) ncols)
                    (vconcat sorts (make-list (- ncols (length sorts)) nil))
                  sorts)))
    (dolist (d dirs)
      (let ((mtf--error-line (plist-get d :line)))
        (condition-case err
            (let ((col (plist-get d :col)))
              (unless (and (>= col 1) (<= col ncols))
                (mtf--error "Sort column out of range: %d" col))
              (let* ((idx (1- col))
                     (existing (aref sorts idx)))
                (dotimes (i (length sorts))
                  (unless (= i idx) (aset sorts i nil)))
                (aset sorts idx
                      (list (if existing (car existing) 'asc)
                            (plist-get d :function)
                            (plist-get d :line)))))
          (error
           (mtf--rethrow-error err)))))
    (plist-put table :sorts sorts)))

(defun mtf--vectorized-apply (op args)
  "Apply scalar OP to ARGS, elementwise when vectors are involved.
Scalar arguments are broadcast against vectors.  Return a vector when
any argument is a vector."
  (let* ((args (mapcar (lambda (a)
                         (if (and (listp a) a)
                             (vconcat a)
                           a))
                       args))
         (vectors (cl-remove-if-not #'vectorp args)))
    (if (null vectors)
        (apply op args)
      (let ((len (length (car vectors))))
        (dolist (v (cdr vectors))
          (unless (= (length v) len)
            (mtf--error
             "Vector length mismatch: %d vs %d" len (length v))))
        (let ((out (make-vector len nil)))
          (dotimes (i len)
            (let ((scalars
                   (mapcar (lambda (a)
                             (if (vectorp a) (aref a i) a))
                           args)))
              (aset out i (apply op scalars))))
          out)))))

(defun mtf--vectorized-operator (operator)
  "Return a function applying OPERATOR with vector broadcasting."
  (lambda (&rest args)
    (mtf--vectorized-apply operator args)))

(defconst mtf--vectorized-operators
  (let (operators)
    (dolist (operator '(+ - * / % 1+ 1- abs min max < > <= >= = /=
                          sqrt expt floor ceiling round truncate))
      (let ((fn (intern (format "mtf--v%s" operator))))
        (defalias fn (mtf--vectorized-operator operator)
          (format "Vectorized `%s' for formula evaluation." operator))
        (push (cons operator fn) operators)))
    (nreverse operators))
  "Arithmetic and comparison operators vectorized in formula blocks.")

(defun mtf--walk-form (function form)
  "Call FUNCTION on nodes in FORM, skipping quoted forms."
  (cond
   ((consp form)
    (unless (memq (car form) '(quote function))
      (funcall function form)
      (mtf--walk-form function (car form))
      (dolist (arg (cdr form))
        (mtf--walk-form function arg))))
   (t (funcall function form))))

(defun mtf--collect-reference-symbols (forms)
  "Return @ reference symbols appearing in FORMS."
  (let (syms)
    (dolist (form forms)
      (mtf--walk-form
       (lambda (node)
         (when (and (symbolp node)
                    (mtf--parse-reference node))
           (push node syms)))
       form))
    (delete-dups (nreverse syms))))

(defun mtf--collect-reference-lines (forms form-lines)
  "Return an alist of reference symbols in FORMS and their first lines.
FORM-LINES supplies the TBLFM line for each form."
  (let (entries seen)
    (cl-loop for form in forms
             for line in form-lines do
             (mtf--walk-form
              (lambda (node)
                (when (and (symbolp node)
                           (mtf--parse-reference node)
                           (not (memq node seen)))
                  (push node seen)
                  (push (cons node line) entries)))
              form))
    (nreverse entries)))

(defun mtf--sett-variable-p (sym)
  "Return non-nil if SYM is a valid `sett' variable target."
  (and (symbolp sym)
       (not (memq sym '(nil t)))
       (let ((name (symbol-name sym)))
         (not (and (> (length name) 0)
                   (eq (aref name 0) ?@))))))

(defun mtf--copy-value (value)
  "Return an independent copy of VALUE when VALUE is mutable."
  (cond
   ((vectorp value) (copy-sequence value))
   ((consp value) (copy-tree value))
   (t value)))

(defun mtf--collect-sett-variables (forms)
  "Return non-reference variable targets used by `sett' in FORMS."
  (let (vars)
    (dolist (form forms)
      (mtf--walk-form
       (lambda (node)
         (when (and (consp node) (eq (car node) 'sett))
           (let ((args (cdr node)))
             (when (cl-evenp (length args))
               (cl-loop for (target _value) on args by #'cddr do
                        (when (mtf--sett-variable-p target)
                          (push target vars)))))))
       form))
    (delete-dups (nreverse vars))))

(defun mtf--transform-sett
    (form bound-pairs ctxvar countvar)
  "Transform a `sett' FORM for evaluation.
BOUND-PAIRS is an alist of (REF-SYMBOL . PARSED-REF).  CTXVAR and
COUNTVAR are the generated lexical variables holding evaluation
context and cell-write count."
  (let ((args (cdr form)))
    (unless (and args (cl-evenp (length args)))
      (mtf--error
       "sett requires target/value pairs"))
    (let ((pieces
           (cl-loop for (target value) on args by #'cddr
                    collect
                    (progn
                      (unless (symbolp target)
                        (mtf--error
                         "sett target must be a symbol"))
                      (let ((ref-code (mtf--reference-code
                                       target ctxvar)))
                        (cond
                         (ref-code
                          (let ((targetvar (make-symbol "--mtf-target"))
                                (valvar (make-symbol "--mtf-value")))
                            `(let ((,targetvar ,ref-code))
                               (let* ((,valvar
                                       ,(mtf--transform-form
                                         value bound-pairs ctxvar countvar)))
                                 (setq ,countvar
                                       (+ ,countvar
                                          (mtf--store-reference
                                           ,ctxvar ,targetvar ,valvar)))
                                 ,@(mapcar
                                    (lambda (pair)
                                      `(setq ,(car pair)
                                             (mtf--resolve-reference
                                              ,ctxvar ',(cdr pair))))
                                    bound-pairs)
                                 ,valvar))))
                         ((mtf--sett-variable-p target)
                          (let ((valvar (make-symbol "--mtf-value")))
                            `(let ((,valvar
                                    ,(mtf--transform-form
                                      value bound-pairs ctxvar countvar)))
                               (setq ,target
                                     (mtf--copy-value
                                      ,valvar))
                               ,valvar)))
                         (t
                          (mtf--error
                           "Invalid sett target: %s" target))))))))
      (if (= (length pieces) 1)
          (car pieces)
        (cons 'progn pieces)))))

(defun mtf--reference-code (target ctxvar)
  "Return a form evaluating to a reference for TARGET, or nil."
  (let ((ref (mtf--parse-reference target)))
    (cond
     (ref `(quote ,ref))
     ((mtf--dynamic-reference-spec target)
      (mtf--transform-dynamic-reference
       ctxvar
       (mtf--dynamic-reference-spec target)))
     (t nil))))

(defun mtf--transform-form
    (form bound-pairs ctxvar countvar)
  "Transform FORM for formula evaluation.
BOUND-PAIRS, CTXVAR, and COUNTVAR are as in
`mtf--transform-sett'."
  (cond
   ((atom form)
    (if-let ((spec (mtf--dynamic-reference-spec form)))
        (mtf--transform-dynamic-reference-value
         ctxvar spec)
      form))
   ((memq (car form) '(quote function)) form)
   ((eq (car form) 'sett)
    (mtf--transform-sett
     form bound-pairs ctxvar countvar))
   ((and (symbolp (car form))
         (assq (car form) mtf--vectorized-operators))
    (let ((helper (cdr (assq (car form)
                             mtf--vectorized-operators))))
      (cons helper
            (mapcar (lambda (a)
                      (mtf--transform-form
                       a bound-pairs ctxvar countvar))
                    (cdr form)))))
   (t
    (cons (mtf--transform-form
           (car form) bound-pairs ctxvar countvar)
          (mapcar (lambda (a)
                    (mtf--transform-form
                     a bound-pairs ctxvar countvar))
                  (cdr form))))))

(defun mtf--eval-forms (ctx forms &optional form-lines)
  "Evaluate FORMS with reference bindings from context CTX.
FORM-LINES supplies each form's 1-based TBLFM line for error
reporting.  Return the number of cells written by `sett' forms."
  (let* ((form-lines (or form-lines
                         (make-list (length forms) nil)))
         (ref-entries (mtf--collect-reference-lines forms form-lines))
         (var-syms (mtf--collect-sett-variables forms))
         (bound-pairs (mapcar (lambda (entry)
                                (let ((sym (car entry)))
                                  (cons sym
                                        (mtf--parse-reference sym))))
                              ref-entries))
         (bindings (append
                    (mapcar (lambda (entry)
                              (let ((sym (car entry))
                                    (line (cdr entry)))
                                (let ((mtf--error-line line))
                                  (condition-case err
                                      (list sym
                                            (list 'quote
                                                  (mtf--resolve-reference
                                                   ctx
                                                   (mtf--parse-reference
                                                    sym))))
                                    (error
                                     (mtf--rethrow-error err))))))
                            ref-entries)
                    (mapcar (lambda (var) (list var nil))
                            var-syms)))
         (ctxvar (make-symbol "--mtf-ctx"))
         (countvar (make-symbol "--mtf-count"))
         (transformed
          (cl-loop for form in forms
                   for line in form-lines
                   collect
                   (let ((errvar (make-symbol "--mtf-err")))
                     (let ((mtf--error-line line))
                       (condition-case err
                           (let ((code (mtf--transform-form
                                        form bound-pairs
                                        ctxvar countvar)))
                             `(let ((mtf--error-line ,line))
                                (condition-case ,errvar
                                    ,code
                                  (error
                                   (mtf--rethrow-error ,errvar)))))
                         (error
                          (mtf--rethrow-error err))))))))
    (eval `(let ,bindings
             (let ((,ctxvar ,(list 'quote ctx))
                   (,countvar 0))
               ,@transformed
               ,countvar))
          t)))

(defun mtf--evaluate-from-text
    (table text &optional sort-text tables line-offset)
  "Evaluate Elisp TEXT against TABLE and apply sort directives.
Optional SORT-TEXT supplies the full code block for sort directives.
Optional TABLES is the list of all tables available to the evaluation
context; it defaults to just TABLE.  LINE-OFFSET is added to the TBLFM
line numbers reported for TEXT."
  (let* ((block-text (or sort-text text))
         (parsed-full (mtf--parse-tblfm
                       (split-string block-text "\n")))
         (directives (plist-get parsed-full :sort-directives))
         (parsed (if (equal block-text text)
                     parsed-full
                   (mtf--parse-tblfm
                    (split-string text "\n")
                    line-offset)))
         (forms (plist-get parsed :forms))
         (form-lines (plist-get parsed :form-lines))
         (tables (or tables (list table)))
         (ctx (list :current table :tables tables))
         (count (mtf--eval-forms ctx forms form-lines)))
    (when directives
      (mtf--apply-sort-directives
       table directives (plist-get table :ncols)))
    count))

(defun mtf--evaluate-table-object
    (tables table text &optional sort-text line-offset)
  "Evaluate TEXT for TABLE among TABLES, sort it, and mark it dirty.
SORT-TEXT, when non-nil, supplies the full code block for directives.
LINE-OFFSET is passed to `mtf--evaluate-from-text'.  Return
\(COUNT . SORTED)."
  (let ((count (mtf--evaluate-from-text
                table text sort-text tables line-offset))
        (sorted (mtf--sort-table table)))
    (plist-put table :dirty t)
    (cons count sorted)))

(defun mtf--evaluate-table-by-delimiter
    (delimiter text &optional sort-text line-offset)
  "Evaluate TEXT for the table at DELIMITER and write all changed tables.
SORT-TEXT is as in `mtf--evaluate-table-object'.  LINE-OFFSET is
passed to `mtf--evaluate-table-object'.  Return (COUNT . SORTED)."
  (save-excursion
    (mtf--goto-line delimiter)
    (mtf--enforce-single-sort-marker))
  (let* ((tables (mtf--collect-all-tables))
         (table (mtf--find-table-by-delimiter
                 tables delimiter)))
    (unless table
      (mtf--error
       "Could not find table for formula block"))
    (let ((result (mtf--evaluate-table-object
                   tables table text sort-text line-offset)))
      (mtf--write-dirty-tables tables)
      result)))

(defun mtf--message-evaluated (count sorted)
  "Report evaluation of COUNT cells and whether the table was SORTED."
  (message "Evaluated %d formula cell%s%s"
           count
           (if (= count 1) "" "s")
           (if sorted " and sorted table" "")))

;;; Writing results and alignment

(defun mtf--escape-cell (s)
  "Escape pipes and newlines in cell string S."
  (let* ((s (replace-regexp-in-string "[\r\n]+" " " s))
         (i 0) (len (length s)) out)
    (while (< i len)
      (let ((c (aref s i)))
        (when (and (eq c ?|) (not (mtf--escaped-p s i)))
          (push ?\\ out))
        (push c out))
      (setq i (1+ i)))
    (apply #'string (nreverse out))))

(defvar-local mtf--sort-marker-history nil
  "Alist of (LINE-MARKER . COLUMN) for recently edited sort markers.")

(defun mtf--delimiter-marker-positions ()
  "Return alist of (COLUMN . POSITION) for sort markers on current line.
COLUMN is 1-based.  Return nil if the current line is not a delimiter row."
  (let* ((lb (line-beginning-position))
         (le (line-end-position))
         (line (buffer-substring-no-properties lb le))
         (len (length line))
         (start 0)
         (i 0)
         segments)
    (while (< i len)
      (when (and (eq (aref line i) ?|)
                 (not (mtf--escaped-p line i)))
        (push (cons start i) segments)
        (setq start (1+ i)))
      (setq i (1+ i)))
    (push (cons start len) segments)
    (setq segments (nreverse segments))
    ;; Drop empty outer segments around leading/trailing pipes.
    (when (and segments
               (string-blank-p (substring line (car (car segments))
                                          (cdr (car segments)))))
      (setq segments (cdr segments)))
    (when (and segments
               (string-blank-p (substring line (car (car (last segments)))
                                          (cdr (car (last segments))))))
      (setq segments (butlast segments)))
    (when (and segments
               (cl-every (lambda (seg)
                           (mtf--delimiter-cell
                            (string-trim (substring line (car seg) (cdr seg)))))
                         segments))
      (let ((col 0)
            result)
        (dolist (seg segments)
          (setq col (1+ col))
          (let* ((raw (substring line (car seg) (cdr seg)))
                 (idx (string-match "[v^]" raw)))
            (when (and idx
                       (cdr (mtf--delimiter-cell
                             (string-trim raw))))
              (push (cons col (+ lb (car seg) idx)) result))))
        (nreverse result)))))

(defun mtf--record-sort-column (line-begin col)
  "Remember that COL is the latest sort column on line at LINE-BEGIN."
  (let ((ln (save-excursion
              (goto-char line-begin)
              (line-number-at-pos))))
    (setq mtf--sort-marker-history
          (cons (cons (copy-marker line-begin t) col)
                (cl-remove-if
                 (lambda (entry)
                   (let ((pos (marker-position (car entry))))
                     (or (null pos)
                         (save-excursion
                           (goto-char pos)
                           (= (line-number-at-pos) ln)))))
                 mtf--sort-marker-history)))))

(defun mtf--recorded-sort-column (ln)
  "Return the recorded latest sort column for line number LN."
  (cl-loop for (m . col) in mtf--sort-marker-history
           for pos = (marker-position m)
           when (and pos
                     (save-excursion
                       (goto-char pos)
                       (= (line-number-at-pos) ln)))
           return col))

(defun mtf--delete-sort-markers-except (markers keep-col)
  "Delete sort marker positions in MARKERS except column KEEP-COL."
  (let ((inhibit-modification-hooks t))
    (dolist (m (reverse markers))
      (unless (eql (car m) keep-col)
        (delete-region (cdr m) (1+ (cdr m)))))))

(defun mtf--enforce-single-sort-marker (&optional preferred-col)
  "Keep only one sort marker on current delimiter row.
Prefer PREFERRED-COL, then the most recently edited column, then the
rightmost marked column.  Return the kept column or nil."
  (let ((markers (mtf--delimiter-marker-positions)))
    (when (> (length markers) 1)
      (let* ((cols (mapcar #'car markers))
             (ln (line-number-at-pos))
             (recorded (mtf--recorded-sort-column ln))
             (keep (cond
                    ((and preferred-col (memq preferred-col cols)) preferred-col)
                    ((and recorded (memq recorded cols)) recorded)
                    (t (car (last cols))))))
        (mtf--delete-sort-markers-except markers keep)
        (mtf--record-sort-column
         (line-beginning-position) keep)
        keep))))

(defun mtf--cleanup-sort-markers-on-tab ()
  "Remove extra sort markers from the table at point."
  (let ((cur (mtf--line-string (line-number-at-pos))))
    (when (or (mtf--table-line-p cur)
              (mtf--elisp-fence-open-p cur)
              (mtf--elisp-fence-close-p cur))
      (let ((info (ignore-errors (mtf--find-table-at-point))))
        (when info
          (save-excursion
            (mtf--goto-line (plist-get info :delimiter))
            (mtf--enforce-single-sort-marker)))))))

(defun mtf--after-change (beg end _len)
  "Keep only the latest sort marker when a delimiter row is edited.
BEG and END bound the changed text."
  (let ((edit-point (point)))
    (save-excursion
      (goto-char beg)
      (let* ((first-line (line-number-at-pos beg))
             (last-line (line-number-at-pos (max beg (1- end))))
             (ln first-line))
        (while (<= ln last-line)
          (goto-char (point-min))
          (forward-line (1- ln))
          (let ((line-begin (line-beginning-position)))
            (when (mtf--delimiter-row-p
                   (mtf--line-string ln))
              (let* ((markers (mtf--delimiter-marker-positions))
                     (nearest (car (sort (copy-sequence markers)
                                         (lambda (a b)
                                           (< (abs (- (cdr a) edit-point))
                                              (abs (- (cdr b) edit-point))))))))
                (when nearest
                  (mtf--record-sort-column
                   line-begin (car nearest))
                  (when (> (length markers) 1)
                    (mtf--enforce-single-sort-marker
                     (car nearest)))))))
          (setq ln (1+ ln)))))))

;;; Sorting

(defun mtf--quicksort (items lessp)
  "Return ITEMS sorted with quicksort according to LESSP."
  (if (or (null items) (null (cdr items)))
      items
    (let* ((len (length items))
           (mid (/ len 2))
           (pivot (nth mid items))
           (rest (append (cl-subseq items 0 mid)
                         (cl-subseq items (1+ mid))))
           left right)
      (dolist (item rest)
        (if (funcall lessp item pivot)
            (push item left)
          (push item right)))
      (append (mtf--quicksort (nreverse left) lessp)
              (list pivot)
              (mtf--quicksort (nreverse right) lessp)))))

(defun mtf--default-sort-key (cell)
  "Return default sort key for CELL string.
Numeric cells become numbers; other cells remain strings."
  (let* ((s (string-trim cell))
         (n (and (not (string-empty-p s))
                 (mtf--parse-number s))))
    (if n n s)))

(defun mtf--sort-value (cell function)
  "Return the sort key for CELL using FUNCTION or the default key.
FUNCTION must accept CELL string and return a number."
  (if function
      (let ((v (condition-case err
                   (funcall function cell)
                 (error
                  (mtf--error
                   "Sort function failed for cell %S: %s"
                   cell
                   (if (eq (car err) 'mtf-error)
                       (cadr err)
                     (error-message-string err)))))))
        (unless (numberp v)
          (mtf--error
           "Sort function returned non-number %S for cell %S" v cell))
        v)
    (mtf--default-sort-key cell)))

(defun mtf--sort-spec-value (cell spec)
  "Return sort key for CELL according to sort SPEC."
  (let ((mtf--error-line (nth 2 spec)))
    (mtf--sort-value cell (nth 1 spec))))

(defun mtf--sort-compare-keys (a b)
  "Compare sort keys A and B, returning -1, 0, or 1.
Numbers compare numerically and precede non-numeric values; strings
compare lexicographically."
  (cond
   ((and (numberp a) (numberp b))
    (cond ((< a b) -1) ((> a b) 1) (t 0)))
   ((numberp a) -1)
   ((numberp b) 1)
   (t
    (let ((as (if (stringp a) a (format "%s" a)))
          (bs (if (stringp b) b (format "%s" b))))
      (cond ((string< as bs) -1) ((string> as bs) 1) (t 0))))))

(defun mtf--sort-entry-lessp (a b specs)
  "Return non-nil if sort entry A precedes B according to SPECS.
Entries are (ROW INDEX KEYS); INDEX preserves original order for ties."
  (let ((keys-a (nth 2 a))
        (keys-b (nth 2 b))
        (specs specs)
        result decided)
    (while (and specs (not decided))
      (let* ((spec (cdr (car specs)))
             (cmp (mtf--sort-compare-keys
                   (car keys-a) (car keys-b))))
        (unless (zerop cmp)
          (setq result (if (eq (car spec) 'asc) (< cmp 0) (> cmp 0))
                decided t)))
      (setq specs (cdr specs)
            keys-a (cdr keys-a)
            keys-b (cdr keys-b)))
    (if decided result (< (nth 1 a) (nth 1 b)))))

(defun mtf--sort-table (table)
  "Sort TABLE rows according to its active column sort specification.
Return non-nil if any sorting was performed."
  (let* ((sorts (or (plist-get table :sorts) []))
         (ncols (plist-get table :ncols))
         (cells (plist-get table :cells))
         (nrows (plist-get table :nrows))
         (active (cl-loop for c below ncols
                          for spec = (and (< c (length sorts))
                                          (aref sorts c))
                          when spec collect (cons c spec))))
    (when active
      (let* ((entries
              (cl-loop for i below nrows
                       collect
                       (list i i
                             (mapcar
                              (lambda (colspec)
                                (mtf--sort-spec-value
                                 (aref cells (+ (* i ncols) (car colspec)))
                                 (cdr colspec)))
                              active))))
             (sorted (mtf--quicksort
                      entries
                      (lambda (a b)
                        (mtf--sort-entry-lessp a b active))))
             (new-cells (copy-sequence cells)))
        (cl-loop for i from 0
                 for entry in sorted do
                 (let ((src (car entry)))
                   (dotimes (c ncols)
                     (aset new-cells (+ (* i ncols) c)
                           (aref cells (+ (* src ncols) c))))))
        (plist-put table :cells new-cells)
        t))))

(defun mtf--string-width (s)
  "Return display width of string S."
  (if (fboundp 'markdown--string-width)
      (markdown--string-width s)
    (string-width s)))

(defun mtf--pad-cell (cell width align)
  "Pad CELL to WIDTH according to ALIGN."
  (let* ((w (mtf--string-width cell))
         (pad (max 0 (- width w))))
    (pcase align
      ('r (concat (make-string pad ?\s) cell))
      ('c (let ((left (/ pad 2)))
            (concat (make-string left ?\s) cell
                    (make-string (- pad left) ?\s))))
      (_ (concat cell (make-string pad ?\s))))))

(defun mtf--align-table (table)
  "Return TABLE rows formatted and aligned as pipe-table lines."
  (let* ((cells (plist-get table :cells))
         (nrows (plist-get table :nrows))
         (ncols (plist-get table :ncols))
         (header-cells (plist-get table :header-cells))
         (aligns (plist-get table :aligns))
         (sorts (or (plist-get table :sorts) []))
         (widths (make-vector ncols 1)))
    (when header-cells
      (dotimes (c ncols)
        (let ((w (mtf--string-width
                  (aref header-cells c))))
          (when (> w (aref widths c))
            (aset widths c w)))))
    (dotimes (c ncols)
      (dotimes (r nrows)
        (let ((w (mtf--string-width
                  (aref cells (+ (* r ncols) c)))))
          (when (> w (aref widths c))
            (aset widths c w)))))
    (let ((indent (plist-get (plist-get table :info) :indent))
          (delim-cells nil)
          lines)
      (dotimes (r nrows)
        (let (row-cells)
          (dotimes (c ncols)
            (let* ((align (if (< c (length aligns)) (aref aligns c) 'd))
                   (cell (mtf--pad-cell
                          (aref cells (+ (* r ncols) c))
                          (aref widths c) align)))
              (push (concat " " cell " ") row-cells)))
          (push (concat indent "|"
                        (mapconcat #'identity (nreverse row-cells) "|")
                        "|")
                lines)))
      (dolist (row (plist-get table :exempt-rows))
        (let (row-cells)
          (dotimes (c ncols)
            (let* ((align (if (< c (length aligns)) (aref aligns c) 'd))
                   (cell (mtf--pad-cell
                          (or (nth c row) "")
                          (aref widths c) align)))
              (push (concat " " cell " ") row-cells)))
          (push (concat indent "|"
                        (mapconcat #'identity (nreverse row-cells) "|")
                        "|")
                lines)))
      (setq lines (nreverse lines))
      (dotimes (c ncols)
        (let* ((w (aref widths c))
               (align (if (< c (length aligns)) (aref aligns c) 'd))
               (sort (and (< c (length sorts)) (aref sorts c)))
               (core (pcase align
                       ('l (concat ":" (make-string w ?-) "-"))
                       ('r (concat "-" (make-string w ?-) ":"))
                       ('c (concat ":" (make-string w ?-) ":"))
                       (_ (concat "-" (make-string w ?-) "-")))))
          (when sort
            ;; Replace one dash with the sort marker so the delimiter
            ;; cell keeps the same width as the column's other cells.
            (let* ((marker (if (eq (car sort) 'asc) ?^ ?v))
                   (pos (if (string-suffix-p ":" core)
                            (- (length core) 2)
                          (1- (length core)))))
              (setq core (if (and (>= pos 0) (eq (aref core pos) ?-))
                             (concat (substring core 0 pos)
                                     (string marker)
                                     (substring core (1+ pos)))
                           (concat core (string marker))))))
          (push core delim-cells)))
      (setq delim-cells (nreverse delim-cells))
      (let ((delim-line (concat indent "|"
                                (mapconcat #'identity delim-cells "|")
                                "|")))
        (if (plist-get (plist-get table :info) :headerless)
            (cons delim-line lines)
          (let (header-line-cells)
            (dotimes (c ncols)
              (let* ((align (if (< c (length aligns)) (aref aligns c) 'd))
                     (cell (mtf--pad-cell
                            (aref header-cells c)
                            (aref widths c) align)))
                (push (concat " " cell " ") header-line-cells)))
            (cons (concat indent "|"
                          (mapconcat #'identity
                                     (nreverse header-line-cells) "|")
                          "|")
                  (cons delim-line lines))))))))

(defun mtf--replace-table-lines (info lines)
  "Replace the table described by INFO with LINES."
  (let* ((first (or (plist-get info :header)
                    (plist-get info :delimiter)))
         (body-end (plist-get info :body-end))
         (beg (save-excursion (mtf--goto-line first) (point)))
         (end (save-excursion (mtf--goto-line (1+ body-end)) (point))))
    (goto-char beg)
    (delete-region beg end)
    (insert (mapconcat #'identity lines "\n") "\n")))

(defun mtf--ensure-writable ()
  "Make the current buffer writable if its file is writable."
  (when buffer-read-only
    (if (and buffer-file-name (file-writable-p buffer-file-name))
        (progn
          (read-only-mode -1)
          (message "Disabled read-only mode to update table"))
      (user-error "Buffer is read-only"))))

(defun mtf--markdown-table-align (orig-fun &rest args)
  "Align a Markdown table, preserving table-formulas sort markers.
When the table at point has a sort marker in its delimiter row, use
`mtf--align-table' so the marker is preserved and
does not confuse `markdown-mode'.  Otherwise call ORIG-FUN with ARGS."
  (let* ((info (and (fboundp 'markdown-table-at-point-p)
                    (markdown-table-at-point-p)
                    (ignore-errors
                      (mtf--find-table-at-point))))
         (sorting (and info
                       (mtf--sorting-delimiter-p
                        (mtf--line-string
                         (plist-get info :delimiter))))))
    (if (not sorting)
        (apply orig-fun args)
      (let* ((first (or (plist-get info :header)
                        (plist-get info :delimiter)))
             (line-offset (- (line-number-at-pos) first))
             (column (current-column))
             (_ (save-excursion
                  (mtf--goto-line
                   (plist-get info :delimiter))
                  (mtf--enforce-single-sort-marker)))
             (table (mtf--read-table info)))
        ;; Honor sort markers when aligning as well as when evaluating.
        (condition-case nil
            (progn
              (let ((parsed (mtf--parse-tblfm
                             (plist-get info :formula-lines))))
                (mtf--apply-sort-directives
                 table (plist-get parsed :sort-directives)
                 (plist-get table :ncols)))
              (mtf--sort-table table))
          (mtf-error nil))
        (mtf--replace-table-lines
         info (mtf--align-table table))
        (mtf--goto-line (+ first line-offset))
        (move-to-column column)))))

(defun mtf--eval-region-context (beg end)
  "Return context plist for an elisp block region BEG..END after a table.
Return nil if region is not inside a fenced elisp block directly after a
Markdown table."
  (let* ((beg-line (line-number-at-pos beg))
         (end-line (line-number-at-pos (max beg (1- end))))
         (line beg-line)
         open)
    (while (and (>= line 1) (not open))
      (let ((s (mtf--line-string line)))
        (cond
         ((mtf--elisp-fence-open-p s)
          (setq open line))
         ((mtf--elisp-fence-close-p s)
          (setq line 0))
         (t (setq line (1- line))))))
    (when open
      (let ((j (1- open)))
        (while (and (>= j 1)
                    (string-blank-p (mtf--line-string j)))
          (setq j (1- j)))
        (when (and (>= j 1)
                   (mtf--tblfm-heading-p
                    (mtf--line-string j)))
          (setq j (1- j))
          (while (and (>= j 1)
                      (string-blank-p
                       (mtf--line-string j)))
            (setq j (1- j))))
        (when (and (>= j 1)
                   (mtf--table-line-p
                    (mtf--line-string j)))
          (save-excursion
            (mtf--goto-line j)
            (let* ((info (mtf--find-table-at-point))
                   (block (ignore-errors
                            (mtf--read-elisp-block
                             (1+ (plist-get info :body-end))
                             (mtf--line-count)))))
              (when (and block
                         (<= (plist-get block :open) end-line)
                         (>= (plist-get block :close) beg-line))
                (let ((content-start (save-excursion
                                       (mtf--goto-line
                                        (1+ (plist-get block :open)))
                                       (point)))
                      (content-end (save-excursion
                                     (mtf--goto-line
                                      (plist-get block :close))
                                     (point))))
                  (list :info info
                        :block block
                        :eval-start (max beg content-start)
                        :eval-end (min end content-end)))))))))))

(defun mtf--eval-region-advice (orig-fun beg end &rest args)
  "Evaluate an elisp code block region BEG..END with table references.
When the region is inside a fenced elisp code block after a table,
bind @ reference variables, evaluate the region, write results back,
align, and sort.  Otherwise call ORIG-FUN."
  (let ((context (and (derived-mode-p 'markdown-mode)
                      (mtf--eval-region-context beg end))))
    (if (not context)
        (apply orig-fun beg end args)
      (mtf--save-cursor
       (mtf--ensure-writable)
       (condition-case err
           (save-excursion
             (let* ((info (plist-get context :info))
                    (block (plist-get context :block))
                    (delimiter (plist-get info :delimiter))
                    (block-text (mapconcat #'identity
                                           (plist-get block :lines) "\n"))
                    (region-text (buffer-substring-no-properties
                                  (plist-get context :eval-start)
                                  (plist-get context :eval-end)))
                    (line-offset
                     (save-excursion
                       (goto-char
                        (plist-get context :eval-start))
                       (max 0 (- (line-number-at-pos)
                                 (1+ (plist-get block :open))))))
                    (result (mtf--evaluate-table-by-delimiter
                             delimiter region-text block-text
                             line-offset)))
               (mtf--message-evaluated
                (car result) (cdr result)))
             nil)
         (mtf-error
          (user-error "%s" (cadr err))))))))

;;; Commands

;;;###autoload
(defun mtf-evaluate ()
  "Evaluate elisp formulas for the Markdown table at point."
  (interactive)
  (mtf--save-cursor
   (mtf--ensure-writable)
   (condition-case err
       (save-excursion
         (let* ((info (mtf--find-table-at-point))
                (delimiter (plist-get info :delimiter))
                (text (mapconcat #'identity
                                 (plist-get info :formula-lines) "\n"))
                (result (mtf--evaluate-table-by-delimiter
                         delimiter text)))
           (mtf--message-evaluated
            (car result) (cdr result))))
     (mtf-error
      (user-error "%s" (cadr err))))))

;;;###autoload
(defun mtf-evaluate-buffer ()
  "Evaluate elisp blocks for every Markdown table in the buffer."
  (interactive)
  (mtf--save-cursor
   (condition-case err
       (let* ((tables (mtf--collect-all-tables))
              (selected (cl-remove-if-not
                         #'mtf--table-evaluable-p
                         tables)))
         (if (null selected)
             (user-error
              "No Markdown tables with elisp blocks or sort markers found")
           (mtf--ensure-writable)
           (save-excursion
             (dolist (table selected)
               (let* ((info (plist-get table :info))
                      (text (mapconcat #'identity
                                       (plist-get info :formula-lines) "\n")))
                 (mtf--evaluate-table-object
                  tables table text)))
             (mtf--write-dirty-tables tables))
           (message "Evaluated %d table%s"
                    (length selected)
                    (if (= (length selected) 1) "" "s"))))
     (mtf-error
      (user-error "%s" (cadr err))))))

(declare-function markdown-cycle "markdown-mode")

(defconst mtf--reference-regexp
  "\\_<\\(?:@@@[+-]?[0-9]+\\|@@[A-Za-z0-9_.+-]*\\|@[A-Za-z0-9_.+-]+\\(?:@[A-Za-z0-9_.+-]*\\)\\{0,2\\}\\|@\\)\\_>"
  "Regexp matching @ table references in formula blocks.")

(defface mtf-reference-face
  '((t (:foreground "#7f7f00")))
  "Face for @ table references in formula blocks."
  :group 'markdown-table-formulas)

(defun mtf--index-variable-names ()
  "Return names used as row or column fields in dynamic references."
  (let (names)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward mtf--reference-regexp nil t)
        (let* ((sym (intern (match-string-no-properties 0)))
               (spec (mtf--dynamic-reference-spec sym))
               (len (plist-get spec :length))
               (fields (plist-get spec :fields)))
          (when spec
            (cl-loop for field in fields
                     for i from 0
                     when (and (eq (car field) :name)
                               (not (and (= len 3) (= i 0))))
                     do (push (symbol-name (cdr field)) names)))))
      names)))

(defun mtf--let-binding-spans (names)
  "Return sorted (BEG . END) spans of let bindings in NAMES."
  (let (spans)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "(\\(?:let\\*?\\)\\_>" nil t)
        (save-excursion
          (goto-char (match-end 0))
          (while (progn (skip-chars-forward " \t\n") (forward-comment 1)))
          (when (eq (char-after) ?\()
            (forward-char 1)
            (let (done)
              (while (not done)
                (while (progn (skip-chars-forward " \t\n") (forward-comment 1)))
                (cond
                 ((or (eobp) (eq (char-after) ?\)))
                  (setq done t))
                 (t
                  (let ((start (point)))
                    (forward-sexp 1)
                    (let ((end (point)))
                      (when (eq (char-after start) ?\()
                        (save-excursion
                          (goto-char (1+ start))
                          (while (progn (skip-chars-forward " \t\n")
                                        (forward-comment 1)))
                          (setq start (point))
                          (unless (memq (char-after) '(?\( ?\)))
                            (forward-sexp 1)
                            (setq end (point)))))
                      (when (member (buffer-substring-no-properties start end)
                                    names)
                        (push (cons start end) spans))))))))))))
    (sort spans (lambda (a b) (< (car a) (car b))))))

(defun mtf--font-lock-let-index-vars (limit)
  "Match let-bound variables used as dynamic row/column indices.
LIMIT is the font-lock region end."
  (let* ((names (mtf--index-variable-names))
         (spans (and names
                     (mtf--let-binding-spans names)))
         (span (cl-find-if (lambda (s)
                             (and (>= (car s) (point))
                                  (< (car s) limit)))
                           spans)))
    (when span
      (goto-char (cdr span))
      (set-match-data (list (car span) (cdr span)))
      t)))

(define-derived-mode mtf-emacs-lisp-mode emacs-lisp-mode
  "Emacs Lisp mode for table formulas.
Adds `sett' highlighting equivalent to `setq', colors @ references,
and highlights let variables used as row or column indices."
  (font-lock-add-keywords
   nil `(("\\_<sett\\_>" . font-lock-keyword-face)
         (,mtf--reference-regexp
          . 'mtf-reference-face)
         (mtf--font-lock-let-index-vars
          . 'mtf-reference-face))))

(defvar-local mtf--saved-native-fontify 'unset
  "Saved value of `markdown-fontify-code-blocks-natively' for this buffer.")

(defvar-local mtf--saved-lang-modes 'unset
  "Saved value of `markdown-code-lang-modes' for this buffer.")

(defvar-local mtf--hidden-overlays nil
  "Overlays collapsing formula blocks after tables in this buffer.")

(defun mtf--block-bounds (info)
  "Return (BEG . END) buffer bounds for the formula block in INFO."
  (when-let ((open (plist-get info :formula-open))
             (close (plist-get info :formula-close)))
    (save-excursion
      (mtf--goto-line open)
      (let ((beg (line-beginning-position)))
        (mtf--goto-line close)
        (cons beg (min (point-max) (1+ (line-end-position))))))))

(defun mtf--make-hidden-overlay (beg end)
  "Create an overlay collapsing BEG..END to an ellipsis."
  (let ((ov (make-overlay beg end nil t)))
    (overlay-put ov 'mtf-block t)
    (overlay-put ov 'display
                 (propertize "..." 'face 'shadow
                             'help-echo "TAB to expand/collapse"))
    (overlay-put ov 'evaporate t)
    ov))

(defun mtf--table-hidden-overlay (bounds)
  "Return the collapse overlay matching BOUNDS, or nil."
  (cl-find-if (lambda (ov)
                (and (overlay-buffer ov)
                     (= (overlay-start ov) (car bounds))
                     (= (overlay-end ov) (cdr bounds))))
              mtf--hidden-overlays))

(defun mtf--toggle-table-block ()
  "Collapse or expand the formula block under the TBLFM heading at point.
Return non-nil if a block was toggled."
  (let* ((ln (line-number-at-pos))
         (info (condition-case nil
                   (mtf--find-table-at-point)
                 (mtf-error nil)))
         (bounds (and info (mtf--block-bounds info))))
    (when (and info bounds
               (eq ln (plist-get info :formula-heading)))
      (let ((ov (mtf--table-hidden-overlay bounds)))
        (if ov
            (progn
              (delete-overlay ov)
              (setq mtf--hidden-overlays
                    (delq ov mtf--hidden-overlays)))
          (push (mtf--make-hidden-overlay
                 (car bounds) (cdr bounds))
                mtf--hidden-overlays))
        t))))

(defun mtf--delete-hidden-overlays ()
  "Delete formula-block collapse overlays in this buffer."
  (dolist (ov mtf--hidden-overlays)
    (delete-overlay ov))
  (setq mtf--hidden-overlays nil))

(defun mtf--hide-table-blocks ()
  "Collapse fenced elisp blocks belonging to tables in this buffer."
  (mtf--delete-hidden-overlays)
  (condition-case nil
      (dolist (table (mtf--collect-all-tables))
        (let ((bounds (mtf--block-bounds
                       (plist-get table :info))))
          (when bounds
            (push (mtf--make-hidden-overlay
                   (car bounds) (cdr bounds))
                  mtf--hidden-overlays))))
    (error nil)))

(defun mtf--font-lock-refresh ()
  "Refresh font-lock in the current buffer."
  (when font-lock-mode
    (when (fboundp 'font-lock-flush)
      (font-lock-flush))
    (font-lock-ensure)))

;;;###autoload
(defun mtf-toggle ()
  "Collapse/expand the TBLFM block at point, else cycle Markdown.
Also remove extra sort markers from the table at point."
  (interactive)
  (mtf--save-cursor
   (mtf--cleanup-sort-markers-on-tab)
   (unless (mtf--toggle-table-block)
     (call-interactively (if (fboundp 'markdown-cycle)
                             #'markdown-cycle
                           #'indent-for-tab-command)))))

(defvar mtf-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "TAB") #'mtf-toggle)
    (define-key map (kbd "C-c C-c") #'mtf-evaluate)
    (define-key map (kbd "C-S-c C-S-c") #'mtf-evaluate-buffer)
    map)
  "Keymap for `mtf-mode'.")

;;;###autoload
(define-minor-mode mtf-mode
  "Minor mode for evaluating Elisp formulas in Markdown pipe tables.
Put an Elisp fenced code block under `#### TBLFM' after a table and use
`C-c C-c' to evaluate it, or run `eval-region' inside the code block.
Formula blocks are folded in this mode; `TAB' toggles them.
\\{mtf-mode-map}"
  :lighter " MTF"
  :keymap mtf-mode-map
  (if mtf-mode
      (progn
        (when (fboundp 'markdown-table-align)
          (unless (advice-member-p #'mtf--markdown-table-align
                                   'markdown-table-align)
            (advice-add 'markdown-table-align :around
                        #'mtf--markdown-table-align)))
        (unless (advice-member-p #'mtf--eval-region-advice
                                 'eval-region)
          (advice-add 'eval-region :around
                      #'mtf--eval-region-advice))
        (add-hook 'after-change-functions
                  #'mtf--after-change nil t)
        (when (eq mtf--saved-native-fontify 'unset)
          (setq-local mtf--saved-native-fontify
                      markdown-fontify-code-blocks-natively))
        (setq-local markdown-fontify-code-blocks-natively t)
        (when (eq mtf--saved-lang-modes 'unset)
          (setq-local mtf--saved-lang-modes
                      markdown-code-lang-modes))
        (setq-local markdown-code-lang-modes
                    (cons '("elisp" . mtf-emacs-lisp-mode)
                          (cl-remove "elisp" markdown-code-lang-modes
                                     :key #'car :test #'equal)))
        (mtf--font-lock-refresh)
        (mtf--hide-table-blocks))
    (when (advice-member-p #'mtf--eval-region-advice
                           'eval-region)
      (advice-remove 'eval-region
                     #'mtf--eval-region-advice))
    (remove-hook 'after-change-functions
                 #'mtf--after-change t)
    (unless (eq mtf--saved-native-fontify 'unset)
      (setq-local markdown-fontify-code-blocks-natively
                  mtf--saved-native-fontify)
      (setq-local mtf--saved-native-fontify 'unset))
    (unless (eq mtf--saved-lang-modes 'unset)
      (setq-local markdown-code-lang-modes
                  mtf--saved-lang-modes)
      (setq-local mtf--saved-lang-modes 'unset))
    (mtf--delete-hidden-overlays)
    (mtf--font-lock-refresh)))

(provide 'markdown-table-formulas)
;;; markdown-table-formulas.el ends here
