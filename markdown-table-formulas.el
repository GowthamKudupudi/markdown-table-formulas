;;; markdown-table-formulas.el --- Evaluate formulas in Markdown pipe tables -*- lexical-binding: t; -*-

;; Author: Gowtham Kudupudi <gowtham@ferryfair.com>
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
;;   M-x markdown-table-formulas-mode
;;
;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defgroup markdown-table-formulas nil
  "Formulas in Markdown pipe tables."
  :group 'markdown)

(defcustom markdown-table-formulas-number-format "%.10g"
  "Format string used for numeric formula results."
  :type 'string)

(define-error 'markdown-table-formulas-error "Markdown table formula error")

(defun mtf--error (fmt &rest args)
  (signal 'markdown-table-formulas-error (list (apply #'format fmt args))))

(defun mtf--line-string (n)
  "Return line N (1-based) of the current buffer without its newline."
  (save-excursion
    (goto-char (point-min))
    (forward-line (1- n))
    (buffer-substring-no-properties (line-beginning-position)
                                    (line-end-position))))

(defun mtf--line-count ()
  (save-excursion
    (goto-char (point-max))
    (line-number-at-pos)))

(defun mtf--goto-line (n)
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

(defun mtf--delimiter-row-p (line)
  "Return non-nil if LINE is a Markdown table delimiter row."
  (let ((cells (mtf--split-row line)))
    (and cells
         (cl-every (lambda (c) (string-match-p "\\`:\?[-]+:\?\\'" c)) cells))))

(defun mtf--table-line-p (line)
  "Return non-nil if LINE looks like a pipe-table line."
  (and (not (string-blank-p line))
       (string-match-p "|" line)
       (not (string-match-p "\\`[ \t]*<!--" line))))

(defun mtf--formula-line-p (line)
  (string-match-p "\\`[ \t]*<!--[ \t]*TBLFM:" line))

(defun mtf--formula-content (line)
  (if (string-match "\\`[ \t]*<!--[ \t]*TBLFM:[ \t]*\\(.*?\\)[ \t]*-->[ \t]*\\'" line)
      (string-trim (match-string 1 line))
    (mtf--error "Malformed TBLFM comment: %s" line)))

(defun mtf--read-formula-blocks (start n)
  "Read TBLFM comments starting at line START, up to line N.
Return (CONTENTS . NEXT-LINE), where CONTENTS is a list of formula
content strings with the HTML comment markers removed.  A comment may
span multiple lines and end with `-->' on its own line."
  (let ((line start)
        (contents nil))
    (while (and (<= line n)
                (mtf--formula-line-p (mtf--line-string line)))
      (let* ((s (mtf--line-string line))
             (body (if (string-match "\\`[ \t]*<!--[ \t]*TBLFM:[ \t]*\\(.*\\)\\'" s)
                       (match-string 1 s)
                     (mtf--error "Malformed TBLFM comment: %s" s)))
             (closed nil))
        (if (string-match "\\`\\(.*?\\)[ \t]*-->[ \t]*\\'" body)
            (progn
              (push (match-string 1 body) contents)
              (setq closed t))
          (push body contents))
        (setq line (1+ line))
        (while (and (not closed) (<= line n))
          (let ((s2 (mtf--line-string line)))
            (if (string-match "\\`\\(.*?\\)[ \t]*-->[ \t]*\\'" s2)
                (progn
                  (push (match-string 1 s2) contents)
                  (setq closed t))
              (push s2 contents)))
          (setq line (1+ line)))
        (unless closed
          (mtf--error "Unterminated TBLFM comment"))))
    (cons (nreverse contents) line)))

