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
;; without converting them to Org tables.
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
;;   @6              current row, column 6 (requires a row context)
;;   @2@6            body row 2, column 6 of the current table
;;   @2@             entire body row 2
;;   @@6             entire column 6 of the current table
;;   @@              entire current table body matrix
;;   @Ledger@2@6     row 2, column 6 of the table under heading Ledger
;;   @Ledger@@       entire body matrix of the Ledger table
;;   @@@6            column 6 of all tables, flattened in document order
;;
;; References may be dynamic: `@row@col' and `@row@3' evaluate symbols
;; row/col as indices, and signed integers are offsets relative to the
;; `sett' target cell, so `(sett @2@3 @-1@+1)' assigns the value of
;; @1@4.  If a table has the same name as the first field, the named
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
;; table with `markdown-table-formulas-evaluate' or evaluate its code
;; block with standard `eval-region'; both update the table.
;;
;; Sorting: put `^' (ascending) or `v' (descending) in a delimiter cell
;; to sort rows by that column, and define a one-argument function with
;; `(deftsort TARGET (cell) ...)'.  `deftsort @@1' sorts rows by
;; column 1; `deftsort @2@' sorts columns by body row 2.  Partial
;; sorts use `deftsort @@COL@ROW' and `deftsort @ROW@@COL'.
;; Row numbers in sort names refer to body rows, excluding the header.
;; The function receives the raw cell string and must return a number.
;; Sorting uses quicksort, keeps the header and delimiter rows fixed,
;; and preserves original order for ties.  Example:
;;
;;   #### TBLFM
;;   ```elisp
;;   (deftsort @@1 (cell)
;;     (let ((v (sscan "%d/%d/%d" cell)))
;;       (+ (nth 0 v) (* 31 (nth 1 v)) (* 12 31 (nth 2 v)))))
;;   ```
;;
;; `sscan' supports C-style %d, %i, %u, %f, %e, %g, %s, %c, and %% and
;; can also be called directly as `(sscan FORMAT STRING)'.
;;
;; Commands:
;;   M-x markdown-table-formulas-evaluate
;;   M-x markdown-table-formulas-evaluate-buffer
;;   M-x markdown-table-formulas-toggle
;;   M-x markdown-table-formulas-mode
;;
;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar markdown-fontify-code-blocks-natively)
(defvar markdown-table-formulas-mode)
(defvar markdown-code-lang-modes)

