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
;; Evaluate spreadsheet-style formulas in GitHub-flavored Markdown pipe
;; tables without converting them to Org tables.
;;
;; Put formulas in an HTML comment immediately after the table:
;;
;;   | Item   | Qty | Price | Total |
;;   |--------|----:|------:|------:|
;;   | Widget |   2 | 10.00 |       |
;;   | Gadget |   3 | 20.00 |       |
;;   | Total  |     |       |       |
;;   <!-- TBLFM: D2=B2*C2; D3=B3*C3; D4=SUM(D2:D3) -->
;;
;; A1 references use column letters and 1-based rows, with the header row
;; as row 1 and the delimiter row not counted.  Org-style references are
;; also accepted, so this works too:
;;
;;   <!-- TBLFM: @2$4=($2*$3)::@3$4=($2*$3)::@>$4=sum(@2$4..@-1$4) -->
;;
;; A range destination fills relative references:
;;
;;   <!-- TBLFM: D2:D3=B2*C2; D4=SUM(D2:D3) -->
;;
;; A column-only destination applies to every body row:
;;
;;   <!-- TBLFM: $4=$2*$3 -->
;;
;; A variable on the left creates a matrix (or scalar) that other
;; formulas can use.  A bare column reference makes the body rows
;; of that column an N-by-1 matrix; a range makes the rectangle:
;;
;;   <!-- TBLFM: var1=$2; var2=@2$3..+2+1; D2=SUM(var1); D3=var2 -->
;;
;; `var2' is the rectangle from @2$3 to the cell two rows and one
;; column further on, i.e. rows 2..4 and columns 3..4.  A single
;; cell reference makes a 1-by-1 matrix, so `var1=$2' is a column
;; vector and `var1=$2$' is the whole column, header included.
;; A variable may also hold an expression, e.g. `doubled=$2*2', and
;; is then evaluated as a matrix expression.  In a cell formula a
;; bare variable evaluates to its first element; use SUM, MIN, MAX,
;; AVERAGE and the other aggregating functions to reduce a matrix.
;;
;; Supported: + - * / ^, comparisons, & concatenation, parentheses,
;; A1 ranges (A1:B3), Org-style ranges (@I..@-1), and functions SUM,
;; AVERAGE/AVG/MEAN, MIN, MAX, COUNT, COUNTA, PRODUCT, MEDIAN, STDEV,
;; STDEVP, ROUND, ABS, SQRT, POWER, MOD, EXP, LN, LOG, LOG10, INT,
;; TRUNC, FLOOR, CEILING, SIGN, PI, CONCAT/CONCATENATE, LEN, UPPER,
;; LOWER, TRIM, IF, IFERROR, AND, OR, NOT, ROWS, COLS/COLUMNS,
;; INDEX/AT, TRANSPOSE, CUMSUM.
;;
;; Matrix variables may be defined in TBLFM comments:
;;
;;   var1=$2                    ; body rows of column 2 (N-by-1)
;;   var2=@2$3..+2+1            ; rectangle from @2$3 to @4$4
;;   var3=@2$3..@4$4            ; explicit range form
;;
;; Variables may be used in formulas (e.g. SUM(var1)).  Matrix
;; comparisons and IF are elementwise, e.g.
;;   var1=@2$2..@+0$2
;;   var2=@2$5..@+0$5
;;   $7=if($4<0, sum(if(var1=$2, var2, 0)), 0)
;;
;; In a variable expression a bare column reference like `$2' is the
;; whole body column; use `@+0$2' to refer to the current row's cell,
;; e.g. `varBuyQty=if(varT=@+0$2, if(varQ>0, varQ, 0), 0)'.
;;
;; Commands:
;;   M-x markdown-table-formulas-evaluate
;;   M-x markdown-table-formulas-evaluate-buffer
;;   M-x markdown-table-formulas-toggle
;;   M-x markdown-table-formulas-mode
;;
;;; Code:

(require 'cl-lib)
(require 'hideshow)
(require 'rx)
(require 'subr-x)

;; Hideshow folds HTML comments.  Markdown has no hideshow block
;; syntax, so use a block-start regexp that never matches.
(add-to-list 'hs-special-modes-alist
             '(markdown-mode "\\`hs-no-block\\'" "-->" "<!--" nil nil))

(defgroup markdown-table-formulas nil
  "Formulas in Markdown pipe tables."
  :group 'markdown)

(defcustom markdown-table-formulas-number-format "%.10g"
  "Format string used for numeric formula results."
  :type 'string)

(defface markdown-table-formulas-delimiter-face
  '((t (:inherit font-lock-comment-delimiter-face)))
  "Face for HTML comment delimiters in TBLFM comments."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-keyword-face
  '((t (:inherit font-lock-keyword-face)))
  "Face for the TBLFM keyword."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-function-face
  '((t (:inherit font-lock-function-name-face)))
  "Face for function names in TBLFM formulas."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-reference-face
  '((t (:inherit font-lock-variable-name-face)))
  "Face for cell references and variables in TBLFM formulas."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-column-face
  '((t (:inherit font-lock-type-face)))
  "Face for `$' column markers in TBLFM formulas."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-row-face
  '((t (:inherit font-lock-constant-face)))
  "Face for `@' row markers in TBLFM formulas."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-constant-face
  '((t (:inherit font-lock-constant-face)))
  "Face for numbers and constants in TBLFM formulas."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-string-face
  '((t (:inherit font-lock-string-face)))
  "Face for string literals in TBLFM formulas."
  :group 'markdown-table-formulas)

(defface markdown-table-formulas-operator-face
  '((t (:inherit font-lock-builtin-face)))
  "Face for operators and punctuation in TBLFM formulas."
  :group 'markdown-table-formulas)

(define-error 'markdown-table-formulas-error "Markdown table formula error")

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

(defun markdown-table-formulas--delimiter-row-p (line)
  "Return non-nil if LINE is a Markdown table delimiter row."
  (let ((cells (markdown-table-formulas--split-row line)))
    (and cells
         (cl-every (lambda (c) (string-match-p "\\`:\?[-]+:\?\\'" c)) cells))))

(defun markdown-table-formulas--table-line-p (line)
  "Return non-nil if LINE looks like a pipe-table line."
  (and (not (string-blank-p line))
       (string-match-p "|" line)
       (not (string-match-p "\\`[ \t]*<!--" line))))

(defun markdown-table-formulas--formula-line-p (line)
  "Return non-nil if LINE starts a TBLFM comment."
  (string-match-p "\\`[ \t]*<!--[ \t]*TBLFM:" line))

(defun markdown-table-formulas--formula-content (line)
  "Extract the formula text from TBLFM comment LINE."
  (if (string-match "\\`[ \t]*<!--[ \t]*TBLFM:[ \t]*\\(.*?\\)[ \t]*-->[ \t]*\\'" line)
      (string-trim (match-string 1 line))
    (markdown-table-formulas--error "Malformed TBLFM comment: %s" line)))

(defun markdown-table-formulas--read-formula-blocks (start n)
  "Read TBLFM comments starting at line START, up to line N.
Return (CONTENTS . NEXT-LINE), where CONTENTS is a list of formula
content strings with the HTML comment markers removed.  A comment may
span multiple lines and end with `-->' on its own line."
  (let ((line start)
        (contents nil))
    (while (and (<= line n)
                (markdown-table-formulas--formula-line-p (markdown-table-formulas--line-string line)))
      (let* ((s (markdown-table-formulas--line-string line))
             (body (if (string-match "\\`[ \t]*<!--[ \t]*TBLFM:[ \t]*\\(.*\\)\\'" s)
                       (match-string 1 s)
                     (markdown-table-formulas--error "Malformed TBLFM comment: %s" s)))
             (closed nil))
        (if (string-match "\\`\\(.*?\\)[ \t]*-->[ \t]*\\'" body)
            (progn
              (push (match-string 1 body) contents)
              (setq closed t))
          (push body contents))
        (setq line (1+ line))
        (while (and (not closed) (<= line n))
          (let ((s2 (markdown-table-formulas--line-string line)))
            (if (string-match "\\`\\(.*?\\)[ \t]*-->[ \t]*\\'" s2)
                (progn
                  (push (match-string 1 s2) contents)
                  (setq closed t))
              (push s2 contents)))
          (setq line (1+ line)))
        (unless closed
          (markdown-table-formulas--error "Unterminated TBLFM comment"))))
    (cons (nreverse contents) line)))