(defun mtf--alignments (delimiter-cells)
  (mapcar (lambda (c)
            (cond ((and (string-prefix-p ":" c) (string-suffix-p ":" c)) 'c)
                  ((string-prefix-p ":" c) 'l)
                  ((string-suffix-p ":" c) 'r)
                  (t 'd)))
          delimiter-cells))

(defun mtf--find-table-at-point ()
  "Find the Markdown table at point and its following TBLFM comments.
Return a plist with :header (nil for a headerless table), :headerless,
:delimiter, :body-start, :body-end, :formula-lines, and :indent."
  (let* ((ln (line-number-at-pos))
         (n (mtf--line-count))
         (cur (mtf--line-string ln)))
    ;; If point is on a TBLFM comment opening, continuation, or closing
    ;; line, locate the comment opener and use the table above it.
    (unless (mtf--table-line-p cur)
      (let ((i (if (string-match-p "\\`[ \t]*-->[ \t]*\\'" cur)
                   (1- ln)
                 ln))
            opener)
        (while (and (>= i 1) (not opener)
                    (not (string-match-p "-->" (mtf--line-string i))))
          (when (mtf--formula-line-p (mtf--line-string i))
            (setq opener i))
          (setq i (1- i)))
        (when opener
          (setq ln (1- opener)))))
    (when (or (< ln 1) (not (mtf--table-line-p (mtf--line-string ln))))
      (mtf--error "No table at point"))
    (let ((top ln) (bottom ln))
      (while (and (> top 1) (mtf--table-line-p (mtf--line-string (1- top))))
        (setq top (1- top)))
      (while (and (< bottom n) (mtf--table-line-p (mtf--line-string (1+ bottom))))
        (setq bottom (1+ bottom)))
      (let* ((headerless (mtf--delimiter-row-p (mtf--line-string top)))
             (delim
              (if headerless top
                (let ((i (1+ top)) found)
                  (while (and (<= i bottom) (not found))
                    (if (mtf--delimiter-row-p (mtf--line-string i))
                        (setq found i)
                      (setq i (1+ i))))
                  found))))
        (unless delim
          (mtf--error "No Markdown table delimiter row at point"))
        (let* ((header (unless headerless (1- delim)))
               (body-end bottom)
               (fline (1+ body-end))
               (blocks (mtf--read-formula-blocks fline n))
               (formula-lines (car blocks)))
          (unless (cl-some (lambda (s) (not (string-blank-p s))) formula-lines)
            (mtf--error "No TBLFM comment immediately after table"))
          (let ((indent (save-excursion
                          (mtf--goto-line (or header delim))
                          (if (looking-at "[ \t]*") (match-string 0) ""))))
            (list :header header
                  :headerless headerless
                  :delimiter delim
                  :body-start (1+ delim)
                  :body-end body-end
                  :formula-lines formula-lines
                  :indent indent)))))))

(defun mtf--heading-name (line)
  "Return the text of ATX heading LINE, or nil."
  (when (string-match "\\`[ \t]*#+[ \t]+\\(.*?\\)[ \t]*#*[ \t]*\\'" line)
    (let ((name (string-trim (match-string 1 line))))
      (unless (string-empty-p name) name))))

(defun mtf--table-name-above (top-line)
  "Return the nearest heading name above TOP-LINE, or nil."
  (let ((i (1- top-line)) name)
    (while (and (>= i 1) (not name))
      (setq name (mtf--heading-name (mtf--line-string i)))
      (setq i (1- i)))
    name))

(defun mtf--find-named-table (name)
  "Find the table whose nearest preceding heading is NAME.
Return (INFO . TABLE), or nil if not found."
  (let ((n (mtf--line-count))
        (i 1) found)
    (while (and (<= i n) (not found))
      (if (mtf--delimiter-row-p (mtf--line-string i))
          (let ((top i) (bottom i))
            (while (and (> top 1)
                        (mtf--table-line-p (mtf--line-string (1- top))))
              (setq top (1- top)))
            (while (and (< bottom n)
                        (mtf--table-line-p (mtf--line-string (1+ bottom))))
              (setq bottom (1+ bottom)))
            (let* ((headerless (mtf--delimiter-row-p (mtf--line-string top)))
                   (delim
                    (if headerless top
                      (let ((k (1+ top)) d)
                        (while (and (<= k bottom) (not d))
                          (if (mtf--delimiter-row-p (mtf--line-string k))
                              (setq d k)
                            (setq k (1+ k))))
                        d))))
              (when (and delim (equal (mtf--table-name-above top) name))
                (let* ((fline (1+ bottom))
                       (blocks (condition-case nil
                                   (mtf--read-formula-blocks fline n)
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
                                             (mtf--goto-line (or header delim))
                                             (if (looking-at "[ \t]*")
                                                 (match-string 0) "")))))
                  (setq found (cons info (mtf--read-table info))))))
            (setq i (1+ bottom)))
        (setq i (1+ i))))
    found))

(defun mtf--read-table (info)
  "Read the table described by INFO into a plist."
  (let* ((header-line (plist-get info :header))
         (header (and header-line
                      (mtf--split-row (mtf--line-string header-line))))
         (delim (mtf--split-row (mtf--line-string (plist-get info :delimiter))))
         (aligns (vconcat (mtf--alignments delim)))
         (body (cl-loop for ln from (plist-get info :body-start)
                        to (plist-get info :body-end)
                        collect (mtf--split-row (mtf--line-string ln))))
         (all (if header (cons header body) body))
         (ncols (apply #'max 1 (mapcar #'length (cons delim all))))
         (rows (vconcat
                (mapcar (lambda (r)
                          (vconcat (append r (make-list (- ncols (length r)) ""))))
                        all))))
    (list :rows rows :aligns aligns :ncols ncols :info info)))

(defun mtf--table-cell (table r c)
  (let ((rows (plist-get table :rows)))
    (unless (and (>= r 1) (<= r (length rows))
                 (>= c 1) (<= c (plist-get table :ncols)))
      (mtf--error "Cell reference out of range: row %d, column %d" r c))
    (aref (aref rows (1- r)) (1- c))))

(defun mtf--set-table-cell (table r c value)
  (aset (aref (plist-get table :rows) (1- r)) (1- c) value))

;;; Tokenizer and parser

(defun mtf--col-number (letters)
  (let ((n 0))
    (dolist (c (string-to-list (upcase letters)))
      (setq n (+ (* n 26) (1+ (- c ?A)))))
    n))

(defun mtf--read-digits (s i)
  (let ((j i) (len (length s)))
    (while (and (< j len) (>= (aref s j) ?0) (<= (aref s j) ?9))
      (setq j (1+ j)))
    (when (> j i)
      (cons (string-to-number (substring s i j)) j))))

(defun mtf--read-row-spec (s i)
  (let ((len (length s)))
    (when (>= i len) (mtf--error "Expected row spec after @"))
    (let ((c (aref s i)))
      (cond
       ((eq c ?<) (cons '(:kind first) (1+ i)))
       ((eq c ?>) (cons '(:kind last) (1+ i)))
       ((memq c '(?I ?i)) (cons '(:kind body-first) (1+ i)))
       ((memq c '(?+ ?-))
        (let ((d (mtf--read-digits s (1+ i))))
          (unless d (mtf--error "Expected digits after %c" c))
          (cons (list :kind 'rel :n (if (eq c ?-) (- (car d)) (car d)))
                (cdr d))))
       ((and (>= c ?0) (<= c ?9))
        (let ((d (mtf--read-digits s i)))
          (cons (list :kind 'abs :n (car d)) (cdr d))))
       (t (mtf--error "Invalid row spec after @"))))))

(defun mtf--read-col-spec (s i)
  (let ((len (length s)))
    (when (>= i len) (mtf--error "Expected column spec after $"))
    (let ((c (aref s i)))
      (cond
       ((eq c ?<) (cons '(:kind first) (1+ i)))
       ((eq c ?>) (cons '(:kind last) (1+ i)))
       ((memq c '(?+ ?-))
        (let ((d (mtf--read-digits s (1+ i))))
          (unless d (mtf--error "Expected digits after %c" c))
          (cons (list :kind 'rel :n (if (eq c ?-) (- (car d)) (car d)))
                (cdr d))))
       ((and (>= c ?0) (<= c ?9))
        (let ((d (mtf--read-digits s i)))
          (cons (list :kind 'abs :n (car d)) (cdr d))))
       (t (mtf--error "Invalid column spec after $"))))))

(defvar mtf--known-variables nil)

(defun mtf--tokenize (s)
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
            (unless (< j len) (mtf--error "Unterminated string literal"))
            (push (list 'str (apply #'string (nreverse out))) tokens)
            (setq i (1+ j))))
         ((eq c ?@)
          (let* ((r (mtf--read-row-spec s (1+ i)))
                 (j (cdr r))
                 (cs nil))
            (when (and (< j len) (eq (aref s j) ?$))
              (let ((cc (mtf--read-col-spec s (1+ j))))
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
                         (col (mtf--col-number letters))
                         (row-abs nil)
                         (l k))
                    (when (and (< l len) (eq (aref s l) ?$))
                      (setq row-abs t l (1+ l)))
                    (let ((d (mtf--read-digits s l)))
                      (unless d (mtf--error "Expected row number in A1 reference"))
                      (push (list 'ref (list :kind 'a1 :row (car d) :col col
                                             :row-abs row-abs :col-abs t))
                            tokens)
                      (setq i (cdr d)))))
              (let ((cc (mtf--read-col-spec s (1+ i))))
                (push (list 'ref (list :kind 'org :row-spec nil :col-spec (car cc)))
                      tokens)
                (setq i (cdr cc))))))
         ((or (and (>= c ?A) (<= c ?Z))
              (and (>= c ?a) (<= c ?z))
              (eq c ?_))
          (let* ((_ (string-match "[A-Za-z_][A-Za-z0-9_]*" s i))
                 (start (match-beginning 0))
                 (end (match-end 0)))
            (unless (= start i) (mtf--error "Unexpected character: %c" c))
            (let ((word (substring s start end)))
              (cond
               ((and (< end len) (eq (aref s end) ?\())
                (push (list 'func word) tokens)
                (setq i end))
               ((and mtf--known-variables
                     (gethash (downcase word) mtf--known-variables))
                (push (list 'ident word) tokens)
                (setq i end))
               ((string-match-p "\\`[A-Za-z]+[0-9]+\\'" word)
                (let* ((split (string-match "[0-9]" word))
                       (letters (substring word 0 split))
                       (digits (substring word split)))
                  (push (list 'ref (list :kind 'a1
                                         :row (string-to-number digits)
                                         :col (mtf--col-number letters)
                                         :row-abs nil :col-abs nil))
                        tokens)
                  (setq i end)))
               ((and (string-match-p "\\`[A-Za-z]+\\'" word)
                     (< end len) (eq (aref s end) ?$)
                     (< (1+ end) len)
                     (let ((d (aref s (1+ end)))) (and (>= d ?0) (<= d ?9))))
                (let ((d (mtf--read-digits s (1+ end))))
                  (push (list 'ref (list :kind 'a1
                                         :row (car d)
                                         :col (mtf--col-number word)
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
         (t (mtf--error "Unexpected character: %c" c)))))
    (nreverse (cons (list 'eof) tokens))))

(defvar mtf--tokens nil)
(defvar mtf--token-pos 0)

(defun mtf--peek () (nth mtf--token-pos mtf--tokens))
(defun mtf--next ()
  (prog1 (nth mtf--token-pos mtf--tokens)
    (setq mtf--token-pos (1+ mtf--token-pos))))
(defun mtf--peek-op (op)
  (let ((tok (mtf--peek)))
    (and (eq (car tok) 'op) (equal (cadr tok) op))))

(defun mtf--parse-range-offset ()
  "Parse a signed integer offset in a range such as `+2+1'."
  (let ((sign 1))
    (cond ((mtf--peek-op "-") (setq sign -1) (mtf--next))
          ((mtf--peek-op "+") (mtf--next)))
    (let ((tok (mtf--next)))
      (unless (eq (car tok) 'num)
        (mtf--error "Expected numeric range offset: %S" tok))
      (* sign (cadr tok)))))

(defun mtf--parse-primary ()
  (let ((tok (mtf--next)))
    (pcase (car tok)
      ('num (cons 'num (cadr tok)))
      ('str (cons 'str (cadr tok)))
      ('const (cons 'const (cadr tok)))
      ('ident (cons 'ident (cadr tok)))
      ('ref
       (let ((r1 (cadr tok)))
         (if (or (mtf--peek-op "..") (mtf--peek-op ":"))
             (progn
               (mtf--next)
               (if (and (eq (plist-get r1 :kind) 'org)
                        (or (mtf--peek-op "+") (mtf--peek-op "-")))
                   (let ((dr (mtf--parse-range-offset))
                         (dc (if (or (mtf--peek-op "+")
                                     (mtf--peek-op "-"))
                                 (mtf--parse-range-offset)
                               0)))
                     (cons 'range
                           (list r1
                                 (list :kind 'delta :base r1
                                       :dr dr :dc dc))))
                 (let ((tok2 (mtf--next)))
                   (unless (eq (car tok2) 'ref)
                     (mtf--error "Expected cell reference after range operator"))
                   (cons 'range (list r1 (cadr tok2))))))
           (cons 'ref r1))))
      ('func
       (unless (mtf--peek-op "(")
         (mtf--error "Expected '(' after function %s" (cadr tok)))
       (mtf--next)
       (let (args)
         (unless (mtf--peek-op ")")
           (push (mtf--parse-expr) args)
           (while (mtf--peek-op ",")
             (mtf--next)
             (push (mtf--parse-expr) args)))
         (unless (mtf--peek-op ")")
           (mtf--error "Expected ')' after function arguments"))
         (mtf--next)
         (list 'call (upcase (cadr tok)) (nreverse args))))
      ('op
       (if (equal (cadr tok) "(")
           (progn
             (let ((e (mtf--parse-expr)))
               (unless (mtf--peek-op ")")
                 (mtf--error "Expected ')'"))
               (mtf--next)
               e))
         (mtf--error "Unexpected operator: %s" (cadr tok))))
      (_ (mtf--error "Unexpected token in formula")))))

(defun mtf--parse-unary ()
  (if (or (mtf--peek-op "+") (mtf--peek-op "-"))
      (let ((op (cadr (mtf--next))))
        (list 'un op (mtf--parse-unary)))
    (mtf--parse-primary)))

(defun mtf--parse-power ()
  (let ((left (mtf--parse-unary)))
    (if (mtf--peek-op "^")
        (progn (mtf--next) (list 'bin "^" left (mtf--parse-power)))
      left)))

(defun mtf--parse-mul ()
  (let ((left (mtf--parse-power)))
    (while (or (mtf--peek-op "*") (mtf--peek-op "/"))
      (let ((op (cadr (mtf--next))))
        (setq left (list 'bin op left (mtf--parse-power)))))
    left))

(defun mtf--parse-add ()
  (let ((left (mtf--parse-mul)))
    (while (or (mtf--peek-op "+") (mtf--peek-op "-"))
      (let ((op (cadr (mtf--next))))
        (setq left (list 'bin op left (mtf--parse-mul)))))
    left))

(defun mtf--parse-concat ()
  (let ((left (mtf--parse-add)))
    (while (mtf--peek-op "&")
      (mtf--next)
      (setq left (list 'bin "&" left (mtf--parse-add))))
    left))

(defun mtf--parse-expr ()
  (let ((left (mtf--parse-concat)))
    (while (let ((tok (mtf--peek)))
             (and (eq (car tok) 'op)
                  (member (cadr tok) '("=" "<>" "!=" "<" ">" "<=" ">="))))
      (let ((op (cadr (mtf--next))))
        (setq left (list 'bin op left (mtf--parse-concat)))))
    left))

(defun mtf--parse-string (s)
  (let ((mtf--tokens (mtf--tokenize s))
        (mtf--token-pos 0))
    (let ((node (mtf--parse-expr)))
      (unless (eq (car (mtf--peek)) 'eof)
        (mtf--error "Unexpected trailing input in formula: %s" s))
      node)))

;;; Formula parsing and evaluation

(defun mtf--split-formulas (str)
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

(defun mtf--find-assignment-eq (str)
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

(defun mtf--parse-dest-node (s)
  (let ((mtf--tokens (mtf--tokenize s))
        (mtf--token-pos 0))
    (let ((node (mtf--parse-primary)))
      (unless (eq (car (mtf--peek)) 'eof)
        (mtf--error "Invalid destination: %s" s))
      (unless (memq (car node) '(ref range))
        (mtf--error "Invalid destination: %s" s))
      node)))

(defun mtf--resolve-dest-row (spec nrows)
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('first 1)
    ('last nrows)
    ('body-first 2)
    ('rel (mtf--error "Relative row is not allowed in a destination"))
    (_ (mtf--error "Invalid destination row"))))

(defun mtf--resolve-dest-col (spec ncols)
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('first 1)
    ('last ncols)
    ('rel (mtf--error "Relative column is not allowed in a destination"))
    (_ (mtf--error "Invalid destination column"))))

(defun mtf--column-dest-p (dest)
  "Return non-nil if DEST is a column-only Org-style destination."
  (and (eq (car dest) 'ref)
       (let ((ref (cdr dest)))
         (and (eq (plist-get ref :kind) 'org)
              (null (plist-get ref :row-spec))
              (not (null (plist-get ref :col-spec)))))))

(defun mtf--resolve-dest-ref (ref nrows ncols)
  (pcase (plist-get ref :kind)
    ('a1 (cons (plist-get ref :row) (plist-get ref :col)))
    ('org
     (let ((rs (plist-get ref :row-spec))
           (cs (plist-get ref :col-spec)))
       (unless (and rs cs)
         (mtf--error "Destination needs both row and column"))
       (cons (mtf--resolve-dest-row rs nrows)
             (mtf--resolve-dest-col cs ncols))))
    (_ (mtf--error "Invalid destination reference"))))

(defun mtf--dest-cells (node nrows ncols)
  (let (cells)
    (pcase (car node)
      ('ref
       (if (mtf--column-dest-p node)
           (let ((ref (cdr node)))
             (unless (>= nrows 2)
               (mtf--error "Column formula needs at least one body row"))
             (let ((col (mtf--resolve-dest-col
                         (plist-get ref :col-spec) ncols)))
               (setq cells (cl-loop for r from 2 to nrows
                                    collect (cons r col)))))
         (let ((ref (cdr node)))
           (when (and (eq (plist-get ref :kind) 'org)
                      (plist-get ref :row-spec)
                      (null (plist-get ref :col-spec)))
             (mtf--error "Destination needs a column"))
           (setq cells (list (mtf--resolve-dest-ref ref nrows ncols))))))
      ('range
       (let* ((r1 (mtf--resolve-dest-ref (nth 0 (cdr node)) nrows ncols))
              (r2 (mtf--resolve-dest-ref (nth 1 (cdr node)) nrows ncols))
              (rmin (min (car r1) (car r2))) (rmax (max (car r1) (car r2)))
              (cmin (min (cdr r1) (cdr r2))) (cmax (max (cdr r1) (cdr r2))))
         (cl-loop for r from rmin to rmax do
                  (cl-loop for c from cmin to cmax do
                           (push (cons r c) cells)))
         (setq cells (nreverse cells))))
      (_ (mtf--error "Invalid destination")))
    (dolist (cell cells)
      (unless (and (>= (car cell) 1) (<= (car cell) nrows)
                   (>= (cdr cell) 1) (<= (cdr cell) ncols))
        (mtf--error "Destination out of range: row %d, column %d"
                    (car cell) (cdr cell))))
    cells))

(defun mtf--variable-lhs-p (lhs nrows ncols)
  "Return non-nil if LHS names a matrix variable rather than a cell destination.
A name containing a lowercase letter or underscore is a variable.
An all-uppercase name is a variable only when it is not itself a
valid cell destination (e.g. `D4'), so `var1' and `DOUBLE' are
variables while `D4' is a cell."
  (let* ((case-fold-search nil)
         (name-ok (and (string-match-p "\\`[A-Za-z_][A-Za-z0-9_]*\\'" lhs)
                      (or (string-match-p "[a-z_]" lhs)
                          (not (condition-case nil
                                   (progn
                                     (mtf--dest-cells (mtf--parse-dest-node lhs)
                                                      nrows ncols)
                                     t)
                                 (markdown-table-formulas-error nil)))))))
    (if name-ok t nil)))

(defun mtf--var-def-kind (node)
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

(defun mtf--parse-assignments (formula-lines nrows ncols)
  (let (parsed known)
    (dolist (line formula-lines)
      (dolist (part (mtf--split-formulas line))
        (push (cons part (mtf--find-assignment-eq part)) parsed)))
    (setq parsed (nreverse parsed))
    ;; Collect variable names first so identifiers in all formulas are
    ;; tokenized as variables instead of A1-style cell references.
    (dolist (entry parsed)
      (when (cdr entry)
        (let* ((part (car entry))
               (eqpos (cdr entry))
               (lhs (string-trim (substring part 0 eqpos))))
          (when (mtf--variable-lhs-p lhs nrows ncols)
            (push (downcase lhs) known)))))
    (let ((mtf--known-variables (make-hash-table :test 'equal))
          assignments)
      (dolist (name known)
        (puthash name t mtf--known-variables))
      (dolist (entry parsed)
        (let* ((part (car entry))
               (eqpos (cdr entry)))
          (unless eqpos
            (mtf--error "Missing '=' in formula: %s" part))
          (let* ((lhs (string-trim (substring part 0 eqpos)))
                 (rhs (string-trim (substring part (1+ eqpos))))
                 (var-name (and (mtf--variable-lhs-p lhs nrows ncols)
                                (downcase lhs))))
            (if var-name
                (let ((expr (mtf--parse-string rhs)))
                  (push (list :variable var-name
                              :kind (mtf--var-def-kind expr)
                              :expr expr
                              :text rhs)
                        assignments))
              (let* ((dest (mtf--parse-dest-node lhs))
                     (cells (mtf--dest-cells dest nrows ncols))
                     (anchor (car cells))
                     (expr (mtf--parse-string rhs)))
                (push (list :anchor-row (car anchor)
                            :anchor-col (cdr anchor)
                            :cells cells
                            :expr expr
                            :text rhs)
                      assignments))))))
      (nreverse assignments))))

(defvar mtf--table nil)
(defvar mtf--formulas nil)
(defvar mtf--memo nil)
(defvar mtf--stack nil)
(defvar mtf--var-defs nil)
(defvar mtf--var-memo nil)
(defvar mtf--var-stack nil)
(defvar mtf--matrix-mode nil)
(defconst mtf--empty 'mtf--empty)
(defconst mtf--missing 'mtf--missing)
(defconst mtf--pi 3.141592653589793)

(cl-defstruct (mtf--matrix (:constructor mtf--matrix-create (rows))
                          (:copier nil))
  rows)

(defun mtf--parse-number (s)
  (let ((trimmed (string-trim s)))
    (when (and (not (string-empty-p trimmed))
               (string-match-p
                "\\`[+-]?\\(?:[0-9][0-9,]*\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][+-]?[0-9]+\\)?\\'"
                trimmed))
      (string-to-number (replace-regexp-in-string "," "" trimmed)))))

(defun mtf--raw-cell-value (r c)
  (let ((raw (mtf--table-cell mtf--table r c)))
    (if (string-empty-p (string-trim raw))
        mtf--empty
      (let ((s (replace-regexp-in-string (regexp-quote "\\|") "|" raw)))
        (or (mtf--parse-number s) s)))))

(defun mtf--cell-value (r c)
  (let* ((key (cons r c))
         (cached (gethash key mtf--memo mtf--missing)))
    (cond
     ((not (eq cached mtf--missing)) cached)
     ((not (gethash key mtf--formulas))
      (mtf--raw-cell-value r c))
     (t
      (when (member key mtf--stack)
        (mtf--error "Circular formula reference at row %d, column %d" r c))
      (let ((mtf--stack (cons key mtf--stack))
            (a (gethash key mtf--formulas)))
        (let ((v (mtf--eval-node (plist-get a :expr) r c
                                 (plist-get a :anchor-row)
                                 (plist-get a :anchor-col))))
          (puthash key v mtf--memo)
          v))))))

(defun mtf--resolve-row-spec (spec dr nrows)
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('rel (+ dr (plist-get spec :n)))
    ('first 1)
    ('last nrows)
    ('body-first 2)
    (_ (mtf--error "Invalid row spec"))))

(defun mtf--resolve-col-spec (spec dc ncols)
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('rel (+ dc (plist-get spec :n)))
    ('first 1)
    ('last ncols)
    (_ (mtf--error "Invalid column spec"))))

(defun mtf--resolve-ref (ref dr dc ar ac)
  (if (eq (plist-get ref :kind) 'delta)
      (let* ((base (mtf--resolve-ref (plist-get ref :base) dr dc ar ac))
             (nrows (length (plist-get mtf--table :rows)))
             (ncols (plist-get mtf--table :ncols))
             (row (+ (car base) (plist-get ref :dr)))
             (col (+ (cdr base) (plist-get ref :dc))))
        (unless (and (>= row 1) (<= row nrows) (>= col 1) (<= col ncols))
          (mtf--error "Cell reference out of range: row %d, column %d" row col))
        (cons row col))
    (let* ((nrows (length (plist-get mtf--table :rows)))
           (ncols (plist-get mtf--table :ncols))
           (row (pcase (plist-get ref :kind)
                ('a1 (if (plist-get ref :row-abs)
                         (plist-get ref :row)
                       (+ dr (- (plist-get ref :row) ar))))
                ('org (let ((rs (plist-get ref :row-spec)))
                        (if (null rs) dr (mtf--resolve-row-spec rs dr nrows))))
                (_ (mtf--error "Invalid reference"))))
         (col (pcase (plist-get ref :kind)
                ('a1 (if (plist-get ref :col-abs)
                         (plist-get ref :col)
                       (+ dc (- (plist-get ref :col) ac))))
                ('org (let ((cs (plist-get ref :col-spec)))
                        (if (null cs) dc (mtf--resolve-col-spec cs dc ncols))))
                (_ (mtf--error "Invalid reference")))))
      (unless (and (>= row 1) (<= row nrows) (>= col 1) (<= col ncols))
        (mtf--error "Cell reference out of range: row %d, column %d" row col))
      (cons row col))))

(defun mtf--flatten-value (v)
  "Flatten a scalar, range list, or matrix into a list of scalar values."
  (cond
   ((mtf--matrix-p v)
    (cl-loop for row in (mtf--matrix-rows v)
             append (cl-loop for x in row append (mtf--flatten-value x))))
   ((listp v)
    (cl-loop for x in v append (mtf--flatten-value x)))
   (t (list v))))

(defun mtf--matrix-dims (m)
  "Return (ROWS . COLS) for matrix M."
  (let ((rows (mtf--matrix-rows m)))
    (cons (length rows)
          (if rows (length (car rows)) 0))))

(defun mtf--matrix-cell-at (v i j)
  "Return cell at zero-based row I, column J of V, broadcasting scalars."
  (if (mtf--matrix-p v)
      (nth j (nth i (mtf--matrix-rows v)))
    v))

(defun mtf--table-body-start-row ()
  "Return the first body row number for the current table."
  (if (plist-get (plist-get mtf--table :info) :headerless) 1 2))

(defun mtf--column-matrix (col)
  "Return the body rows of COL as an N-by-1 matrix."
  (let* ((nrows (length (plist-get mtf--table :rows)))
         (start (mtf--table-body-start-row)))
    (mtf--matrix-create
     (cl-loop for r from start to nrows
              collect (list (mtf--cell-value r col))))))

(defun mtf--range-matrix (r1 r2)
  "Return the rectangle between resolved cells R1 and R2 as a matrix."
  (let ((rmin (min (car r1) (car r2)))
        (rmax (max (car r1) (car r2)))
        (cmin (min (cdr r1) (cdr r2)))
        (cmax (max (cdr r1) (cdr r2))))
    (mtf--matrix-create
     (cl-loop for r from rmin to rmax
              collect (cl-loop for c from cmin to cmax
                               collect (mtf--cell-value r c))))))

(defun mtf--eval-as-matrix (node dr dc ar ac)
  "Evaluate NODE preserving ranges and column references as matrices."
  (let ((mtf--matrix-mode t))
    (mtf--eval-node node dr dc ar ac)))

(defun mtf--variable-value (name &optional dr dc ar ac)
  "Return the value of matrix/scalar variable NAME.
A `column definition evaluates to the body rows of the column as an
N-by-1 matrix, a `range definition to the rectangle, and an
`expr definition to the matrix expression.  Relative references are
resolved against the current formula cell DR/DC/AR/AC.  The result is
always an `mtf--matrix (or a scalar, if the expression was scalar)."
  (let* ((dr (or dr 1))
         (dc (or dc 1))
         (ar (or ar 1))
         (ac (or ac 1))
         (vname (downcase name))
         (cache-key (list vname dr dc ar ac))
         (cached (and mtf--var-memo
                      (gethash cache-key mtf--var-memo mtf--missing))))
    (cond
     ((not (eq cached mtf--missing)) cached)
     ((or (null mtf--var-defs) (not (gethash vname mtf--var-defs)))
      (mtf--error "Unknown variable: %s" name))
     ((member vname mtf--var-stack)
      (mtf--error "Circular variable reference: %s" name))
     (t
      (let* ((mtf--var-stack (cons vname mtf--var-stack))
             (def (gethash vname mtf--var-defs))
             (mtf--matrix-mode t)
             (v (pcase (plist-get def :kind)
                  ('column
                   (mtf--column-matrix
                    (mtf--resolve-col-spec
                     (plist-get (cdr (plist-get def :expr)) :col-spec)
                     1 (plist-get mtf--table :ncols))))
                  ('range
                   (let ((cell (mtf--eval-node
                                (plist-get def :expr) dr dc ar ac)))
                     (if (mtf--matrix-p cell)
                         cell
                       (mtf--matrix-create (list (list cell))))))
                  (_ (mtf--eval-node (plist-get def :expr)
                                     dr dc ar ac)))))
        (puthash cache-key v mtf--var-memo)
        v)))))

(defun mtf--install-assignments (assignments formulas vars)
  "Install cell formulas and variable definitions from ASSIGNMENTS."
  (dolist (a assignments)
    (if (plist-get a :variable)
        (puthash (plist-get a :variable) a vars)
      (dolist (cell (plist-get a :cells))
        (puthash cell a formulas)))))

(defun mtf--format-number (x)
  (let ((s (format markdown-table-formulas-number-format x)))
    (if (equal s "-0") "0" s)))

(defun mtf--to-number (v)
  (cond ((numberp v) v)
        ((eq v mtf--empty) 0)
        ((stringp v) (or (mtf--parse-number v)
                         (mtf--error "Not a number: %s" v)))
        (t (mtf--error "Not a number"))))

(defun mtf--to-string (v)
  (cond ((eq v mtf--empty) "")
        ((numberp v) (mtf--format-number v))
        ((stringp v) v)
        (t (format "%s" v))))

(defun mtf--maybe-number (v)
  (cond ((numberp v) v)
        ((stringp v) (mtf--parse-number v))
        (t nil)))

(defun mtf--truthy (v)
  (cond ((numberp v) (not (zerop v)))
        ((eq v mtf--empty) nil)
        ((stringp v)
         (let ((s (downcase (string-trim v))))
           (and (not (string-empty-p s))
                (not (equal s "false"))
                (not (equal s "0")))))
        ((mtf--matrix-p v)
         (let ((cells (mtf--flatten-value v)))
           (cond ((null cells) nil)
                 ((null (cdr cells)) (mtf--truthy (car cells)))
                 (t (cl-some #'mtf--truthy cells)))))
        (t (and v t))))

(defun mtf--compare (op l r)
  (let* ((ln (mtf--maybe-number l))
         (rn (mtf--maybe-number r))
         (cmp (if (and ln rn)
                  (cond ((< ln rn) -1) ((> ln rn) 1) (t 0))
                (let ((ls (mtf--to-string l))
                      (rs (mtf--to-string r)))
                  (cond ((string< ls rs) -1) ((string> ls rs) 1) (t 0))))))
    (pcase op
      ("=" (zerop cmp))
      ("<>" (not (zerop cmp)))
      ("!=" (not (zerop cmp)))
      ("<" (< cmp 0))
      (">" (> cmp 0))
      ("<=" (<= cmp 0))
      (">=" (>= cmp 0))
      (_ (mtf--error "Unknown comparison: %s" op)))))

(defun mtf--scalar-bin (op a b)
  "Evaluate scalar binary OP on A and B."
  (pcase op
    ("+" (+ a b))
    ("-" (- a b))
    ("*" (* a b))
    ("/" (if (zerop b)
             (mtf--error "Division by zero")
           (/ (float a) b)))
    ("^" (expt a b))
    (_ (mtf--error "Unknown operator: %s" op))))

(defun mtf--eval-scalar-bin (op l r)
  "Evaluate binary OP on scalar operands L and R."
  (cond
   ((member op '("+" "-" "*" "/" "^"))
    (mtf--scalar-bin op (mtf--to-number l) (mtf--to-number r)))
   ((equal op "&") (concat (mtf--to-string l) (mtf--to-string r)))
   ((member op '("=" "<>" "!=" "<" ">" "<=" ">="))
    (mtf--compare op l r))
   (t (mtf--error "Unknown operator: %s" op))))

(defun mtf--eval-bin (op l r)
  "Evaluate binary OP, broadcasting matrices elementwise if needed."
  (if (or (mtf--matrix-p l) (mtf--matrix-p r))
      (let ((dims (if (mtf--matrix-p l)
                      (mtf--matrix-dims l)
                    (mtf--matrix-dims r))))
        (when (and (mtf--matrix-p l) (mtf--matrix-p r)
                   (not (equal dims (mtf--matrix-dims r))))
          (mtf--error "Matrix dimensions differ: %d by %d vs %d by %d"
                      (car dims) (cdr dims)
                      (car (mtf--matrix-dims r))
                      (cdr (mtf--matrix-dims r))))
        (mtf--matrix-create
         (cl-loop for i below (car dims) collect
                  (cl-loop for j below (cdr dims) collect
                           (mtf--eval-scalar-bin
                            op
                            (mtf--matrix-cell-at l i j)
                            (mtf--matrix-cell-at r i j))))))
    (mtf--eval-scalar-bin op l r)))

(defun mtf--eval-node (node dr dc ar ac)
  (pcase (car node)
    ('num (cdr node))
    ('str (cdr node))
    ('const (pcase (cdr node)
              ('pi mtf--pi)
              ('true 1)
              ('false 0)
              (_ (mtf--error "Unknown constant"))))
    ('ident (mtf--variable-value (cdr node) dr dc ar ac))
    ('ref
     (let* ((ref (cdr node))
            (cell (mtf--resolve-ref ref dr dc ar ac)))
       (if (and mtf--matrix-mode
                (eq (plist-get ref :kind) 'org)
                (null (plist-get ref :row-spec))
                (plist-get ref :col-spec))
           (mtf--column-matrix (cdr cell))
         (mtf--cell-value (car cell) (cdr cell)))))
    ('range
     (let ((m (mtf--range-matrix
               (mtf--resolve-ref (nth 0 (cdr node)) dr dc ar ac)
               (mtf--resolve-ref (nth 1 (cdr node)) dr dc ar ac))))
       (if mtf--matrix-mode m (mtf--flatten-value m))))
    ('un
     (let ((v (mtf--eval-node (nth 2 node) dr dc ar ac)))
       (if (mtf--matrix-p v)
           (mtf--matrix-create
            (mapcar (lambda (row)
                      (mapcar (lambda (x)
                                (if (equal (nth 1 node) "-")
                                    (- (mtf--to-number x))
                                  (mtf--to-number x)))
                              row))
                    (mtf--matrix-rows v)))
         (let ((n (mtf--to-number v)))
           (if (equal (nth 1 node) "-") (- n) n)))))
    ('bin
     (mtf--eval-bin (nth 1 node)
                    (mtf--eval-node (nth 2 node) dr dc ar ac)
                    (mtf--eval-node (nth 3 node) dr dc ar ac)))
    ('call (mtf--eval-call (nth 1 node) (nth 2 node) dr dc ar ac))
    (_ (mtf--error "Invalid formula expression"))))

(defun mtf--eval-args-flat (args dr dc ar ac)
  "Evaluate ARGS, flattening matrices and range lists to scalars."
  (let (vals)
    (dolist (a args)
      (let ((v (mtf--eval-node a dr dc ar ac)))
        (dolist (x (mtf--flatten-value v))
          (push x vals))))
    (nreverse vals)))

(defun mtf--numeric-values (vals)
  (let (out)
    (dolist (v vals)
      (dolist (x (mtf--flatten-value v))
        (let ((n (mtf--maybe-number x)))
          (when n (push n out)))))
    (nreverse out)))

(defun mtf--round (x digits)
  (let* ((factor (expt 10 digits))
         (scaled (* x factor))
         (rounded (if (>= scaled 0)
                      (floor (+ scaled 0.5))
                    (ceiling (- scaled 0.5)))))
    (/ (float rounded) factor)))

(defun mtf--eval-call (name args dr dc ar ac)
  (cond
   ((equal name "IF")
    (unless (>= (length args) 2)
      (mtf--error "IF needs at least 2 arguments"))
    (let ((cond-v (mtf--eval-node (nth 0 args) dr dc ar ac)))
      (if (mtf--matrix-p cond-v)
          (let* ((dims (mtf--matrix-dims cond-v))
                 (then-v (mtf--eval-node (nth 1 args) dr dc ar ac))
                 (else-v (if (nth 2 args)
                             (mtf--eval-node (nth 2 args) dr dc ar ac)
                           mtf--empty)))
            (when (and (mtf--matrix-p then-v)
                       (not (equal dims (mtf--matrix-dims then-v))))
              (mtf--error "IF branch dimensions differ from condition"))
            (when (and (mtf--matrix-p else-v)
                       (not (equal dims (mtf--matrix-dims else-v))))
              (mtf--error "IF branch dimensions differ from condition"))
            (mtf--matrix-create
             (cl-loop for i below (car dims) collect
                      (cl-loop for j below (cdr dims) collect
                               (if (mtf--truthy
                                    (mtf--matrix-cell-at cond-v i j))
                                   (mtf--matrix-cell-at then-v i j)
                                 (mtf--matrix-cell-at else-v i j))))))
        (if (mtf--truthy cond-v)
            (mtf--eval-node (nth 1 args) dr dc ar ac)
          (if (nth 2 args)
              (mtf--eval-node (nth 2 args) dr dc ar ac)
            mtf--empty)))))
   ((equal name "IFERROR")
    (unless (>= (length args) 2)
      (mtf--error "IFERROR needs 2 arguments"))
    (condition-case nil
        (mtf--eval-node (nth 0 args) dr dc ar ac)
      (markdown-table-formulas-error
       (mtf--eval-node (nth 1 args) dr dc ar ac))
      (arith-error
       (mtf--eval-node (nth 1 args) dr dc ar ac))))
   ((equal name "IFS")
    (unless (and (>= (length args) 2) (cl-evenp (length args)))
      (mtf--error "IFS needs condition/value pairs"))
    (let ((rest args) result found)
      (while (and rest (not found))
        (if (mtf--truthy (mtf--eval-node (car rest) dr dc ar ac))
            (setq result (mtf--eval-node (cadr rest) dr dc ar ac)
                  found t)
          (setq rest (cddr rest))))
      (if found result mtf--empty)))
   ((equal name "SWITCH")
    (unless (>= (length args) 2)
      (mtf--error "SWITCH needs a value and at least one argument"))
    (let* ((target (mtf--eval-node (car args) dr dc ar ac))
           (rest (cdr args))
           (has-default (cl-oddp (length rest)))
           (default (and has-default (car (last rest))))
           (pairs (if has-default (butlast rest) rest))
           result found)
      (while (and pairs (not found))
        (let ((case-val (mtf--eval-node (car pairs) dr dc ar ac)))
          (if (mtf--compare "=" target case-val)
              (setq result (mtf--eval-node (cadr pairs) dr dc ar ac)
                    found t)
            (setq pairs (cddr pairs)))))
      (cond (found result)
            (default (mtf--eval-node default dr dc ar ac))
            (t mtf--empty))))
   ((member name '("AND" "OR"))
    (let ((vals (mtf--eval-args-flat args dr dc ar ac)))
      (if (equal name "AND")
          (if (cl-every #'mtf--truthy vals) 1 0)
        (if (cl-some #'mtf--truthy vals) 1 0))))
   ((equal name "CUMSUM")
    (unless (= (length args) 1)
      (mtf--error "CUMSUM needs 1 argument"))
    (let ((v (mtf--eval-as-matrix (nth 0 args) dr dc ar ac)))
      (cond
       ((mtf--matrix-p v)
        (let ((running 0))
          (mtf--matrix-create
           (mapcar (lambda (row)
                     (mapcar (lambda (cell)
                               (setq running
                                     (+ running (mtf--to-number cell)))
                               running)
                             row))
                   (mtf--matrix-rows v)))))
       ((listp v)
        (let ((running 0))
          (mapcar (lambda (cell)
                    (setq running (+ running (mtf--to-number cell)))
                    running)
                  v)))
       (t (mtf--to-number v)))))
   ((member name '("ROWS" "COLS" "COLUMNS"))
    (unless (= (length args) 1)
      (mtf--error "%s needs 1 argument" name))
    (let ((v (mtf--eval-as-matrix (nth 0 args) dr dc ar ac)))
      (cond
       ((mtf--matrix-p v)
        (let ((dims (mtf--matrix-dims v)))
          (if (equal name "ROWS") (car dims) (cdr dims))))
       ((listp v)
        (if (equal name "ROWS") 1 (length v)))
       (t (if (equal name "ROWS") 1 1)))))
   ((member name '("INDEX" "AT"))
    (unless (and (>= (length args) 2) (<= (length args) 3))
      (mtf--error "%s needs 2 or 3 arguments" name))
    (let* ((v (mtf--eval-as-matrix (nth 0 args) dr dc ar ac))
           (row (truncate (mtf--to-number
                           (mtf--eval-node (nth 1 args) dr dc ar ac))))
           (col (if (nth 2 args)
                    (truncate (mtf--to-number
                               (mtf--eval-node (nth 2 args) dr dc ar ac)))
                  1)))
      (cond
       ((mtf--matrix-p v)
        (let* ((rows (mtf--matrix-rows v))
               (nrows (length rows))
               (ncols (if rows (length (car rows)) 0)))
          (unless (and (>= row 1) (<= row nrows)
                       (>= col 1) (<= col ncols))
            (mtf--error "INDEX out of range: row %d, column %d" row col))
          (nth (1- col) (nth (1- row) rows))))
       ((listp v)
        (if (and (= col 1) (>= row 1) (<= row (length v)))
            (nth (1- row) v)
          (mtf--error "INDEX out of range: row %d, column %d" row col)))
       (t (if (and (= row 1) (= col 1))
              v
            (mtf--error "INDEX out of range: row %d, column %d" row col))))))
   ((equal name "TRANSPOSE")
    (unless (= (length args) 1)
      (mtf--error "TRANSPOSE needs 1 argument"))
    (let ((v (mtf--eval-as-matrix (nth 0 args) dr dc ar ac)))
      (if (not (mtf--matrix-p v))
          (if (listp v)
              (mtf--matrix-create (mapcar #'list v))
            v)
        (let* ((rows (mtf--matrix-rows v))
               (nrows (length rows))
               (ncols (if rows (length (car rows)) 0)))
          (mtf--matrix-create
           (cl-loop for c below ncols collect
                    (cl-loop for r below nrows collect
                             (nth c (nth r rows)))))))))
   ((equal name "REMOTE")
    (unless (= (length args) 2)
      (mtf--error "REMOTE needs 2 arguments"))
    (let* ((name-node (nth 0 args))
           (table-name (pcase (car name-node)
                         ('ident (cdr name-node))
                         ('str (cdr name-node))
                         (_ (mtf--error
                             "REMOTE table name must be an identifier or string"))))
           (ref-node (nth 1 args))
           (found (mtf--find-named-table table-name)))
      (unless found
        (mtf--error "Unknown table in REMOTE: %s" table-name))
      (let* ((info (car found))
             (remote-table (cdr found))
             (nrows (length (plist-get remote-table :rows)))
             (ncols (plist-get remote-table :ncols))
             (remote-assignments
              (condition-case nil
                  (mtf--parse-assignments
                   (plist-get info :formula-lines) nrows ncols)
                (markdown-table-formulas-error nil))))
        (let ((mtf--table remote-table)
              (mtf--formulas (make-hash-table :test 'equal))
              (mtf--memo (make-hash-table :test 'equal))
              (mtf--stack mtf--stack)
              (mtf--var-defs (make-hash-table :test 'equal))
              (mtf--var-memo (make-hash-table :test 'equal))
              (mtf--var-stack nil)
              (mtf--matrix-mode mtf--matrix-mode))
          (mtf--install-assignments remote-assignments
                                    mtf--formulas mtf--var-defs)
          (mtf--eval-node ref-node 1 1 1 1)))))
   (t
    (let ((vals (mtf--eval-args-flat args dr dc ar ac)))
      (cond
       ((member name '("SUM" "VSUM"))
        (apply #'+ (mtf--numeric-values vals)))
       ((member name '("AVERAGE" "AVG" "MEAN" "VAVG" "VMEAN"))
        (let ((ns (mtf--numeric-values vals)))
          (unless ns (mtf--error "AVERAGE of no numeric values"))
          (/ (apply #'+ ns) (float (length ns)))))
       ((member name '("MIN" "VMIN"))
        (let ((ns (mtf--numeric-values vals)))
          (if ns (apply #'min ns) 0)))
       ((member name '("MAX" "VMAX"))
        (let ((ns (mtf--numeric-values vals)))
          (if ns (apply #'max ns) 0)))
       ((equal name "COUNT")
        (length (mtf--numeric-values vals)))
       ((equal name "COUNTA")
        (cl-count-if (lambda (v) (not (eq v mtf--empty))) vals))
       ((equal name "PRODUCT")
        (let ((ns (mtf--numeric-values vals)))
          (if ns (apply #'* ns) 1)))
       ((equal name "MEDIAN")
        (let* ((ns (sort (mtf--numeric-values vals) #'<))
               (n (length ns)))
          (unless ns (mtf--error "MEDIAN of no numeric values"))
          (if (cl-oddp n)
              (nth (/ n 2) ns)
            (/ (+ (nth (1- (/ n 2)) ns) (nth (/ n 2) ns)) 2.0))))
       ((member name '("STDEV" "STDEVP"))
        (let* ((ns (mtf--numeric-values vals))
               (n (length ns))
               (mean (if ns (/ (apply #'+ ns) (float n)) 0)))
          (when (or (zerop n) (and (equal name "STDEV") (< n 2)))
            (mtf--error "%s needs enough numeric values" name))
          (let ((ss (apply #'+ (mapcar (lambda (x) (expt (- x mean) 2)) ns))))
            (sqrt (/ ss (if (equal name "STDEV") (1- n) n))))))
       ((equal name "ROUND")
        (let ((x (mtf--to-number (nth 0 vals)))
              (d (if (nth 1 vals)
                     (truncate (mtf--to-number (nth 1 vals)))
                   0)))
          (mtf--round x d)))
       ((equal name "ABS") (abs (mtf--to-number (nth 0 vals))))
       ((equal name "SQRT") (sqrt (mtf--to-number (nth 0 vals))))
       ((equal name "POWER")
        (expt (mtf--to-number (nth 0 vals))
              (mtf--to-number (nth 1 vals))))
       ((equal name "MOD")
        (let ((a (mtf--to-number (nth 0 vals)))
              (b (mtf--to-number (nth 1 vals))))
          (if (zerop b) (mtf--error "MOD by zero") (mod a b))))
       ((equal name "EXP") (exp (mtf--to-number (nth 0 vals))))
       ((equal name "LN") (log (mtf--to-number (nth 0 vals))))
       ((equal name "LOG")
        (let ((x (mtf--to-number (nth 0 vals)))
              (base (if (nth 1 vals) (mtf--to-number (nth 1 vals)) 10)))
          (/ (log x) (log base))))
       ((equal name "LOG10") (/ (log (mtf--to-number (nth 0 vals))) (log 10)))
       ((equal name "INT") (floor (mtf--to-number (nth 0 vals))))
       ((equal name "TRUNC") (truncate (mtf--to-number (nth 0 vals))))
       ((equal name "FLOOR") (floor (mtf--to-number (nth 0 vals))))
       ((equal name "CEILING") (ceiling (mtf--to-number (nth 0 vals))))
       ((equal name "SIGN")
        (let ((x (mtf--to-number (nth 0 vals))))
          (cond ((> x 0) 1) ((< x 0) -1) (t 0))))
       ((equal name "PI") mtf--pi)
       ((member name '("CONCAT" "CONCATENATE"))
        (mapconcat #'mtf--to-string vals ""))
       ((equal name "LEN") (length (mtf--to-string (nth 0 vals))))
       ((equal name "UPPER") (upcase (mtf--to-string (nth 0 vals))))
       ((equal name "LOWER") (downcase (mtf--to-string (nth 0 vals))))
       ((equal name "TRIM") (string-trim (mtf--to-string (nth 0 vals))))
       ((equal name "NOT") (if (mtf--truthy (nth 0 vals)) 0 1))
       (t (mtf--error "Unknown function: %s" name)))))))

(defun mtf--evaluate-table (table assignments)
  (let ((mtf--table table)
        (mtf--formulas (make-hash-table :test 'equal))
        (mtf--var-defs (make-hash-table :test 'equal))
        (mtf--var-memo (make-hash-table :test 'equal))
        (mtf--var-stack nil)
        (mtf--memo (make-hash-table :test 'equal))
        (mtf--stack nil)
        results)
    (mtf--install-assignments assignments mtf--formulas mtf--var-defs)
    (maphash (lambda (cell _a)
               (push (cons cell (mtf--cell-value (car cell) (cdr cell)))
                     results))
             mtf--formulas)
    results))

;;; Writing results and alignment

(defun mtf--escape-cell (s)
  (let* ((s (replace-regexp-in-string "[\r\n]+" " " s))
         (i 0) (len (length s)) out)
    (while (< i len)
      (let ((c (aref s i)))
        (when (and (eq c ?|) (not (mtf--escaped-p s i)))
          (push ?\\ out))
        (push c out))
      (setq i (1+ i)))
    (apply #'string (nreverse out))))

(defun mtf--write-results (table results)
  (dolist (entry results)
    (let ((cell (car entry))
          (v (cdr entry)))
      (when (mtf--matrix-p v)
        (let ((dims (mtf--matrix-dims v)))
          (if (and (= (car dims) 1) (= (cdr dims) 1))
              (setq v (car (car (mtf--matrix-rows v))))
            (mtf--error "Formula at row %d, column %d produced a %d-by-%d matrix; use an aggregate or INDEX"
                        (car cell) (cdr cell) (car dims) (cdr dims)))))
      (mtf--set-table-cell table (car cell) (cdr cell)
                           (mtf--escape-cell (mtf--to-string v))))))

(defun mtf--string-width (s)
  (if (fboundp 'markdown--string-width)
      (markdown--string-width s)
    (string-width s)))

(defun mtf--pad-cell (cell width align)
  (let* ((w (mtf--string-width cell))
         (pad (max 0 (- width w))))
    (pcase align
      ('r (concat (make-string pad ?\s) cell))
      ('c (let ((left (/ pad 2)))
            (concat (make-string left ?\s) cell
                    (make-string (- pad left) ?\s))))
      (_ (concat cell (make-string pad ?\s))))))

(defun mtf--align-table (table)
  (let* ((rows (plist-get table :rows))
         (nrows (length rows))
         (ncols (plist-get table :ncols))
         (aligns (plist-get table :aligns))
         (widths (make-vector ncols 1)))
    (dotimes (c ncols)
      (dotimes (r nrows)
        (let ((w (mtf--string-width (aref (aref rows r) c))))
          (when (> w (aref widths c))
            (aset widths c w)))))
    (let ((indent (plist-get (plist-get table :info) :indent))
          lines)
      (dotimes (r nrows)
        (let (cells)
          (dotimes (c ncols)
            (let* ((align (if (< c (length aligns)) (aref aligns c) 'd))
                   (cell (mtf--pad-cell (aref (aref rows r) c)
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

(defun mtf--replace-table-lines (info lines)
  (let* ((first (or (plist-get info :header)
                    (plist-get info :delimiter)))
         (body-end (plist-get info :body-end))
         (beg (save-excursion (mtf--goto-line first) (point)))
         (end (save-excursion (mtf--goto-line (1+ body-end)) (point))))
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
        (let* ((info (mtf--find-table-at-point))
               (table (mtf--read-table info))
               (nrows (length (plist-get table :rows)))
               (ncols (plist-get table :ncols))
               (assignments (mtf--parse-assignments
                             (plist-get info :formula-lines) nrows ncols))
               (results (mtf--evaluate-table table assignments)))
          (mtf--write-results table results)
          (mtf--replace-table-lines info (mtf--align-table table))
          (message "Evaluated %d formula cell%s"
                   (length results)
                   (if (= (length results) 1) "" "s"))))
    (markdown-table-formulas-error
     (user-error "%s" (cadr err)))))

;;;###autoload
(defun markdown-table-formulas-evaluate-buffer ()
  "Evaluate TBLFM formulas for every Markdown table in the buffer."
  (interactive)
  (let ((n (mtf--line-count))
        (i 1)
        tables)
    ;; Collect table body lines immediately followed by a TBLFM comment.
    (while (<= i n)
      (when (and (> i 1)
                 (mtf--formula-line-p (mtf--line-string i))
                 (mtf--table-line-p (mtf--line-string (1- i))))
        (push (1- i) tables))
      (setq i (1+ i)))
    (setq tables (nreverse tables))
    (if (null tables)
        (user-error "No Markdown tables with TBLFM comments found")
      (dolist (line tables)
        (save-excursion
          (mtf--goto-line line)
          (markdown-table-formulas-evaluate)))
      (message "Evaluated %d table%s"
               (length tables)
               (if (= (length tables) 1) "" "s")))))

(defvar markdown-table-formulas-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-x f") #'markdown-table-formulas-evaluate)
    (define-key map (kbd "C-c C-x F") #'markdown-table-formulas-evaluate-buffer)
    map)
  "Keymap for `markdown-table-formulas-mode'.")

;;;###autoload
(define-minor-mode markdown-table-formulas-mode
  "Minor mode for evaluating formulas in Markdown pipe tables.
\\{markdown-table-formulas-mode-map}"
  :lighter " MTF"
  :keymap markdown-table-formulas-mode-map)

(provide 'markdown-table-formulas)
;;; markdown-table-formulas.el ends here