(defgroup markdown-table-formulas nil
  "Formulas in Markdown pipe tables."
  :group 'markdown)

(defcustom markdown-table-formulas-number-format "%.10g"
  "Format string used for numeric formula results."
  :type 'string)

(define-error 'markdown-table-formulas-error "Markdown table formula error")

(defvar markdown-table-formulas--current-row nil
  "Current body row for `@N' references, or nil when there is no row context.
This is intended to be bound dynamically by a future row-context construct.")

(defvar markdown-table-formulas--base-cell nil
  "Base cell (ROW . COL) for relative dynamic references, or nil.")

(defun markdown-table-formulas--error (fmt &rest args)
  "Signal a `markdown-table-formulas-error' using FMT and ARGS."
  (signal 'markdown-table-formulas-error (list (apply #'format fmt args))))

(defun markdown-table-formulas--line-string (n)
  "Return line N (1-based) of the current buffer without its newline."
  (save-excursion
    (goto-char (point-min))
    (forward-line (1- n))
    (buffer-substring-no-properties (line-beginning-position)
                                    (line-end-position))))

(defun markdown-table-formulas--line-count ()
  "Return the number of lines in the current buffer."
  (save-excursion
    (goto-char (point-max))
    (line-number-at-pos)))

(defun markdown-table-formulas--goto-line (n)
  "Move point to the beginning of line N."
  (goto-char (point-min))
  (forward-line (1- n)))

(defun markdown-table-formulas--escaped-p (s i)
  "Return non-nil if character at index I in S is backslash-escaped."
  (let ((n 0) (j (1- i)))
    (while (and (>= j 0) (eq (aref s j) ?\\))
      (setq n (1+ n) j (1- j)))
    (cl-oddp n)))

(defun markdown-table-formulas--split-row (line)
  "Split a Markdown pipe-table row LINE into trimmed cell strings."
  (let* ((s (string-trim line))
         (len (length s)))
    (when (and (> len 0) (eq (aref s 0) ?|))
      (setq s (substring s 1) len (length s)))
    (when (and (> len 0) (eq (aref s (1- len)) ?|)
               (not (markdown-table-formulas--escaped-p s (1- len))))
      (setq s (substring s 0 (1- len)) len (length s)))
    (let ((i 0) (start 0) cells)
      (while (< i len)
        (when (and (eq (aref s i) ?|) (not (markdown-table-formulas--escaped-p s i)))
          (push (string-trim (substring s start i)) cells)
          (setq start (1+ i)))
        (setq i (1+ i)))
      (push (string-trim (substring s start)) cells)
      (nreverse cells))))

(defun markdown-table-formulas--delimiter-cell (cell)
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

(defun markdown-table-formulas--delimiter-row-p (line)
  "Return non-nil if LINE is a Markdown table delimiter row."
  (let ((cells (markdown-table-formulas--split-row line)))
    (and cells
         (cl-every #'markdown-table-formulas--delimiter-cell cells))))

(defun markdown-table-formulas--sorting-delimiter-p (line)
  "Return non-nil if delimiter row LINE has a sort marker."
  (let ((cells (markdown-table-formulas--split-row line)))
    (and cells
         (cl-some (lambda (c)
                    (cdr (markdown-table-formulas--delimiter-cell c)))
                  cells))))

(defun markdown-table-formulas--table-line-p (line)
  "Return non-nil if LINE looks like a pipe-table line."
  (and (not (string-blank-p line))
       (string-match-p "|" line)
       (not (string-match-p "\\`[ \t]*<!--" line))))

(defun markdown-table-formulas--elisp-fence-open-p (line)
  "Return non-nil if LINE opens a fenced elisp code block."
  (string-match-p
   "\\`[ \t]*```+[ \t]*\\(?:elisp\\|emacs-lisp\\|lisp\\)[ \t]*\\'" line))

(defun markdown-table-formulas--tblfm-heading-p (line)
  "Return non-nil if LINE is an ATX `TBLFM' heading."
  (string-match-p
   "\\`[ \t]*#\\{1,6\\}[ \t]+TBLFM[ \t]*#*[ \t]*\\'" line))

(defun markdown-table-formulas--elisp-fence-close-p (line)
  "Return non-nil if LINE closes a fenced code block."
  (string-match-p "\\`[ \t]*```+[ \t]*\\'" line))

(defun markdown-table-formulas--read-elisp-block (start n)
  "Read an elisp fenced code block after line START, up to line N.
Skip blank lines before the opening fence.  Return a plist with
`:open', `:close', `:lines', and `:next', or nil if no fence starts
after the table.  Signal an error if the fence is unterminated."
  (let ((line start)
        (heading nil))
    (while (and (<= line n)
                (string-blank-p (markdown-table-formulas--line-string line)))
      (setq line (1+ line)))
    (when (and (<= line n)
               (markdown-table-formulas--tblfm-heading-p
                (markdown-table-formulas--line-string line)))
      (setq heading line
            line (1+ line))
      (while (and (<= line n)
                  (string-blank-p (markdown-table-formulas--line-string line)))
        (setq line (1+ line))))
    (when (and (<= line n)
               (markdown-table-formulas--elisp-fence-open-p
                (markdown-table-formulas--line-string line)))
      (let ((open line)
            (lines nil)
            (closed nil))
        (setq line (1+ line))
        (while (and (<= line n) (not closed))
          (let ((s (markdown-table-formulas--line-string line)))
            (if (markdown-table-formulas--elisp-fence-close-p s)
                (setq closed t)
              (push s lines)))
          (setq line (1+ line)))
        (unless closed
          (markdown-table-formulas--error "Unterminated elisp code block"))
        (list :open open
              :close (1- line)
              :heading heading
              :lines (nreverse lines)
              :next line)))))

(defun markdown-table-formulas--alignments (delimiter-cells)
  "Return column alignments parsed from DELIMITER-CELLS."
  (mapcar (lambda (c)
            (car (markdown-table-formulas--delimiter-cell c)))
          delimiter-cells))

(defun markdown-table-formulas--sort-specs (delimiter-cells)
  "Return vector of sort specs parsed from DELIMITER-CELLS.
Only the last marked column is kept: marking another column replaces
the previous sort column."
  (let* ((specs (vconcat
                 (mapcar (lambda (c)
                           (cdr (markdown-table-formulas--delimiter-cell c)))
                         delimiter-cells)))
         (last nil))
    (cl-loop for i below (length specs)
             when (aref specs i) do (setq last i))
    (when last
      (cl-loop for i below (length specs)
               unless (= i last) do (aset specs i nil)))
    specs))

(defun markdown-table-formulas--table-info (top delim bottom)
  "Return the table info for table delimited by TOP..BOTTOM and DELIM."
  (let* ((headerless (= top delim))
         (header (unless headerless (1- delim)))
         (n (markdown-table-formulas--line-count))
         (block (condition-case nil
                    (markdown-table-formulas--read-elisp-block
                     (1+ bottom) n)
                  (error nil)))
         (name (markdown-table-formulas--table-name-above top))
         (indent (save-excursion
                   (markdown-table-formulas--goto-line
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

(defun markdown-table-formulas--table-evaluable-p (table)
  "Return non-nil if TABLE has a formula block or sort marker."
  (let* ((info (plist-get table :info))
         (lines (plist-get info :formula-lines))
         (delim (plist-get info :delimiter)))
    (or (cl-some (lambda (s)
                   (not (string-blank-p s)))
                 lines)
        (and delim
             (markdown-table-formulas--sorting-delimiter-p
              (markdown-table-formulas--line-string delim))))))

(defun markdown-table-formulas--table-range-p (info line)
  "Return non-nil if LINE is in the table described by INFO."
  (let ((start (or (plist-get info :header)
                   (plist-get info :delimiter)))
        (end (plist-get info :body-end)))
    (and start end (<= start line end))))

(defun markdown-table-formulas--find-table-at-point ()
  "Find the Markdown table at point and its following elisp code block.
Return the table info plist."
  (let* ((tables (markdown-table-formulas--collect-all-tables))
         (ln (line-number-at-pos))
         (inside (cl-find-if (lambda (table)
                               (markdown-table-formulas--table-range-p
                                (plist-get table :info) ln))
                             tables)))
    (when (and inside
               (not (markdown-table-formulas--table-evaluable-p inside)))
      (markdown-table-formulas--error
       "No elisp code block after table"))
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
                           #'markdown-table-formulas--table-evaluable-p tables)
                          :initial-value nil))))
      (unless table
        (markdown-table-formulas--error "No table at point"))
      (plist-get table :info))))

(defun markdown-table-formulas--heading-name (line)
  "Return the text of ATX heading LINE, or nil."
  (when (string-match "\\`[ \t]*#+[ \t]+\\(.*?\\)[ \t]*#*[ \t]*\\'" line)
    (let ((name (string-trim (match-string 1 line))))
      (unless (string-empty-p name) name))))

(defun markdown-table-formulas--table-name-above (top-line)
  "Return the nearest non-TBLFM heading name above TOP-LINE, or nil."
  (let ((i (1- top-line)) name)
    (while (and (>= i 1) (not name))
      (setq name (markdown-table-formulas--heading-name
                  (markdown-table-formulas--line-string i)))
      (when (equal name "TBLFM")
        (setq name nil))
      (setq i (1- i)))
    name))

(defun markdown-table-formulas--read-table (info)
  "Read the table described by INFO into a plist.
The header is stored separately in :header-cells.  The table body is
stored as a flat row-major vector in :cells and treated as a 2D matrix
excluding the header."
  (let* ((header-line (plist-get info :header))
         (header-cells (and header-line
                            (markdown-table-formulas--split-row
                             (markdown-table-formulas--line-string
                              header-line))))
         (delim (markdown-table-formulas--split-row
                 (markdown-table-formulas--line-string
                  (plist-get info :delimiter))))
         (aligns (vconcat (markdown-table-formulas--alignments delim)))
         (sorts (markdown-table-formulas--sort-specs delim))
         (body (cl-loop for ln from (plist-get info :body-start)
                        to (plist-get info :body-end)
                        collect (markdown-table-formulas--split-row
                                 (markdown-table-formulas--line-string ln))))
         (all (if header-cells (cons header-cells body) body))
         (ncols (apply #'max 1 (mapcar #'length (cons delim all))))
         (pad (lambda (row)
                (append row (make-list (- ncols (length row)) ""))))
         (header-vector (and header-cells
                             (vconcat (funcall pad header-cells))))
         (body-rows (mapcar pad body))
         (cells (vconcat (apply #'append body-rows)))
         (aligns (vconcat (append aligns (make-list (- ncols (length aligns)) 'd))))
         (sorts (vconcat (append sorts (make-list (- ncols (length sorts)) nil)))))
    (list :header-cells header-vector
          :cells cells
          :nrows (length body-rows)
          :ncols ncols
          :aligns aligns
          :sorts sorts
          :name (plist-get info :name)
          :dirty nil
          :info info)))

(defun markdown-table-formulas--table-cell (table r c)
  "Return the raw cell string at body row R, column C in TABLE."
  (let ((nrows (plist-get table :nrows))
        (ncols (plist-get table :ncols)))
    (unless (and (>= r 1) (<= r nrows)
                 (>= c 1) (<= c ncols))
      (markdown-table-formulas--error
       "Cell reference out of range: row %d, column %d" r c))
    (aref (plist-get table :cells)
          (+ (* (1- r) ncols) (1- c)))))

(defun markdown-table-formulas--set-table-cell (table r c value)
  "Set body row R, column C of TABLE to VALUE."
  (let ((ncols (plist-get table :ncols)))
    (aset (plist-get table :cells)
          (+ (* (1- r) ncols) (1- c))
          value)))

;;; Elisp formula engine

(defun markdown-table-formulas--parse-number (s)
  "Parse string S as a number, or return nil."
  (let ((trimmed (string-trim s)))
    (when (and (not (string-empty-p trimmed))
               (string-match-p
                "\\`[+-]?\\(?:[0-9][0-9,]*\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][+-]?[0-9]+\\)?\\'"
                trimmed))
      (string-to-number (replace-regexp-in-string "," "" trimmed)))))

(defun markdown-table-formulas--format-number (x)
  "Format number X using the configured number format."
  (let ((s (format markdown-table-formulas-number-format x)))
    (if (equal s "-0") "0" s)))

(defun markdown-table-formulas--to-string (v)
  "Coerce value V to a display string."
  (cond ((null v) "")
        ((numberp v) (markdown-table-formulas--format-number v))
        ((stringp v) v)
        ((eq v t) "t")
        (t (format "%s" v))))

(defun markdown-table-formulas--raw-to-value (s)
  "Convert raw cell string S to a number or string."
  (let ((raw (replace-regexp-in-string (regexp-quote "\\|") "|" s)))
    (cond ((string-empty-p (string-trim raw)) 0)
          ((markdown-table-formulas--parse-number raw))
          (t raw))))

(defun markdown-table-formulas--table-cell-value (table r c)
  "Return the value at body row R, column C of TABLE."
  (markdown-table-formulas--raw-to-value
   (markdown-table-formulas--table-cell table r c)))

(defun markdown-table-formulas--row-values (table row)
  "Return a vector of values in body ROW of TABLE."
  (let ((ncols (plist-get table :ncols)))
    (vconcat
     (cl-loop for col from 1 to ncols
              collect (markdown-table-formulas--table-cell-value
                       table row col)))))

(defun markdown-table-formulas--column-values (table col)
  "Return a vector of values in body COLUMN COL of TABLE."
  (let ((nrows (plist-get table :nrows)))
    (vconcat
     (cl-loop for row from 1 to nrows
              collect (markdown-table-formulas--table-cell-value
                       table row col)))))

(defun markdown-table-formulas--collect-all-tables ()
  "Read every Markdown pipe table in the current buffer.
Return table plists in document order, each with :name, :info, and
:dirty fields."
  (let ((n (markdown-table-formulas--line-count))
        (i 1)
        tables)
    (while (<= i n)
      (if (markdown-table-formulas--delimiter-row-p
           (markdown-table-formulas--line-string i))
          (let ((delim i))
            (let ((top i)
                  (bottom i))
              (while (and (> top 1)
                          (markdown-table-formulas--table-line-p
                           (markdown-table-formulas--line-string (1- top))))
                (setq top (1- top)))
              (while (and (< bottom n)
                          (markdown-table-formulas--table-line-p
                           (markdown-table-formulas--line-string (1+ bottom))))
                (setq bottom (1+ bottom)))
              (let* ((info (markdown-table-formulas--table-info
                            top delim bottom))
                     (table (markdown-table-formulas--read-table info)))
                (plist-put table :name (plist-get info :name))
                (plist-put table :dirty nil)
                (push table tables))
              (setq i (1+ bottom))))
        (setq i (1+ i))))
    (nreverse tables)))

(defun markdown-table-formulas--write-dirty-tables (tables)
  "Align and write back all dirty tables in TABLES."
  (let ((dirty (cl-remove-if-not (lambda (tbl) (plist-get tbl :dirty))
                                 tables)))
    (dolist (table (sort dirty
                         (lambda (a b)
                           (> (plist-get (plist-get a :info) :delimiter)
                              (plist-get (plist-get b :info) :delimiter)))))
      (markdown-table-formulas--replace-table-lines
       (plist-get table :info)
       (markdown-table-formulas--align-table table))
      (plist-put table :dirty nil))))

(defun markdown-table-formulas--matrix-values (table)
  "Return the body of TABLE as a flat row-major vector of values."
  (vconcat (mapcar #'markdown-table-formulas--raw-to-value
                   (plist-get table :cells))))

(defun markdown-table-formulas--reference-integer-p (string)
  "Return non-nil if STRING is a nonnegative decimal integer."
  (and (stringp string)
       (string-match-p "\\`[0-9]+\\'" string)))

(defun markdown-table-formulas--reference-index (string)
  "Return STRING as a positive integer, or nil."
  (when (markdown-table-formulas--reference-integer-p string)
    (let ((n (string-to-number string)))
      (when (>= n 1) n))))

(defun markdown-table-formulas--parse-reference (sym)
  "Parse SYM as an @-style table reference.
Return a plist describing the reference, or nil if SYM is not a table
reference.  The optional table and row parts follow the notation
`[@table][@row]@column'.  A bare `@column' refers to the current row;
`@@column' is the current table's whole column; `@@@column' is the
column across all tables; `@row@column' is an explicit body cell; and
`@table@@' is a named table's full body matrix."
  (when (and (symbolp sym)
             (let ((name (symbol-name sym)))
               (and (>= (length name) 2)
                    (eq (aref name 0) ?@))))
    (let* ((body (substring (symbol-name sym) 1))
           (parts (split-string body "@"))
           (len (length parts)))
      (pcase len
        (1
         (let ((col (markdown-table-formulas--reference-index (nth 0 parts))))
           (when col
             (list :table nil :all-tables nil
                   :row 'current :col col :shape 'cell))))
        (2
         (let ((a (nth 0 parts))
               (b (nth 1 parts)))
           (cond
            ((or (string-empty-p a)
                 (markdown-table-formulas--reference-integer-p a))
             (let ((row (unless (string-empty-p a)
                          (markdown-table-formulas--reference-index a)))
                   (col (unless (string-empty-p b)
                          (markdown-table-formulas--reference-index b))))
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
                       (markdown-table-formulas--reference-index cstr)))
                (row (cond
                      ((string-empty-p rstr) nil)
                      ((markdown-table-formulas--reference-integer-p rstr)
                       (markdown-table-formulas--reference-index rstr))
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

(defun markdown-table-formulas--dynamic-reference-spec (sym)
  "Return a normalized spec for dynamic reference SYM, or nil.
SYM must begin with @ and not be a static reference.  Fields may be
empty, absolute integers, signed relative integers, or names whose
values are evaluated while the surrounding expression is evaluated."
  (when (and (symbolp sym)
             (let ((name (symbol-name sym)))
               (and (>= (length name) 2)
                    (eq (aref name 0) ?@)))
             (not (markdown-table-formulas--parse-reference sym)))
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
             ((string-match-p "\\`[0-9]+\\'" part)
              (push (cons :abs (string-to-number part)) fields))
             ((string-match-p "\\`[+-][0-9]+\\'" part)
              (push (cons :rel (string-to-number part)) fields))
             ((string-match "\\`[A-Za-z_.][A-Za-z0-9_.-]*\\'" part)
              (push (cons :name (intern part)) fields))
             (t (setq ok nil))))
          (when ok
            (list :length len :fields (nreverse fields))))))))

(defun markdown-table-formulas--table-name-exists-p (ctx name)
  "Return non-nil if context CTX has a table NAME."
  (cl-some (lambda (table)
             (equal name (plist-get table :name)))
           (plist-get ctx :tables)))

(defun markdown-table-formulas--field-point (field kind ctx)
  "Resolve dynamic FIELD for KIND in context CTX.
KIND is `row', `col' or `table'.  Relative fields use
`markdown-table-formulas--base-cell'."
  (pcase kind
    ('table
     (pcase (car field)
       (:empty nil)
       (:abs nil)
       (:rel
        (markdown-table-formulas--error
         "Table field may not be a relative offset"))
       (:name
        (markdown-table-formulas--error
         "Table name must be a literal table heading"))
       (:table
        (let ((sym (cdr field)))
          (if (markdown-table-formulas--table-name-exists-p
               ctx (symbol-name sym))
              (symbol-name sym)
            (markdown-table-formulas--error
             "Unknown table reference: @%s" sym))))
       (_ (markdown-table-formulas--error
           "Unknown dynamic reference field: %S" field))))
    (_
     (pcase (car field)
       (:empty nil)
       (:abs (cdr field))
       (:rel
        (let* ((base markdown-table-formulas--base-cell)
               (origin (if (eq kind 'row)
                           (and base (car base))
                         (and base (cdr base)))))
          (unless origin
            (markdown-table-formulas--error
             "Relative reference needs a single-cell base"))
          (+ origin (cdr field))))
       (:name
        (let ((value (cdr field)))
          (unless (integerp value)
            (markdown-table-formulas--error
             "Reference field must evaluate to an integer"))
          value))
       (:table
        (markdown-table-formulas--error
         "Table name field may not be used as a row or column index"))
       (_ (markdown-table-formulas--error
           "Unknown dynamic reference field: %S" field))))))

(defun markdown-table-formulas--check-index (value what)
  "Return VALUE if it is a positive integer, else signal an error."
  (if (and (integerp value) (>= value 1))
      value
    (markdown-table-formulas--error
     "%s index must be a positive integer, got %S" what value)))

(defun markdown-table-formulas--dynamic-reference (ctx spec)
  "Resolve dynamic reference SPEC in evaluation context CTX."
  (let* ((len (plist-get spec :length))
         (fields (plist-get spec :fields)))
    (pcase len
      (1
       (let ((col (markdown-table-formulas--field-point
                   (nth 0 fields) 'col ctx)))
         (list :table nil :all-tables nil
               :row 'current
               :col (markdown-table-formulas--check-index col "Column")
               :shape 'cell)))
      (2
       (let* ((a (nth 0 fields))
              (b (nth 1 fields)))
         (if (eq (car a) :table)
             ;; Named table + column: omitted row means current row.
             (let ((table (markdown-table-formulas--field-point
                           a 'table ctx))
                   (col (markdown-table-formulas--field-point
                         b 'col ctx)))
               (list :table table :all-tables nil
                     :row 'current
                     :col (markdown-table-formulas--check-index col "Column")
                     :shape 'cell))
           (let ((row (markdown-table-formulas--field-point a 'row ctx))
                 (col (markdown-table-formulas--field-point b 'col ctx)))
             (cond
              ((and (null row) (null col))
               (list :table nil :all-tables nil
                     :row nil :col nil :shape 'matrix))
              ((null col)
               (list :table nil :all-tables nil
                     :row (markdown-table-formulas--check-index row "Row")
                     :col nil :shape 'row))
              ((null row)
               (list :table nil :all-tables nil
                     :row nil
                     :col (markdown-table-formulas--check-index col "Column")
                     :shape 'column))
              (t
               (list :table nil :all-tables nil
                     :row (markdown-table-formulas--check-index row "Row")
                     :col (markdown-table-formulas--check-index col "Column")
                     :shape 'cell)))))))
      (3
       (let* ((table (markdown-table-formulas--field-point
                      (nth 0 fields) 'table ctx)))
         (if (null table)
             ;; Leading empty table field: all tables in the buffer.
             (let ((row (markdown-table-formulas--field-point
                         (nth 1 fields) 'row ctx))
                   (col (markdown-table-formulas--field-point
                         (nth 2 fields) 'col ctx)))
               (unless (and (null row) col)
                 (markdown-table-formulas--error
                  "All-tables reference must be a column plane"))
               (list :table nil :all-tables t
                     :row nil
                     :col (markdown-table-formulas--check-index col "Column")
                     :shape 'plane-column))
           (let* ((row (markdown-table-formulas--field-point
                        (nth 1 fields) 'row ctx))
                  (col (markdown-table-formulas--field-point
                        (nth 2 fields) 'col ctx)))
             (cond
              ((and (null row) (null col))
               (list :table table :all-tables nil
                     :row nil :col nil :shape 'matrix))
              ((null col)
               (list :table table :all-tables nil
                     :row (markdown-table-formulas--check-index row "Row")
                     :col nil :shape 'row))
              ((null row)
               (list :table table :all-tables nil
                     :row nil
                     :col (markdown-table-formulas--check-index col "Column")
                     :shape 'column))
              (t
               (list :table table :all-tables nil
                     :row (markdown-table-formulas--check-index row "Row")
                     :col (markdown-table-formulas--check-index col "Column")
                     :shape 'cell))))))))))

(defun markdown-table-formulas--base-from-reference (ref)
  "Return (ROW . COL) base for REF, or nil when REF is not a cell."
  (pcase (plist-get ref :shape)
    ('cell
     (let ((row (plist-get ref :row))
           (col (plist-get ref :col)))
       (and (integerp row) (integerp col) (cons row col))))
    (_ nil)))

(defun markdown-table-formulas--transform-dynamic-reference-value
    (ctxvar spec)
  "Return code resolving dynamic reference SPEC to a value."
  (list 'markdown-table-formulas--resolve-reference
        ctxvar
        (markdown-table-formulas--transform-dynamic-reference ctxvar spec)))

(defun markdown-table-formulas--transform-dynamic-reference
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
                     (:rel `(cons :rel ,(cdr field)))
                     (:name
                      (cond
                       ((and (= len 3) (= i 0))
                        `(cons :table ',(cdr field)))
                       ((and (= len 2) (= i 0)
                             (eq (car (nth 1 fields)) :abs))
                        `(if (markdown-table-formulas--table-name-exists-p
                              ,ctxvar ,(symbol-name (cdr field)))
                             (cons :table ',(cdr field))
                           (cons :name ,(cdr field))))
                       (t
                        `(cons :name ,(cdr field)))))
                     (_ (error "Invalid dynamic reference field: %S" field))))))
    (list 'markdown-table-formulas--dynamic-reference
          ctxvar
          (list 'list
                :length
                len
                :fields
                (cons 'list field-code)))))

(defun markdown-table-formulas--find-table-by-name (tables name)
  "Return the table in TABLES named NAME, or signal an error."
  (let ((found (cl-find name tables
                        :key (lambda (tbl) (plist-get tbl :name))
                        :test #'equal)))
    (unless found
      (markdown-table-formulas--error "Unknown table reference: @%s" name))
    found))

(defun markdown-table-formulas--find-table-by-delimiter (tables delimiter)
  "Return the table in TABLES whose delimiter line is DELIMITER."
  (cl-find delimiter tables
           :key (lambda (tbl)
                  (plist-get (plist-get tbl :info) :delimiter))
           :test #'=))

(defun markdown-table-formulas--current-row-index ()
  "Return the active current body row index, or signal an error."
  (let ((row markdown-table-formulas--current-row))
    (unless (and (integerp row) (>= row 1))
      (markdown-table-formulas--error
       "Reference needs a current row context (use @row@col explicitly)"))
    row))

(defun markdown-table-formulas--tables-with-column (tables col)
  "Return TABLES that have a column number COL."
  (cl-remove-if-not (lambda (tbl)
                      (>= (plist-get tbl :ncols) col))
                    tables))

(defun markdown-table-formulas--resolve-plane-column (tables col)
  "Return column COL from every table in TABLES as one flattened vector."
  (let* ((selected (markdown-table-formulas--tables-with-column tables col))
         (columns (mapcar (lambda (tbl)
                            (markdown-table-formulas--column-values tbl col))
                          selected)))
    (unless selected
      (markdown-table-formulas--error
       "No table has column %d" col))
    (apply #'vconcat columns)))

(defun markdown-table-formulas--reference-target (ctx ref)
  "Return (TABLE . ROW) resolved for REF in evaluation context CTX.
TABLE is nil for all-tables references."
  (let ((row (plist-get ref :row)))
    (when (eq row 'current)
      (setq row (markdown-table-formulas--current-row-index)))
    (cons (if (plist-get ref :all-tables)
              nil
            (if (plist-get ref :table)
                (markdown-table-formulas--find-table-by-name
                 (plist-get ctx :tables)
                 (plist-get ref :table))
              (plist-get ctx :current)))
          row)))

(defun markdown-table-formulas--resolve-reference (ctx ref)
  "Resolve reference REF in evaluation context CTX to a value."
  (let* ((shape (plist-get ref :shape))
         (col (plist-get ref :col))
         (target (markdown-table-formulas--reference-target ctx ref))
         (table (car target))
         (row (cdr target)))
    (pcase shape
      ('plane-column
       (markdown-table-formulas--resolve-plane-column
        (plist-get ctx :tables) col))
      ('cell
       (markdown-table-formulas--table-cell-value table row col))
      ('row
       (markdown-table-formulas--row-values table row))
      ('column
       (markdown-table-formulas--column-values table col))
      ('matrix
       (markdown-table-formulas--matrix-values table))
      (_
       (markdown-table-formulas--error "Unknown reference shape: %S" shape)))))

(defun markdown-table-formulas--assignment-values (value expected what)
  "Coerce assignment VALUE to a list of EXPECTED values for WHAT.
A vector/list must have exactly EXPECTED elements.  A scalar is
broadcast to all EXPECTED elements."
  (cond
   ((vectorp value)
    (unless (= (length value) expected)
      (markdown-table-formulas--error
       "%s assignment must have length %d, got %d"
       what expected (length value)))
    (append value nil))
   ((consp value)
    (unless (= (length value) expected)
      (markdown-table-formulas--error
       "%s assignment must have length %d, got %d"
       what expected (length value)))
    (copy-sequence value))
   ((or (numberp value) (stringp value) (null value) (eq value t))
    (make-list expected value))
   (t
    (markdown-table-formulas--error
     "Cannot assign value %S to %s" value what))))

(defun markdown-table-formulas--store-table-cell (table row col value)
  "Store VALUE in body ROW, COL of TABLE and mark TABLE dirty."
  (let ((nrows (plist-get table :nrows))
        (ncols (plist-get table :ncols)))
    (unless (and (>= row 1) (<= row nrows)
                 (>= col 1) (<= col ncols))
      (markdown-table-formulas--error
       "Cell reference out of range: row %d, column %d" row col))
    (markdown-table-formulas--set-table-cell
     table row col
     (markdown-table-formulas--escape-cell
      (markdown-table-formulas--to-string value)))
    (plist-put table :dirty t)
    1))

(defun markdown-table-formulas--store-reference (ctx ref value)
  "Store VALUE at reference REF in context CTX.  Return cells stored."
  (let* ((shape (plist-get ref :shape))
         (col (plist-get ref :col))
         (tables (plist-get ctx :tables))
         (target (markdown-table-formulas--reference-target ctx ref))
         (table (car target))
         (row (cdr target)))
    (pcase shape
      ('plane-column
       (let* ((selected (markdown-table-formulas--tables-with-column tables col))
              (total (cl-loop for tbl in selected
                              sum (plist-get tbl :nrows)))
              (vals (markdown-table-formulas--assignment-values
                     value total "Plane column"))
              (remaining vals))
         (unless selected
           (markdown-table-formulas--error "No table has column %d" col))
         (dolist (tbl selected)
           (cl-loop for r from 1 to (plist-get tbl :nrows) do
                    (markdown-table-formulas--store-table-cell
                     tbl r col (pop remaining))))
         total))
      ('cell
       (markdown-table-formulas--store-table-cell table row col value))
      ('row
       (let* ((ncols (plist-get table :ncols))
              (vals (markdown-table-formulas--assignment-values
                     value ncols "Row")))
         (cl-loop for c from 1 for v in vals do
                  (markdown-table-formulas--store-table-cell
                   table row c v))
         ncols))
      ('column
       (let* ((nrows (plist-get table :nrows))
              (vals (markdown-table-formulas--assignment-values
                     value nrows "Column")))
         (cl-loop for r from 1 for v in vals do
                  (markdown-table-formulas--store-table-cell
                   table r col v))
         nrows))
      ('matrix
       (let* ((nrows (plist-get table :nrows))
              (ncols (plist-get table :ncols))
              (vals (markdown-table-formulas--assignment-values
                     value (* nrows ncols) "Matrix"))
              (idx 0))
         (cl-loop for r from 1 to nrows do
                  (cl-loop for c from 1 to ncols do
                           (markdown-table-formulas--store-table-cell
                            table r c (nth idx vals))
                           (setq idx (1+ idx))))
         (* nrows ncols)))
      (_
       (markdown-table-formulas--error
        "Cannot assign to reference shape: %S" shape)))))

(defun markdown-table-formulas--sscan (format string)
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
            (markdown-table-formulas--error "Trailing %% in sscan format"))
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
              (_ (markdown-table-formulas--error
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

(defalias 'markdown-table-formulas-sscan #'markdown-table-formulas--sscan)
(defalias 'sscan #'markdown-table-formulas--sscan)

(defun markdown-table-formulas--parse-sort-directive (form)
  "Parse FORM as a `deftsort' directive, or return nil.
A directive is `(deftsort TARGET (cell) BODY...)' where TARGET is
`@@COL', `@@COL@ROW', `@ROW@', or `@ROW@@COL'."
  (when (and (consp form) (eq (car form) 'deftsort))
    (let* ((target-sym (cadr form))
           (args (caddr form))
           (body (cdddr form)))
      (unless (symbolp target-sym)
        (markdown-table-formulas--error
         "Sort target must be an @ reference symbol"))
      (let* ((target (symbol-name target-sym))
             (target-info
              (cond
               ((string-match "\\`@@\\([0-9]+\\)@\\([0-9]+\\)\\'" target)
                (list :axis 'rows
                      :col (string-to-number (match-string 1 target))
                      :start-row (string-to-number (match-string 2 target))))
               ((string-match "\\`@@\\([0-9]+\\)\\'" target)
                (list :axis 'rows
                      :col (string-to-number (match-string 1 target))))
               ((string-match "\\`@\\([0-9]+\\)@@\\([0-9]+\\)\\'" target)
                (list :axis 'columns
                      :row (string-to-number (match-string 1 target))
                      :start-col (string-to-number (match-string 2 target))))
               ((string-match "\\`@\\([0-9]+\\)@\\'" target)
                (list :axis 'columns
                      :row (string-to-number (match-string 1 target))))
               (t (markdown-table-formulas--error
                   "Invalid sort target: %s" target-sym)))))
        (unless (and (consp args) (null (cdr args)) (symbolp (car args)))
          (markdown-table-formulas--error
           "Sort declaration %s must take one argument" target-sym))
        (append target-info
                (list :name target-sym
                      :function (eval `(lambda ,args ,@body) t)))))))

(defun markdown-table-formulas--read-forms (text)
  "Read all Elisp forms from TEXT."
  (let ((pos 0) (len (length text)) forms done)
    (while (not done)
      (let ((start (string-match "[^ \t\n\r]" text pos)))
        (if (or (null start) (>= start len))
            (setq done t)
          (setq pos start)
          (condition-case err
              (let ((res (read-from-string text pos)))
                (push (car res) forms)
                (setq pos (cdr res)))
            (end-of-file (setq done t))
            (error
             (markdown-table-formulas--error
              "Invalid Elisp in table code block: %s" (error-message-string err)))))))
    (nreverse forms)))

(defun markdown-table-formulas--parse-tblfm (formula-lines)
  "Parse FORMULA-LINES into a plist with :forms and :sort-directives.
Sort directives use `(deftsort TARGET (cell) ...)'; target notation
follows `@@COL', `@@COL@ROW', `@ROW@', and `@ROW@@COL'."
  (let ((directives nil)
        (forms nil))
    (dolist (form (markdown-table-formulas--read-forms
                   (mapconcat #'identity formula-lines "\n")))
      (let ((directive (markdown-table-formulas--parse-sort-directive form)))
        (if directive
            (push directive directives)
          (push form forms))))
    (list :sort-directives (nreverse directives)
          :forms (nreverse forms))))

(defun markdown-table-formulas--apply-sort-directives (table dirs ncols)
  "Apply sort directives DIRS to TABLE.
NCOLS is the table's number of columns."
  (let* ((sorts (copy-sequence (or (plist-get table :sorts) [])))
         (sorts (if (< (length sorts) ncols)
                    (vconcat sorts (make-list (- ncols (length sorts)) nil))
                  sorts))
         (row-sort nil)
         (row-start nil))
    (dolist (d dirs)
      (pcase (plist-get d :axis)
        ('rows
         (let ((col (plist-get d :col)))
           (unless (and (>= col 1) (<= col ncols))
             (markdown-table-formulas--error "Sort column out of range: %d" col))
           (let* ((idx (1- col))
                  (existing (aref sorts idx)))
             (dotimes (i (length sorts))
               (unless (= i idx) (aset sorts i nil)))
             (aset sorts idx
                   (cons (if existing (car existing) 'asc)
                         (plist-get d :function)))
             (setq row-sort nil
                   row-start (plist-get d :start-row)))))
        ('columns
         (let ((row (plist-get d :row)))
           (dotimes (i (length sorts))
             (aset sorts i nil))
           (setq row-sort (list :row row
                                :function (plist-get d :function)
                                :start-col (or (plist-get d :start-col) 1))
                 row-start nil)))))
    (plist-put table :sorts sorts)
    (plist-put table :row-sort row-sort)
    (plist-put table :sort-row-start row-start)))

(defun markdown-table-formulas--vectorized-apply (op args)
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
            (markdown-table-formulas--error
             "Vector length mismatch: %d vs %d" len (length v))))
        (let ((out (make-vector len nil)))
          (dotimes (i len)
            (let ((scalars
                   (mapcar (lambda (a)
                             (if (vectorp a) (aref a i) a))
                           args)))
              (aset out i (apply op scalars))))
          out)))))

(defun markdown-table-formulas--vectorized-operator (operator)
  "Return a function applying OPERATOR with vector broadcasting."
  (lambda (&rest args)
    (markdown-table-formulas--vectorized-apply operator args)))

(defconst markdown-table-formulas--vectorized-operators
  (let (operators)
    (dolist (operator '(+ - * / % 1+ 1- abs min max < > <= >= = /=
                          sqrt expt floor ceiling round truncate))
      (let ((fn (intern (format "markdown-table-formulas--v%s" operator))))
        (defalias fn (markdown-table-formulas--vectorized-operator operator)
          (format "Vectorized `%s' for formula evaluation." operator))
        (push (cons operator fn) operators)))
    (nreverse operators))
  "Arithmetic and comparison operators vectorized in formula blocks.")

(defun markdown-table-formulas--walk-form (function form)
  "Call FUNCTION on nodes in FORM, skipping quoted forms."
  (cond
   ((consp form)
    (unless (memq (car form) '(quote function))
      (funcall function form)
      (markdown-table-formulas--walk-form function (car form))
      (dolist (arg (cdr form))
        (markdown-table-formulas--walk-form function arg))))
   (t (funcall function form))))

(defun markdown-table-formulas--collect-reference-symbols (forms)
  "Return @ reference symbols appearing in FORMS."
  (let (syms)
    (dolist (form forms)
      (markdown-table-formulas--walk-form
       (lambda (node)
         (when (and (symbolp node)
                    (markdown-table-formulas--parse-reference node))
           (push node syms)))
       form))
    (delete-dups (nreverse syms))))

(defun markdown-table-formulas--sett-variable-p (sym)
  "Return non-nil if SYM is a valid `sett' variable target."
  (and (symbolp sym)
       (not (memq sym '(nil t)))
       (let ((name (symbol-name sym)))
         (not (and (> (length name) 0)
                   (eq (aref name 0) ?@))))))

(defun markdown-table-formulas--copy-value (value)
  "Return an independent copy of VALUE when VALUE is mutable."
  (cond
   ((vectorp value) (copy-sequence value))
   ((consp value) (copy-tree value))
   (t value)))

(defun markdown-table-formulas--collect-sett-variables (forms)
  "Return non-reference variable targets used by `sett' in FORMS."
  (let (vars)
    (dolist (form forms)
      (markdown-table-formulas--walk-form
       (lambda (node)
         (when (and (consp node) (eq (car node) 'sett))
           (let ((args (cdr node)))
             (when (cl-evenp (length args))
               (cl-loop for (target _value) on args by #'cddr do
                        (when (markdown-table-formulas--sett-variable-p target)
                          (push target vars)))))))
       form))
    (delete-dups (nreverse vars))))

(defun markdown-table-formulas--transform-sett
    (form bound-pairs ctxvar countvar)
  "Transform a `sett' FORM for evaluation.
BOUND-PAIRS is an alist of (REF-SYMBOL . PARSED-REF).  CTXVAR and
COUNTVAR are the generated lexical variables holding evaluation
context and cell-write count."
  (let ((args (cdr form)))
    (unless (and args (cl-evenp (length args)))
      (markdown-table-formulas--error
       "sett requires target/value pairs"))
    (let ((pieces
           (cl-loop for (target value) on args by #'cddr
                    collect
                    (progn
                      (unless (symbolp target)
                        (markdown-table-formulas--error
                         "sett target must be a symbol"))
                      (let ((ref-code (markdown-table-formulas--reference-code
                                       target ctxvar)))
                        (cond
                         (ref-code
                          (let ((targetvar (make-symbol "--mtf-target"))
                                (valvar (make-symbol "--mtf-value")))
                            `(let ((,targetvar ,ref-code))
                               (let* ((markdown-table-formulas--base-cell
                                       (markdown-table-formulas--base-from-reference
                                        ,targetvar))
                                      (,valvar
                                       ,(markdown-table-formulas--transform-form
                                         value bound-pairs ctxvar countvar)))
                                 (setq ,countvar
                                       (+ ,countvar
                                          (markdown-table-formulas--store-reference
                                           ,ctxvar ,targetvar ,valvar)))
                                 ,@(mapcar
                                    (lambda (pair)
                                      `(setq ,(car pair)
                                             (markdown-table-formulas--resolve-reference
                                              ,ctxvar ',(cdr pair))))
                                    bound-pairs)
                                 ,valvar))))
                         ((markdown-table-formulas--sett-variable-p target)
                          (let ((valvar (make-symbol "--mtf-value")))
                            `(let ((markdown-table-formulas--base-cell nil)
                                   (,valvar
                                    ,(markdown-table-formulas--transform-form
                                      value bound-pairs ctxvar countvar)))
                               (setq ,target
                                     (markdown-table-formulas--copy-value
                                      ,valvar))
                               ,valvar)))
                         (t
                          (markdown-table-formulas--error
                           "Invalid sett target: %s" target))))))))
      (if (= (length pieces) 1)
          (car pieces)
        (cons 'progn pieces)))))

(defun markdown-table-formulas--reference-code (target ctxvar)
  "Return a form evaluating to a reference for TARGET, or nil."
  (let ((ref (markdown-table-formulas--parse-reference target)))
    (cond
     (ref `(quote ,ref))
     ((markdown-table-formulas--dynamic-reference-spec target)
      (markdown-table-formulas--transform-dynamic-reference
       ctxvar
       (markdown-table-formulas--dynamic-reference-spec target)))
     (t nil))))

(defun markdown-table-formulas--transform-form
    (form bound-pairs ctxvar countvar)
  "Transform FORM for formula evaluation.
BOUND-PAIRS, CTXVAR, and COUNTVAR are as in
`markdown-table-formulas--transform-sett'."
  (cond
   ((atom form)
    (if-let ((spec (markdown-table-formulas--dynamic-reference-spec form)))
        (markdown-table-formulas--transform-dynamic-reference-value
         ctxvar spec)
      form))
   ((memq (car form) '(quote function)) form)
   ((eq (car form) 'sett)
    (markdown-table-formulas--transform-sett
     form bound-pairs ctxvar countvar))
   ((and (symbolp (car form))
         (assq (car form) markdown-table-formulas--vectorized-operators))
    (let ((helper (cdr (assq (car form)
                             markdown-table-formulas--vectorized-operators))))
      (cons helper
            (mapcar (lambda (a)
                      (markdown-table-formulas--transform-form
                       a bound-pairs ctxvar countvar))
                    (cdr form)))))
   (t
    (cons (markdown-table-formulas--transform-form
           (car form) bound-pairs ctxvar countvar)
          (mapcar (lambda (a)
                    (markdown-table-formulas--transform-form
                     a bound-pairs ctxvar countvar))
                  (cdr form))))))

(defun markdown-table-formulas--eval-forms (ctx forms)
  "Evaluate FORMS with reference bindings from context CTX.
Return the number of cells written by `sett' forms."
  (let* ((ref-syms (markdown-table-formulas--collect-reference-symbols forms))
         (var-syms (markdown-table-formulas--collect-sett-variables forms))
         (bound-pairs (mapcar (lambda (sym)
                                (cons sym
                                      (markdown-table-formulas--parse-reference
                                       sym)))
                              ref-syms))
         (bindings (append
                    (mapcar (lambda (pair)
                              (list (car pair)
                                    (list 'quote
                                          (markdown-table-formulas--resolve-reference
                                           ctx (cdr pair)))))
                            bound-pairs)
                    (mapcar (lambda (var) (list var nil)) var-syms)))
         (ctxvar (make-symbol "--mtf-ctx"))
         (countvar (make-symbol "--mtf-count"))
         (transformed
          (mapcar (lambda (form)
                    (markdown-table-formulas--transform-form
                     form bound-pairs ctxvar countvar))
                  forms)))
    (eval `(let ,bindings
             (let ((,ctxvar ,(list 'quote ctx))
                   (,countvar 0)
                   (markdown-table-formulas--base-cell nil))
               ,@transformed
               ,countvar))
          t)))

(defun markdown-table-formulas--evaluate-from-text
    (table text &optional sort-text tables)
  "Evaluate Elisp TEXT against TABLE and apply sort directives.
Optional SORT-TEXT supplies the full code block for sort directives.
Optional TABLES is the list of all tables available to the evaluation
context; it defaults to just TABLE."
  (let* ((block-text (or sort-text text))
         (parsed-full (markdown-table-formulas--parse-tblfm
                       (split-string block-text "\n")))
         (directives (plist-get parsed-full :sort-directives))
         (forms (if (equal block-text text)
                    (plist-get parsed-full :forms)
                  (plist-get (markdown-table-formulas--parse-tblfm
                              (split-string text "\n"))
                             :forms)))
         (tables (or tables (list table)))
         (ctx (list :current table :tables tables))
         (count (markdown-table-formulas--eval-forms ctx forms)))
    (when directives
      (markdown-table-formulas--apply-sort-directives
       table directives (plist-get table :ncols)))
    count))

(defun markdown-table-formulas--evaluate-table-object
    (tables table text &optional sort-text)
  "Evaluate TEXT for TABLE among TABLES, sort it, and mark it dirty.
SORT-TEXT, when non-nil, supplies the full code block for directives.
Return (COUNT . SORTED)."
  (let ((count (markdown-table-formulas--evaluate-from-text
                table text sort-text tables))
        (sorted (markdown-table-formulas--sort-table table)))
    (plist-put table :dirty t)
    (cons count sorted)))

(defun markdown-table-formulas--evaluate-table-by-delimiter
    (delimiter text &optional sort-text)
  "Evaluate TEXT for the table at DELIMITER and write all changed tables.
SORT-TEXT is as in `markdown-table-formulas--evaluate-table-object'.
Return (COUNT . SORTED)."
  (save-excursion
    (markdown-table-formulas--goto-line delimiter)
    (markdown-table-formulas--enforce-single-sort-marker))
  (let* ((tables (markdown-table-formulas--collect-all-tables))
         (table (markdown-table-formulas--find-table-by-delimiter
                 tables delimiter)))
    (unless table
      (markdown-table-formulas--error
       "Could not find table for formula block"))
    (let ((result (markdown-table-formulas--evaluate-table-object
                   tables table text sort-text)))
      (markdown-table-formulas--write-dirty-tables tables)
      result)))

(defun markdown-table-formulas--message-evaluated (count sorted)
  "Report evaluation of COUNT cells and whether the table was SORTED."
  (message "Evaluated %d formula cell%s%s"
           count
           (if (= count 1) "" "s")
           (if sorted " and sorted table" "")))

;;; Writing results and alignment

(defun markdown-table-formulas--escape-cell (s)
  "Escape pipes and newlines in cell string S."
  (let* ((s (replace-regexp-in-string "[\r\n]+" " " s))
         (i 0) (len (length s)) out)
    (while (< i len)
      (let ((c (aref s i)))
        (when (and (eq c ?|) (not (markdown-table-formulas--escaped-p s i)))
          (push ?\\ out))
        (push c out))
      (setq i (1+ i)))
    (apply #'string (nreverse out))))

(defvar-local markdown-table-formulas--sort-marker-history nil
  "Alist of (LINE-MARKER . COLUMN) for recently edited sort markers.")

(defun markdown-table-formulas--delimiter-marker-positions ()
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
                 (not (markdown-table-formulas--escaped-p line i)))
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
                           (markdown-table-formulas--delimiter-cell
                            (string-trim (substring line (car seg) (cdr seg)))))
                         segments))
      (let ((col 0)
            result)
        (dolist (seg segments)
          (setq col (1+ col))
          (let* ((raw (substring line (car seg) (cdr seg)))
                 (idx (string-match "[v^]" raw)))
            (when (and idx
                       (cdr (markdown-table-formulas--delimiter-cell
                             (string-trim raw))))
              (push (cons col (+ lb (car seg) idx)) result))))
        (nreverse result)))))

(defun markdown-table-formulas--record-sort-column (line-begin col)
  "Remember that COL is the latest sort column on line at LINE-BEGIN."
  (let ((ln (save-excursion
              (goto-char line-begin)
              (line-number-at-pos))))
    (setq markdown-table-formulas--sort-marker-history
          (cons (cons (copy-marker line-begin t) col)
                (cl-remove-if
                 (lambda (entry)
                   (let ((pos (marker-position (car entry))))
                     (or (null pos)
                         (save-excursion
                           (goto-char pos)
                           (= (line-number-at-pos) ln)))))
                 markdown-table-formulas--sort-marker-history)))))

(defun markdown-table-formulas--recorded-sort-column (ln)
  "Return the recorded latest sort column for line number LN."
  (cl-loop for (m . col) in markdown-table-formulas--sort-marker-history
           for pos = (marker-position m)
           when (and pos
                     (save-excursion
                       (goto-char pos)
                       (= (line-number-at-pos) ln)))
           return col))

(defun markdown-table-formulas--delete-sort-markers-except (markers keep-col)
  "Delete sort marker positions in MARKERS except column KEEP-COL."
  (let ((inhibit-modification-hooks t))
    (dolist (m (reverse markers))
      (unless (eql (car m) keep-col)
        (delete-region (cdr m) (1+ (cdr m)))))))

(defun markdown-table-formulas--enforce-single-sort-marker (&optional preferred-col)
  "Keep only one sort marker on current delimiter row.
Prefer PREFERRED-COL, then the most recently edited column, then the
rightmost marked column.  Return the kept column or nil."
  (let ((markers (markdown-table-formulas--delimiter-marker-positions)))
    (when (> (length markers) 1)
      (let* ((cols (mapcar #'car markers))
             (ln (line-number-at-pos))
             (recorded (markdown-table-formulas--recorded-sort-column ln))
             (keep (cond
                    ((and preferred-col (memq preferred-col cols)) preferred-col)
                    ((and recorded (memq recorded cols)) recorded)
                    (t (car (last cols))))))
        (markdown-table-formulas--delete-sort-markers-except markers keep)
        (markdown-table-formulas--record-sort-column
         (line-beginning-position) keep)
        keep))))

(defun markdown-table-formulas--cleanup-sort-markers-on-tab ()
  "Remove extra sort markers from the table at point."
  (let ((cur (markdown-table-formulas--line-string (line-number-at-pos))))
    (when (or (markdown-table-formulas--table-line-p cur)
              (markdown-table-formulas--elisp-fence-open-p cur)
              (markdown-table-formulas--elisp-fence-close-p cur))
      (let ((info (ignore-errors (markdown-table-formulas--find-table-at-point))))
        (when info
          (save-excursion
            (markdown-table-formulas--goto-line (plist-get info :delimiter))
            (markdown-table-formulas--enforce-single-sort-marker)))))))

(defun markdown-table-formulas--after-change (beg end _len)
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
            (when (markdown-table-formulas--delimiter-row-p
                   (markdown-table-formulas--line-string ln))
              (let* ((markers (markdown-table-formulas--delimiter-marker-positions))
                     (nearest (car (sort (copy-sequence markers)
                                         (lambda (a b)
                                           (< (abs (- (cdr a) edit-point))
                                              (abs (- (cdr b) edit-point))))))))
                (when nearest
                  (markdown-table-formulas--record-sort-column
                   line-begin (car nearest))
                  (when (> (length markers) 1)
                    (markdown-table-formulas--enforce-single-sort-marker
                     (car nearest)))))))
          (setq ln (1+ ln)))))))

;;; Sorting

(defun markdown-table-formulas--quicksort (items lessp)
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
      (append (markdown-table-formulas--quicksort (nreverse left) lessp)
              (list pivot)
              (markdown-table-formulas--quicksort (nreverse right) lessp)))))

(defun markdown-table-formulas--default-sort-key (cell)
  "Return default sort key for CELL string.
Numeric cells become numbers; other cells remain strings."
  (let* ((s (string-trim cell))
         (n (and (not (string-empty-p s))
                 (markdown-table-formulas--parse-number s))))
    (if n n s)))

(defun markdown-table-formulas--sort-value (cell function)
  "Return the sort key for CELL using FUNCTION or the default key.
FUNCTION must accept CELL string and return a number."
  (if function
      (let ((v (funcall function cell)))
        (unless (numberp v)
          (markdown-table-formulas--error
           "Sort function returned non-number %S for cell %S" v cell))
        v)
    (markdown-table-formulas--default-sort-key cell)))

(defun markdown-table-formulas--sort-spec-value (cell spec)
  "Return sort key for CELL according to sort SPEC."
  (markdown-table-formulas--sort-value cell (cdr spec)))

(defun markdown-table-formulas--sort-compare-keys (a b)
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

(defun markdown-table-formulas--sort-entry-lessp (a b specs)
  "Return non-nil if sort entry A precedes B according to SPECS.
Entries are (ROW INDEX KEYS); INDEX preserves original order for ties."
  (let ((keys-a (nth 2 a))
        (keys-b (nth 2 b))
        (specs specs)
        result decided)
    (while (and specs (not decided))
      (let* ((spec (cdr (car specs)))
             (cmp (markdown-table-formulas--sort-compare-keys
                   (car keys-a) (car keys-b))))
        (unless (zerop cmp)
          (setq result (if (eq (car spec) 'asc) (< cmp 0) (> cmp 0))
                decided t)))
      (setq specs (cdr specs)
            keys-a (cdr keys-a)
            keys-b (cdr keys-b)))
    (if decided result (< (nth 1 a) (nth 1 b)))))

(defun markdown-table-formulas--sort-columns-by-row (table)
  "Sort columns of TABLE by the key row in its `:row-sort' spec.
Return non-nil if columns were sorted."
  (let* ((spec (plist-get table :row-sort))
         (cells (plist-get table :cells))
         (nrows (plist-get table :nrows))
         (ncols (plist-get table :ncols))
         (row (plist-get spec :row))
         (function (plist-get spec :function))
         (start-col (max 1 (or (plist-get spec :start-col) 1))))
    (when (and (>= row 1) (<= row nrows))
      (let* ((key-row (cl-loop for c below ncols
                               collect (aref cells (+ (* (1- row) ncols) c))))
             (active (list (cons 0 (cons 'asc function))))
             (entries
              (cl-loop for c from (1- start-col) below ncols
                       collect
                       (list c c
                             (list (markdown-table-formulas--sort-value
                                    (nth c key-row) function)))))
             (sorted
              (markdown-table-formulas--quicksort
               entries
               (lambda (a b)
                 (markdown-table-formulas--sort-entry-lessp a b active))))
             (order (append (cl-loop for c below (1- start-col) collect c)
                            (mapcar #'car sorted)))
             (new-cells (make-vector (* nrows ncols) "")))
        (cl-loop for r below nrows do
                 (cl-loop for new-c from 0
                          for old-c in order do
                          (aset new-cells (+ (* r ncols) new-c)
                                (aref cells (+ (* r ncols) old-c)))))
        (plist-put table :cells new-cells)
        (let ((header-cells (plist-get table :header-cells))
              (aligns (plist-get table :aligns))
              (sorts (plist-get table :sorts)))
          (when (vectorp header-cells)
            (plist-put table :header-cells
                       (vconcat (mapcar (lambda (c)
                                          (if (< c (length header-cells))
                                              (aref header-cells c)
                                            ""))
                                        order))))
          (when (vectorp aligns)
            (plist-put table :aligns
                       (vconcat (mapcar (lambda (c)
                                          (if (< c (length aligns))
                                              (aref aligns c)
                                            'd))
                                        order))))
          (when (vectorp sorts)
            (plist-put table :sorts
                       (vconcat (mapcar (lambda (c)
                                          (if (< c (length sorts))
                                              (aref sorts c)
                                            nil))
                                        order)))))
        t))))

(defun markdown-table-formulas--sort-table (table)
  "Sort TABLE according to its active row or column sort specification.
Return non-nil if any sorting was performed."
  (if (plist-get table :row-sort)
      (markdown-table-formulas--sort-columns-by-row table)
    (let* ((sorts (or (plist-get table :sorts) []))
           (ncols (plist-get table :ncols))
           (cells (plist-get table :cells))
           (nrows (plist-get table :nrows))
           (active (cl-loop for c below ncols
                            for spec = (and (< c (length sorts)) (aref sorts c))
                            when spec collect (cons c spec))))
      (when active
        (let* ((row-start (plist-get table :sort-row-start))
               (start (if row-start (max 0 (1- row-start)) 0))
               (entries
                (cl-loop for i from start below nrows
                         collect
                         (list i i
                               (mapcar
                                (lambda (colspec)
                                  (markdown-table-formulas--sort-spec-value
                                   (aref cells (+ (* i ncols) (car colspec)))
                                   (cdr colspec)))
                                active))))
               (sorted (markdown-table-formulas--quicksort
                        entries
                        (lambda (a b)
                          (markdown-table-formulas--sort-entry-lessp a b active))))
               (new-cells (copy-sequence cells)))
          (cl-loop for i from start
                   for entry in sorted do
                   (let ((src (car entry)))
                     (dotimes (c ncols)
                       (aset new-cells (+ (* i ncols) c)
                             (aref cells (+ (* src ncols) c))))))
          (plist-put table :cells new-cells)
          t)))))

(defun markdown-table-formulas--string-width (s)
  "Return display width of string S."
  (if (fboundp 'markdown--string-width)
      (markdown--string-width s)
    (string-width s)))

(defun markdown-table-formulas--pad-cell (cell width align)
  "Pad CELL to WIDTH according to ALIGN."
  (let* ((w (markdown-table-formulas--string-width cell))
         (pad (max 0 (- width w))))
    (pcase align
      ('r (concat (make-string pad ?\s) cell))
      ('c (let ((left (/ pad 2)))
            (concat (make-string left ?\s) cell
                    (make-string (- pad left) ?\s))))
      (_ (concat cell (make-string pad ?\s))))))

(defun markdown-table-formulas--align-table (table)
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
        (let ((w (markdown-table-formulas--string-width
                  (aref header-cells c))))
          (when (> w (aref widths c))
            (aset widths c w)))))
    (dotimes (c ncols)
      (dotimes (r nrows)
        (let ((w (markdown-table-formulas--string-width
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
                   (cell (markdown-table-formulas--pad-cell
                          (aref cells (+ (* r ncols) c))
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
                     (cell (markdown-table-formulas--pad-cell
                            (aref header-cells c)
                            (aref widths c) align)))
                (push (concat " " cell " ") header-line-cells)))
            (cons (concat indent "|"
                          (mapconcat #'identity
                                     (nreverse header-line-cells) "|")
                          "|")
                  (cons delim-line lines))))))))

(defun markdown-table-formulas--replace-table-lines (info lines)
  "Replace the table described by INFO with LINES."
  (let* ((first (or (plist-get info :header)
                    (plist-get info :delimiter)))
         (body-end (plist-get info :body-end))
         (beg (save-excursion (markdown-table-formulas--goto-line first) (point)))
         (end (save-excursion (markdown-table-formulas--goto-line (1+ body-end)) (point))))
    (goto-char beg)
    (delete-region beg end)
    (insert (mapconcat #'identity lines "\n") "\n")))

(defun markdown-table-formulas--ensure-writable ()
  "Make the current buffer writable if its file is writable."
  (when buffer-read-only
    (if (and buffer-file-name (file-writable-p buffer-file-name))
        (progn
          (read-only-mode -1)
          (message "Disabled read-only mode to update table"))
      (user-error "Buffer is read-only"))))

(defun markdown-table-formulas--markdown-table-align (orig-fun &rest args)
  "Align a Markdown table, preserving table-formulas sort markers.
When the table at point has a sort marker in its delimiter row, use
`markdown-table-formulas--align-table' so the marker is preserved and
does not confuse `markdown-mode'.  Otherwise call ORIG-FUN with ARGS."
  (let* ((info (and (fboundp 'markdown-table-at-point-p)
                    (markdown-table-at-point-p)
                    (ignore-errors
                      (markdown-table-formulas--find-table-at-point))))
         (sorting (and info
                       (markdown-table-formulas--sorting-delimiter-p
                        (markdown-table-formulas--line-string
                         (plist-get info :delimiter))))))
    (if (not sorting)
        (apply orig-fun args)
      (let* ((first (or (plist-get info :header)
                        (plist-get info :delimiter)))
             (line-offset (- (line-number-at-pos) first))
             (column (current-column))
             (_ (save-excursion
                  (markdown-table-formulas--goto-line
                   (plist-get info :delimiter))
                  (markdown-table-formulas--enforce-single-sort-marker)))
             (table (markdown-table-formulas--read-table info)))
        ;; Honor sort markers when aligning as well as when evaluating.
        (condition-case nil
            (progn
              (let ((parsed (markdown-table-formulas--parse-tblfm
                             (plist-get info :formula-lines))))
                (markdown-table-formulas--apply-sort-directives
                 table (plist-get parsed :sort-directives)
                 (plist-get table :ncols)))
              (markdown-table-formulas--sort-table table))
          (markdown-table-formulas-error nil))
        (markdown-table-formulas--replace-table-lines
         info (markdown-table-formulas--align-table table))
        (markdown-table-formulas--goto-line (+ first line-offset))
        (move-to-column column)))))

(defun markdown-table-formulas--eval-region-context (beg end)
  "Return context plist for an elisp block region BEG..END after a table.
Return nil if region is not inside a fenced elisp block directly after a
Markdown table."
  (let* ((beg-line (line-number-at-pos beg))
         (end-line (line-number-at-pos (max beg (1- end))))
         (line beg-line)
         open)
    (while (and (>= line 1) (not open))
      (let ((s (markdown-table-formulas--line-string line)))
        (cond
         ((markdown-table-formulas--elisp-fence-open-p s)
          (setq open line))
         ((markdown-table-formulas--elisp-fence-close-p s)
          (setq line 0))
         (t (setq line (1- line))))))
    (when open
      (let ((j (1- open)))
        (while (and (>= j 1)
                    (string-blank-p (markdown-table-formulas--line-string j)))
          (setq j (1- j)))
        (when (and (>= j 1)
                   (markdown-table-formulas--tblfm-heading-p
                    (markdown-table-formulas--line-string j)))
          (setq j (1- j))
          (while (and (>= j 1)
                      (string-blank-p
                       (markdown-table-formulas--line-string j)))
            (setq j (1- j))))
        (when (and (>= j 1)
                   (markdown-table-formulas--table-line-p
                    (markdown-table-formulas--line-string j)))
          (save-excursion
            (markdown-table-formulas--goto-line j)
            (let* ((info (markdown-table-formulas--find-table-at-point))
                   (block (ignore-errors
                            (markdown-table-formulas--read-elisp-block
                             (1+ (plist-get info :body-end))
                             (markdown-table-formulas--line-count)))))
              (when (and block
                         (<= (plist-get block :open) end-line)
                         (>= (plist-get block :close) beg-line))
                (let ((content-start (save-excursion
                                       (markdown-table-formulas--goto-line
                                        (1+ (plist-get block :open)))
                                       (point)))
                      (content-end (save-excursion
                                     (markdown-table-formulas--goto-line
                                      (plist-get block :close))
                                     (point))))
                  (list :info info
                        :block block
                        :eval-start (max beg content-start)
                        :eval-end (min end content-end)))))))))))

(defun markdown-table-formulas--eval-region-advice (orig-fun beg end &rest args)
  "Evaluate an elisp code block region BEG..END with table references.
When the region is inside a fenced elisp code block after a table,
bind @ reference variables, evaluate the region, write results back,
align, and sort.  Otherwise call ORIG-FUN."
  (let ((context (and (derived-mode-p 'markdown-mode)
                      (markdown-table-formulas--eval-region-context beg end))))
    (if (not context)
        (apply orig-fun beg end args)
      (markdown-table-formulas--ensure-writable)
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
                   (result (markdown-table-formulas--evaluate-table-by-delimiter
                            delimiter region-text block-text)))
              (markdown-table-formulas--message-evaluated
               (car result) (cdr result)))
            nil)
        (markdown-table-formulas-error
         (user-error "%s" (cadr err)))))))

;;; Commands

;;;###autoload
(defun markdown-table-formulas-evaluate ()
  "Evaluate elisp formulas for the Markdown table at point."
  (interactive)
  (markdown-table-formulas--ensure-writable)
  (condition-case err
      (save-excursion
        (let* ((info (markdown-table-formulas--find-table-at-point))
               (delimiter (plist-get info :delimiter))
               (text (mapconcat #'identity
                                (plist-get info :formula-lines) "\n"))
               (result (markdown-table-formulas--evaluate-table-by-delimiter
                        delimiter text)))
          (markdown-table-formulas--message-evaluated
           (car result) (cdr result))))
    (markdown-table-formulas-error
     (user-error "%s" (cadr err)))))

(defun markdown-table-formulas-evaluate-buffer ()
  "Evaluate elisp blocks for every Markdown table in the buffer."
  (interactive)
  (condition-case err
      (let* ((tables (markdown-table-formulas--collect-all-tables))
             (selected (cl-remove-if-not
                        #'markdown-table-formulas--table-evaluable-p
                        tables)))
        (if (null selected)
            (user-error
             "No Markdown tables with elisp blocks or sort markers found")
          (markdown-table-formulas--ensure-writable)
          (save-excursion
            (dolist (table selected)
              (let* ((info (plist-get table :info))
                     (text (mapconcat #'identity
                                      (plist-get info :formula-lines) "\n")))
                (markdown-table-formulas--evaluate-table-object
                 tables table text)))
            (markdown-table-formulas--write-dirty-tables tables))
          (message "Evaluated %d table%s"
                   (length selected)
                   (if (= (length selected) 1) "" "s"))))
    (markdown-table-formulas-error
     (user-error "%s" (cadr err)))))

(declare-function markdown-cycle "markdown-mode")

(defconst markdown-table-formulas--reference-regexp
  "\\_<\\(?:@@@[0-9]+\\|@@[A-Za-z0-9_.+-]*\\|@[A-Za-z0-9_.+-]+\\(?:@[A-Za-z0-9_.+-]*\\)\\{0,2\\}\\)\\_>"
  "Regexp matching @ table references in formula blocks.")

(defface markdown-table-formulas-reference-face
  '((t (:foreground "#7f7f00")))
  "Face for @ table references in formula blocks."
  :group 'markdown-table-formulas)

(defun markdown-table-formulas--index-variable-names ()
  "Return names used as row or column fields in dynamic references."
  (let (names)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward markdown-table-formulas--reference-regexp nil t)
        (let* ((sym (intern (match-string-no-properties 0)))
               (spec (markdown-table-formulas--dynamic-reference-spec sym))
               (len (plist-get spec :length))
               (fields (plist-get spec :fields)))
          (when spec
            (cl-loop for field in fields
                     for i from 0
                     when (and (eq (car field) :name)
                               (not (and (= len 3) (= i 0))))
                     do (push (symbol-name (cdr field)) names)))))
      names)))

(defun markdown-table-formulas--let-binding-spans (names)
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

(defun markdown-table-formulas--font-lock-let-index-vars (limit)
  "Match let-bound variables used as dynamic row/column indices.
LIMIT is the font-lock region end."
  (let* ((names (markdown-table-formulas--index-variable-names))
         (spans (and names
                     (markdown-table-formulas--let-binding-spans names)))
         (span (cl-find-if (lambda (s)
                             (and (>= (car s) (point))
                                  (< (car s) limit)))
                           spans)))
    (when span
      (goto-char (cdr span))
      (set-match-data (list (car span) (cdr span)))
      t)))

(define-derived-mode markdown-table-formulas-emacs-lisp-mode emacs-lisp-mode
  "Emacs Lisp mode for table formulas.
Adds `sett' highlighting equivalent to `setq', colors @ references,
and highlights let variables used as row or column indices."
  (font-lock-add-keywords
   nil `(("\\_<sett\\_>" . font-lock-keyword-face)
         (,markdown-table-formulas--reference-regexp
          . 'markdown-table-formulas-reference-face)
         (markdown-table-formulas--font-lock-let-index-vars
          . 'markdown-table-formulas-reference-face))))

(defvar-local markdown-table-formulas--saved-native-fontify 'unset
  "Saved value of `markdown-fontify-code-blocks-natively' for this buffer.")

(defvar-local markdown-table-formulas--saved-lang-modes 'unset
  "Saved value of `markdown-code-lang-modes' for this buffer.")

(defvar-local markdown-table-formulas--hidden-overlays nil
  "Overlays collapsing formula blocks after tables in this buffer.")

(defun markdown-table-formulas--block-bounds (info)
  "Return (BEG . END) buffer bounds for the formula block in INFO."
  (when-let ((open (plist-get info :formula-open))
             (close (plist-get info :formula-close)))
    (save-excursion
      (markdown-table-formulas--goto-line open)
      (let ((beg (line-beginning-position)))
        (markdown-table-formulas--goto-line close)
        (cons beg (min (point-max) (1+ (line-end-position))))))))

(defun markdown-table-formulas--make-hidden-overlay (beg end)
  "Create an overlay collapsing BEG..END to an ellipsis."
  (let ((ov (make-overlay beg end nil t)))
    (overlay-put ov 'markdown-table-formulas-block t)
    (overlay-put ov 'display
                 (propertize "..." 'face 'shadow
                             'help-echo "TAB to expand/collapse"))
    (overlay-put ov 'evaporate t)
    ov))

(defun markdown-table-formulas--table-hidden-overlay (bounds)
  "Return the collapse overlay matching BOUNDS, or nil."
  (cl-find-if (lambda (ov)
                (and (overlay-buffer ov)
                     (= (overlay-start ov) (car bounds))
                     (= (overlay-end ov) (cdr bounds))))
              markdown-table-formulas--hidden-overlays))

(defun markdown-table-formulas--toggle-table-block ()
  "Collapse or expand the formula block belonging to table at point.
Return non-nil if a block was toggled."
  (let* ((ln (line-number-at-pos))
         (line (markdown-table-formulas--line-string ln))
         (info (condition-case nil
                   (markdown-table-formulas--find-table-at-point)
                 (markdown-table-formulas-error nil)))
         (bounds (and info (markdown-table-formulas--block-bounds info)))
         (point-pos (point)))
    (when (and info bounds
               (or (markdown-table-formulas--table-line-p line)
                   (eq ln (plist-get info :formula-heading))
                   (and (<= (car bounds) point-pos)
                        (< point-pos (cdr bounds)))))
      (let ((ov (markdown-table-formulas--table-hidden-overlay bounds)))
        (if ov
            (progn
              (delete-overlay ov)
              (setq markdown-table-formulas--hidden-overlays
                    (delq ov markdown-table-formulas--hidden-overlays)))
          (push (markdown-table-formulas--make-hidden-overlay
                 (car bounds) (cdr bounds))
                markdown-table-formulas--hidden-overlays))
        t))))

(defun markdown-table-formulas--delete-hidden-overlays ()
  "Delete formula-block collapse overlays in this buffer."
  (dolist (ov markdown-table-formulas--hidden-overlays)
    (delete-overlay ov))
  (setq markdown-table-formulas--hidden-overlays nil))

(defun markdown-table-formulas--hide-table-blocks ()
  "Collapse fenced elisp blocks belonging to tables in this buffer."
  (markdown-table-formulas--delete-hidden-overlays)
  (condition-case nil
      (dolist (table (markdown-table-formulas--collect-all-tables))
        (let ((bounds (markdown-table-formulas--block-bounds
                       (plist-get table :info))))
          (when bounds
            (push (markdown-table-formulas--make-hidden-overlay
                   (car bounds) (cdr bounds))
                  markdown-table-formulas--hidden-overlays))))
    (error nil)))

(defun markdown-table-formulas--font-lock-refresh ()
  "Refresh font-lock in the current buffer."
  (when font-lock-mode
    (when (fboundp 'font-lock-flush)
      (font-lock-flush))
    (font-lock-ensure)))

(defun markdown-table-formulas-toggle ()
  "Collapse/expand the formula block at point, else cycle Markdown.
Also remove extra sort markers from the table at point."
  (interactive)
  (markdown-table-formulas--cleanup-sort-markers-on-tab)
  (unless (markdown-table-formulas--toggle-table-block)
    (call-interactively (if (fboundp 'markdown-cycle)
                            #'markdown-cycle
                          #'indent-for-tab-command))))

(defvar markdown-table-formulas-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "TAB") #'markdown-table-formulas-toggle)
    (define-key map (kbd "C-c C-c") #'markdown-table-formulas-evaluate)
    (define-key map (kbd "C-S-c C-S-c") #'markdown-table-formulas-evaluate-buffer)
    map)
  "Keymap for `markdown-table-formulas-mode'.")

;;;###autoload
(define-minor-mode markdown-table-formulas-mode
  "Minor mode for evaluating Elisp formulas in Markdown pipe tables.
Put an Elisp fenced code block under `#### TBLFM' after a table and use
`C-c C-c' to evaluate it, or run `eval-region' inside the code block.
Formula blocks are folded in this mode; `TAB' toggles them.
\\{markdown-table-formulas-mode-map}"
  :lighter " MTF"
  :keymap markdown-table-formulas-mode-map
  (if markdown-table-formulas-mode
      (progn
        (when (fboundp 'markdown-table-align)
          (unless (advice-member-p #'markdown-table-formulas--markdown-table-align
                                   'markdown-table-align)
            (advice-add 'markdown-table-align :around
                        #'markdown-table-formulas--markdown-table-align)))
        (unless (advice-member-p #'markdown-table-formulas--eval-region-advice
                                 'eval-region)
          (advice-add 'eval-region :around
                      #'markdown-table-formulas--eval-region-advice))
        (add-hook 'after-change-functions
                  #'markdown-table-formulas--after-change nil t)
        (when (eq markdown-table-formulas--saved-native-fontify 'unset)
          (setq-local markdown-table-formulas--saved-native-fontify
                      markdown-fontify-code-blocks-natively))
        (setq-local markdown-fontify-code-blocks-natively t)
        (when (eq markdown-table-formulas--saved-lang-modes 'unset)
          (setq-local markdown-table-formulas--saved-lang-modes
                      markdown-code-lang-modes))
        (setq-local markdown-code-lang-modes
                    (cons '("elisp" . markdown-table-formulas-emacs-lisp-mode)
                          (cl-remove "elisp" markdown-code-lang-modes
                                     :key #'car :test #'equal)))
        (markdown-table-formulas--font-lock-refresh)
        (markdown-table-formulas--hide-table-blocks))
    (when (advice-member-p #'markdown-table-formulas--eval-region-advice
                           'eval-region)
      (advice-remove 'eval-region
                     #'markdown-table-formulas--eval-region-advice))
    (remove-hook 'after-change-functions
                 #'markdown-table-formulas--after-change t)
    (unless (eq markdown-table-formulas--saved-native-fontify 'unset)
      (setq-local markdown-fontify-code-blocks-natively
                  markdown-table-formulas--saved-native-fontify)
      (setq-local markdown-table-formulas--saved-native-fontify 'unset))
    (unless (eq markdown-table-formulas--saved-lang-modes 'unset)
      (setq-local markdown-code-lang-modes
                  markdown-table-formulas--saved-lang-modes)
      (setq-local markdown-table-formulas--saved-lang-modes 'unset))
    (markdown-table-formulas--delete-hidden-overlays)
    (markdown-table-formulas--font-lock-refresh)))

(provide 'markdown-table-formulas)
;;; markdown-table-formulas.el ends here