(defun markdown-table-formulas--alignments (delimiter-cells)
  "Return column alignments parsed from DELIMITER-CELLS."
  (mapcar (lambda (c)
            (cond ((and (string-prefix-p ":" c) (string-suffix-p ":" c)) 'c)
                  ((string-prefix-p ":" c) 'l)
                  ((string-suffix-p ":" c) 'r)
                  (t 'd)))
          delimiter-cells))

(defun markdown-table-formulas--find-table-at-point ()
  "Find the Markdown table at point and its following TBLFM comments.
Return a plist with :header (nil for a headerless table), :headerless,
:delimiter, :body-start, :body-end, :formula-lines, and :indent."
  (let* ((ln (line-number-at-pos))
         (n (markdown-table-formulas--line-count))
         (cur (markdown-table-formulas--line-string ln)))
    ;; If point is on a TBLFM comment opening, continuation, or closing
    ;; line, locate the comment opener and use the table above it.
    (unless (markdown-table-formulas--table-line-p cur)
      (let ((i (if (string-match-p "\\`[ \t]*-->[ \t]*\\'" cur)
                   (1- ln)
                 ln))
            opener)
        (while (and (>= i 1) (not opener)
                    (not (string-match-p "-->" (markdown-table-formulas--line-string i))))
          (when (markdown-table-formulas--formula-line-p (markdown-table-formulas--line-string i))
            (setq opener i))
          (setq i (1- i)))
        (when opener
          (setq ln (1- opener)))))
    (when (or (< ln 1) (not (markdown-table-formulas--table-line-p (markdown-table-formulas--line-string ln))))
      (markdown-table-formulas--error "No table at point"))
    (let ((top ln) (bottom ln))
      (while (and (> top 1) (markdown-table-formulas--table-line-p (markdown-table-formulas--line-string (1- top))))
        (setq top (1- top)))
      (while (and (< bottom n) (markdown-table-formulas--table-line-p (markdown-table-formulas--line-string (1+ bottom))))
        (setq bottom (1+ bottom)))
      (let* ((headerless (markdown-table-formulas--delimiter-row-p (markdown-table-formulas--line-string top)))
             (delim
              (if headerless top
                (let ((i (1+ top)) found)
                  (while (and (<= i bottom) (not found))
                    (if (markdown-table-formulas--delimiter-row-p (markdown-table-formulas--line-string i))
                        (setq found i)
                      (setq i (1+ i))))
                  found))))
        (unless delim
          (markdown-table-formulas--error "No Markdown table delimiter row at point"))
        (let* ((header (unless headerless (1- delim)))
               (body-end bottom)
               (fline (1+ body-end))
               (blocks (markdown-table-formulas--read-formula-blocks fline n))
               (formula-lines (car blocks)))
          (unless (cl-some (lambda (s) (not (string-blank-p s))) formula-lines)
            (markdown-table-formulas--error "No TBLFM comment immediately after table"))
          (let ((indent (save-excursion
                          (markdown-table-formulas--goto-line (or header delim))
                          (if (looking-at "[ \t]*") (match-string 0) ""))))
            (list :header header
                  :headerless headerless
                  :delimiter delim
                  :body-start (1+ delim)
                  :body-end body-end
                  :formula-lines formula-lines
                  :indent indent)))))))

(defun markdown-table-formulas--heading-name (line)
  "Return the text of ATX heading LINE, or nil."
  (when (string-match "\\`[ \t]*#+[ \t]+\\(.*?\\)[ \t]*#*[ \t]*\\'" line)
    (let ((name (string-trim (match-string 1 line))))
      (unless (string-empty-p name) name))))

(defun markdown-table-formulas--table-name-above (top-line)
  "Return the nearest heading name above TOP-LINE, or nil."
  (let ((i (1- top-line)) name)
    (while (and (>= i 1) (not name))
      (setq name (markdown-table-formulas--heading-name (markdown-table-formulas--line-string i)))
      (setq i (1- i)))
    name))

(defun markdown-table-formulas--find-named-table (name)
  "Find the table whose nearest preceding heading is NAME.
Return (INFO . TABLE), or nil if not found."
  (let ((n (markdown-table-formulas--line-count))
        (i 1) found)
    (while (and (<= i n) (not found))
      (if (markdown-table-formulas--delimiter-row-p (markdown-table-formulas--line-string i))
          (let ((top i) (bottom i))
            (while (and (> top 1)
                        (markdown-table-formulas--table-line-p (markdown-table-formulas--line-string (1- top))))
              (setq top (1- top)))
            (while (and (< bottom n)
                        (markdown-table-formulas--table-line-p (markdown-table-formulas--line-string (1+ bottom))))
              (setq bottom (1+ bottom)))
            (let* ((headerless (markdown-table-formulas--delimiter-row-p (markdown-table-formulas--line-string top)))
                   (delim
                    (if headerless top
                      (let ((k (1+ top)) d)
                        (while (and (<= k bottom) (not d))
                          (if (markdown-table-formulas--delimiter-row-p (markdown-table-formulas--line-string k))
                              (setq d k)
                            (setq k (1+ k))))
                        d))))
              (when (and delim (equal (markdown-table-formulas--table-name-above top) name))
                (let* ((fline (1+ bottom))
                       (blocks (condition-case nil
                                   (markdown-table-formulas--read-formula-blocks fline n)
                                 (markdown-table-formulas-error nil)))
                       (formula-lines (car blocks))
                       (header (unless headerless (1- delim)))
                       (info (list :header header
                                   :headerless headerless
                                   :delimiter delim
                                   :body-start (1+ delim)
                                   :body-end bottom
                                   :formula-lines formula-lines
                                   :indent (save-excursion
                                             (markdown-table-formulas--goto-line (or header delim))
                                             (if (looking-at "[ \t]*")
                                                 (match-string 0) "")))))
                  (setq found (cons info (markdown-table-formulas--read-table info))))))
            (setq i (1+ bottom)))
        (setq i (1+ i))))
    found))

(defun markdown-table-formulas--read-table (info)
  "Read the table described by INFO into a plist."
  (let* ((header-line (plist-get info :header))
         (header (and header-line
                      (markdown-table-formulas--split-row (markdown-table-formulas--line-string header-line))))
         (delim (markdown-table-formulas--split-row (markdown-table-formulas--line-string (plist-get info :delimiter))))
         (aligns (vconcat (markdown-table-formulas--alignments delim)))
         (body (cl-loop for ln from (plist-get info :body-start)
                        to (plist-get info :body-end)
                        collect (markdown-table-formulas--split-row (markdown-table-formulas--line-string ln))))
         (all (if header (cons header body) body))
         (ncols (apply #'max 1 (mapcar #'length (cons delim all))))
         (rows (vconcat
                (mapcar (lambda (r)
                          (vconcat (append r (make-list (- ncols (length r)) ""))))
                        all))))
    (list :rows rows :aligns aligns :ncols ncols :info info)))

(defun markdown-table-formulas--table-cell (table r c)
  "Return the raw cell string at row R, column C in TABLE."
  (let ((rows (plist-get table :rows)))
    (unless (and (>= r 1) (<= r (length rows))
                 (>= c 1) (<= c (plist-get table :ncols)))
      (markdown-table-formulas--error "Cell reference out of range: row %d, column %d" r c))
    (aref (aref rows (1- r)) (1- c))))

(defun markdown-table-formulas--set-table-cell (table r c value)
  "Set row R, column C of TABLE to VALUE."
  (aset (aref (plist-get table :rows) (1- r)) (1- c) value))

;;; Tokenizer and parser

(defun markdown-table-formulas--col-number (letters)
  "Convert spreadsheet column LETTERS to a 1-based number."
  (let ((n 0))
    (dolist (c (string-to-list (upcase letters)))
      (setq n (+ (* n 26) (1+ (- c ?A)))))
    n))

(defun markdown-table-formulas--read-digits (s i)
  "Read digits from string S starting at index I."
  (let ((j i) (len (length s)))
    (while (and (< j len) (>= (aref s j) ?0) (<= (aref s j) ?9))
      (setq j (1+ j)))
    (when (> j i)
      (cons (string-to-number (substring s i j)) j))))

(defun markdown-table-formulas--read-row-spec (s i)
  "Read an Org-style row spec from S at index I."
  (let ((len (length s)))
    (when (>= i len) (markdown-table-formulas--error "Expected row spec after @"))
    (let ((c (aref s i)))
      (cond
       ((eq c ?<) (cons '(:kind first) (1+ i)))
       ((eq c ?>) (cons '(:kind last) (1+ i)))
       ((memq c '(?I ?i)) (cons '(:kind body-first) (1+ i)))
       ((memq c '(?+ ?-))
        (let ((d (markdown-table-formulas--read-digits s (1+ i))))
          (unless d (markdown-table-formulas--error "Expected digits after %c" c))
          (cons (list :kind 'rel :n (if (eq c ?-) (- (car d)) (car d)))
                (cdr d))))
       ((and (>= c ?0) (<= c ?9))
        (let ((d (markdown-table-formulas--read-digits s i)))
          (cons (list :kind 'abs :n (car d)) (cdr d))))
       (t (markdown-table-formulas--error "Invalid row spec after @"))))))

(defun markdown-table-formulas--read-col-spec (s i)
  "Read an Org-style column spec from S at index I."
  (let ((len (length s)))
    (when (>= i len) (markdown-table-formulas--error "Expected column spec after $"))
    (let ((c (aref s i)))
      (cond
       ((eq c ?<) (cons '(:kind first) (1+ i)))
       ((eq c ?>) (cons '(:kind last) (1+ i)))
       ((memq c '(?+ ?-))
        (let ((d (markdown-table-formulas--read-digits s (1+ i))))
          (unless d (markdown-table-formulas--error "Expected digits after %c" c))
          (cons (list :kind 'rel :n (if (eq c ?-) (- (car d)) (car d)))
                (cdr d))))
       ((and (>= c ?0) (<= c ?9))
        (let ((d (markdown-table-formulas--read-digits s i)))
          (cons (list :kind 'abs :n (car d)) (cdr d))))
       (t (markdown-table-formulas--error "Invalid column spec after $"))))))

(defvar markdown-table-formulas--known-variables nil
  "Hash table of known variable names during parsing.")

(defun markdown-table-formulas--tokenize (s)
  "Tokenize formula string S into a list of tokens."
  (let ((i 0) (len (length s)) tokens)
    (while (< i len)
      (let ((c (aref s i)))
        (cond
         ((memq c '(?\s ?\t ?\n ?\r))
          (setq i (1+ i)))
         ((or (and (>= c ?0) (<= c ?9))
              (and (eq c ?.) (< (1+ i) len)
                   (>= (aref s (1+ i)) ?0) (<= (aref s (1+ i)) ?9)))
          (string-match "\\(?:[0-9]+\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][+-]?[0-9]+\\)?" s i)
          (push (list 'num (string-to-number (match-string 0 s))) tokens)
          (setq i (match-end 0)))
         ((eq c ?\")
          (let ((j (1+ i)) out)
            (while (and (< j len) (not (eq (aref s j) ?\")))
              (if (and (eq (aref s j) ?\\) (< (1+ j) len))
                  (let ((n (aref s (1+ j))))
                    (push (cond ((eq n ?n) ?\n) ((eq n ?t) ?\t) (t n)) out)
                    (setq j (+ j 2)))
                (push (aref s j) out)
                (setq j (1+ j))))
            (unless (< j len) (markdown-table-formulas--error "Unterminated string literal"))
            (push (list 'str (apply #'string (nreverse out))) tokens)
            (setq i (1+ j))))
         ((eq c ?@)
          (let* ((r (markdown-table-formulas--read-row-spec s (1+ i)))
                 (j (cdr r))
                 (cs nil))
            (when (and (< j len) (eq (aref s j) ?$))
              (let ((cc (markdown-table-formulas--read-col-spec s (1+ j))))
                (setq cs (car cc) j (cdr cc))))
            (push (list 'ref (list :kind 'org :row-spec (car r) :col-spec cs)) tokens)
            (setq i j)))
         ((eq c ?$)
          (let ((j (1+ i)))
            (if (and (< j len)
                     (let ((d (aref s j)))
                       (or (and (>= d ?A) (<= d ?Z))
                           (and (>= d ?a) (<= d ?z)))))
                (let* ((start j) (k j))
                  (while (and (< k len)
                              (let ((d (aref s k)))
                                (or (and (>= d ?A) (<= d ?Z))
                                    (and (>= d ?a) (<= d ?z)))))
                    (setq k (1+ k)))
                  (let* ((letters (substring s start k))
                         (col (markdown-table-formulas--col-number letters))
                         (row-abs nil)
                         (l k))
                    (when (and (< l len) (eq (aref s l) ?$))
                      (setq row-abs t l (1+ l)))
                    (let ((d (markdown-table-formulas--read-digits s l)))
                      (unless d (markdown-table-formulas--error "Expected row number in A1 reference"))
                      (push (list 'ref (list :kind 'a1 :row (car d) :col col
                                             :row-abs row-abs :col-abs t))
                            tokens)
                      (setq i (cdr d)))))
              (let ((cc (markdown-table-formulas--read-col-spec s (1+ i))))
                (push (list 'ref (list :kind 'org :row-spec nil :col-spec (car cc)))
                      tokens)
                (setq i (cdr cc))))))
         ((or (and (>= c ?A) (<= c ?Z))
              (and (>= c ?a) (<= c ?z))
              (eq c ?_))
          (let* ((_ (string-match "[A-Za-z_][A-Za-z0-9_]*" s i))
                 (start (match-beginning 0))
                 (end (match-end 0)))
            (unless (= start i) (markdown-table-formulas--error "Unexpected character: %c" c))
            (let ((word (substring s start end)))
              (cond
               ((and (< end len) (eq (aref s end) ?\())
                (push (list 'func word) tokens)
                (setq i end))
               ((and markdown-table-formulas--known-variables
                     (gethash (downcase word) markdown-table-formulas--known-variables))
                (push (list 'ident word) tokens)
                (setq i end))
               ((string-match-p "\\`[A-Za-z]+[0-9]+\\'" word)
                (let* ((split (string-match "[0-9]" word))
                       (letters (substring word 0 split))
                       (digits (substring word split)))
                  (push (list 'ref (list :kind 'a1
                                         :row (string-to-number digits)
                                         :col (markdown-table-formulas--col-number letters)
                                         :row-abs nil :col-abs nil))
                        tokens)
                  (setq i end)))
               ((and (string-match-p "\\`[A-Za-z]+\\'" word)
                     (< end len) (eq (aref s end) ?$)
                     (< (1+ end) len)
                     (let ((d (aref s (1+ end)))) (and (>= d ?0) (<= d ?9))))
                (let ((d (markdown-table-formulas--read-digits s (1+ end))))
                  (push (list 'ref (list :kind 'a1
                                         :row (car d)
                                         :col (markdown-table-formulas--col-number word)
                                         :row-abs t :col-abs nil))
                        tokens)
                  (setq i (cdr d))))
               ((member (upcase word) '("TRUE" "FALSE" "PI"))
                (push (list 'const (intern (downcase word))) tokens)
                (setq i end))
               (t
                (push (list 'ident word) tokens)
                (setq i end))))))
         ((and (< (1+ i) len)
               (member (substring s i (+ i 2)) '("<=" ">=" "<>" "!=" "..")))
          (push (list 'op (substring s i (+ i 2))) tokens)
          (setq i (+ i 2)))
         ((string-match-p "[+*/^&(),:=<>-]" (char-to-string c))
          (push (list 'op (char-to-string c)) tokens)
          (setq i (1+ i)))
         (t (markdown-table-formulas--error "Unexpected character: %c" c)))))
    (nreverse (cons (list 'eof) tokens))))

(defvar markdown-table-formulas--tokens nil
  "List of tokens for the formula currently being parsed.")
(defvar markdown-table-formulas--token-pos 0
  "Current position in `markdown-table-formulas--tokens'.")

(defun markdown-table-formulas--peek ()
  "Return the current token."
  (nth markdown-table-formulas--token-pos markdown-table-formulas--tokens))
(defun markdown-table-formulas--next ()
  "Consume and return the current token."
  (prog1 (nth markdown-table-formulas--token-pos markdown-table-formulas--tokens)
    (setq markdown-table-formulas--token-pos (1+ markdown-table-formulas--token-pos))))
(defun markdown-table-formulas--peek-op (op)
  "Return non-nil if the current token is operator OP."
  (let ((tok (markdown-table-formulas--peek)))
    (and (eq (car tok) 'op) (equal (cadr tok) op))))

(defun markdown-table-formulas--parse-range-offset ()
  "Parse a signed integer offset in a range such as `+2+1'."
  (let ((sign 1))
    (cond ((markdown-table-formulas--peek-op "-") (setq sign -1) (markdown-table-formulas--next))
          ((markdown-table-formulas--peek-op "+") (markdown-table-formulas--next)))
    (let ((tok (markdown-table-formulas--next)))
      (unless (eq (car tok) 'num)
        (markdown-table-formulas--error "Expected numeric range offset: %S" tok))
      (* sign (cadr tok)))))

(defun markdown-table-formulas--parse-primary ()
  "Parse a primary expression."
  (let ((tok (markdown-table-formulas--next)))
    (pcase (car tok)
      ('num (cons 'num (cadr tok)))
      ('str (cons 'str (cadr tok)))
      ('const (cons 'const (cadr tok)))
      ('ident (cons 'ident (cadr tok)))
      ('ref
       (let ((r1 (cadr tok)))
         (if (or (markdown-table-formulas--peek-op "..") (markdown-table-formulas--peek-op ":"))
             (progn
               (markdown-table-formulas--next)
               (if (and (eq (plist-get r1 :kind) 'org)
                        (or (markdown-table-formulas--peek-op "+") (markdown-table-formulas--peek-op "-")))
                   (let ((dr (markdown-table-formulas--parse-range-offset))
                         (dc (if (or (markdown-table-formulas--peek-op "+")
                                     (markdown-table-formulas--peek-op "-"))
                                 (markdown-table-formulas--parse-range-offset)
                               0)))
                     (cons 'range
                           (list r1
                                 (list :kind 'delta :base r1
                                       :dr dr :dc dc))))
                 (let ((tok2 (markdown-table-formulas--next)))
                   (unless (eq (car tok2) 'ref)
                     (markdown-table-formulas--error "Expected cell reference after range operator"))
                   (cons 'range (list r1 (cadr tok2))))))
           (cons 'ref r1))))
      ('func
       (unless (markdown-table-formulas--peek-op "(")
         (markdown-table-formulas--error "Expected '(' after function %s" (cadr tok)))
       (markdown-table-formulas--next)
       (let (args)
         (unless (markdown-table-formulas--peek-op ")")
           (push (markdown-table-formulas--parse-expr) args)
           (while (markdown-table-formulas--peek-op ",")
             (markdown-table-formulas--next)
             (push (markdown-table-formulas--parse-expr) args)))
         (unless (markdown-table-formulas--peek-op ")")
           (markdown-table-formulas--error "Expected ')' after function arguments"))
         (markdown-table-formulas--next)
         (list 'call (upcase (cadr tok)) (nreverse args))))
      ('op
       (if (equal (cadr tok) "(")
           (progn
             (let ((e (markdown-table-formulas--parse-expr)))
               (unless (markdown-table-formulas--peek-op ")")
                 (markdown-table-formulas--error "Expected ')'"))
               (markdown-table-formulas--next)
               e))
         (markdown-table-formulas--error "Unexpected operator: %s" (cadr tok))))
      (_ (markdown-table-formulas--error "Unexpected token in formula")))))

(defun markdown-table-formulas--parse-unary ()
  "Parse a unary expression."
  (if (or (markdown-table-formulas--peek-op "+") (markdown-table-formulas--peek-op "-"))
      (let ((op (cadr (markdown-table-formulas--next))))
        (list 'un op (markdown-table-formulas--parse-unary)))
    (markdown-table-formulas--parse-primary)))

(defun markdown-table-formulas--parse-power ()
  "Parse an exponentiation expression."
  (let ((left (markdown-table-formulas--parse-unary)))
    (if (markdown-table-formulas--peek-op "^")
        (progn (markdown-table-formulas--next) (list 'bin "^" left (markdown-table-formulas--parse-power)))
      left)))

(defun markdown-table-formulas--parse-mul ()
  "Parse a multiplication or division expression."
  (let ((left (markdown-table-formulas--parse-power)))
    (while (or (markdown-table-formulas--peek-op "*") (markdown-table-formulas--peek-op "/"))
      (let ((op (cadr (markdown-table-formulas--next))))
        (setq left (list 'bin op left (markdown-table-formulas--parse-power)))))
    left))

(defun markdown-table-formulas--parse-add ()
  "Parse an addition or subtraction expression."
  (let ((left (markdown-table-formulas--parse-mul)))
    (while (or (markdown-table-formulas--peek-op "+") (markdown-table-formulas--peek-op "-"))
      (let ((op (cadr (markdown-table-formulas--next))))
        (setq left (list 'bin op left (markdown-table-formulas--parse-mul)))))
    left))

(defun markdown-table-formulas--parse-concat ()
  "Parse a string concatenation expression."
  (let ((left (markdown-table-formulas--parse-add)))
    (while (markdown-table-formulas--peek-op "&")
      (markdown-table-formulas--next)
      (setq left (list 'bin "&" left (markdown-table-formulas--parse-add))))
    left))

(defun markdown-table-formulas--parse-expr ()
  "Parse a formula expression."
  (let ((left (markdown-table-formulas--parse-concat)))
    (while (let ((tok (markdown-table-formulas--peek)))
             (and (eq (car tok) 'op)
                  (member (cadr tok) '("=" "<>" "!=" "<" ">" "<=" ">="))))
      (let ((op (cadr (markdown-table-formulas--next))))
        (setq left (list 'bin op left (markdown-table-formulas--parse-concat)))))
    left))

(defun markdown-table-formulas--parse-string (s)
  "Parse formula string S into an expression node."
  (let ((markdown-table-formulas--tokens (markdown-table-formulas--tokenize s))
        (markdown-table-formulas--token-pos 0))
    (let ((node (markdown-table-formulas--parse-expr)))
      (unless (eq (car (markdown-table-formulas--peek)) 'eof)
        (markdown-table-formulas--error "Unexpected trailing input in formula: %s" s))
      node)))

;;; Formula parsing and evaluation

(defun markdown-table-formulas--split-formulas (str)
  "Split STR on top-level `;' or `::' separators."
  (let ((i 0) (len (length str)) (depth 0) (in-str nil) (esc nil)
        (start 0) parts)
    (while (< i len)
      (let ((c (aref str i)))
        (cond
         (in-str
          (cond (esc (setq esc nil))
                ((eq c ?\\) (setq esc t))
                ((eq c ?\") (setq in-str nil))))
         ((eq c ?\") (setq in-str t))
         ((eq c ?\() (setq depth (1+ depth)))
         ((eq c ?\)) (setq depth (max 0 (1- depth))))
         ((and (= depth 0) (eq c ?\;))
          (push (string-trim (substring str start i)) parts)
          (setq start (1+ i)))
         ((and (= depth 0) (eq c ?:) (< (1+ i) len)
               (eq (aref str (1+ i)) ?:))
          (push (string-trim (substring str start i)) parts)
          (setq i (1+ i) start (1+ i)))))
      (setq i (1+ i)))
    (push (string-trim (substring str start)) parts)
    (cl-remove-if #'string-empty-p (nreverse parts))))

(defun markdown-table-formulas--find-assignment-eq (str)
  "Return index of the top-level assignment `=' in STR, or nil.
A `:' range separator is not an assignment, and neither is a
comparison `=' inside parentheses."
  (let ((i 0) (len (length str)) (depth 0) (in-str nil) (esc nil) found)
    (while (and (< i len) (not found))
      (let ((c (aref str i)))
        (cond
         (in-str
          (cond (esc (setq esc nil))
                ((eq c ?\\) (setq esc t))
                ((eq c ?\") (setq in-str nil))))
         ((eq c ?\") (setq in-str t))
         ((eq c ?\() (setq depth (1+ depth)))
         ((eq c ?\)) (setq depth (max 0 (1- depth))))
         ((and (= depth 0) (eq c ?=))
          (let ((prev (if (> i 0) (aref str (1- i)) nil))
                (next (if (< (1+ i) len) (aref str (1+ i)) nil)))
            (unless (or (memq prev '(?< ?> ?! ?=)) (eq next ?=))
              (setq found i))))))
      (setq i (1+ i)))
    found))

(defun markdown-table-formulas--parse-dest-node (s)
  "Parse destination string S into a reference or range node."
  (let ((markdown-table-formulas--tokens (markdown-table-formulas--tokenize s))
        (markdown-table-formulas--token-pos 0))
    (let ((node (markdown-table-formulas--parse-primary)))
      (unless (eq (car (markdown-table-formulas--peek)) 'eof)
        (markdown-table-formulas--error "Invalid destination: %s" s))
      (unless (memq (car node) '(ref range))
        (markdown-table-formulas--error "Invalid destination: %s" s))
      node)))

(defun markdown-table-formulas--resolve-dest-row (spec nrows)
  "Resolve destination row SPEC against NROWS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('first 1)
    ('last nrows)
    ('body-first 2)
    ('rel (markdown-table-formulas--error "Relative row is not allowed in a destination"))
    (_ (markdown-table-formulas--error "Invalid destination row"))))

(defun markdown-table-formulas--resolve-dest-col (spec ncols)
  "Resolve destination column SPEC against NCOLS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('first 1)
    ('last ncols)
    ('rel (markdown-table-formulas--error "Relative column is not allowed in a destination"))
    (_ (markdown-table-formulas--error "Invalid destination column"))))

(defun markdown-table-formulas--column-dest-p (dest)
  "Return non-nil if DEST is a column-only Org-style destination."
  (and (eq (car dest) 'ref)
       (let ((ref (cdr dest)))
         (and (eq (plist-get ref :kind) 'org)
              (null (plist-get ref :row-spec))
              (not (null (plist-get ref :col-spec)))))))

(defun markdown-table-formulas--resolve-dest-ref (ref nrows ncols)
  "Resolve destination reference REF against NROWS and NCOLS."
  (pcase (plist-get ref :kind)
    ('a1 (cons (plist-get ref :row) (plist-get ref :col)))
    ('org
     (let ((rs (plist-get ref :row-spec))
           (cs (plist-get ref :col-spec)))
       (unless (and rs cs)
         (markdown-table-formulas--error "Destination needs both row and column"))
       (cons (markdown-table-formulas--resolve-dest-row rs nrows)
             (markdown-table-formulas--resolve-dest-col cs ncols))))
    (_ (markdown-table-formulas--error "Invalid destination reference"))))

(defun markdown-table-formulas--dest-cells (node nrows ncols)
  "Return destination cells for NODE within NROWS by NCOLS table."
  (let (cells)
    (pcase (car node)
      ('ref
       (if (markdown-table-formulas--column-dest-p node)
           (let ((ref (cdr node)))
             (unless (>= nrows 2)
               (markdown-table-formulas--error "Column formula needs at least one body row"))
             (let ((col (markdown-table-formulas--resolve-dest-col
                         (plist-get ref :col-spec) ncols)))
               (setq cells (cl-loop for r from 2 to nrows
                                    collect (cons r col)))))
         (let ((ref (cdr node)))
           (when (and (eq (plist-get ref :kind) 'org)
                      (plist-get ref :row-spec)
                      (null (plist-get ref :col-spec)))
             (markdown-table-formulas--error "Destination needs a column"))
           (setq cells (list (markdown-table-formulas--resolve-dest-ref ref nrows ncols))))))
      ('range
       (let* ((r1 (markdown-table-formulas--resolve-dest-ref (nth 0 (cdr node)) nrows ncols))
              (r2 (markdown-table-formulas--resolve-dest-ref (nth 1 (cdr node)) nrows ncols))
              (rmin (min (car r1) (car r2))) (rmax (max (car r1) (car r2)))
              (cmin (min (cdr r1) (cdr r2))) (cmax (max (cdr r1) (cdr r2))))
         (cl-loop for r from rmin to rmax do
                  (cl-loop for c from cmin to cmax do
                           (push (cons r c) cells)))
         (setq cells (nreverse cells))))
      (_ (markdown-table-formulas--error "Invalid destination")))
    (dolist (cell cells)
      (unless (and (>= (car cell) 1) (<= (car cell) nrows)
                   (>= (cdr cell) 1) (<= (cdr cell) ncols))
        (markdown-table-formulas--error "Destination out of range: row %d, column %d"
                    (car cell) (cdr cell))))
    cells))

(defun markdown-table-formulas--variable-lhs-p (lhs nrows ncols)
  "Return non-nil if LHS names a variable for an NROWS by NCOLS table.
A name containing a lowercase letter or underscore is a variable.
An all-uppercase name is a variable only when it is not itself a
valid cell destination (e.g. `D4'), so `var1' and `DOUBLE' are
variables while `D4' is a cell."
  (let* ((case-fold-search nil)
         (name-ok (and (string-match-p "\\`[A-Za-z_][A-Za-z0-9_]*\\'" lhs)
                      (or (string-match-p "[a-z_]" lhs)
                          (not (condition-case nil
                                   (progn
                                     (markdown-table-formulas--dest-cells (markdown-table-formulas--parse-dest-node lhs)
                                                      nrows ncols)
                                     t)
                                 (markdown-table-formulas-error nil)))))))
    (if name-ok t nil)))

(defun markdown-table-formulas--var-def-kind (node)
  "Classify variable RHS NODE as `scalar, `column, `range, or `expr.
A bare Org-style column reference (no row spec) is a column; a
single cell reference is a 1-by-1 range; anything else is an
expression to be evaluated in matrix mode."
  (pcase (car node)
    ('ref (let ((ref (cdr node)))
            (if (and (eq (plist-get ref :kind) 'org)
                     (null (plist-get ref :row-spec))
                     (plist-get ref :col-spec))
                'column
              'range)))
    ('range 'range)
    (_ 'expr)))

(defun markdown-table-formulas--parse-assignments (formula-lines nrows ncols)
  "Parse FORMULA-LINES into assignments for NROWS by NCOLS table."
  (let (parsed known)
    (dolist (line formula-lines)
      (dolist (part (markdown-table-formulas--split-formulas line))
        (push (cons part (markdown-table-formulas--find-assignment-eq part)) parsed)))
    (setq parsed (nreverse parsed))
    ;; Collect variable names first so identifiers in all formulas are
    ;; tokenized as variables instead of A1-style cell references.
    (dolist (entry parsed)
      (when (cdr entry)
        (let* ((part (car entry))
               (eqpos (cdr entry))
               (lhs (string-trim (substring part 0 eqpos))))
          (when (markdown-table-formulas--variable-lhs-p lhs nrows ncols)
            (push (downcase lhs) known)))))
    (let ((markdown-table-formulas--known-variables (make-hash-table :test 'equal))
          assignments)
      (dolist (name known)
        (puthash name t markdown-table-formulas--known-variables))
      (dolist (entry parsed)
        (let* ((part (car entry))
               (eqpos (cdr entry)))
          (unless eqpos
            (markdown-table-formulas--error "Missing '=' in formula: %s" part))
          (let* ((lhs (string-trim (substring part 0 eqpos)))
                 (rhs (string-trim (substring part (1+ eqpos))))
                 (var-name (and (markdown-table-formulas--variable-lhs-p lhs nrows ncols)
                                (downcase lhs))))
            (if var-name
                (let ((expr (markdown-table-formulas--parse-string rhs)))
                  (push (list :variable var-name
                              :kind (markdown-table-formulas--var-def-kind expr)
                              :expr expr
                              :text rhs)
                        assignments))
              (let* ((dest (markdown-table-formulas--parse-dest-node lhs))
                     (cells (markdown-table-formulas--dest-cells dest nrows ncols))
                     (anchor (car cells))
                     (expr (markdown-table-formulas--parse-string rhs)))
                (push (list :anchor-row (car anchor)
                            :anchor-col (cdr anchor)
                            :cells cells
                            :expr expr
                            :text rhs)
                      assignments))))))
      (nreverse assignments))))

(defvar markdown-table-formulas--table nil
  "Current table being evaluated.")
(defvar markdown-table-formulas--formulas nil
  "Hash table of cell formulas being evaluated.")
(defvar markdown-table-formulas--memo nil
  "Hash table of cached cell values.")
(defvar markdown-table-formulas--stack nil
  "Stack of cells currently being evaluated.")
(defvar markdown-table-formulas--var-defs nil
  "Hash table of variable definitions.")
(defvar markdown-table-formulas--var-memo nil
  "Hash table of cached variable values.")
(defvar markdown-table-formulas--var-stack nil
  "Stack of variables currently being evaluated.")
(defvar markdown-table-formulas--matrix-mode nil
  "Non-nil while evaluating expression as a matrix.")
(defconst markdown-table-formulas--empty 'markdown-table-formulas--empty
  "Sentinel value representing an empty table cell.")
(defconst markdown-table-formulas--missing 'markdown-table-formulas--missing
  "Sentinel value for missing cache entries.")
(defconst markdown-table-formulas--pi 3.141592653589793
  "The mathematical constant pi.")

(cl-defstruct (markdown-table-formulas--matrix (:constructor markdown-table-formulas--matrix-create (rows))
                          (:copier nil))
  rows)

(defun markdown-table-formulas--parse-number (s)
  "Parse string S as a number, or return nil."
  (let ((trimmed (string-trim s)))
    (when (and (not (string-empty-p trimmed))
               (string-match-p
                "\\`[+-]?\\(?:[0-9][0-9,]*\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][+-]?[0-9]+\\)?\\'"
                trimmed))
      (string-to-number (replace-regexp-in-string "," "" trimmed)))))

(defun markdown-table-formulas--raw-cell-value (r c)
  "Return raw scalar value at row R, column C."
  (let ((raw (markdown-table-formulas--table-cell markdown-table-formulas--table r c)))
    (if (string-empty-p (string-trim raw))
        markdown-table-formulas--empty
      (let ((s (replace-regexp-in-string (regexp-quote "\\|") "|" raw)))
        (or (markdown-table-formulas--parse-number s) s)))))

(defun markdown-table-formulas--cell-value (r c)
  "Return evaluated value at row R, column C."
  (let* ((key (cons r c))
         (cached (gethash key markdown-table-formulas--memo markdown-table-formulas--missing)))
    (cond
     ((not (eq cached markdown-table-formulas--missing)) cached)
     ((not (gethash key markdown-table-formulas--formulas))
      (markdown-table-formulas--raw-cell-value r c))
     (t
      (when (member key markdown-table-formulas--stack)
        (markdown-table-formulas--error "Circular formula reference at row %d, column %d" r c))
      (let ((markdown-table-formulas--stack (cons key markdown-table-formulas--stack))
            (a (gethash key markdown-table-formulas--formulas)))
        (let ((v (markdown-table-formulas--eval-node (plist-get a :expr) r c
                                 (plist-get a :anchor-row)
                                 (plist-get a :anchor-col))))
          (puthash key v markdown-table-formulas--memo)
          v))))))

(defun markdown-table-formulas--resolve-row-spec (spec dr nrows)
  "Resolve row SPEC relative to DR in a table with NROWS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('rel (+ dr (plist-get spec :n)))
    ('first 1)
    ('last nrows)
    ('body-first 2)
    (_ (markdown-table-formulas--error "Invalid row spec"))))

(defun markdown-table-formulas--resolve-col-spec (spec dc ncols)
  "Resolve column SPEC relative to DC in a table with NCOLS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('rel (+ dc (plist-get spec :n)))
    ('first 1)
    ('last ncols)
    (_ (markdown-table-formulas--error "Invalid column spec"))))

(defun markdown-table-formulas--resolve-ref (ref dr dc ar ac)
  "Resolve reference REF with current DR/DC and anchor AR/AC."
  (if (eq (plist-get ref :kind) 'delta)
      (let* ((base (markdown-table-formulas--resolve-ref (plist-get ref :base) dr dc ar ac))
             (nrows (length (plist-get markdown-table-formulas--table :rows)))
             (ncols (plist-get markdown-table-formulas--table :ncols))
             (row (+ (car base) (plist-get ref :dr)))
             (col (+ (cdr base) (plist-get ref :dc))))
        (unless (and (>= row 1) (<= row nrows) (>= col 1) (<= col ncols))
          (markdown-table-formulas--error "Cell reference out of range: row %d, column %d" row col))
        (cons row col))
    (let* ((nrows (length (plist-get markdown-table-formulas--table :rows)))
           (ncols (plist-get markdown-table-formulas--table :ncols))
           (row (pcase (plist-get ref :kind)
                ('a1 (if (plist-get ref :row-abs)
                         (plist-get ref :row)
                       (+ dr (- (plist-get ref :row) ar))))
                ('org (let ((rs (plist-get ref :row-spec)))
                        (if (null rs) dr (markdown-table-formulas--resolve-row-spec rs dr nrows))))
                (_ (markdown-table-formulas--error "Invalid reference"))))
         (col (pcase (plist-get ref :kind)
                ('a1 (if (plist-get ref :col-abs)
                         (plist-get ref :col)
                       (+ dc (- (plist-get ref :col) ac))))
                ('org (let ((cs (plist-get ref :col-spec)))
                        (if (null cs) dc (markdown-table-formulas--resolve-col-spec cs dc ncols))))
                (_ (markdown-table-formulas--error "Invalid reference")))))
      (unless (and (>= row 1) (<= row nrows) (>= col 1) (<= col ncols))
        (markdown-table-formulas--error "Cell reference out of range: row %d, column %d" row col))
      (cons row col))))

(defun markdown-table-formulas--flatten-value (v)
  "Flatten V, a scalar, range list, or matrix, into a list of scalar values."
  (cond
   ((markdown-table-formulas--matrix-p v)
    (cl-loop for row in (markdown-table-formulas--matrix-rows v)
             append (cl-loop for x in row append (markdown-table-formulas--flatten-value x))))
   ((listp v)
    (cl-loop for x in v append (markdown-table-formulas--flatten-value x)))
   (t (list v))))

(defun markdown-table-formulas--matrix-dims (m)
  "Return (ROWS . COLS) for matrix M."
  (let ((rows (markdown-table-formulas--matrix-rows m)))
    (cons (length rows)
          (if rows (length (car rows)) 0))))

(defun markdown-table-formulas--matrix-cell-at (v i j)
  "Return cell at zero-based row I, column J of V, broadcasting scalars."
  (if (markdown-table-formulas--matrix-p v)
      (nth j (nth i (markdown-table-formulas--matrix-rows v)))
    v))

(defun markdown-table-formulas--table-body-start-row ()
  "Return the first body row number for the current table."
  (if (plist-get (plist-get markdown-table-formulas--table :info) :headerless) 1 2))

(defun markdown-table-formulas--column-matrix (col)
  "Return the body rows of COL as an N-by-1 matrix."
  (let* ((nrows (length (plist-get markdown-table-formulas--table :rows)))
         (start (markdown-table-formulas--table-body-start-row)))
    (markdown-table-formulas--matrix-create
     (cl-loop for r from start to nrows
              collect (list (markdown-table-formulas--cell-value r col))))))

(defun markdown-table-formulas--range-matrix (r1 r2)
  "Return the rectangle between resolved cells R1 and R2 as a matrix."
  (let ((rmin (min (car r1) (car r2)))
        (rmax (max (car r1) (car r2)))
        (cmin (min (cdr r1) (cdr r2)))
        (cmax (max (cdr r1) (cdr r2))))
    (markdown-table-formulas--matrix-create
     (cl-loop for r from rmin to rmax
              collect (cl-loop for c from cmin to cmax
                               collect (markdown-table-formulas--cell-value r c))))))

(defun markdown-table-formulas--eval-as-matrix (node dr dc ar ac)
  "Evaluate NODE at DR/DC and anchor AR/AC as a matrix."
  (let ((markdown-table-formulas--matrix-mode t))
    (markdown-table-formulas--eval-node node dr dc ar ac)))

(defun markdown-table-formulas--variable-value (name &optional dr dc ar ac)
  "Return the value of matrix/scalar variable NAME.
A `column definition evaluates to the body rows of the column as an
N-by-1 matrix, a `range definition to the rectangle, and an
`expr definition to the matrix expression.  Relative references are
resolved against the current formula cell DR, DC, AR, and AC.  The result
is always a matrix (or a scalar, if the expression was scalar)."
  (let* ((dr (or dr 1))
         (dc (or dc 1))
         (ar (or ar 1))
         (ac (or ac 1))
         (vname (downcase name))
         (cache-key (list vname dr dc ar ac))
         (cached (and markdown-table-formulas--var-memo
                      (gethash cache-key markdown-table-formulas--var-memo markdown-table-formulas--missing))))
    (cond
     ((not (eq cached markdown-table-formulas--missing)) cached)
     ((or (null markdown-table-formulas--var-defs) (not (gethash vname markdown-table-formulas--var-defs)))
      (markdown-table-formulas--error "Unknown variable: %s" name))
     ((member vname markdown-table-formulas--var-stack)
      (markdown-table-formulas--error "Circular variable reference: %s" name))
     (t
      (let* ((markdown-table-formulas--var-stack (cons vname markdown-table-formulas--var-stack))
             (def (gethash vname markdown-table-formulas--var-defs))
             (markdown-table-formulas--matrix-mode t)
             (v (pcase (plist-get def :kind)
                  ('column
                   (markdown-table-formulas--column-matrix
                    (markdown-table-formulas--resolve-col-spec
                     (plist-get (cdr (plist-get def :expr)) :col-spec)
                     1 (plist-get markdown-table-formulas--table :ncols))))
                  ('range
                   (let ((cell (markdown-table-formulas--eval-node
                                (plist-get def :expr) dr dc ar ac)))
                     (if (markdown-table-formulas--matrix-p cell)
                         cell
                       (markdown-table-formulas--matrix-create (list (list cell))))))
                  (_ (markdown-table-formulas--eval-node (plist-get def :expr)
                                     dr dc ar ac)))))
        (puthash cache-key v markdown-table-formulas--var-memo)
        v)))))

(defun markdown-table-formulas--install-assignments (assignments formulas vars)
  "Install cell formulas into FORMULAS and variables into VARS from ASSIGNMENTS."
  (dolist (a assignments)
    (if (plist-get a :variable)
        (puthash (plist-get a :variable) a vars)
      (dolist (cell (plist-get a :cells))
        (puthash cell a formulas)))))

(defun markdown-table-formulas--format-number (x)
  "Format number X using the configured number format."
  (let ((s (format markdown-table-formulas-number-format x)))
    (if (equal s "-0") "0" s)))

(defun markdown-table-formulas--to-number (v)
  "Coerce value V to a number."
  (cond ((numberp v) v)
        ((eq v markdown-table-formulas--empty) 0)
        ((stringp v) (or (markdown-table-formulas--parse-number v)
                         (markdown-table-formulas--error "Not a number: %s" v)))
        (t (markdown-table-formulas--error "Not a number"))))

(defun markdown-table-formulas--to-string (v)
  "Coerce value V to a display string."
  (cond ((eq v markdown-table-formulas--empty) "")
        ((numberp v) (markdown-table-formulas--format-number v))
        ((stringp v) v)
        (t (format "%s" v))))

(defun markdown-table-formulas--maybe-number (v)
  "Return V as a number if possible, otherwise nil."
  (cond ((numberp v) v)
        ((stringp v) (markdown-table-formulas--parse-number v))
        (t nil)))

(defun markdown-table-formulas--truthy (v)
  "Return non-nil if value V is truthy."
  (cond ((numberp v) (not (zerop v)))
        ((eq v markdown-table-formulas--empty) nil)
        ((stringp v)
         (let ((s (downcase (string-trim v))))
           (and (not (string-empty-p s))
                (not (equal s "false"))
                (not (equal s "0")))))
        ((markdown-table-formulas--matrix-p v)
         (let ((cells (markdown-table-formulas--flatten-value v)))
           (cond ((null cells) nil)
                 ((null (cdr cells)) (markdown-table-formulas--truthy (car cells)))
                 (t (cl-some #'markdown-table-formulas--truthy cells)))))
        (t (and v t))))

(defun markdown-table-formulas--compare (op l r)
  "Compare L and R using operator OP."
  (let* ((ln (markdown-table-formulas--maybe-number l))
         (rn (markdown-table-formulas--maybe-number r))
         (cmp (if (and ln rn)
                  (cond ((< ln rn) -1) ((> ln rn) 1) (t 0))
                (let ((ls (markdown-table-formulas--to-string l))
                      (rs (markdown-table-formulas--to-string r)))
                  (cond ((string< ls rs) -1) ((string> ls rs) 1) (t 0))))))
    (pcase op
      ("=" (zerop cmp))
      ("<>" (not (zerop cmp)))
      ("!=" (not (zerop cmp)))
      ("<" (< cmp 0))
      (">" (> cmp 0))
      ("<=" (<= cmp 0))
      (">=" (>= cmp 0))
      (_ (markdown-table-formulas--error "Unknown comparison: %s" op)))))

(defun markdown-table-formulas--scalar-bin (op a b)
  "Evaluate scalar binary OP on A and B."
  (pcase op
    ("+" (+ a b))
    ("-" (- a b))
    ("*" (* a b))
    ("/" (if (zerop b)
             (markdown-table-formulas--error "Division by zero")
           (/ (float a) b)))
    ("^" (expt a b))
    (_ (markdown-table-formulas--error "Unknown operator: %s" op))))

(defun markdown-table-formulas--eval-scalar-bin (op l r)
  "Evaluate binary OP on scalar operands L and R."
  (cond
   ((member op '("+" "-" "*" "/" "^"))
    (markdown-table-formulas--scalar-bin op (markdown-table-formulas--to-number l) (markdown-table-formulas--to-number r)))
   ((equal op "&") (concat (markdown-table-formulas--to-string l) (markdown-table-formulas--to-string r)))
   ((member op '("=" "<>" "!=" "<" ">" "<=" ">="))
    (markdown-table-formulas--compare op l r))
   (t (markdown-table-formulas--error "Unknown operator: %s" op))))

(defun markdown-table-formulas--eval-bin (op l r)
  "Evaluate binary OP on L and R, broadcasting matrices elementwise."
  (if (or (markdown-table-formulas--matrix-p l) (markdown-table-formulas--matrix-p r))
      (let ((dims (if (markdown-table-formulas--matrix-p l)
                      (markdown-table-formulas--matrix-dims l)
                    (markdown-table-formulas--matrix-dims r))))
        (when (and (markdown-table-formulas--matrix-p l) (markdown-table-formulas--matrix-p r)
                   (not (equal dims (markdown-table-formulas--matrix-dims r))))
          (markdown-table-formulas--error "Matrix dimensions differ: %d by %d vs %d by %d"
                      (car dims) (cdr dims)
                      (car (markdown-table-formulas--matrix-dims r))
                      (cdr (markdown-table-formulas--matrix-dims r))))
        (markdown-table-formulas--matrix-create
         (cl-loop for i below (car dims) collect
                  (cl-loop for j below (cdr dims) collect
                           (markdown-table-formulas--eval-scalar-bin
                            op
                            (markdown-table-formulas--matrix-cell-at l i j)
                            (markdown-table-formulas--matrix-cell-at r i j))))))
    (markdown-table-formulas--eval-scalar-bin op l r)))

(defun markdown-table-formulas--eval-node (node dr dc ar ac)
  "Evaluate expression NODE at DR/DC with anchor AR/AC."
  (pcase (car node)
    ('num (cdr node))
    ('str (cdr node))
    ('const (pcase (cdr node)
              ('pi markdown-table-formulas--pi)
              ('true 1)
              ('false 0)
              (_ (markdown-table-formulas--error "Unknown constant"))))
    ('ident (markdown-table-formulas--variable-value (cdr node) dr dc ar ac))
    ('ref
     (let* ((ref (cdr node))
            (cell (markdown-table-formulas--resolve-ref ref dr dc ar ac)))
       (if (and markdown-table-formulas--matrix-mode
                (eq (plist-get ref :kind) 'org)
                (null (plist-get ref :row-spec))
                (plist-get ref :col-spec))
           (markdown-table-formulas--column-matrix (cdr cell))
         (markdown-table-formulas--cell-value (car cell) (cdr cell)))))
    ('range
     (let ((m (markdown-table-formulas--range-matrix
               (markdown-table-formulas--resolve-ref (nth 0 (cdr node)) dr dc ar ac)
               (markdown-table-formulas--resolve-ref (nth 1 (cdr node)) dr dc ar ac))))
       (if markdown-table-formulas--matrix-mode m (markdown-table-formulas--flatten-value m))))
    ('un
     (let ((v (markdown-table-formulas--eval-node (nth 2 node) dr dc ar ac)))
       (if (markdown-table-formulas--matrix-p v)
           (markdown-table-formulas--matrix-create
            (mapcar (lambda (row)
                      (mapcar (lambda (x)
                                (if (equal (nth 1 node) "-")
                                    (- (markdown-table-formulas--to-number x))
                                  (markdown-table-formulas--to-number x)))
                              row))
                    (markdown-table-formulas--matrix-rows v)))
         (let ((n (markdown-table-formulas--to-number v)))
           (if (equal (nth 1 node) "-") (- n) n)))))
    ('bin
     (markdown-table-formulas--eval-bin (nth 1 node)
                    (markdown-table-formulas--eval-node (nth 2 node) dr dc ar ac)
                    (markdown-table-formulas--eval-node (nth 3 node) dr dc ar ac)))
    ('call (markdown-table-formulas--eval-call (nth 1 node) (nth 2 node) dr dc ar ac))
    (_ (markdown-table-formulas--error "Invalid formula expression"))))

(defun markdown-table-formulas--eval-args-flat (args dr dc ar ac)
  "Evaluate ARGS at DR/DC and anchor AR/AC, flattening matrices and ranges."
  (let (vals)
    (dolist (a args)
      (let ((v (markdown-table-formulas--eval-node a dr dc ar ac)))
        (dolist (x (markdown-table-formulas--flatten-value v))
          (push x vals))))
    (nreverse vals)))

(defun markdown-table-formulas--numeric-values (vals)
  "Return numeric values from VALS."
  (let (out)
    (dolist (v vals)
      (dolist (x (markdown-table-formulas--flatten-value v))
        (let ((n (markdown-table-formulas--maybe-number x)))
          (when n (push n out)))))
    (nreverse out)))

(defun markdown-table-formulas--round (x digits)
  "Round X to DIGITS decimal places."
  (let* ((factor (expt 10 digits))
         (scaled (* x factor))
         (rounded (if (>= scaled 0)
                      (floor (+ scaled 0.5))
                    (ceiling (- scaled 0.5)))))
    (/ (float rounded) factor)))

(defun markdown-table-formulas--eval-call (name args dr dc ar ac)
  "Evaluate function call NAME with ARGS at DR/DC and anchor AR/AC."
  (cond
   ((equal name "IF")
    (unless (>= (length args) 2)
      (markdown-table-formulas--error "IF needs at least 2 arguments"))
    (let ((cond-v (markdown-table-formulas--eval-node (nth 0 args) dr dc ar ac)))
      (if (markdown-table-formulas--matrix-p cond-v)
          (let* ((dims (markdown-table-formulas--matrix-dims cond-v))
                 (then-v (markdown-table-formulas--eval-node (nth 1 args) dr dc ar ac))
                 (else-v (if (nth 2 args)
                             (markdown-table-formulas--eval-node (nth 2 args) dr dc ar ac)
                           markdown-table-formulas--empty)))
            (when (and (markdown-table-formulas--matrix-p then-v)
                       (not (equal dims (markdown-table-formulas--matrix-dims then-v))))
              (markdown-table-formulas--error "IF branch dimensions differ from condition"))
            (when (and (markdown-table-formulas--matrix-p else-v)
                       (not (equal dims (markdown-table-formulas--matrix-dims else-v))))
              (markdown-table-formulas--error "IF branch dimensions differ from condition"))
            (markdown-table-formulas--matrix-create
             (cl-loop for i below (car dims) collect
                      (cl-loop for j below (cdr dims) collect
                               (if (markdown-table-formulas--truthy
                                    (markdown-table-formulas--matrix-cell-at cond-v i j))
                                   (markdown-table-formulas--matrix-cell-at then-v i j)
                                 (markdown-table-formulas--matrix-cell-at else-v i j))))))
        (if (markdown-table-formulas--truthy cond-v)
            (markdown-table-formulas--eval-node (nth 1 args) dr dc ar ac)
          (if (nth 2 args)
              (markdown-table-formulas--eval-node (nth 2 args) dr dc ar ac)
            markdown-table-formulas--empty)))))
   ((equal name "IFERROR")
    (unless (>= (length args) 2)
      (markdown-table-formulas--error "IFERROR needs 2 arguments"))
    (condition-case nil
        (markdown-table-formulas--eval-node (nth 0 args) dr dc ar ac)
      (markdown-table-formulas-error
       (markdown-table-formulas--eval-node (nth 1 args) dr dc ar ac))
      (arith-error
       (markdown-table-formulas--eval-node (nth 1 args) dr dc ar ac))))
   ((equal name "IFS")
    (unless (and (>= (length args) 2) (cl-evenp (length args)))
      (markdown-table-formulas--error "IFS needs condition/value pairs"))
    (let ((rest args) result found)
      (while (and rest (not found))
        (if (markdown-table-formulas--truthy (markdown-table-formulas--eval-node (car rest) dr dc ar ac))
            (setq result (markdown-table-formulas--eval-node (cadr rest) dr dc ar ac)
                  found t)
          (setq rest (cddr rest))))
      (if found result markdown-table-formulas--empty)))
   ((equal name "SWITCH")
    (unless (>= (length args) 2)
      (markdown-table-formulas--error "SWITCH needs a value and at least one argument"))
    (let* ((target (markdown-table-formulas--eval-node (car args) dr dc ar ac))
           (rest (cdr args))
           (has-default (cl-oddp (length rest)))
           (default (and has-default (car (last rest))))
           (pairs (if has-default (butlast rest) rest))
           result found)
      (while (and pairs (not found))
        (let ((case-val (markdown-table-formulas--eval-node (car pairs) dr dc ar ac)))
          (if (markdown-table-formulas--compare "=" target case-val)
              (setq result (markdown-table-formulas--eval-node (cadr pairs) dr dc ar ac)
                    found t)
            (setq pairs (cddr pairs)))))
      (cond (found result)
            (default (markdown-table-formulas--eval-node default dr dc ar ac))
            (t markdown-table-formulas--empty))))
   ((member name '("AND" "OR"))
    (let ((vals (markdown-table-formulas--eval-args-flat args dr dc ar ac)))
      (if (equal name "AND")
          (if (cl-every #'markdown-table-formulas--truthy vals) 1 0)
        (if (cl-some #'markdown-table-formulas--truthy vals) 1 0))))
   ((equal name "CUMSUM")
    (unless (= (length args) 1)
      (markdown-table-formulas--error "CUMSUM needs 1 argument"))
    (let ((v (markdown-table-formulas--eval-as-matrix (nth 0 args) dr dc ar ac)))
      (cond
       ((markdown-table-formulas--matrix-p v)
        (let ((running 0))
          (markdown-table-formulas--matrix-create
           (mapcar (lambda (row)
                     (mapcar (lambda (cell)
                               (setq running
                                     (+ running (markdown-table-formulas--to-number cell)))
                               running)
                             row))
                   (markdown-table-formulas--matrix-rows v)))))
       ((listp v)
        (let ((running 0))
          (mapcar (lambda (cell)
                    (setq running (+ running (markdown-table-formulas--to-number cell)))
                    running)
                  v)))
       (t (markdown-table-formulas--to-number v)))))
   ((member name '("ROWS" "COLS" "COLUMNS"))
    (unless (= (length args) 1)
      (markdown-table-formulas--error "%s needs 1 argument" name))
    (let ((v (markdown-table-formulas--eval-as-matrix (nth 0 args) dr dc ar ac)))
      (cond
       ((markdown-table-formulas--matrix-p v)
        (let ((dims (markdown-table-formulas--matrix-dims v)))
          (if (equal name "ROWS") (car dims) (cdr dims))))
       ((listp v)
        (if (equal name "ROWS") 1 (length v)))
       (t (if (equal name "ROWS") 1 1)))))
   ((member name '("INDEX" "AT"))
    (unless (and (>= (length args) 2) (<= (length args) 3))
      (markdown-table-formulas--error "%s needs 2 or 3 arguments" name))
    (let* ((v (markdown-table-formulas--eval-as-matrix (nth 0 args) dr dc ar ac))
           (row (truncate (markdown-table-formulas--to-number
                           (markdown-table-formulas--eval-node (nth 1 args) dr dc ar ac))))
           (col (if (nth 2 args)
                    (truncate (markdown-table-formulas--to-number
                               (markdown-table-formulas--eval-node (nth 2 args) dr dc ar ac)))
                  1)))
      (cond
       ((markdown-table-formulas--matrix-p v)
        (let* ((rows (markdown-table-formulas--matrix-rows v))
               (nrows (length rows))
               (ncols (if rows (length (car rows)) 0)))
          (unless (and (>= row 1) (<= row nrows)
                       (>= col 1) (<= col ncols))
            (markdown-table-formulas--error "INDEX out of range: row %d, column %d" row col))
          (nth (1- col) (nth (1- row) rows))))
       ((listp v)
        (if (and (= col 1) (>= row 1) (<= row (length v)))
            (nth (1- row) v)
          (markdown-table-formulas--error "INDEX out of range: row %d, column %d" row col)))
       (t (if (and (= row 1) (= col 1))
              v
            (markdown-table-formulas--error "INDEX out of range: row %d, column %d" row col))))))
   ((equal name "TRANSPOSE")
    (unless (= (length args) 1)
      (markdown-table-formulas--error "TRANSPOSE needs 1 argument"))
    (let ((v (markdown-table-formulas--eval-as-matrix (nth 0 args) dr dc ar ac)))
      (if (not (markdown-table-formulas--matrix-p v))
          (if (listp v)
              (markdown-table-formulas--matrix-create (mapcar #'list v))
            v)
        (let* ((rows (markdown-table-formulas--matrix-rows v))
               (nrows (length rows))
               (ncols (if rows (length (car rows)) 0)))
          (markdown-table-formulas--matrix-create
           (cl-loop for c below ncols collect
                    (cl-loop for r below nrows collect
                             (nth c (nth r rows)))))))))
   ((equal name "REMOTE")
    (unless (= (length args) 2)
      (markdown-table-formulas--error "REMOTE needs 2 arguments"))
    (let* ((name-node (nth 0 args))
           (table-name (pcase (car name-node)
                         ('ident (cdr name-node))
                         ('str (cdr name-node))
                         (_ (markdown-table-formulas--error
                             "REMOTE table name must be an identifier or string"))))
           (ref-node (nth 1 args))
           (found (markdown-table-formulas--find-named-table table-name)))
      (unless found
        (markdown-table-formulas--error "Unknown table in REMOTE: %s" table-name))
      (let* ((info (car found))
             (remote-table (cdr found))
             (nrows (length (plist-get remote-table :rows)))
             (ncols (plist-get remote-table :ncols))
             (remote-assignments
              (condition-case nil
                  (markdown-table-formulas--parse-assignments
                   (plist-get info :formula-lines) nrows ncols)
                (markdown-table-formulas-error nil))))
        (let ((markdown-table-formulas--table remote-table)
              (markdown-table-formulas--formulas (make-hash-table :test 'equal))
              (markdown-table-formulas--memo (make-hash-table :test 'equal))
              (markdown-table-formulas--stack markdown-table-formulas--stack)
              (markdown-table-formulas--var-defs (make-hash-table :test 'equal))
              (markdown-table-formulas--var-memo (make-hash-table :test 'equal))
              (markdown-table-formulas--var-stack nil)
              (markdown-table-formulas--matrix-mode markdown-table-formulas--matrix-mode))
          (markdown-table-formulas--install-assignments remote-assignments
                                    markdown-table-formulas--formulas markdown-table-formulas--var-defs)
          (markdown-table-formulas--eval-node ref-node 1 1 1 1)))))
   (t
    (let ((vals (markdown-table-formulas--eval-args-flat args dr dc ar ac)))
      (cond
       ((member name '("SUM" "VSUM"))
        (apply #'+ (markdown-table-formulas--numeric-values vals)))
       ((member name '("AVERAGE" "AVG" "MEAN" "VAVG" "VMEAN"))
        (let ((ns (markdown-table-formulas--numeric-values vals)))
          (unless ns (markdown-table-formulas--error "AVERAGE of no numeric values"))
          (/ (apply #'+ ns) (float (length ns)))))
       ((member name '("MIN" "VMIN"))
        (let ((ns (markdown-table-formulas--numeric-values vals)))
          (if ns (apply #'min ns) 0)))
       ((member name '("MAX" "VMAX"))
        (let ((ns (markdown-table-formulas--numeric-values vals)))
          (if ns (apply #'max ns) 0)))
       ((equal name "COUNT")
        (length (markdown-table-formulas--numeric-values vals)))
       ((equal name "COUNTA")
        (cl-count-if (lambda (v) (not (eq v markdown-table-formulas--empty))) vals))
       ((equal name "PRODUCT")
        (let ((ns (markdown-table-formulas--numeric-values vals)))
          (if ns (apply #'* ns) 1)))
       ((equal name "MEDIAN")
        (let* ((ns (sort (markdown-table-formulas--numeric-values vals) #'<))
               (n (length ns)))
          (unless ns (markdown-table-formulas--error "MEDIAN of no numeric values"))
          (if (cl-oddp n)
              (nth (/ n 2) ns)
            (/ (+ (nth (1- (/ n 2)) ns) (nth (/ n 2) ns)) 2.0))))
       ((member name '("STDEV" "STDEVP"))
        (let* ((ns (markdown-table-formulas--numeric-values vals))
               (n (length ns))
               (mean (if ns (/ (apply #'+ ns) (float n)) 0)))
          (when (or (zerop n) (and (equal name "STDEV") (< n 2)))
            (markdown-table-formulas--error "%s needs enough numeric values" name))
          (let ((ss (apply #'+ (mapcar (lambda (x) (expt (- x mean) 2)) ns))))
            (sqrt (/ ss (if (equal name "STDEV") (1- n) n))))))
       ((equal name "ROUND")
        (let ((x (markdown-table-formulas--to-number (nth 0 vals)))
              (d (if (nth 1 vals)
                     (truncate (markdown-table-formulas--to-number (nth 1 vals)))
                   0)))
          (markdown-table-formulas--round x d)))
       ((equal name "ABS") (abs (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "SQRT") (sqrt (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "POWER")
        (expt (markdown-table-formulas--to-number (nth 0 vals))
              (markdown-table-formulas--to-number (nth 1 vals))))
       ((equal name "MOD")
        (let ((a (markdown-table-formulas--to-number (nth 0 vals)))
              (b (markdown-table-formulas--to-number (nth 1 vals))))
          (if (zerop b) (markdown-table-formulas--error "MOD by zero") (mod a b))))
       ((equal name "EXP") (exp (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "LN") (log (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "LOG")
        (let ((x (markdown-table-formulas--to-number (nth 0 vals)))
              (base (if (nth 1 vals) (markdown-table-formulas--to-number (nth 1 vals)) 10)))
          (/ (log x) (log base))))
       ((equal name "LOG10") (/ (log (markdown-table-formulas--to-number (nth 0 vals))) (log 10)))
       ((equal name "INT") (floor (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "TRUNC") (truncate (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "FLOOR") (floor (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "CEILING") (ceiling (markdown-table-formulas--to-number (nth 0 vals))))
       ((equal name "SIGN")
        (let ((x (markdown-table-formulas--to-number (nth 0 vals))))
          (cond ((> x 0) 1) ((< x 0) -1) (t 0))))
       ((equal name "PI") markdown-table-formulas--pi)
       ((member name '("CONCAT" "CONCATENATE"))
        (mapconcat #'markdown-table-formulas--to-string vals ""))
       ((equal name "LEN") (length (markdown-table-formulas--to-string (nth 0 vals))))
       ((equal name "UPPER") (upcase (markdown-table-formulas--to-string (nth 0 vals))))
       ((equal name "LOWER") (downcase (markdown-table-formulas--to-string (nth 0 vals))))
       ((equal name "TRIM") (string-trim (markdown-table-formulas--to-string (nth 0 vals))))
       ((equal name "NOT") (if (markdown-table-formulas--truthy (nth 0 vals)) 0 1))
       (t (markdown-table-formulas--error "Unknown function: %s" name)))))))

(defun markdown-table-formulas--evaluate-table (table assignments)
  "Evaluate ASSIGNMENTS against TABLE and return results."
  (let ((markdown-table-formulas--table table)
        (markdown-table-formulas--formulas (make-hash-table :test 'equal))
        (markdown-table-formulas--var-defs (make-hash-table :test 'equal))
        (markdown-table-formulas--var-memo (make-hash-table :test 'equal))
        (markdown-table-formulas--var-stack nil)
        (markdown-table-formulas--memo (make-hash-table :test 'equal))
        (markdown-table-formulas--stack nil)
        results)
    (markdown-table-formulas--install-assignments assignments markdown-table-formulas--formulas markdown-table-formulas--var-defs)
    (maphash (lambda (cell _a)
               (push (cons cell (markdown-table-formulas--cell-value (car cell) (cdr cell)))
                     results))
             markdown-table-formulas--formulas)
    results))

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

(defun markdown-table-formulas--write-results (table results)
  "Write RESULTS into TABLE cells."
  (dolist (entry results)
    (let ((cell (car entry))
          (v (cdr entry)))
      (when (markdown-table-formulas--matrix-p v)
        (let ((dims (markdown-table-formulas--matrix-dims v)))
          (if (and (= (car dims) 1) (= (cdr dims) 1))
              (setq v (car (car (markdown-table-formulas--matrix-rows v))))
            (markdown-table-formulas--error "Formula at row %d, column %d produced a %d-by-%d matrix; use an aggregate or INDEX"
                        (car cell) (cdr cell) (car dims) (cdr dims)))))
      (markdown-table-formulas--set-table-cell table (car cell) (cdr cell)
                           (markdown-table-formulas--escape-cell (markdown-table-formulas--to-string v))))))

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
  (let* ((rows (plist-get table :rows))
         (nrows (length rows))
         (ncols (plist-get table :ncols))
         (aligns (plist-get table :aligns))
         (widths (make-vector ncols 1)))
    (dotimes (c ncols)
      (dotimes (r nrows)
        (let ((w (markdown-table-formulas--string-width (aref (aref rows r) c))))
          (when (> w (aref widths c))
            (aset widths c w)))))
    (let ((indent (plist-get (plist-get table :info) :indent))
          lines)
      (dotimes (r nrows)
        (let (cells)
          (dotimes (c ncols)
            (let* ((align (if (< c (length aligns)) (aref aligns c) 'd))
                   (cell (markdown-table-formulas--pad-cell (aref (aref rows r) c)
                                        (aref widths c) align)))
              (push (concat " " cell " ") cells)))
          (push (concat indent "|"
                        (mapconcat #'identity (nreverse cells) "|")
                        "|")
                lines)))
      (setq lines (nreverse lines))
      (let (delim-cells)
        (dotimes (c ncols)
          (let* ((w (aref widths c))
                 (align (if (< c (length aligns)) (aref aligns c) 'd))
                 (d (pcase align
                      ('l (concat ":" (make-string w ?-) "-"))
                      ('r (concat "-" (make-string w ?-) ":"))
                      ('c (concat ":" (make-string w ?-) ":"))
                      (_ (concat "-" (make-string w ?-) "-")))))
            (push d delim-cells)))
        (setq delim-cells (nreverse delim-cells))
        (let ((delim-line (concat indent "|"
                                  (mapconcat #'identity delim-cells "|")
                                  "|")))
          (if (plist-get (plist-get table :info) :headerless)
              (setq lines (cons delim-line lines))
            (setq lines (append (list (nth 0 lines) delim-line)
                                (cdr lines))))))
      lines)))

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

;;; Commands

;;;###autoload
(defun markdown-table-formulas-evaluate ()
  "Evaluate TBLFM formulas for the Markdown table at point."
  (interactive)
  (condition-case err
      (save-excursion
        (let* ((info (markdown-table-formulas--find-table-at-point))
               (table (markdown-table-formulas--read-table info))
               (nrows (length (plist-get table :rows)))
               (ncols (plist-get table :ncols))
               (assignments (markdown-table-formulas--parse-assignments
                             (plist-get info :formula-lines) nrows ncols))
               (results (markdown-table-formulas--evaluate-table table assignments)))
          (markdown-table-formulas--write-results table results)
          (markdown-table-formulas--replace-table-lines info (markdown-table-formulas--align-table table))
          (message "Evaluated %d formula cell%s"
                   (length results)
                   (if (= (length results) 1) "" "s"))))
    (markdown-table-formulas-error
     (user-error "%s" (cadr err)))))

;;;###autoload
(defun markdown-table-formulas-evaluate-buffer ()
  "Evaluate TBLFM formulas for every Markdown table in the buffer."
  (interactive)
  (let ((n (markdown-table-formulas--line-count))
        (i 1)
        tables)
    ;; Collect table body lines immediately followed by a TBLFM comment.
    (while (<= i n)
      (when (and (> i 1)
                 (markdown-table-formulas--formula-line-p (markdown-table-formulas--line-string i))
                 (markdown-table-formulas--table-line-p (markdown-table-formulas--line-string (1- i))))
        (push (1- i) tables))
      (setq i (1+ i)))
    (setq tables (nreverse tables))
    (if (null tables)
        (user-error "No Markdown tables with TBLFM comments found")
      (dolist (line tables)
        (save-excursion
          (markdown-table-formulas--goto-line line)
          (markdown-table-formulas-evaluate)))
      (message "Evaluated %d table%s"
               (length tables)
               (if (= (length tables) 1) "" "s")))))

(declare-function markdown-cycle "markdown-mode")

(defconst markdown-table-formulas--font-lock-command-regexp
  "\\(<!--\\)\\([ \t]*\\)\\(TBLFM:\\)"
  "Regexp matching the opening of a TBLFM comment.")

(defconst markdown-table-formulas--font-lock-token-regexp
  (rx
   (or
    ;; 1: string literal
    (group (seq "\"" (zero-or-more (or (seq "\\" anychar)
                                       (not (any "\"\\\n")))) "\""))
    ;; 2: closing HTML comment delimiter
    (group "-->")
    ;; 3, 4: function name and opening parenthesis
    (seq (group (seq (any "A-Za-z_") (zero-or-more (any "A-Za-z0-9_"))))
         (group "("))
    ;; 5: boolean and constant names
    (seq (regexp "\\b")
         (group (or (regexp "[Tt][Rr][Uu][Ee]")
                    (regexp "[Ff][Aa][Ll][Ss][Ee]")
                    (regexp "[Pp][Ii]")))
         (regexp "\\b"))
    ;; 6: number literal
    (group (or (seq (one-or-more (any "0-9"))
                    (optional "." (zero-or-more (any "0-9")))
                    (optional (any "eE") (optional (any "+-"))
                              (one-or-more (any "0-9"))))
               (seq "." (one-or-more (any "0-9"))
                    (optional (any "eE") (optional (any "+-"))
                              (one-or-more (any "0-9"))))))
    ;; 7: row marker
    (group "@")
    ;; 8: column marker
    (group "$")
    ;; 9: cell reference, variable name, or identifier
    (group (seq (any "A-Za-z_") (zero-or-more (any "A-Za-z0-9_"))))
    ;; 10: operator or punctuation
    (group (or "<=" ">=" "<>" "!=" ".."
               (any "+*/^&(),:=<>;.-")))))
  "Regexp matching tokens inside a TBLFM comment body.")

(defun markdown-table-formulas--font-lock-prepare ()
  "Move to the start of a TBLFM body and return its comment end."
  (let* ((body-start (match-end 0))
         (end (save-match-data
                (save-excursion
                  (goto-char body-start)
                  (when (search-forward "-->" nil t)
                    (point))))))
    (goto-char body-start)
    (or end (line-end-position))))

(defconst markdown-table-formulas-font-lock-keywords
  `((,markdown-table-formulas--font-lock-command-regexp
     ;; Opening delimiter and TBLFM keyword.
     (1 'markdown-table-formulas-delimiter-face t t)
     (3 'markdown-table-formulas-keyword-face t t)
     ;; Tokens between the opening keyword and closing HTML delimiter.
     (,markdown-table-formulas--font-lock-token-regexp
      (markdown-table-formulas--font-lock-prepare)
      nil
      (1 'markdown-table-formulas-string-face t t)
      (2 'markdown-table-formulas-delimiter-face t t)
      (3 'markdown-table-formulas-function-face t t)
      (4 'markdown-table-formulas-operator-face t t)
      (5 'markdown-table-formulas-constant-face t t)
      (6 'markdown-table-formulas-constant-face t t)
      (7 'markdown-table-formulas-row-face t t)
      (8 'markdown-table-formulas-column-face t t)
      (9 'markdown-table-formulas-reference-face t t)
      (10 'markdown-table-formulas-operator-face t t))))
  "Font-lock keywords for TBLFM comments.")

(defun markdown-table-formulas--font-lock-refresh ()
  "Refresh font-lock in the current buffer."
  (when font-lock-mode
    (when (fboundp 'font-lock-flush)
      (font-lock-flush))
    (font-lock-ensure)))

(defun markdown-table-formulas--comment-beg ()
  "Return the beginning of the HTML comment at point, or nil."
  (when (bound-and-true-p hs-minor-mode)
    (or (nth 8 (syntax-ppss))
        (car (hs-inside-comment-p)))))

;;;###autoload
(defun markdown-table-formulas-toggle ()
  "Expand or collapse the HTML comment at point with hideshow.
Outside an HTML comment, run `markdown-cycle' when available."
  (interactive)
  (let ((beg (markdown-table-formulas--comment-beg)))
    (cond
     ((and beg (hs-already-hidden-p))
      (hs-show-block))
     (beg
      (save-excursion
        (goto-char beg)
        (hs-toggle-hiding)))
     (t
      (call-interactively (if (fboundp 'markdown-cycle)
                              #'markdown-cycle
                            #'indent-for-tab-command))))))

(defvar markdown-table-formulas-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "TAB") #'markdown-table-formulas-toggle)
    (define-key map (kbd "C-c C-c") #'markdown-table-formulas-evaluate)
    (define-key map (kbd "C-S-c C-S-c") #'markdown-table-formulas-evaluate-buffer)
    map)
  "Keymap for `markdown-table-formulas-mode'.")

;;;###autoload
(define-minor-mode markdown-table-formulas-mode
  "Minor mode for evaluating formulas in Markdown pipe tables.
TBLFM comments are folded on enable with hideshow; press TAB on an
HTML comment to collapse or expand it.
\\{markdown-table-formulas-mode-map}"
  :lighter " MTF"
  :keymap markdown-table-formulas-mode-map
  (if markdown-table-formulas-mode
      (progn
        (font-lock-add-keywords nil
                                markdown-table-formulas-font-lock-keywords)
        (markdown-table-formulas--font-lock-refresh)
        (hs-minor-mode 1)
        (save-excursion
          (let ((hs-c-start-regexp "<!--[ \t]*TBLFM:")
                (inhibit-message t))
            (hs-hide-all))))
    (font-lock-remove-keywords nil
                               markdown-table-formulas-font-lock-keywords)
    (markdown-table-formulas--font-lock-refresh)
    (when hs-minor-mode
      (let ((inhibit-message t))
        (hs-minor-mode -1)))))

(provide 'markdown-table-formulas)
;;; markdown-table-formulas.el ends here
