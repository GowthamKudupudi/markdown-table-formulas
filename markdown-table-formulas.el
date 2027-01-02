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
;; Evaluate formulas in GitHub-flavored Markdown pipe tables without
;; converting them to Org tables.  The `mtf-' prefix is short for
;; Markdown Table Formulas.
;;
;; Three fenced formula block languages are supported after a table:
;;
;;   a1-tblfm     A1-style formulas such as D2=B2*C2 and D4=SUM(D2:D3)
;;   org-tblfm    Org-style formulas such as @2$4=@2$2*@2$3 and $4=$2*$3
;;   elisp        Arbitrary Elisp using `@' references and `sett'
;;
;; A1/Org-style formulas may also be embedded in TBLFM HTML comments
;; after the table, either single-line or multi-line:
;;
;;   <!-- TBLFM: B2=A2*2; B3=A3*2 -->
;;   <!-- TBLFM
;;   $2=$1*2
;;   -->
;;
;; The colon after `TBLFM' is optional.  Both A1-style and Org-style
;; formulas are accepted inside TBLFM comments.  Comments may be mixed
;; with fenced blocks.
;;
;; A table may have several formula blocks; they execute in definition
;; order, and each block sees updates written by earlier blocks.  A
;; `a1-tblfm' or `org-tblfm' block or comment may also use `;', `::',
;; or separate lines for multiple formulas, variables, REMOTE, and
;; spreadsheet functions such as SUM, AVERAGE, MIN, MAX, IF, INDEX,
;; TRANSPOSE, and CUMSUM.  In those two styles headers count as row 1
;; when present (`@I' is the first body row).
;;
;; For safety, `elisp' fences are skipped unless `mtf-elisp-enabled' is
;; non-nil; `a1-tblfm' and `org-tblfm' blocks and comments are always
;; evaluated.  A `#### TBLFM' heading before a block is optional; when
;; present it folds the block and toggles all following blocks without
;; their own heading.  Blocks without any heading remain unfolded.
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
;; to sort rows by that column, and define a comparator with
;; `(def-tsort-lt COL (tcell bcell) BODY...)'.  `def-tsort-lt 1' sorts
;; body rows by column 1.  BODY receives two raw cell strings and must
;; return non-nil when tcell should come before bcell.  Sorting uses
;; quicksort, keeps the header and delimiter rows fixed, and preserves
;; original order for ties.  Example:
;;
;;   #### TBLFM
;;   ```elisp
;;   (def-tsort-lt 1 (tcell bcell)
;;     (let ((a (sscan "%d/%d/%d" tcell))
;;           (b (sscan "%d/%d/%d" bcell)))
;;       (< (+ (nth 0 a) (* 31 (nth 1 a)) (* 12 31 (nth 2 a)))
;;          (+ (nth 0 b) (* 31 (nth 1 b)) (* 12 31 (nth 2 b))))))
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
(require 'hideshow)
(require 'subr-x)

(defvar markdown-fontify-code-blocks-natively)
(defvar mtf-mode)
(defvar markdown-code-lang-modes)
(defvar markdown-ts-fontify-code-blocks-natively)
(defvar markdown-ts-code-block-modes)

(defgroup markdown-table-formulas nil
  "Formulas in Markdown pipe tables."
  :group 'markdown)

(defcustom mtf-number-format "%.10g"
  "Format string used for numeric formula results."
  :type 'string)

(defcustom mtf-elisp-enabled nil
  "When non-nil, evaluate `elisp' fenced formula blocks.
`org-tblfm' and `a1-tblfm' blocks are always evaluated.  For safety,
arbitrary Elisp blocks are skipped unless this is enabled."
  :type 'boolean)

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

(defvar-local mtf--line-starts-cache nil
  "Cached line beginnings for this buffer, keyed by modification tick.")

(defun mtf--line-starts ()
  "Return a vector of the beginning positions of every line in the buffer.
The cache is invalidated whenever the buffer text or narrowing changes,
so line access is O(1) after one linear scan."
  (let* ((tick (buffer-chars-modified-tick))
         (beg (point-min))
         (end (point-max))
         (cache mtf--line-starts-cache))
    (if (and cache
             (= tick (plist-get cache :tick))
             (= beg (plist-get cache :beg))
             (= end (plist-get cache :end)))
        (plist-get cache :starts)
      (let (starts)
        (save-excursion
          (goto-char beg)
          (push beg starts)
          (while (search-forward "\n" end t)
            (push (point) starts)))
        (setq starts (vconcat (nreverse starts)))
        (setq mtf--line-starts-cache
              (list :tick tick :beg beg :end end :starts starts))
        starts))))

(defun mtf--line-string (n)
  "Return line N (1-based) of the current buffer without its newline."
  (let* ((starts (mtf--line-starts))
         (idx (1- n)))
    (if (and (>= idx 0) (< idx (length starts)))
        (let ((start (aref starts idx)))
          (if (= start (point-max))
              ""
            (save-excursion
              (goto-char start)
              (buffer-substring-no-properties start
                                              (line-end-position)))))
      (save-excursion
        (goto-char (point-min))
        (forward-line (1- n))
        (buffer-substring-no-properties (line-beginning-position)
                                        (line-end-position))))))

(defun mtf--line-count ()
  "Return the number of lines in the current buffer."
  (length (mtf--line-starts)))

(defun mtf--line-number-at-position (pos)
  "Return the 1-based line number of buffer position POS."
  (let* ((starts (mtf--line-starts))
         (lo 0)
         (hi (1- (length starts))))
    (while (< lo hi)
      (let ((mid (/ (+ lo hi 1) 2)))
        (if (<= (aref starts mid) pos)
            (setq lo mid)
          (setq hi (1- mid)))))
    (1+ lo)))

(defun mtf--goto-line (n)
  "Move point to the beginning of line N."
  (let ((starts (mtf--line-starts)))
    (if (and (>= n 1) (<= n (length starts)))
        (goto-char (aref starts (1- n)))
      (goto-char (point-min))
      (forward-line (1- n)))))

(defun mtf--generic-fence-open (line)
  "Return (CHAR . LENGTH) if LINE opens a Markdown fenced code block."
  (when (string-match "\\`[ \t]*\\(`\\{3,\\}\\|~\\{3,\\}\\)" line)
    (let ((marker (match-string 1 line)))
      (cons (aref marker 0) (length marker)))))

(defun mtf--generic-fence-close-p (line open)
  "Return non-nil if LINE closes fenced code block OPEN."
  (and open
       (let ((ch (car open))
             (min-len (cdr open)))
         (string-match
          (concat "\\`[ \t]*"
                  (regexp-quote (char-to-string ch))
                  "\\{" (number-to-string min-len) ",\\}[ \t]*\\'")
          line))))

(defvar-local mtf--fence-ranges-cache nil
  "Cached fenced code block line ranges for this buffer.")

(defun mtf--fence-ranges ()
  "Return a vector of (START . END) fenced code block line ranges."
  (let* ((tick (buffer-chars-modified-tick))
         (beg (point-min))
         (end (point-max))
         (cache mtf--fence-ranges-cache))
    (if (and cache
             (= tick (plist-get cache :tick))
             (= beg (plist-get cache :beg))
             (= end (plist-get cache :end)))
        (plist-get cache :ranges)
      (let* ((n (mtf--line-count))
             (i 1)
             ranges)
        (while (<= i n)
          (let ((open (mtf--generic-fence-open (mtf--line-string i))))
            (if open
                (let ((start i)
                      (scan (1+ i))
                      closed)
                  (while (and (<= scan n) (not closed))
                    (if (mtf--generic-fence-close-p
                         (mtf--line-string scan) open)
                        (setq closed scan)
                      (setq scan (1+ scan))))
                  (push (cons start (or closed n)) ranges)
                  (setq i (1+ (or closed n))))
              (setq i (1+ i)))))
        (setq ranges (vconcat (nreverse ranges)))
        (setq mtf--fence-ranges-cache
              (list :tick tick :beg beg :end end :ranges ranges))
        ranges))))

(defun mtf--fenced-line-p (line)
  "Return non-nil if line number LINE is inside a fenced code block."
  (let ((ranges (mtf--fence-ranges))
        found)
    (cl-loop for range across ranges
             until (> (car range) line)
             when (and (<= (car range) line)
                       (<= line (cdr range)))
             do (setq found t)
             and return t)
    found))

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

(defun mtf--fence-language (line)
  "Return (LANGUAGE . NAME) if LINE opens a supported formula fence.
LANGUAGE is `elisp', `org', or `a1' and NAME is the fence info string."
  (when (let ((case-fold-search t))
          (string-match
           "\\`[ \t]*```+[ \t]*\\([^ \t`]+\\)[ \t]*\\'" line))
    (let* ((name (downcase (match-string 1 line)))
           (language (cond
                      ((member name '("elisp" "emacs-lisp" "lisp")) 'elisp)
                      ((equal name "org-tblfm") 'org)
                      ((equal name "a1-tblfm") 'a1)
                      (t nil))))
      (when language
        (cons language name)))))

(defun mtf--formula-fence-open-p (line)
  "Return non-nil if LINE opens a supported formula code block."
  (mtf--fence-language line))

(defun mtf--elisp-fence-open-p (line)
  "Return non-nil if LINE opens a fenced elisp code block."
  (eq (car (mtf--fence-language line)) 'elisp))

(defun mtf--tblfm-heading-p (line)
  "Return non-nil if LINE is an ATX `TBLFM' heading."
  (string-match-p
   "\\`[ \t]*#\\{1,6\\}[ \t]+TBLFM[ \t]*#*[ \t]*\\'" line))

(defun mtf--elisp-fence-close-p (line)
  "Return non-nil if LINE closes a fenced code block."
  (string-match-p "\\`[ \t]*```+[ \t]*\\'" line))

(defun mtf--comment-opening (line)
  "Return plist describing LINE opening a TBLFM HTML comment, or nil.
The plist contains :language, :language-name, :content-offset, and
:rest.  Supported forms are `<!-- TBLFM: ... -->', `<!--TBLFM:
... -->', and a multiline opener such as `<!-- TBLFM' or
`<!-- TBLFM:'.  Space after `<!--' and the colon after `TBLFM' are
optional."
  (let ((case-fold-search t))
    (when (string-match "\\`[ \t]*<!--[ \t]*TBLFM\\(.*\\)\\'" line)
      (let* ((tail (match-string 1 line))
             (tail-base (match-beginning 1))
             (rest nil)
             (offset nil))
        (cond
         ((string-match "\\`[ \t]*:[ \t]*\\(.*\\)\\'" tail)
          (setq rest (match-string 1 tail)
                offset (+ tail-base (match-beginning 1))))
         ((string-match "\\`[ \t]+\\(.*\\)\\'" tail)
          (setq rest (match-string 1 tail)
                offset (+ tail-base (match-beginning 1))))
         ((string-blank-p tail)
          (setq rest ""
                offset (length line))))
        (when offset
          (list :language 'org
                :language-name "TBLFM"
                :content-offset offset
                :rest rest))))))

(defun mtf--comment-closing (line)
  "If LINE closes a TBLFM comment, return its content before `-->'.
Otherwise return nil."
  (when (string-match "\\`\\(.*?\\)[ \t]*-->[ \t]*\\'" line)
    (match-string 1 line)))

(defun mtf--read-comment-block (open info n heading)
  "Read TBLFM comment starting at line OPEN with opening INFO up to N.
HEADING is the optional line of the preceding `TBLFM' heading.  Return
a formula block plist whose :next is the line after the comment."
  (let* ((content-offset (plist-get info :content-offset))
         (rest (plist-get info :rest))
         (opening-close (mtf--comment-closing rest))
         close-line
         next-line
         entries)
    (push (cons open (or opening-close rest)) entries)
    (if opening-close
        (setq close-line open
              next-line (1+ open))
      (let ((scan (1+ open))
            closed)
        (while (and (<= scan n) (not closed))
          (let* ((s (mtf--line-string scan))
                 (content (mtf--comment-closing s)))
            (if content
                (progn
                  (push (cons scan content) entries)
                  (setq close-line scan
                        next-line (1+ scan)
                        closed t))
              (push (cons scan s) entries)))
          (setq scan (1+ scan)))
        (unless closed
          (mtf--error "Unterminated TBLFM comment"))))
    (let ((ordered (nreverse entries)))
      (while (and ordered (string-blank-p (cdr (car ordered))))
        (setq ordered (cdr ordered)))
      (while (and ordered (string-blank-p (cdr (car (last ordered)))))
        (setq ordered (butlast ordered)))
      (list :language (plist-get info :language)
            :language-name (plist-get info :language-name)
            :comment t
            :content-offset content-offset
            :open open
            :close close-line
            :heading heading
            :lines (mapcar #'cdr ordered)
            :first-line (if ordered (caar ordered) open)
            :last-line (if ordered (caar (last ordered)) open)
            :next next-line))))

(defun mtf--read-formula-blocks (start n)
  "Read formula blocks after line START, up to line N.
A formula block is either a fenced `elisp', `org-tblfm', or
`a1-tblfm' code block or a TBLFM HTML comment such as
`<!-- TBLFM: ... -->'.  Return a list of block plists in definition
order, each with `:language', `:open', `:close', `:heading', `:lines',
`:first-line', `:last-line', `:comment', and `:next'.  Skip blank lines
and optional `TBLFM' headings between blocks."
  (let ((line start)
        blocks)
    (let (done)
      (while (and (<= line n) (not done))
        (while (and (<= line n)
                    (string-blank-p (mtf--line-string line)))
          (setq line (1+ line)))
        (if (> line n)
            (setq done t)
          (let ((heading nil))
            (when (mtf--tblfm-heading-p (mtf--line-string line))
              (setq heading line
                    line (1+ line))
              (while (and (<= line n)
                          (string-blank-p (mtf--line-string line)))
                (setq line (1+ line))))
            (let* ((line-str (and (<= line n)
                                  (mtf--line-string line)))
                   (comment-info (and line-str
                                      (mtf--comment-opening line-str)))
                   (fence-info (and line-str
                                    (not comment-info)
                                    (mtf--fence-language line-str))))
              (cond
               (comment-info
                (let ((block (mtf--read-comment-block
                              line comment-info n heading)))
                  (push block blocks)
                  (setq line (plist-get block :next))))
               (fence-info
                (let* ((language (car fence-info))
                       (name (cdr fence-info))
                       (open line)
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
                    (mtf--error "Unterminated %s code block" name))
                  (let ((close (1- line)))
                    (push (list :language language
                                :language-name name
                                :comment nil
                                :open open
                                :close close
                                :heading heading
                                :lines (nreverse lines)
                                :first-line (1+ open)
                                :last-line (max (1+ open) (1- close))
                                :next line)
                          blocks))))
               (t
                (setq done t))))))))
    (nreverse blocks)))

(defun mtf--read-elisp-block (start n)
  "Read the first formula fenced code block after line START, up to N.
Return a block plist or nil if no formula fence starts after the table."
  (car (mtf--read-formula-blocks start n)))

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
         (blocks (condition-case nil
                     (mtf--read-formula-blocks
                      (1+ bottom) n)
                   (error nil)))
         (first (car blocks))
         (last-block (car (last blocks)))
         (headings (cl-loop for b in blocks
                            for h = (plist-get b :heading)
                            when h collect h))
         (start (cl-loop for b in blocks
                         minimize (or (plist-get b :heading)
                                      (plist-get b :open))))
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
          :formula-blocks blocks
          :formula-lines (plist-get first :lines)
          :formula-open (plist-get first :open)
          :formula-close (plist-get last-block :close)
          :formula-heading (or (plist-get first :heading)
                               (car headings))
          :formula-headings headings
          :formula-start start
          :indent indent
          :name name)))

(defun mtf--table-evaluable-p (table)
  "Return non-nil if TABLE has a formula block or sort marker."
  (let* ((info (plist-get table :info))
         (blocks (plist-get info :formula-blocks))
         (delim (plist-get info :delimiter)))
    (or (cl-some (lambda (block)
                   (cl-some (lambda (s)
                              (not (string-blank-p s)))
                            (plist-get block :lines)))
                 blocks)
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
  "Return non-nil if LINE is inside the formula blocks described by INFO.
The range includes the TBLFM headings, fences, and content."
  (let ((start (or (plist-get info :formula-start)
                   (plist-get info :formula-heading)
                   (plist-get info :formula-open)))
        (end (plist-get info :formula-close)))
    (and start end (<= start line) (<= line end))))

(defun mtf--table-bounds-for-delimiter (delim)
  "Return (TOP . BOTTOM) line bounds for the table with delimiter row DELIM."
  (let ((n (mtf--line-count))
        (top delim)
        (bottom delim))
    (while (and (> top 1)
                (not (mtf--fenced-line-p (1- top)))
                (mtf--table-line-p
                 (mtf--line-string (1- top))))
      (setq top (1- top)))
    (while (and (< bottom n)
                (not (mtf--fenced-line-p (1+ bottom)))
                (mtf--table-line-p
                 (mtf--line-string (1+ bottom))))
      (setq bottom (1+ bottom)))
    (cons top bottom)))

(defun mtf--table-info-local-at-line (ln)
  "Return table info near line LN without parsing every table in the buffer.
The table containing LN is preferred.  If LN is inside an attached
formula block, return that table's info.  Return nil when no local
table applies."
  (let* ((n (mtf--line-count))
         (line (and (<= 1 ln n) (mtf--line-string ln)))
         info)
    (when (and line
               (not (mtf--fenced-line-p ln))
               (or (mtf--table-line-p line)
                   (mtf--delimiter-row-p line)))
      (let ((top ln)
            (bottom ln))
        (while (and (> top 1)
                    (not (mtf--fenced-line-p (1- top)))
                    (mtf--table-line-p
                     (mtf--line-string (1- top))))
          (setq top (1- top)))
        (while (and (< bottom n)
                    (not (mtf--fenced-line-p (1+ bottom)))
                    (mtf--table-line-p
                     (mtf--line-string (1+ bottom))))
          (setq bottom (1+ bottom)))
        (let ((delim (cl-loop for l from top to bottom
                              when (mtf--delimiter-row-p
                                    (mtf--line-string l))
                              return l)))
          (when delim
            (setq info (mtf--table-info top delim bottom))))))
    (unless info
      (let ((scan ln))
        (while (and (>= scan 1) (not info))
          (when (and (not (mtf--fenced-line-p scan))
                     (mtf--delimiter-row-p
                      (mtf--line-string scan)))
            (let* ((bounds (mtf--table-bounds-for-delimiter scan))
                   (candidate (mtf--table-info
                               (car bounds) scan (cdr bounds))))
              (when (mtf--formula-block-range-p candidate ln)
                (setq info candidate))))
          (setq scan (1- scan)))))
    info))

(defun mtf--find-table-at-point ()
  "Find the Markdown table at point and its following formula blocks.
If point is inside a table's TBLFM formula block, return that table's
info rather than the nearest table.  Otherwise return the table
containing point, or the nearest evaluable table to point."
  (let* ((ln (line-number-at-pos))
         (local (mtf--table-info-local-at-line ln)))
    (if local
        (progn
          (unless (mtf--table-evaluable-p (list :info local))
            (mtf--error
             "No formula code block after table"))
          local)
      (let* ((tables (mtf--collect-all-tables))
             (inside (cl-find-if (lambda (table)
                                   (mtf--table-range-p
                                    (plist-get table :info) ln))
                                 tables)))
        (when (and inside
                   (not (mtf--table-evaluable-p inside)))
          (mtf--error
           "No formula code block after table"))
        (let ((in-formula (cl-find-if
                           (lambda (table)
                             (mtf--formula-block-range-p
                              (plist-get table :info) ln))
                           tables)))
          (when in-formula
            (unless (mtf--table-evaluable-p in-formula)
              (mtf--error
               "No formula code block after table"))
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
          (plist-get table :info))))))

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

(defun mtf--table-from-info (info)
  "Read a table object from INFO."
  (let ((table (mtf--read-table info)))
    (plist-put table :name (plist-get info :name))
    (plist-put table :dirty nil)
    table))

(defun mtf--copy-table (table)
  "Return a shallow copy of TABLE with independently mutable vectors."
  (let ((copy (copy-sequence table)))
    (when (plist-member table :cells)
      (plist-put copy :cells (copy-sequence (plist-get table :cells))))
    (when (vectorp (plist-get table :header-cells))
      (plist-put copy :header-cells
                 (copy-sequence (plist-get table :header-cells))))
    (when (vectorp (plist-get table :aligns))
      (plist-put copy :aligns
                 (copy-sequence (plist-get table :aligns))))
    (when (vectorp (plist-get table :sorts))
      (plist-put copy :sorts
                 (copy-sequence (plist-get table :sorts))))
    (when (plist-get table :exempt-rows)
      (plist-put copy :exempt-rows
                 (mapcar #'copy-sequence
                         (plist-get table :exempt-rows))))
    copy))

(defvar-local mtf--tables-cache nil
  "Cached parsed tables for this buffer, keyed by modification tick.")

(defun mtf--collect-all-tables-uncached ()
  "Read every Markdown pipe table in the current buffer."
  (let* ((n (mtf--line-count))
         (candidate-re
          "^[ \t\r|:^v-]*-[ \t\r|:^v-]*$")
         tables)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward candidate-re nil t)
        (let* ((pos (match-beginning 0))
               (ln (mtf--line-number-at-position pos))
               (line (match-string-no-properties 0)))
          (if (or (mtf--fenced-line-p ln)
                  (not (mtf--delimiter-row-p line)))
              (goto-char (match-end 0))
            (let* ((delim ln)
                   (bounds (mtf--table-bounds-for-delimiter delim))
                   (top (car bounds))
                   (bottom (cdr bounds))
                   (info (mtf--table-info top delim bottom))
                   (table (mtf--table-from-info info)))
              (push table tables)
              (if (< bottom n)
                  (mtf--goto-line (1+ bottom))
                (goto-char (point-max))))))))
    (nreverse tables)))

(defun mtf--collect-all-tables ()
  "Read every Markdown pipe table in the current buffer.
Return table plists in document order, each with :name, :info, and
:dirty fields.  Results are cached by buffer modification tick and
returned as independent copies so callers may mutate them safely."
  (let* ((tick (buffer-chars-modified-tick))
         (beg (point-min))
         (end (point-max))
         (cache mtf--tables-cache))
    (if (and cache
             (= tick (plist-get cache :tick))
             (= beg (plist-get cache :beg))
             (= end (plist-get cache :end)))
        (mapcar #'mtf--copy-table (plist-get cache :tables))
      (let ((tables (mtf--collect-all-tables-uncached)))
        (setq mtf--tables-cache
              (list :tick tick :beg beg :end end
                    :tables (mapcar #'mtf--copy-table tables)))
        tables))))

(cl-defstruct (mtf--table-pool
               (:constructor mtf--new-table-pool (tables all-loaded buffer))
               (:copier nil))
  "Lazy table collection used during single-table evaluation."
  tables
  all-loaded
  buffer)

(defun mtf--table-pool-from-table (table)
  "Return a new lazy table pool containing just TABLE."
  (mtf--new-table-pool (list table) nil (current-buffer)))

(defun mtf--table-pool-loaded-tables (pool)
  "Return the tables already loaded into POOL."
  (mtf--table-pool-tables pool))

(defun mtf--table-pool-add-table (pool table)
  "Add TABLE to POOL unless a table with the same delimiter is loaded."
  (let ((delimiter (plist-get (plist-get table :info) :delimiter)))
    (unless (cl-find delimiter (mtf--table-pool-tables pool)
                     :key (lambda (tbl)
                            (plist-get (plist-get tbl :info) :delimiter))
                     :test #'=)
      (setf (mtf--table-pool-tables pool)
            (cons table (mtf--table-pool-tables pool)))))
  table)

(defun mtf--table-pool-all-tables (pool)
  "Return all tables in POOL, parsing remaining ones if needed."
  (unless (mtf--table-pool-all-loaded pool)
    (let* ((loaded (mtf--table-pool-tables pool))
           (collected (mtf--collect-all-tables))
           (merged
            (mapcar (lambda (table)
                      (or (cl-find
                           (plist-get (plist-get table :info) :delimiter)
                           loaded
                           :key (lambda (tbl)
                                  (plist-get (plist-get tbl :info)
                                             :delimiter))
                           :test #'=)
                          table))
                    collected)))
      (dolist (table loaded)
        (unless (cl-find
                 (plist-get (plist-get table :info) :delimiter)
                 merged
                 :key (lambda (tbl)
                        (plist-get (plist-get tbl :info) :delimiter))
                 :test #'=)
          (setq merged (append merged (list table)))))
      (setf (mtf--table-pool-tables pool) merged
            (mtf--table-pool-all-loaded pool) t)))
  (mtf--table-pool-tables pool))

(defun mtf--table-info-by-name-local (name)
  "Return info for the first table named NAME without parsing other tables."
  (let ((n (mtf--line-count))
        (ln 1)
        found)
    (while (and (<= ln n) (not found))
      (let* ((line (mtf--line-string ln))
             (heading (mtf--heading-name line)))
        (if (and heading (equal heading name))
            (let ((scan (1+ ln))
                  stop)
              (while (and (<= scan n) (not stop) (not found))
                (let* ((s (mtf--line-string scan))
                       (h (mtf--heading-name s)))
                  (cond
                   ((and h (not (equal h "TBLFM")))
                    (setq stop t))
                   ((and (not (mtf--fenced-line-p scan))
                         (mtf--delimiter-row-p s))
                    (let* ((bounds (mtf--table-bounds-for-delimiter scan))
                           (info (mtf--table-info
                                  (car bounds) scan (cdr bounds))))
                      (when (equal (plist-get info :name) name)
                        (setq found info)))
                    (setq stop t))))
                (setq scan (1+ scan)))
              (setq ln (1+ ln)))
          (setq ln (1+ ln)))))
    found))

(defun mtf--table-pool-find-by-name (pool name)
  "Return the table named NAME in POOL, loading only that table if needed."
  (or (cl-find name (mtf--table-pool-tables pool)
               :key (lambda (tbl) (plist-get tbl :name))
               :test #'equal)
      (when (not (mtf--table-pool-all-loaded pool))
        (let ((info (mtf--table-info-by-name-local name)))
          (when info
            (mtf--table-pool-add-table
             pool (mtf--table-from-info info)))))))

(defun mtf--table-pool-find-by-delimiter (pool delimiter)
  "Return the table at DELIMITER in POOL, loading all tables if needed."
  (or (cl-find delimiter (mtf--table-pool-tables pool)
               :key (lambda (tbl)
                      (plist-get (plist-get tbl :info) :delimiter))
               :test #'=)
      (cl-find delimiter (mtf--table-pool-all-tables pool)
               :key (lambda (tbl)
                      (plist-get (plist-get tbl :info) :delimiter))
               :test #'=)))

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

(defun mtf--ctx-tables (ctx)
  "Return all tables available in evaluation context CTX."
  (let ((pool (plist-get ctx :pool)))
    (if pool
        (mtf--table-pool-all-tables pool)
      (plist-get ctx :tables))))

(defun mtf--ctx-find-table-by-name (ctx name &optional noerror)
  "Return the table named NAME in context CTX.
Unless NOERROR is non-nil, signal an error if no such table exists."
  (let ((pool (plist-get ctx :pool)))
    (if pool
        (let ((table (mtf--table-pool-find-by-name pool name)))
          (if table
              table
            (unless noerror
              (mtf--error "Unknown table reference: @%s" name))))
      (if noerror
          (cl-find name (plist-get ctx :tables)
                   :key (lambda (tbl) (plist-get tbl :name))
                   :test #'equal)
        (mtf--find-table-by-name (plist-get ctx :tables) name)))))

(defun mtf--table-name-exists-p (ctx name)
  "Return non-nil if context CTX has a table NAME."
  (and (mtf--ctx-find-table-by-name ctx name t) t))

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
                      (mtf--ctx-find-table-by-name
                       ctx (plist-get ref :table))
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
        (mtf--ctx-tables ctx) (plist-get ref :col)))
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
         (tables (mtf--ctx-tables ctx))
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

(defconst mtf--sscan-space-chars
  '(?\s ?\t ?\n ?\v ?\f ?\r))

(defconst mtf--sscan-integer-res
  '((?d . "[-+]?[0-9]+")
    (?u . "[-+]?[0-9]+")
    (?o . "[-+]?[0-7]+")
    (?x . "[-+]?\\(?:0[xX]\\)?[0-9a-fA-F]+")
    (?X . "[-+]?\\(?:0[xX]\\)?[0-9a-fA-F]+")
    (?i . "[-+]?\\(?:0[xX][0-9a-fA-F]+\\|0[0-7]*\\|[1-9][0-9]*\\)")))

(defconst mtf--sscan-float-re
  (concat
   "[-+]?\\(?:"
   "0[xX]\\(?:[0-9a-fA-F]+\\(?:\\.[0-9a-fA-F]*\\)?\\|\\.[0-9a-fA-F]+\\)\\(?:[pP][-+]?[0-9]+\\)?"
   "\\|"
   "\\(?:[0-9]+\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\(?:[eE][-+]?[0-9]+\\)?"
   "\\|"
   "[iI][nN][fF]\\(?:[iI][nN][iI][tT][yY]\\)?"
   "\\|"
   "[nN][aA][nN]\\(?:[(][0-9A-Za-z_]*[)]\\)?"
   "\\)"))

(defvar mtf--sscan-format-cache (make-hash-table :test #'equal))

(defun mtf--sscan-compile-scanset (format i)
  "Parse a scanset in FORMAT starting at I, just after `['.
Return (NEW-INDEX . SCANSET)."
  (let ((len (length format))
        (negative nil)
        ranges
        closed)
    (when (and (< i len) (eq (aref format i) ?^))
      (setq negative t)
      (setq i (1+ i)))
    (when (and (< i len) (eq (aref format i) ?\]))
      (push (cons ?\] ?\]) ranges)
      (setq i (1+ i)))
    (while (and (< i len) (not closed))
      (let ((ch (aref format i)))
        (cond
         ((eq ch ?\])
          (setq closed t)
          (setq i (1+ i)))
         ((and (< (+ i 2) len)
               (eq (aref format (+ i 1)) ?-)
               (not (eq (aref format (+ i 2)) ?\])))
          (let ((end (aref format (+ i 2))))
            (if (<= ch end)
                (push (cons ch end) ranges)
              (push (cons ch ch) ranges)
              (push (cons ?- ?-) ranges)
              (push (cons end end) ranges))
            (setq i (+ i 3))))
         (t
          (push (cons ch ch) ranges)
          (setq i (1+ i))))))
    (unless closed
      (mtf--error "Unterminated scanset in sscan format"))
    (cons i (cons negative (nreverse ranges)))))

(defun mtf--sscan-compile (format)
  "Compile scanf-like FORMAT into a list of tokens."
  (let ((i 0)
        (len (length format))
        tokens)
    (while (< i len)
      (let ((c (aref format i)))
        (cond
         ((memq c mtf--sscan-space-chars)
          (while (and (< i len)
                      (memq (aref format i) mtf--sscan-space-chars))
            (setq i (1+ i)))
          (push '(space) tokens))
         ((eq c ?%)
          (setq i (1+ i))
          (when (>= i len)
            (mtf--error "Trailing %% in sscan format"))
          (if (eq (aref format i) ?%)
              (progn
                (push (list 'lit ?%) tokens)
                (setq i (1+ i)))
            (let ((suppress nil)
                  (width nil))
              (when (and (< i len) (eq (aref format i) ?*))
                (setq suppress t)
                (setq i (1+ i)))
              (when (and (< i len)
                         (>= (aref format i) ?0)
                         (<= (aref format i) ?9))
                (let ((start i))
                  (while (and (< i len)
                              (>= (aref format i) ?0)
                              (<= (aref format i) ?9))
                    (setq i (1+ i)))
                  (setq width (string-to-number
                               (substring format start i)))
                  (when (<= width 0)
                    (mtf--error
                     "Invalid field width in sscan format"))))
              (when (< i len)
                (pcase (aref format i)
                  (?h
                   (setq i (1+ i))
                   (when (and (< i len) (eq (aref format i) ?h))
                     (setq i (1+ i))))
                  (?l
                   (setq i (1+ i))
                   (when (and (< i len) (eq (aref format i) ?l))
                     (setq i (1+ i))))
                  ((or ?j ?z ?t ?L)
                   (setq i (1+ i)))))
              (when (>= i len)
                (mtf--error "Trailing %% in sscan format"))
              (let ((spec (aref format i)))
                (setq i (1+ i))
                (cond
                 ((eq spec ?\[)
                  (let ((parsed (mtf--sscan-compile-scanset format i)))
                    (setq i (car parsed))
                    (push (list 'conv ?\[ suppress width (cdr parsed))
                          tokens)))
                 ((memq spec '(?d ?i ?u ?o ?x ?X
                               ?f ?F ?e ?E ?g ?G ?a ?A
                               ?s ?c ?n))
                  (push (list 'conv spec suppress width) tokens))
                 (t
                  (mtf--error
                   "Unsupported sscan conversion: %%%c" spec)))))))
         (t
          (push (list 'lit c) tokens)
          (setq i (1+ i))))))
    (nreverse tokens)))

(defun mtf--sscan-int-base (text)
  "Return the integer base for a `%i' field TEXT."
  (let ((i 0) (len (length text)))
    (when (and (< i len) (memq (aref text i) '(?+ ?-)))
      (setq i (1+ i)))
    (cond
     ((and (<= (+ i 2) len)
           (eq (aref text i) ?0)
           (memq (aref text (1+ i)) '(?x ?X)))
      16)
     ((and (< i len) (eq (aref text i) ?0))
      8)
     (t 10))))

(defun mtf--sscan-parse-integer (text base)
  "Parse integer TEXT in BASE."
  (let ((i 0) (len (length text)) (sign 1))
    (when (and (< i len) (memq (aref text i) '(?+ ?-)))
      (when (eq (aref text i) ?-)
        (setq sign -1))
      (setq i (1+ i)))
    (when (and (= base 16)
               (<= (+ i 2) len)
               (eq (aref text i) ?0)
               (memq (aref text (1+ i)) '(?x ?X)))
      (setq i (+ i 2)))
    (* sign (string-to-number (substring text i) base))))

(defun mtf--sscan-hex-digit (ch)
  "Return the numeric value of hex digit CH."
  (cond
   ((and (>= ch ?0) (<= ch ?9)) (- ch ?0))
   ((and (>= ch ?a) (<= ch ?f)) (+ 10 (- ch ?a)))
   (t (+ 10 (- ch ?A)))))

(defun mtf--sscan-parse-hex-float (body)
  "Parse hex floating-point BODY beginning with `0x' or `0X'."
  (let* ((s (substring body 2))
         (p (string-match "[pP]" s))
         (mantissa (if p (substring s 0 p) s))
         (exponent (if p (string-to-number (substring s (1+ p))) 0))
         (dot (string-match "\\." mantissa))
         (int-part (if dot (substring mantissa 0 dot) mantissa))
         (frac-part (if dot (substring mantissa (1+ dot)) ""))
         (value 0.0))
    (dotimes (i (length int-part))
      (setq value (+ (* value 16.0)
                     (mtf--sscan-hex-digit (aref int-part i)))))
    (let ((scale (/ 1.0 16.0)))
      (dotimes (i (length frac-part))
        (setq value (+ value
                       (* (mtf--sscan-hex-digit (aref frac-part i)) scale)))
        (setq scale (/ scale 16.0))))
    (* value (expt 2.0 exponent))))

(defun mtf--sscan-parse-float (text)
  "Parse floating-point TEXT."
  (let* ((i 0)
         (len (length text))
         (sign 1))
    (when (and (< i len) (memq (aref text i) '(?+ ?-)))
      (when (eq (aref text i) ?-)
        (setq sign -1))
      (setq i (1+ i)))
    (let* ((body (substring text i))
           (lower (downcase body)))
      (cond
       ((string-prefix-p "inf" lower)
        (string-to-number (if (< sign 0) "-1.0e+INF" "1.0e+INF")))
       ((string-prefix-p "nan" lower)
        (string-to-number "0.0e+NaN"))
       ((string-prefix-p "0x" lower)
        (* sign (mtf--sscan-parse-hex-float body)))
       (t
        (float (string-to-number text)))))))

(defun mtf--sscan-scanset-p (ch scanset)
  "Return non-nil when CH is matched by compiled SCANSET."
  (let* ((negated (car scanset))
         (found (cl-some (lambda (range)
                           (and (<= (car range) ch)
                                (<= ch (cdr range))))
                         (cdr scanset))))
    (if negated (not found) found)))

(defun mtf--sscan-match-at (string pos end re)
  "Match RE at POS before END in STRING, returning matched text or nil."
  (let* ((sub (substring string pos end))
         (case-fold-search nil))
    (when (string-match (concat "\\`" re) sub)
      (match-string 0 sub))))

(defun mtf--sscan-scan (tokens string)
  "Scan STRING according to compiled TOKENS.
Return a list of parsed values, or nil on failure."
  (let ((pos 0) (len (length string)) values failed)
    (while (and tokens (not failed))
      (let ((token (pop tokens)))
        (pcase (car token)
          ('space
           (while (and (< pos len)
                       (memq (aref string pos) mtf--sscan-space-chars))
             (setq pos (1+ pos))))
          ('lit
           (let ((ch (cadr token)))
             (if (and (< pos len) (eq (aref string pos) ch))
                 (setq pos (1+ pos))
               (setq failed t))))
          ('conv
           (let* ((spec (nth 1 token))
                  (suppress (nth 2 token))
                  (width (nth 3 token))
                  (extra (nth 4 token))
                  (value nil)
                  (matched t))
             (cond
              ((eq spec ?n)
               (setq value pos))
              ((eq spec ?c)
               (let ((n (or width 1)))
                 (if (<= (+ pos n) len)
                     (setq value (substring string pos (+ pos n))
                           pos (+ pos n))
                   (setq matched nil))))
              ((eq spec ?\[)
               (let* ((limit (or width (- len pos)))
                      (end (min len (+ pos limit)))
                      (start pos))
                 (while (and (< pos end)
                             (mtf--sscan-scanset-p
                              (aref string pos) extra))
                   (setq pos (1+ pos)))
                 (if (> pos start)
                     (setq value (substring string start pos))
                   (setq matched nil))))
              (t
               (while (and (< pos len)
                           (memq (aref string pos) mtf--sscan-space-chars))
                 (setq pos (1+ pos)))
               (let* ((end (if width (min len (+ pos width)) len))
                      (re (cond
                           ((eq spec ?s) "[^ \t\n\v\f\r]+")
                           ((memq spec '(?f ?F ?e ?E ?g ?G ?a ?A))
                            mtf--sscan-float-re)
                           (t (cdr (assq spec mtf--sscan-integer-res)))))
                      (text (and re (mtf--sscan-match-at string pos end re))))
                 (if (null text)
                     (setq matched nil)
                   (setq pos (+ pos (length text))
                         value (cond
                                ((eq spec ?s) text)
                                ((memq spec '(?f ?F ?e ?E ?g ?G ?a ?A))
                                 (mtf--sscan-parse-float text))
                                ((eq spec ?i)
                                 (mtf--sscan-parse-integer
                                  text (mtf--sscan-int-base text)))
                                ((memq spec '(?x ?X))
                                 (mtf--sscan-parse-integer text 16))
                                ((eq spec ?o)
                                 (mtf--sscan-parse-integer text 8))
                                (t
                                 (mtf--sscan-parse-integer text 10))))))))
             (if matched
                 (unless suppress
                   (push value values))
               (setq failed t)))))))
    (unless failed
      (nreverse values))))

(defun mtf--sscan (format string)
  "Parse STRING according to scanf-like FORMAT and return a list of values.
Supported conversions include %d, %i, %u, %o, %x, %X, %f, %F, %e, %E,
%g, %G, %a, %A, %s, %c, %n, and %[...] scansets, with optional `*'
suppression, field widths, length modifiers, and literal %%.  Return nil
when parsing fails."
  (let ((tokens (gethash format mtf--sscan-format-cache 'missing)))
    (when (eq tokens 'missing)
      (setq tokens (mtf--sscan-compile format))
      (puthash format tokens mtf--sscan-format-cache))
    (mtf--sscan-scan tokens string)))

(defalias 'mtf-sscan #'mtf--sscan)
(defalias 'sscan #'mtf--sscan)

(defun mtf--parse-sort-directive (form)
  "Parse FORM as a `def-tsort-lt' directive, or return nil.
A directive is `(def-tsort-lt COL (tcell bcell) BODY...)' where COL
is a positive integer column number and BODY returns non-nil when
tcell should sort before bcell."
  (when (and (consp form) (eq (car form) 'def-tsort-lt))
    (let ((col (cadr form))
          (args (caddr form))
          (body (cdddr form)))
      (unless (and (integerp col) (> col 0))
        (mtf--error
         "Sort column must be a positive integer: %S" col))
      (unless (and (consp args)
                   (null (cddr args))
                   (symbolp (car args))
                   (symbolp (cadr args)))
        (mtf--error
         "Sort declaration %d must take two arguments" col))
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
use `(def-tsort-lt COL (tcell bcell) ...)' with COL a positive integer
column number."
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
         (ctx (if (mtf--table-pool-p tables)
                  (list :current table :pool tables :tables nil)
                (list :current table :tables tables)))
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

(defun mtf--table-sort-marker-p (table)
  "Return non-nil if TABLE has an active delimiter sort marker."
  (cl-some #'identity (append (plist-get table :sorts) nil)))

(defun mtf--evaluate-table-all-blocks
    (tables table &optional single-block partial-lines line-offset)
  "Evaluate active formula blocks for TABLE in definition order.
TABLES supplies the table context for cross-table references.  When
SINGLE-BLOCK is non-nil evaluate only that block; PARTIAL-LINES
replaces its content (for `eval-region'), and LINE-OFFSET is added to
reported formula line numbers.  Return a plist with :count, :sorted,
:evaluated, and :disabled-elisp."
  (let* ((info (plist-get table :info))
         (blocks (if single-block
                     (list single-block)
                   (plist-get info :formula-blocks)))
         (count 0)
         (evaluated nil)
         (disabled-elisp nil)
         (sort-directives nil)
         (engine nil)
         (engine-dirty nil))
    (cl-labels
        ((sync-engine ()
           (when (and engine engine-dirty)
             (mtf--calc-sync-table engine table)
             (setq engine-dirty nil)))
         (ensure-engine ()
           (unless engine
             (setq engine (mtf--calc-engine-table table)))))
      (dolist (block blocks)
        (let* ((language (plist-get block :language))
               (partial-p
                (and single-block
                     (eq block single-block)
                     partial-lines
                     t))
               (lines (if partial-p
                          partial-lines
                        (plist-get block :lines)))
               (offset (if partial-p (or line-offset 0) 0)))
          (pcase language
            ((or 'org 'a1)
             (ensure-engine)
             (let ((cells (mtf--calc-evaluate-lines
                           engine lines tables offset)))
               (setq count (+ count cells)
                     evaluated t
                     engine-dirty t)))
            ('elisp
             (if (not mtf-elisp-enabled)
                 (setq disabled-elisp t)
               (sync-engine)
               (setq engine nil)
               (let* ((full-lines (plist-get block :lines))
                      (parsed-full (mtf--parse-tblfm full-lines))
                      (parsed (if partial-p
                                  (mtf--parse-tblfm lines offset)
                                parsed-full))
                      (forms (plist-get parsed :forms))
                      (form-lines (plist-get parsed :form-lines))
                      (directives
                       (plist-get parsed-full :sort-directives))
                      (ctx (if (mtf--table-pool-p tables)
                               (list :current table :pool tables :tables nil)
                             (list :current table :tables tables)))
                      (cells (mtf--eval-forms
                              ctx forms form-lines)))
                 (setq count (+ count cells)
                       sort-directives
                       (append sort-directives directives)
                       evaluated t)))))))
      (sync-engine)
      (when sort-directives
        (mtf--apply-sort-directives
         table sort-directives (plist-get table :ncols)))
      (let ((sorted
             (if (or sort-directives
                     (mtf--table-sort-marker-p table))
                 (mtf--sort-table table)
               nil)))
        (when (or evaluated sorted)
          (plist-put table :dirty t))
        (list :count count
              :sorted sorted
              :evaluated evaluated
              :disabled-elisp disabled-elisp)))))

(defun mtf--evaluate-table-all-by-delimiter
    (delimiter &optional single-block partial-lines line-offset)
  "Evaluate all active blocks for the table at DELIMITER and write changes.
SINGLE-BLOCK, PARTIAL-LINES, and LINE-OFFSET are passed to
`mtf--evaluate-table-all-blocks'.  Return its result plist."
  (save-excursion
    (mtf--goto-line delimiter)
    (mtf--enforce-single-sort-marker))
  (let* ((tables (mtf--collect-all-tables))
         (table (mtf--find-table-by-delimiter
                 tables delimiter)))
    (unless table
      (mtf--error
       "Could not find table for formula block"))
    (let ((result (mtf--evaluate-table-all-blocks
                   tables table single-block partial-lines line-offset)))
      (mtf--write-dirty-tables tables)
      result)))

;;; A1 and Org-style formula engine

;;; Tokenizer and parser

(defun mtf--calc-col-number (letters)
  "Convert spreadsheet column LETTERS to a 1-based number."
  (let ((n 0))
    (dolist (c (string-to-list (upcase letters)))
      (setq n (+ (* n 26) (1+ (- c ?A)))))
    n))

(defun mtf--calc-read-digits (s i)
  "Read digits from string S starting at index I."
  (let ((j i) (len (length s)))
    (while (and (< j len) (>= (aref s j) ?0) (<= (aref s j) ?9))
      (setq j (1+ j)))
    (when (> j i)
      (cons (string-to-number (substring s i j)) j))))

(defun mtf--calc-read-row-spec (s i)
  "Read an Org-style row spec from S at index I."
  (let ((len (length s)))
    (when (>= i len) (mtf--error "Expected row spec after @"))
    (let ((c (aref s i)))
      (cond
       ((eq c ?<) (cons '(:kind first) (1+ i)))
       ((eq c ?>) (cons '(:kind last) (1+ i)))
       ((memq c '(?I ?i)) (cons '(:kind body-first) (1+ i)))
       ((memq c '(?+ ?-))
        (let ((d (mtf--calc-read-digits s (1+ i))))
          (unless d (mtf--error "Expected digits after %c" c))
          (cons (list :kind 'rel :n (if (eq c ?-) (- (car d)) (car d)))
                (cdr d))))
       ((and (>= c ?0) (<= c ?9))
        (let ((d (mtf--calc-read-digits s i)))
          (cons (list :kind 'abs :n (car d)) (cdr d))))
       (t (mtf--error "Invalid row spec after @"))))))

(defun mtf--calc-read-col-spec (s i)
  "Read an Org-style column spec from S at index I."
  (let ((len (length s)))
    (when (>= i len) (mtf--error "Expected column spec after $"))
    (let ((c (aref s i)))
      (cond
       ((eq c ?<) (cons '(:kind first) (1+ i)))
       ((eq c ?>) (cons '(:kind last) (1+ i)))
       ((memq c '(?+ ?-))
        (let ((d (mtf--calc-read-digits s (1+ i))))
          (unless d (mtf--error "Expected digits after %c" c))
          (cons (list :kind 'rel :n (if (eq c ?-) (- (car d)) (car d)))
                (cdr d))))
       ((and (>= c ?0) (<= c ?9))
        (let ((d (mtf--calc-read-digits s i)))
          (cons (list :kind 'abs :n (car d)) (cdr d))))
       (t (mtf--error "Invalid column spec after $"))))))

(defvar mtf--calc-known-variables nil
  "Hash table of known variable names during parsing.")

(defun mtf--calc-tokenize (s)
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
            (unless (< j len) (mtf--error "Unterminated string literal"))
            (push (list 'str (apply #'string (nreverse out))) tokens)
            (setq i (1+ j))))
         ((eq c ?@)
          (let* ((r (mtf--calc-read-row-spec s (1+ i)))
                 (j (cdr r))
                 (cs nil))
            (when (and (< j len) (eq (aref s j) ?$))
              (let ((cc (mtf--calc-read-col-spec s (1+ j))))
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
                         (col (mtf--calc-col-number letters))
                         (row-abs nil)
                         (l k))
                    (when (and (< l len) (eq (aref s l) ?$))
                      (setq row-abs t l (1+ l)))
                    (let ((d (mtf--calc-read-digits s l)))
                      (unless d (mtf--error "Expected row number in A1 reference"))
                      (push (list 'ref (list :kind 'a1 :row (car d) :col col
                                             :row-abs row-abs :col-abs t))
                            tokens)
                      (setq i (cdr d)))))
              (let ((cc (mtf--calc-read-col-spec s (1+ i))))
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
               ((and mtf--calc-known-variables
                     (gethash (downcase word) mtf--calc-known-variables))
                (push (list 'ident word) tokens)
                (setq i end))
               ((string-match-p "\\`[A-Za-z]+[0-9]+\\'" word)
                (let* ((split (string-match "[0-9]" word))
                       (letters (substring word 0 split))
                       (digits (substring word split)))
                  (push (list 'ref (list :kind 'a1
                                         :row (string-to-number digits)
                                         :col (mtf--calc-col-number letters)
                                         :row-abs nil :col-abs nil))
                        tokens)
                  (setq i end)))
               ((and (string-match-p "\\`[A-Za-z]+\\'" word)
                     (< end len) (eq (aref s end) ?$)
                     (< (1+ end) len)
                     (let ((d (aref s (1+ end)))) (and (>= d ?0) (<= d ?9))))
                (let ((d (mtf--calc-read-digits s (1+ end))))
                  (push (list 'ref (list :kind 'a1
                                         :row (car d)
                                         :col (mtf--calc-col-number word)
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

(defvar mtf--calc-tokens nil
  "List of tokens for the formula currently being parsed.")
(defvar mtf--calc-token-pos 0
  "Current position in `mtf--calc-tokens'.")

(defun mtf--calc-peek ()
  "Return the current token."
  (nth mtf--calc-token-pos mtf--calc-tokens))
(defun mtf--calc-next ()
  "Consume and return the current token."
  (prog1 (nth mtf--calc-token-pos mtf--calc-tokens)
    (setq mtf--calc-token-pos (1+ mtf--calc-token-pos))))
(defun mtf--calc-peek-op (op)
  "Return non-nil if the current token is operator OP."
  (let ((tok (mtf--calc-peek)))
    (and (eq (car tok) 'op) (equal (cadr tok) op))))

(defun mtf--calc-parse-range-offset ()
  "Parse a signed integer offset in a range such as `+2+1'."
  (let ((sign 1))
    (cond ((mtf--calc-peek-op "-") (setq sign -1) (mtf--calc-next))
          ((mtf--calc-peek-op "+") (mtf--calc-next)))
    (let ((tok (mtf--calc-next)))
      (unless (eq (car tok) 'num)
        (mtf--error "Expected numeric range offset: %S" tok))
      (* sign (cadr tok)))))

(defun mtf--calc-parse-primary ()
  "Parse a primary expression."
  (let ((tok (mtf--calc-next)))
    (pcase (car tok)
      ('num (cons 'num (cadr tok)))
      ('str (cons 'str (cadr tok)))
      ('const (cons 'const (cadr tok)))
      ('ident (cons 'ident (cadr tok)))
      ('ref
       (let ((r1 (cadr tok)))
         (if (or (mtf--calc-peek-op "..") (mtf--calc-peek-op ":"))
             (progn
               (mtf--calc-next)
               (if (and (eq (plist-get r1 :kind) 'org)
                        (or (mtf--calc-peek-op "+") (mtf--calc-peek-op "-")))
                   (let ((dr (mtf--calc-parse-range-offset))
                         (dc (if (or (mtf--calc-peek-op "+")
                                     (mtf--calc-peek-op "-"))
                                 (mtf--calc-parse-range-offset)
                               0)))
                     (cons 'range
                           (list r1
                                 (list :kind 'delta :base r1
                                       :dr dr :dc dc))))
                 (let ((tok2 (mtf--calc-next)))
                   (unless (eq (car tok2) 'ref)
                     (mtf--error "Expected cell reference after range operator"))
                   (cons 'range (list r1 (cadr tok2))))))
           (cons 'ref r1))))
      ('func
       (unless (mtf--calc-peek-op "(")
         (mtf--error "Expected '(' after function %s" (cadr tok)))
       (mtf--calc-next)
       (let (args)
         (unless (mtf--calc-peek-op ")")
           (push (mtf--calc-parse-expr) args)
           (while (mtf--calc-peek-op ",")
             (mtf--calc-next)
             (push (mtf--calc-parse-expr) args)))
         (unless (mtf--calc-peek-op ")")
           (mtf--error "Expected ')' after function arguments"))
         (mtf--calc-next)
         (list 'call (upcase (cadr tok)) (nreverse args))))
      ('op
       (if (equal (cadr tok) "(")
           (progn
             (let ((e (mtf--calc-parse-expr)))
               (unless (mtf--calc-peek-op ")")
                 (mtf--error "Expected ')'"))
               (mtf--calc-next)
               e))
         (mtf--error "Unexpected operator: %s" (cadr tok))))
      (_ (mtf--error "Unexpected token in formula")))))

(defun mtf--calc-parse-unary ()
  "Parse a unary expression."
  (if (or (mtf--calc-peek-op "+") (mtf--calc-peek-op "-"))
      (let ((op (cadr (mtf--calc-next))))
        (list 'un op (mtf--calc-parse-unary)))
    (mtf--calc-parse-primary)))

(defun mtf--calc-parse-power ()
  "Parse an exponentiation expression."
  (let ((left (mtf--calc-parse-unary)))
    (if (mtf--calc-peek-op "^")
        (progn (mtf--calc-next) (list 'bin "^" left (mtf--calc-parse-power)))
      left)))

(defun mtf--calc-parse-mul ()
  "Parse a multiplication or division expression."
  (let ((left (mtf--calc-parse-power)))
    (while (or (mtf--calc-peek-op "*") (mtf--calc-peek-op "/"))
      (let ((op (cadr (mtf--calc-next))))
        (setq left (list 'bin op left (mtf--calc-parse-power)))))
    left))

(defun mtf--calc-parse-add ()
  "Parse an addition or subtraction expression."
  (let ((left (mtf--calc-parse-mul)))
    (while (or (mtf--calc-peek-op "+") (mtf--calc-peek-op "-"))
      (let ((op (cadr (mtf--calc-next))))
        (setq left (list 'bin op left (mtf--calc-parse-mul)))))
    left))

(defun mtf--calc-parse-concat ()
  "Parse a string concatenation expression."
  (let ((left (mtf--calc-parse-add)))
    (while (mtf--calc-peek-op "&")
      (mtf--calc-next)
      (setq left (list 'bin "&" left (mtf--calc-parse-add))))
    left))

(defun mtf--calc-parse-expr ()
  "Parse a formula expression."
  (let ((left (mtf--calc-parse-concat)))
    (while (let ((tok (mtf--calc-peek)))
             (and (eq (car tok) 'op)
                  (member (cadr tok) '("=" "<>" "!=" "<" ">" "<=" ">="))))
      (let ((op (cadr (mtf--calc-next))))
        (setq left (list 'bin op left (mtf--calc-parse-concat)))))
    left))

(defun mtf--calc-parse-string (s)
  "Parse formula string S into an expression node."
  (let ((mtf--calc-tokens (mtf--calc-tokenize s))
        (mtf--calc-token-pos 0))
    (let ((node (mtf--calc-parse-expr)))
      (unless (eq (car (mtf--calc-peek)) 'eof)
        (mtf--error "Unexpected trailing input in formula: %s" s))
      node)))

;;; Formula parsing and evaluation

(defun mtf--calc-split-formulas (str)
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

(defun mtf--calc-find-assignment-eq (str)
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

(defun mtf--calc-parse-dest-node (s)
  "Parse destination string S into a reference or range node."
  (let ((mtf--calc-tokens (mtf--calc-tokenize s))
        (mtf--calc-token-pos 0))
    (let ((node (mtf--calc-parse-primary)))
      (unless (eq (car (mtf--calc-peek)) 'eof)
        (mtf--error "Invalid destination: %s" s))
      (unless (memq (car node) '(ref range))
        (mtf--error "Invalid destination: %s" s))
      node)))

(defun mtf--calc-resolve-dest-row (spec nrows)
  "Resolve destination row SPEC against NROWS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('first 1)
    ('last nrows)
    ('body-first (mtf--calc-table-body-start-row))
    ('rel (mtf--error "Relative row is not allowed in a destination"))
    (_ (mtf--error "Invalid destination row"))))

(defun mtf--calc-resolve-dest-col (spec ncols)
  "Resolve destination column SPEC against NCOLS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('first 1)
    ('last ncols)
    ('rel (mtf--error "Relative column is not allowed in a destination"))
    (_ (mtf--error "Invalid destination column"))))

(defun mtf--calc-column-dest-p (dest)
  "Return non-nil if DEST is a column-only Org-style destination."
  (and (eq (car dest) 'ref)
       (let ((ref (cdr dest)))
         (and (eq (plist-get ref :kind) 'org)
              (null (plist-get ref :row-spec))
              (not (null (plist-get ref :col-spec)))))))

(defun mtf--calc-resolve-dest-ref (ref nrows ncols)
  "Resolve destination reference REF against NROWS and NCOLS."
  (pcase (plist-get ref :kind)
    ('a1 (cons (plist-get ref :row) (plist-get ref :col)))
    ('org
     (let ((rs (plist-get ref :row-spec))
           (cs (plist-get ref :col-spec)))
       (unless (and rs cs)
         (mtf--error "Destination needs both row and column"))
       (cons (mtf--calc-resolve-dest-row rs nrows)
             (mtf--calc-resolve-dest-col cs ncols))))
    (_ (mtf--error "Invalid destination reference"))))

(defun mtf--calc-dest-cells (node nrows ncols)
  "Return destination cells for NODE within NROWS by NCOLS table."
  (let (cells)
    (pcase (car node)
      ('ref
       (if (mtf--calc-column-dest-p node)
           (let* ((ref (cdr node))
                  (start (mtf--calc-table-body-start-row))
                  (col (mtf--calc-resolve-dest-col
                        (plist-get ref :col-spec) ncols)))
             (when (> start nrows)
               (mtf--error "Column formula needs at least one body row"))
             (setq cells (cl-loop for r from start to nrows
                                  collect (cons r col))))
         (let ((ref (cdr node)))
           (when (and (eq (plist-get ref :kind) 'org)
                      (plist-get ref :row-spec)
                      (null (plist-get ref :col-spec)))
             (mtf--error "Destination needs a column"))
           (setq cells (list (mtf--calc-resolve-dest-ref ref nrows ncols))))))
      ('range
       (let* ((r1 (mtf--calc-resolve-dest-ref (nth 0 (cdr node)) nrows ncols))
              (r2 (mtf--calc-resolve-dest-ref (nth 1 (cdr node)) nrows ncols))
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

(defun mtf--calc-variable-lhs-p (lhs nrows ncols)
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
                                     (mtf--calc-dest-cells (mtf--calc-parse-dest-node lhs)
                                                      nrows ncols)
                                     t)
                                 (mtf-error nil)))))))
    (if name-ok t nil)))

(defun mtf--calc-var-def-kind (node)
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

(defun mtf--calc-parse-assignments (formula-lines nrows ncols &optional line-offset)
  "Parse FORMULA-LINES into assignments for NROWS by NCOLS table.
LINE-OFFSET is added to reported formula line numbers."
  (let ((line (or line-offset 0))
        parsed known)
    (dolist (text formula-lines)
      (setq line (1+ line))
      (let ((mtf--error-line line))
        (condition-case err
            (dolist (part (mtf--calc-split-formulas text))
              (push (list part (mtf--calc-find-assignment-eq part) line) parsed))
          (error (mtf--rethrow-error err)))))
    (setq parsed (nreverse parsed))
    ;; Collect variable names first so identifiers in all formulas are
    ;; tokenized as variables instead of A1-style cell references.
    (dolist (entry parsed)
      (let ((mtf--error-line (nth 2 entry)))
        (when (nth 1 entry)
          (condition-case err
              (let* ((part (nth 0 entry))
                     (eqpos (nth 1 entry))
                     (lhs (string-trim (substring part 0 eqpos))))
                (when (mtf--calc-variable-lhs-p lhs nrows ncols)
                  (push (downcase lhs) known)))
            (error (mtf--rethrow-error err))))))
    (let ((mtf--calc-known-variables (make-hash-table :test 'equal))
          assignments)
      (dolist (name known)
        (puthash name t mtf--calc-known-variables))
      (dolist (entry parsed)
        (let ((mtf--error-line (nth 2 entry)))
          (condition-case err
              (let* ((part (nth 0 entry))
                     (eqpos (nth 1 entry))
                     (line (nth 2 entry)))
                (unless eqpos
                  (mtf--error "Missing '=' in formula: %s" part))
                (let* ((lhs (string-trim (substring part 0 eqpos)))
                       (rhs (string-trim (substring part (1+ eqpos))))
                       (var-name (and (mtf--calc-variable-lhs-p lhs nrows ncols)
                                      (downcase lhs))))
                  (if var-name
                      (let ((expr (mtf--calc-parse-string rhs)))
                        (push (list :variable var-name
                                    :kind (mtf--calc-var-def-kind expr)
                                    :expr expr
                                    :text rhs
                                    :line line)
                              assignments))
                    (let* ((dest (mtf--calc-parse-dest-node lhs))
                           (cells (mtf--calc-dest-cells dest nrows ncols))
                           (anchor (car cells))
                           (expr (mtf--calc-parse-string rhs)))
                      (push (list :anchor-row (car anchor)
                                  :anchor-col (cdr anchor)
                                  :cells cells
                                  :expr expr
                                  :text rhs
                                  :line line)
                            assignments)))))
            (error (mtf--rethrow-error err)))))
      (nreverse assignments))))

(defvar mtf--calc-table nil
  "Current table being evaluated.")
(defvar mtf--calc-all-tables nil
  "All current tables available to REMOTE evaluation.")
(defvar mtf--calc-table-pool nil
  "Lazy table pool available to REMOTE evaluation, when active.")
(defvar mtf--calc-remote-stack nil
  "Table names currently being evaluated through REMOTE.")
(defvar mtf--calc-formulas nil
  "Hash table of cell formulas being evaluated.")
(defvar mtf--calc-memo nil
  "Hash table of cached cell values.")
(defvar mtf--calc-stack nil
  "Stack of cells currently being evaluated.")
(defvar mtf--calc-var-defs nil
  "Hash table of variable definitions.")
(defvar mtf--calc-var-memo nil
  "Hash table of cached variable values.")
(defvar mtf--calc-var-stack nil
  "Stack of variables currently being evaluated.")
(defvar mtf--calc-matrix-mode nil
  "Non-nil while evaluating expression as a matrix.")
(defconst mtf--calc-empty 'mtf--calc-empty
  "Sentinel value representing an empty table cell.")
(defconst mtf--calc-missing 'mtf--calc-missing
  "Sentinel value for missing cache entries.")
(defconst mtf--calc-pi 3.141592653589793
  "The mathematical constant pi.")

(cl-defstruct (mtf--calc-matrix (:constructor mtf--calc-matrix-create (rows))
                          (:copier nil))
  rows)



(defun mtf--calc-table-cell (table r c)
  "Return the raw cell string at row R, column C in engine TABLE."
  (let ((rows (plist-get table :rows)))
    (unless (and (>= r 1) (<= r (length rows))
                 (>= c 1) (<= c (plist-get table :ncols)))
      (mtf--error "Cell reference out of range: row %d, column %d" r c))
    (aref (aref rows (1- r)) (1- c))))

(defun mtf--calc-set-table-cell (table r c value)
  "Set row R, column C of engine TABLE to VALUE."
  (let ((rows (plist-get table :rows)))
    (unless (and (>= r 1) (<= r (length rows))
                 (>= c 1) (<= c (plist-get table :ncols)))
      (mtf--error "Cell reference out of range: row %d, column %d" r c))
    (aset (aref rows (1- r)) (1- c) value)))

(defun mtf--calc-raw-cell-value (r c)
  "Return raw scalar value at row R, column C."
  (let ((raw (mtf--calc-table-cell mtf--calc-table r c)))
    (if (string-empty-p (string-trim raw))
        mtf--calc-empty
      (let ((s (replace-regexp-in-string (regexp-quote "\\|") "|" raw)))
        (or (mtf--parse-number s) s)))))

(defun mtf--calc-cell-value (r c)
  "Return evaluated value at row R, column C."
  (let* ((key (cons r c))
         (cached (gethash key mtf--calc-memo mtf--calc-missing)))
    (cond
     ((not (eq cached mtf--calc-missing)) cached)
     ((not (gethash key mtf--calc-formulas))
      (let ((v (mtf--calc-raw-cell-value r c)))
        (puthash key v mtf--calc-memo)
        v))
     (t
      (when (member key mtf--calc-stack)
        (mtf--error "Circular formula reference at row %d, column %d" r c))
      (let* ((a (gethash key mtf--calc-formulas))
             (mtf--error-line (or (plist-get a :line) mtf--error-line))
             (mtf--calc-stack (cons key mtf--calc-stack)))
        (let ((v (mtf--calc-eval-node (plist-get a :expr) r c
                                 (plist-get a :anchor-row)
                                 (plist-get a :anchor-col))))
          (puthash key v mtf--calc-memo)
          v))))))

(defun mtf--calc-resolve-row-spec (spec dr nrows)
  "Resolve row SPEC relative to DR in a table with NROWS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('rel (+ dr (plist-get spec :n)))
    ('first 1)
    ('last nrows)
    ('body-first (mtf--calc-table-body-start-row))
    (_ (mtf--error "Invalid row spec"))))

(defun mtf--calc-resolve-col-spec (spec dc ncols)
  "Resolve column SPEC relative to DC in a table with NCOLS."
  (pcase (plist-get spec :kind)
    ('abs (plist-get spec :n))
    ('rel (+ dc (plist-get spec :n)))
    ('first 1)
    ('last ncols)
    (_ (mtf--error "Invalid column spec"))))

(defun mtf--calc-resolve-ref (ref dr dc ar ac)
  "Resolve reference REF with current DR/DC and anchor AR/AC."
  (if (eq (plist-get ref :kind) 'delta)
      (let* ((base (mtf--calc-resolve-ref (plist-get ref :base) dr dc ar ac))
             (nrows (length (plist-get mtf--calc-table :rows)))
             (ncols (plist-get mtf--calc-table :ncols))
             (row (+ (car base) (plist-get ref :dr)))
             (col (+ (cdr base) (plist-get ref :dc))))
        (unless (and (>= row 1) (<= row nrows) (>= col 1) (<= col ncols))
          (mtf--error "Cell reference out of range: row %d, column %d" row col))
        (cons row col))
    (let* ((nrows (length (plist-get mtf--calc-table :rows)))
           (ncols (plist-get mtf--calc-table :ncols))
           (row (pcase (plist-get ref :kind)
                ('a1 (if (plist-get ref :row-abs)
                         (plist-get ref :row)
                       (+ dr (- (plist-get ref :row) ar))))
                ('org (let ((rs (plist-get ref :row-spec)))
                        (if (null rs) dr (mtf--calc-resolve-row-spec rs dr nrows))))
                (_ (mtf--error "Invalid reference"))))
         (col (pcase (plist-get ref :kind)
                ('a1 (if (plist-get ref :col-abs)
                         (plist-get ref :col)
                       (+ dc (- (plist-get ref :col) ac))))
                ('org (let ((cs (plist-get ref :col-spec)))
                        (if (null cs) dc (mtf--calc-resolve-col-spec cs dc ncols))))
                (_ (mtf--error "Invalid reference")))))
      (unless (and (>= row 1) (<= row nrows) (>= col 1) (<= col ncols))
        (mtf--error "Cell reference out of range: row %d, column %d" row col))
      (cons row col))))

(defun mtf--calc-flatten-value (v)
  "Flatten V, a scalar, range list, or matrix, into a list of scalar values."
  (cond
   ((mtf--calc-matrix-p v)
    (cl-loop for row in (mtf--calc-matrix-rows v)
             append (cl-loop for x in row append (mtf--calc-flatten-value x))))
   ((listp v)
    (cl-loop for x in v append (mtf--calc-flatten-value x)))
   (t (list v))))

(defun mtf--calc-matrix-dims (m)
  "Return (ROWS . COLS) for matrix M."
  (let ((rows (mtf--calc-matrix-rows m)))
    (cons (length rows)
          (if rows (length (car rows)) 0))))

(defun mtf--calc-matrix-cell-at (v i j)
  "Return cell at zero-based row I, column J of V, broadcasting scalars."
  (if (mtf--calc-matrix-p v)
      (nth j (nth i (mtf--calc-matrix-rows v)))
    v))

(defun mtf--calc-table-body-start-row ()
  "Return the first body row number for the current table."
  (if (plist-get (plist-get mtf--calc-table :info) :headerless) 1 2))

(defun mtf--calc-column-matrix (col)
  "Return the body rows of COL as an N-by-1 matrix."
  (let* ((nrows (length (plist-get mtf--calc-table :rows)))
         (start (mtf--calc-table-body-start-row)))
    (mtf--calc-matrix-create
     (cl-loop for r from start to nrows
              collect (list (mtf--calc-cell-value r col))))))

(defun mtf--calc-range-matrix (r1 r2)
  "Return the rectangle between resolved cells R1 and R2 as a matrix."
  (let ((rmin (min (car r1) (car r2)))
        (rmax (max (car r1) (car r2)))
        (cmin (min (cdr r1) (cdr r2)))
        (cmax (max (cdr r1) (cdr r2))))
    (mtf--calc-matrix-create
     (cl-loop for r from rmin to rmax
              collect (cl-loop for c from cmin to cmax
                               collect (mtf--calc-cell-value r c))))))

(defun mtf--calc-eval-as-matrix (node dr dc ar ac)
  "Evaluate NODE at DR/DC and anchor AR/AC as a matrix."
  (let ((mtf--calc-matrix-mode t))
    (mtf--calc-eval-node node dr dc ar ac)))

(defun mtf--calc-variable-value (name &optional dr dc ar ac)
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
         (def (and mtf--calc-var-defs
                   (gethash vname mtf--calc-var-defs)))
         (cache-key (list vname dr dc ar ac))
         (cached (and mtf--calc-var-memo
                      (gethash cache-key mtf--calc-var-memo mtf--calc-missing))))
    (cond
     ((not (eq cached mtf--calc-missing)) cached)
     ((null def)
      (mtf--error "Unknown variable: %s" name))
     ((member vname mtf--calc-var-stack)
      (mtf--error "Circular variable reference: %s" name))
     (t
      (let* ((mtf--calc-var-stack (cons vname mtf--calc-var-stack))
             (mtf--error-line (or (plist-get def :line) mtf--error-line))
             (mtf--calc-matrix-mode t)
             (v (pcase (plist-get def :kind)
                  ('column
                   (mtf--calc-column-matrix
                    (mtf--calc-resolve-col-spec
                     (plist-get (cdr (plist-get def :expr)) :col-spec)
                     1 (plist-get mtf--calc-table :ncols))))
                  ('range
                   (let ((cell (mtf--calc-eval-node
                                (plist-get def :expr) dr dc ar ac)))
                     (if (mtf--calc-matrix-p cell)
                         cell
                       (mtf--calc-matrix-create (list (list cell))))))
                  (_ (mtf--calc-eval-node (plist-get def :expr)
                                     dr dc ar ac)))))
        (puthash cache-key v mtf--calc-var-memo)
        v)))))

(defun mtf--calc-install-assignments (assignments formulas vars)
  "Install cell formulas into FORMULAS and variables into VARS from ASSIGNMENTS."
  (dolist (a assignments)
    (if (plist-get a :variable)
        (puthash (plist-get a :variable) a vars)
      (dolist (cell (plist-get a :cells))
        (puthash cell a formulas)))))



(defun mtf--calc-to-number (v)
  "Coerce value V to a number."
  (cond ((numberp v) v)
        ((eq v mtf--calc-empty) 0)
        ((stringp v) (or (mtf--parse-number v)
                         (mtf--error "Not a number: %s" v)))
        (t (mtf--error "Not a number"))))

(defun mtf--calc-to-string (v)
  "Coerce value V to a display string."
  (cond ((eq v mtf--calc-empty) "")
        ((numberp v) (mtf--format-number v))
        ((stringp v) v)
        (t (format "%s" v))))

(defun mtf--calc-maybe-number (v)
  "Return V as a number if possible, otherwise nil."
  (cond ((numberp v) v)
        ((stringp v) (mtf--parse-number v))
        (t nil)))

(defun mtf--calc-truthy (v)
  "Return non-nil if value V is truthy."
  (cond ((numberp v) (not (zerop v)))
        ((eq v mtf--calc-empty) nil)
        ((stringp v)
         (let ((s (downcase (string-trim v))))
           (and (not (string-empty-p s))
                (not (equal s "false"))
                (not (equal s "0")))))
        ((mtf--calc-matrix-p v)
         (let ((cells (mtf--calc-flatten-value v)))
           (cond ((null cells) nil)
                 ((null (cdr cells)) (mtf--calc-truthy (car cells)))
                 (t (cl-some #'mtf--calc-truthy cells)))))
        (t (and v t))))

(defun mtf--calc-compare (op l r)
  "Compare L and R using operator OP."
  (let* ((ln (mtf--calc-maybe-number l))
         (rn (mtf--calc-maybe-number r))
         (cmp (if (and ln rn)
                  (cond ((< ln rn) -1) ((> ln rn) 1) (t 0))
                (let ((ls (mtf--calc-to-string l))
                      (rs (mtf--calc-to-string r)))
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

(defun mtf--calc-scalar-bin (op a b)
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

(defun mtf--calc-eval-scalar-bin (op l r)
  "Evaluate binary OP on scalar operands L and R."
  (cond
   ((member op '("+" "-" "*" "/" "^"))
    (mtf--calc-scalar-bin op (mtf--calc-to-number l) (mtf--calc-to-number r)))
   ((equal op "&") (concat (mtf--calc-to-string l) (mtf--calc-to-string r)))
   ((member op '("=" "<>" "!=" "<" ">" "<=" ">="))
    (mtf--calc-compare op l r))
   (t (mtf--error "Unknown operator: %s" op))))

(defun mtf--calc-eval-bin (op l r)
  "Evaluate binary OP on L and R, broadcasting matrices elementwise."
  (if (or (mtf--calc-matrix-p l) (mtf--calc-matrix-p r))
      (let ((dims (if (mtf--calc-matrix-p l)
                      (mtf--calc-matrix-dims l)
                    (mtf--calc-matrix-dims r))))
        (when (and (mtf--calc-matrix-p l) (mtf--calc-matrix-p r)
                   (not (equal dims (mtf--calc-matrix-dims r))))
          (mtf--error "Matrix dimensions differ: %d by %d vs %d by %d"
                      (car dims) (cdr dims)
                      (car (mtf--calc-matrix-dims r))
                      (cdr (mtf--calc-matrix-dims r))))
        (mtf--calc-matrix-create
         (cl-loop for i below (car dims) collect
                  (cl-loop for j below (cdr dims) collect
                           (mtf--calc-eval-scalar-bin
                            op
                            (mtf--calc-matrix-cell-at l i j)
                            (mtf--calc-matrix-cell-at r i j))))))
    (mtf--calc-eval-scalar-bin op l r)))

(defun mtf--calc-eval-node (node dr dc ar ac)
  "Evaluate expression NODE at DR/DC with anchor AR/AC."
  (pcase (car node)
    ('num (cdr node))
    ('str (cdr node))
    ('const (pcase (cdr node)
              ('pi mtf--calc-pi)
              ('true 1)
              ('false 0)
              (_ (mtf--error "Unknown constant"))))
    ('ident (mtf--calc-variable-value (cdr node) dr dc ar ac))
    ('ref
     (let* ((ref (cdr node))
            (cell (mtf--calc-resolve-ref ref dr dc ar ac)))
       (if (and mtf--calc-matrix-mode
                (eq (plist-get ref :kind) 'org)
                (null (plist-get ref :row-spec))
                (plist-get ref :col-spec))
           (mtf--calc-column-matrix (cdr cell))
         (mtf--calc-cell-value (car cell) (cdr cell)))))
    ('range
     (let ((m (mtf--calc-range-matrix
               (mtf--calc-resolve-ref (nth 0 (cdr node)) dr dc ar ac)
               (mtf--calc-resolve-ref (nth 1 (cdr node)) dr dc ar ac))))
       (if mtf--calc-matrix-mode m (mtf--calc-flatten-value m))))
    ('un
     (let ((v (mtf--calc-eval-node (nth 2 node) dr dc ar ac)))
       (if (mtf--calc-matrix-p v)
           (mtf--calc-matrix-create
            (mapcar (lambda (row)
                      (mapcar (lambda (x)
                                (if (equal (nth 1 node) "-")
                                    (- (mtf--calc-to-number x))
                                  (mtf--calc-to-number x)))
                              row))
                    (mtf--calc-matrix-rows v)))
         (let ((n (mtf--calc-to-number v)))
           (if (equal (nth 1 node) "-") (- n) n)))))
    ('bin
     (mtf--calc-eval-bin (nth 1 node)
                    (mtf--calc-eval-node (nth 2 node) dr dc ar ac)
                    (mtf--calc-eval-node (nth 3 node) dr dc ar ac)))
    ('call (mtf--calc-eval-call (nth 1 node) (nth 2 node) dr dc ar ac))
    (_ (mtf--error "Invalid formula expression"))))

(defun mtf--calc-eval-args-flat (args dr dc ar ac)
  "Evaluate ARGS at DR/DC and anchor AR/AC, flattening matrices and ranges."
  (let (vals)
    (dolist (a args)
      (let ((v (mtf--calc-eval-node a dr dc ar ac)))
        (dolist (x (mtf--calc-flatten-value v))
          (push x vals))))
    (nreverse vals)))

(defun mtf--calc-numeric-values (vals)
  "Return numeric values from VALS."
  (let (out)
    (dolist (v vals)
      (dolist (x (mtf--calc-flatten-value v))
        (let ((n (mtf--calc-maybe-number x)))
          (when n (push n out)))))
    (nreverse out)))

(defun mtf--calc-round (x digits)
  "Round X to DIGITS decimal places."
  (let* ((factor (expt 10 digits))
         (scaled (* x factor))
         (rounded (if (>= scaled 0)
                      (floor (+ scaled 0.5))
                    (ceiling (- scaled 0.5)))))
    (/ (float rounded) factor)))

(defun mtf--calc-eval-call (name args dr dc ar ac)
  "Evaluate function call NAME with ARGS at DR/DC and anchor AR/AC."
  (cond
   ((equal name "IF")
    (unless (>= (length args) 2)
      (mtf--error "IF needs at least 2 arguments"))
    (let ((cond-v (mtf--calc-eval-node (nth 0 args) dr dc ar ac)))
      (if (mtf--calc-matrix-p cond-v)
          (let* ((dims (mtf--calc-matrix-dims cond-v))
                 (then-v (mtf--calc-eval-node (nth 1 args) dr dc ar ac))
                 (else-v (if (nth 2 args)
                             (mtf--calc-eval-node (nth 2 args) dr dc ar ac)
                           mtf--calc-empty)))
            (when (and (mtf--calc-matrix-p then-v)
                       (not (equal dims (mtf--calc-matrix-dims then-v))))
              (mtf--error "IF branch dimensions differ from condition"))
            (when (and (mtf--calc-matrix-p else-v)
                       (not (equal dims (mtf--calc-matrix-dims else-v))))
              (mtf--error "IF branch dimensions differ from condition"))
            (mtf--calc-matrix-create
             (cl-loop for i below (car dims) collect
                      (cl-loop for j below (cdr dims) collect
                               (if (mtf--calc-truthy
                                    (mtf--calc-matrix-cell-at cond-v i j))
                                   (mtf--calc-matrix-cell-at then-v i j)
                                 (mtf--calc-matrix-cell-at else-v i j))))))
        (if (mtf--calc-truthy cond-v)
            (mtf--calc-eval-node (nth 1 args) dr dc ar ac)
          (if (nth 2 args)
              (mtf--calc-eval-node (nth 2 args) dr dc ar ac)
            mtf--calc-empty)))))
   ((equal name "IFERROR")
    (unless (>= (length args) 2)
      (mtf--error "IFERROR needs 2 arguments"))
    (condition-case nil
        (mtf--calc-eval-node (nth 0 args) dr dc ar ac)
      (mtf-error
       (mtf--calc-eval-node (nth 1 args) dr dc ar ac))
      (arith-error
       (mtf--calc-eval-node (nth 1 args) dr dc ar ac))))
   ((equal name "IFS")
    (unless (and (>= (length args) 2) (cl-evenp (length args)))
      (mtf--error "IFS needs condition/value pairs"))
    (let ((rest args) result found)
      (while (and rest (not found))
        (if (mtf--calc-truthy (mtf--calc-eval-node (car rest) dr dc ar ac))
            (setq result (mtf--calc-eval-node (cadr rest) dr dc ar ac)
                  found t)
          (setq rest (cddr rest))))
      (if found result mtf--calc-empty)))
   ((equal name "SWITCH")
    (unless (>= (length args) 2)
      (mtf--error "SWITCH needs a value and at least one argument"))
    (let* ((target (mtf--calc-eval-node (car args) dr dc ar ac))
           (rest (cdr args))
           (has-default (cl-oddp (length rest)))
           (default (and has-default (car (last rest))))
           (pairs (if has-default (butlast rest) rest))
           result found)
      (while (and pairs (not found))
        (let ((case-val (mtf--calc-eval-node (car pairs) dr dc ar ac)))
          (if (mtf--calc-compare "=" target case-val)
              (setq result (mtf--calc-eval-node (cadr pairs) dr dc ar ac)
                    found t)
            (setq pairs (cddr pairs)))))
      (cond (found result)
            (default (mtf--calc-eval-node default dr dc ar ac))
            (t mtf--calc-empty))))
   ((member name '("AND" "OR"))
    (let ((vals (mtf--calc-eval-args-flat args dr dc ar ac)))
      (if (equal name "AND")
          (if (cl-every #'mtf--calc-truthy vals) 1 0)
        (if (cl-some #'mtf--calc-truthy vals) 1 0))))
   ((equal name "CUMSUM")
    (unless (= (length args) 1)
      (mtf--error "CUMSUM needs 1 argument"))
    (let ((v (mtf--calc-eval-as-matrix (nth 0 args) dr dc ar ac)))
      (cond
       ((mtf--calc-matrix-p v)
        (let ((running 0))
          (mtf--calc-matrix-create
           (mapcar (lambda (row)
                     (mapcar (lambda (cell)
                               (setq running
                                     (+ running (mtf--calc-to-number cell)))
                               running)
                             row))
                   (mtf--calc-matrix-rows v)))))
       ((listp v)
        (let ((running 0))
          (mapcar (lambda (cell)
                    (setq running (+ running (mtf--calc-to-number cell)))
                    running)
                  v)))
       (t (mtf--calc-to-number v)))))
   ((member name '("ROWS" "COLS" "COLUMNS"))
    (unless (= (length args) 1)
      (mtf--error "%s needs 1 argument" name))
    (let ((v (mtf--calc-eval-as-matrix (nth 0 args) dr dc ar ac)))
      (cond
       ((mtf--calc-matrix-p v)
        (let ((dims (mtf--calc-matrix-dims v)))
          (if (equal name "ROWS") (car dims) (cdr dims))))
       ((listp v)
        (if (equal name "ROWS") 1 (length v)))
       (t (if (equal name "ROWS") 1 1)))))
   ((member name '("INDEX" "AT"))
    (unless (and (>= (length args) 2) (<= (length args) 3))
      (mtf--error "%s needs 2 or 3 arguments" name))
    (let* ((v (mtf--calc-eval-as-matrix (nth 0 args) dr dc ar ac))
           (row (truncate (mtf--calc-to-number
                           (mtf--calc-eval-node (nth 1 args) dr dc ar ac))))
           (col (if (nth 2 args)
                    (truncate (mtf--calc-to-number
                               (mtf--calc-eval-node (nth 2 args) dr dc ar ac)))
                  1)))
      (cond
       ((mtf--calc-matrix-p v)
        (let* ((rows (mtf--calc-matrix-rows v))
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
    (let ((v (mtf--calc-eval-as-matrix (nth 0 args) dr dc ar ac)))
      (if (not (mtf--calc-matrix-p v))
          (if (listp v)
              (mtf--calc-matrix-create (mapcar #'list v))
            v)
        (let* ((rows (mtf--calc-matrix-rows v))
               (nrows (length rows))
               (ncols (if rows (length (car rows)) 0)))
          (mtf--calc-matrix-create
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
           (found (if mtf--calc-table-pool
                      (mtf--table-pool-find-by-name
                       mtf--calc-table-pool table-name)
                    (cl-find table-name mtf--calc-all-tables
                             :key (lambda (tbl) (plist-get tbl :name))
                             :test #'equal))))
      (unless found
        (mtf--error "Unknown table in REMOTE: %s" table-name))
      (when (member table-name mtf--calc-remote-stack)
        (mtf--error "Circular REMOTE reference: %s" table-name))
      (let* ((remote-table (mtf--calc-engine-table found))
             (nrows (length (plist-get remote-table :rows)))
             (ncols (plist-get remote-table :ncols)))
        (let ((mtf--calc-remote-stack
               (cons table-name mtf--calc-remote-stack)))
          ;; Evaluate the remote table's formula blocks in definition order
          ;; so REMOTE sees the same sequential semantics as a direct run.
          (dolist (block (plist-get (plist-get found :info)
                                    :formula-blocks))
            (when (memq (plist-get block :language) '(org a1))
              (let ((assignments
                     (let ((mtf--calc-table remote-table))
                       (condition-case nil
                           (mtf--calc-parse-assignments
                            (plist-get block :lines) nrows ncols)
                         (mtf-error nil)))))
                (when assignments
                  (let ((results
                         (mtf--calc-evaluate-table
                          remote-table assignments)))
                    (mtf--calc-write-results remote-table results))))))
          (let ((mtf--calc-table remote-table)
                (mtf--calc-formulas (make-hash-table :test 'equal))
                (mtf--calc-memo (make-hash-table :test 'equal))
                (mtf--calc-stack mtf--calc-stack)
                (mtf--calc-var-defs (make-hash-table :test 'equal))
                (mtf--calc-var-memo (make-hash-table :test 'equal))
                (mtf--calc-var-stack nil)
                (mtf--calc-matrix-mode mtf--calc-matrix-mode))
            (mtf--calc-eval-node ref-node 1 1 1 1))))))
   (t
    (let ((vals (mtf--calc-eval-args-flat args dr dc ar ac)))
      (cond
       ((member name '("SUM" "VSUM"))
        (apply #'+ (mtf--calc-numeric-values vals)))
       ((member name '("AVERAGE" "AVG" "MEAN" "VAVG" "VMEAN"))
        (let ((ns (mtf--calc-numeric-values vals)))
          (unless ns (mtf--error "AVERAGE of no numeric values"))
          (/ (apply #'+ ns) (float (length ns)))))
       ((member name '("MIN" "VMIN"))
        (let ((ns (mtf--calc-numeric-values vals)))
          (if ns (apply #'min ns) 0)))
       ((member name '("MAX" "VMAX"))
        (let ((ns (mtf--calc-numeric-values vals)))
          (if ns (apply #'max ns) 0)))
       ((equal name "COUNT")
        (length (mtf--calc-numeric-values vals)))
       ((equal name "COUNTA")
        (cl-count-if (lambda (v) (not (eq v mtf--calc-empty))) vals))
       ((equal name "PRODUCT")
        (let ((ns (mtf--calc-numeric-values vals)))
          (if ns (apply #'* ns) 1)))
       ((equal name "MEDIAN")
        (let* ((ns (sort (mtf--calc-numeric-values vals) #'<))
               (n (length ns)))
          (unless ns (mtf--error "MEDIAN of no numeric values"))
          (if (cl-oddp n)
              (nth (/ n 2) ns)
            (/ (+ (nth (1- (/ n 2)) ns) (nth (/ n 2) ns)) 2.0))))
       ((member name '("STDEV" "STDEVP"))
        (let* ((ns (mtf--calc-numeric-values vals))
               (n (length ns))
               (mean (if ns (/ (apply #'+ ns) (float n)) 0)))
          (when (or (zerop n) (and (equal name "STDEV") (< n 2)))
            (mtf--error "%s needs enough numeric values" name))
          (let ((ss (apply #'+ (mapcar (lambda (x) (expt (- x mean) 2)) ns))))
            (sqrt (/ ss (if (equal name "STDEV") (1- n) n))))))
       ((equal name "ROUND")
        (let ((x (mtf--calc-to-number (nth 0 vals)))
              (d (if (nth 1 vals)
                     (truncate (mtf--calc-to-number (nth 1 vals)))
                   0)))
          (mtf--calc-round x d)))
       ((equal name "ABS") (abs (mtf--calc-to-number (nth 0 vals))))
       ((equal name "SQRT") (sqrt (mtf--calc-to-number (nth 0 vals))))
       ((equal name "POWER")
        (expt (mtf--calc-to-number (nth 0 vals))
              (mtf--calc-to-number (nth 1 vals))))
       ((equal name "MOD")
        (let ((a (mtf--calc-to-number (nth 0 vals)))
              (b (mtf--calc-to-number (nth 1 vals))))
          (if (zerop b) (mtf--error "MOD by zero") (mod a b))))
       ((equal name "EXP") (exp (mtf--calc-to-number (nth 0 vals))))
       ((equal name "LN") (log (mtf--calc-to-number (nth 0 vals))))
       ((equal name "LOG")
        (let ((x (mtf--calc-to-number (nth 0 vals)))
              (base (if (nth 1 vals) (mtf--calc-to-number (nth 1 vals)) 10)))
          (/ (log x) (log base))))
       ((equal name "LOG10") (/ (log (mtf--calc-to-number (nth 0 vals))) (log 10)))
       ((equal name "INT") (floor (mtf--calc-to-number (nth 0 vals))))
       ((equal name "TRUNC") (truncate (mtf--calc-to-number (nth 0 vals))))
       ((equal name "FLOOR") (floor (mtf--calc-to-number (nth 0 vals))))
       ((equal name "CEILING") (ceiling (mtf--calc-to-number (nth 0 vals))))
       ((equal name "SIGN")
        (let ((x (mtf--calc-to-number (nth 0 vals))))
          (cond ((> x 0) 1) ((< x 0) -1) (t 0))))
       ((equal name "PI") mtf--calc-pi)
       ((member name '("CONCAT" "CONCATENATE"))
        (mapconcat #'mtf--calc-to-string vals ""))
       ((equal name "LEN") (length (mtf--calc-to-string (nth 0 vals))))
       ((equal name "UPPER") (upcase (mtf--calc-to-string (nth 0 vals))))
       ((equal name "LOWER") (downcase (mtf--calc-to-string (nth 0 vals))))
       ((equal name "TRIM") (string-trim (mtf--calc-to-string (nth 0 vals))))
       ((equal name "NOT") (if (mtf--calc-truthy (nth 0 vals)) 0 1))
       (t (mtf--error "Unknown function: %s" name)))))))

(defun mtf--calc-evaluate-table (table assignments)
  "Evaluate ASSIGNMENTS against engine TABLE and return results.
Each result is (CELL LINE VALUE)."
  (let ((mtf--calc-table table)
        (mtf--calc-formulas (make-hash-table :test 'equal))
        (mtf--calc-var-defs (make-hash-table :test 'equal))
        (mtf--calc-var-memo (make-hash-table :test 'equal))
        (mtf--calc-var-stack nil)
        (mtf--calc-memo (make-hash-table :test 'equal))
        (mtf--calc-stack nil)
        results)
    (mtf--calc-install-assignments assignments mtf--calc-formulas mtf--calc-var-defs)
    (maphash (lambda (cell a)
               (push (list cell
                           (plist-get a :line)
                           (mtf--calc-cell-value (car cell) (cdr cell)))
                     results))
             mtf--calc-formulas)
    results))

(defun mtf--calc-write-results (table results)
  "Write RESULTS into engine TABLE rows."
  (dolist (entry results)
    (let* ((cell (nth 0 entry))
           (line (nth 1 entry))
           (v (nth 2 entry))
           (mtf--error-line (or line mtf--error-line)))
      (when (mtf--calc-matrix-p v)
        (let ((dims (mtf--calc-matrix-dims v)))
          (if (and (= (car dims) 1) (= (cdr dims) 1))
              (setq v (car (car (mtf--calc-matrix-rows v))))
            (mtf--error "Formula at row %d, column %d produced a %d-by-%d matrix; use an aggregate or INDEX"
                        (car cell) (cdr cell) (car dims) (cdr dims)))))
      (mtf--calc-set-table-cell
       table (car cell) (cdr cell)
       (mtf--escape-cell (mtf--calc-to-string v))))))

(defun mtf--calc-table-to-rows (table)
  "Return TABLE cells as a vector of row vectors including any header."
  (let* ((ncols (plist-get table :ncols))
         (nrows (plist-get table :nrows))
         (header (plist-get table :header-cells))
         (cells (plist-get table :cells))
         (offset (if header 1 0))
         (rows (make-vector (+ offset nrows) nil)))
    (when header
      (aset rows 0 (copy-sequence header)))
    (dotimes (r nrows)
      (let ((row (make-vector ncols "")))
        (dotimes (c ncols)
          (aset row c (aref cells (+ (* r ncols) c))))
        (aset rows (+ offset r) row)))
    rows))

(defun mtf--calc-engine-table (table)
  "Build an A1/Org engine table snapshot from current TABLE."
  (list :rows (mtf--calc-table-to-rows table)
        :ncols (plist-get table :ncols)
        :aligns (plist-get table :aligns)
        :info (plist-get table :info)
        :source table))

(defun mtf--calc-sync-table (engine table)
  "Copy engine TABLE rows back into current TABLE."
  (let* ((rows (plist-get engine :rows))
         (header (plist-get table :header-cells))
         (offset (if header 1 0))
         (nrows (plist-get table :nrows))
         (ncols (plist-get table :ncols))
         (cells (plist-get table :cells)))
    (when header
      (plist-put table :header-cells (copy-sequence (aref rows 0))))
    (dotimes (r nrows)
      (let ((row (aref rows (+ offset r))))
        (dotimes (c ncols)
          (aset cells (+ (* r ncols) c) (aref row c)))))
    (plist-put table :dirty t)))

(defun mtf--calc-evaluate-lines (engine lines tables &optional line-offset)
  "Evaluate formula LINES on engine table using TABLES context.
LINE-OFFSET is added to reported formula line numbers.  Return the
number of formula cells evaluated."
  (let* ((nrows (length (plist-get engine :rows)))
         (ncols (plist-get engine :ncols))
         (source (plist-get engine :source))
         (mtf--calc-table engine)
         (mtf--calc-table-pool
          (and (mtf--table-pool-p tables) tables))
         (mtf--calc-all-tables
          (cond
           ((mtf--table-pool-p tables)
            (mtf--table-pool-loaded-tables tables))
           (tables tables)
           (source (list source))))
         (mtf--calc-remote-stack
          (or mtf--calc-remote-stack
              (and source
                   (plist-get source :name)
                   (list (plist-get source :name)))))
         (assignments (mtf--calc-parse-assignments
                       lines nrows ncols line-offset)))
    (let ((results (mtf--calc-evaluate-table engine assignments)))
      (mtf--calc-write-results engine results)
      (length results))))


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
              (mtf--fence-language cur)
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

(defun mtf--call-sort-comparator (function left right spec)
  "Call sort comparator FUNCTION with raw cells LEFT and RIGHT.
SPEC supplies the sort directive line for error reporting.  Return
non-nil when LEFT should precede RIGHT."
  (let ((mtf--error-line (nth 2 spec)))
    (condition-case err
        (funcall function left right)
      (error
       (if (eq (car err) 'mtf-error)
           (mtf--error "%s" (cadr err))
         (mtf--error
          "Sort comparator failed for cells %S and %S: %s"
          left right (error-message-string err)))))))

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

(defun mtf--sort-entry-lessp (a b specs cells ncols)
  "Return non-nil if sort entry A precedes B according to SPECS.
Entries are (ROW INDEX KEYS); KEYS holds precomputed default keys where
SPEC has no custom comparator.  CELLS and NCOLS supply raw cell strings
to custom comparators.  INDEX preserves original order for ties."
  (let ((keys-a (nth 2 a))
        (keys-b (nth 2 b))
        (row-a (car a))
        (row-b (car b))
        (specs specs)
        result decided)
    (while (and specs (not decided))
      (let* ((colspec (car specs))
             (col (car colspec))
             (spec (cdr colspec))
             (function (nth 1 spec)))
        (if function
            (let* ((cell-a (aref cells (+ (* row-a ncols) col)))
                   (cell-b (aref cells (+ (* row-b ncols) col)))
                   (ab (mtf--call-sort-comparator
                        function cell-a cell-b spec)))
              (if ab
                  (setq result (eq (car spec) 'asc)
                        decided t)
                (let ((ba (mtf--call-sort-comparator
                           function cell-b cell-a spec)))
                  (when ba
                    (setq result (eq (car spec) 'desc)
                          decided t)))))
          (let ((cmp (mtf--sort-compare-keys
                      (car keys-a) (car keys-b))))
            (unless (zerop cmp)
              (setq result (if (eq (car spec) 'asc)
                               (< cmp 0)
                             (> cmp 0))
                    decided t)))))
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
                                (let ((spec (cdr colspec)))
                                  (unless (nth 1 spec)
                                    (mtf--default-sort-key
                                     (aref cells
                                           (+ (* i ncols)
                                              (car colspec)))))))
                              active))))
             (sorted (mtf--quicksort
                      entries
                      (lambda (a b)
                        (mtf--sort-entry-lessp
                         a b active cells ncols))))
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
            (let ((directives
                   (when mtf-elisp-enabled
                     (cl-loop
                      for block in (plist-get info :formula-blocks)
                      when (eq (plist-get block :language) 'elisp)
                      append
                      (condition-case nil
                          (plist-get
                           (mtf--parse-tblfm
                            (plist-get block :lines))
                           :sort-directives)
                        (mtf-error nil))))))
              (when directives
                (mtf--apply-sort-directives
                 table directives (plist-get table :ncols)))
              (mtf--sort-table table))
          (mtf-error nil))
        (mtf--replace-table-lines
         info (mtf--align-table table))
        (mtf--goto-line (+ first line-offset))
        (move-to-column column)))))

(defun mtf--block-content-bounds (block)
  "Return (BEG . END) buffer bounds for the formula content of BLOCK.
The bounds exclude fence lines and TBLFM HTML comment delimiters."
  (let ((open (plist-get block :open))
        (close (plist-get block :close)))
    (if (plist-get block :comment)
        (save-excursion
          (let* ((first-line (or (plist-get block :first-line) open))
                 (last-line (or (plist-get block :last-line) open))
                 (beg (progn
                        (mtf--goto-line
                         (if (= first-line open) open first-line))
                        (if (= first-line open)
                            (+ (line-beginning-position)
                               (or (plist-get block :content-offset) 0))
                          (line-beginning-position))))
                 (end (if (= last-line close)
                          (progn
                            (mtf--goto-line close)
                            (let ((line (mtf--line-string close)))
                              (+ (line-beginning-position)
                                 (or (string-match "-->" line)
                                     (length line)))))
                        (progn
                          (mtf--goto-line (1+ last-line))
                          (line-beginning-position)))))
            (cons beg (max beg end))))
      (save-excursion
        (let ((beg (progn (mtf--goto-line (1+ open))
                          (point)))
              (end (progn (mtf--goto-line close)
                          (point))))
          (cons beg (max beg end)))))))

(defun mtf--eval-region-context (beg end)
  "Return context plist for a formula block region BEG..END.
Return nil if the region is not inside a supported formula block
attached to a Markdown table."
  (let* ((beg-line (line-number-at-pos beg))
         (end-line (line-number-at-pos (max beg (1- end))))
         found)
    (dolist (table (mtf--collect-all-tables))
      (unless found
        (let ((info (plist-get table :info)))
          (dolist (block (plist-get info :formula-blocks))
            (unless found
              (let ((open (plist-get block :open))
                    (close (plist-get block :close)))
                (when (and open close
                           (<= open end-line)
                           (>= close beg-line))
                  (setq found (cons info block)))))))))
    (when found
      (let* ((info (car found))
             (block (cdr found))
             (bounds (mtf--block-content-bounds block))
             (eval-start (max beg (car bounds)))
             (eval-end (min end (cdr bounds)))
             (first-line (or (plist-get block :first-line)
                             (1+ (plist-get block :open)))))
        (when (<= eval-start eval-end)
          (list :info info
                :block block
                :language (plist-get block :language)
                :eval-start eval-start
                :eval-end eval-end
                :line-offset
                (save-excursion
                  (goto-char eval-start)
                  (max 0 (- (line-number-at-pos)
                            first-line)))))))))

(defun mtf--eval-region-advice (orig-fun beg end &rest args)
  "Evaluate a fenced formula block region BEG..END with table references.
When the region is inside an attached formula block, evaluate only the
selected lines, write results back, align, and sort.  Otherwise call
ORIG-FUN."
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
                    (language (plist-get context :language))
                    (delimiter (plist-get info :delimiter))
                    (region-text
                     (buffer-substring-no-properties
                      (plist-get context :eval-start)
                      (plist-get context :eval-end)))
                    (line-offset (plist-get context :line-offset)))
               (pcase language
                 ('elisp
                  (unless mtf-elisp-enabled
                    (user-error
                     "Elisp formula blocks are disabled; set `mtf-elisp-enabled' to enable them"))
                  (let* ((block-text
                          (mapconcat #'identity
                                     (plist-get block :lines) "\n"))
                         (result (mtf--evaluate-table-by-delimiter
                                  delimiter region-text block-text
                                  line-offset)))
                    (mtf--message-evaluated
                     (car result) (cdr result))))
                 ((or 'org 'a1)
                  (let ((result
                         (mtf--evaluate-table-all-by-delimiter
                          delimiter block
                          (split-string region-text "\n")
                          line-offset)))
                    (mtf--message-evaluated
                     (plist-get result :count)
                     (plist-get result :sorted))))))
             nil)
         (mtf-error
          (user-error "%s" (cadr err))))))))

;;; Commands

;;;###autoload
(defun mtf-evaluate ()
  "Evaluate formula blocks for the Markdown table at point."
  (interactive)
  (mtf--save-cursor
   (mtf--ensure-writable)
   (condition-case err
       (save-excursion
         (let* ((info (mtf--find-table-at-point))
                (delimiter (plist-get info :delimiter)))
           (save-excursion
             (mtf--goto-line delimiter)
             (mtf--enforce-single-sort-marker))
           (let* ((table (mtf--table-from-info info))
                  (pool (mtf--table-pool-from-table table))
                  (result (mtf--evaluate-table-all-blocks
                           pool table)))
             (mtf--write-dirty-tables
              (mtf--table-pool-loaded-tables pool))
             (if (and (plist-get result :disabled-elisp)
                      (not (plist-get result :evaluated))
                      (not (plist-get result :sorted)))
                 (message
                  "Elisp formula blocks are disabled; set `mtf-elisp-enabled' to enable them")
               (mtf--message-evaluated
                (plist-get result :count)
                (plist-get result :sorted))))))
     (mtf-error
      (user-error "%s" (cadr err))))))

;;;###autoload
(defun mtf-evaluate-buffer ()
  "Evaluate formula blocks for every Markdown table in the buffer."
  (interactive)
  (mtf--save-cursor
   (condition-case err
       (let* ((tables (mtf--collect-all-tables))
              (selected (cl-remove-if-not
                         #'mtf--table-evaluable-p
                         tables)))
         (if (null selected)
             (user-error
              "No Markdown tables with formula blocks or sort markers found")
           (mtf--ensure-writable)
           (save-excursion
             (let ((done 0)
                   (disabled-elisp nil))
               (dolist (table selected)
                 (let ((result
                        (mtf--evaluate-table-all-blocks
                         tables table)))
                   (when (or (plist-get result :evaluated)
                             (plist-get result :sorted))
                     (setq done (1+ done)))
                   (when (plist-get result :disabled-elisp)
                     (setq disabled-elisp t))))
               (mtf--write-dirty-tables tables)
               (cond
                ((> done 0)
                 (message "Evaluated %d table%s"
                          done
                          (if (= done 1) "" "s")))
                (disabled-elisp
                 (message
                  "Elisp formula blocks are disabled; set `mtf-elisp-enabled' to enable them"))
                (t
                 (message "Evaluated 0 tables")))))))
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

(defface mtf-function-face
  '((t (:inherit font-lock-function-name-face)))
  "Face for function names in org-tblfm and a1-tblfm formulas."
  :group 'markdown-table-formulas)

(defface mtf-column-face
  '((t (:inherit font-lock-type-face)))
  "Face for `$' column markers in org-tblfm formulas."
  :group 'markdown-table-formulas)

(defface mtf-row-face
  '((t (:inherit font-lock-constant-face)))
  "Face for `@' row markers in org-tblfm formulas."
  :group 'markdown-table-formulas)

(defface mtf-constant-face
  '((t (:inherit font-lock-constant-face)))
  "Face for numbers and constants in formula blocks."
  :group 'markdown-table-formulas)

(defface mtf-string-face
  '((t (:inherit font-lock-string-face)))
  "Face for string literals in formula blocks."
  :group 'markdown-table-formulas)

(defface mtf-operator-face
  '((t (:inherit font-lock-builtin-face)))
  "Face for operators and punctuation in formula blocks."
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

(defconst mtf--formula-token-regexp
  (rx
   (or
    ;; 1: string literal
    (group (seq "\"" (zero-or-more (or (seq "\\" anychar)
                                       (not (any "\"\\\n")))) "\""))
    ;; 2: function name and opening parenthesis
    (seq (group (seq (any "A-Za-z_") (zero-or-more (any "A-Za-z0-9_"))))
         "(")
    ;; 3: boolean and constant names
    (seq (regexp "\\b")
         (group (or (regexp "[Tt][Rr][Uu][Ee]")
                    (regexp "[Ff][Aa][Ll][Ss][Ee]")
                    (regexp "[Pp][Ii]")))
         (regexp "\\b"))
    ;; 4: number literal
    (group (or (seq (one-or-more (any "0-9"))
                    (optional "." (zero-or-more (any "0-9")))
                    (optional (any "eE") (optional (any "+-"))
                              (one-or-more (any "0-9"))))
               (seq "." (one-or-more (any "0-9"))
                    (optional (any "eE") (optional (any "+-"))
                              (one-or-more (any "0-9"))))))
    ;; 5: row marker
    (group "@")
    ;; 6: column marker
    (group "$")
    ;; 7: cell reference, variable name, or identifier
    (group (seq (any "A-Za-z_") (zero-or-more (any "A-Za-z0-9_"))))
    ;; 8: operator or punctuation
    (group (or "<=" ">=" "<>" "!=" ".."
               (any "+*/^&(),:=<>;.-")))))
  "Regexp matching tokens inside an org-tblfm or a1-tblfm block.")

(defconst mtf-formula-font-lock-keywords
  `((,mtf--formula-token-regexp
     (1 'mtf-string-face t t)
     (2 'mtf-function-face t t)
     (3 'mtf-constant-face t t)
     (4 'mtf-constant-face t t)
     (5 'mtf-row-face t t)
     (6 'mtf-column-face t t)
     (7 'mtf-reference-face t t)
     (8 'mtf-operator-face t t)))
  "Font-lock keywords for org-tblfm and a1-tblfm formula blocks.")

(define-derived-mode mtf-org-tblfm-mode prog-mode "Org-TBLFM"
  "Major mode for Org-style table formula blocks."
  (font-lock-add-keywords nil mtf-formula-font-lock-keywords))

(define-derived-mode mtf-a1-tblfm-mode prog-mode "A1-TBLFM"
  "Major mode for A1-style table formula blocks."
  (font-lock-add-keywords nil mtf-formula-font-lock-keywords))

(defconst mtf--comment-open-font-lock-regexp
  "\\(<!--\\)\\([ \t]*\\)\\(TBLFM\\)\\_>\\([ \t]*:\\)?"
  "Regexp matching the opening of a TBLFM HTML comment.")

(defun mtf--font-lock-comment-prepare ()
  "Move to the start of a TBLFM comment body and return its end."
  (let* ((body-start (match-end 0))
         (end (save-match-data
                (save-excursion
                  (goto-char body-start)
                  (when (search-forward "-->" nil t)
                    (match-beginning 0))))))
    (goto-char body-start)
    (or end (line-end-position))))

(defconst mtf-comment-font-lock-keywords
  `((,mtf--comment-open-font-lock-regexp
     (1 'font-lock-comment-delimiter-face t t)
     (3 'font-lock-keyword-face t t)
     (4 'mtf-operator-face t t)
     (,mtf--formula-token-regexp
      (mtf--font-lock-comment-prepare)
      nil
      (1 'mtf-string-face t t)
      (2 'mtf-function-face t t)
      (3 'mtf-constant-face t t)
      (4 'mtf-constant-face t t)
      (5 'mtf-row-face t t)
      (6 'mtf-column-face t t)
      (7 'mtf-reference-face t t)
      (8 'mtf-operator-face t t))))
  "Font-lock keywords for formulas in TBLFM HTML comments.")

(defvar-local mtf--saved-native-fontify 'unset
  "Saved value of `markdown-fontify-code-blocks-natively' for this buffer.")

(defvar-local mtf--saved-lang-modes 'unset
  "Saved value of `markdown-code-lang-modes' for this buffer.")

(defvar-local mtf--saved-ts-native-fontify 'unset
  "Saved value of `markdown-ts-fontify-code-blocks-natively'.")

(defvar-local mtf--saved-ts-lang-modes 'unset
  "Saved value of `markdown-ts-code-block-modes' for this buffer.")

(defvar-local mtf--comment-font-lock-active nil
  "Non-nil when comment font-lock keywords are active in this buffer.")

(defconst mtf--hs-comment-start-regexp
  "<!--[ \t]*TBLFM\\(?:[ \t]*:\\|[ \t]+\\|$\\)"
  "Regexp matching a TBLFM HTML comment opener for hideshow.")

(defconst mtf--hs-heading-start-regexp
  "^[ \t]*#\\{1,6\\}[ \t]+TBLFM[ \t]*#*[ \t]*$"
  "Regexp matching a TBLFM heading for hideshow.")

(defun mtf--hs-forward-group (_arg)
  "Move point to the end of the formula block group at heading point.
This is the hideshow forward function configured by `mtf-mode'."
  (let* ((start (line-number-at-pos))
         (line (1+ start))
         (n (mtf--line-count))
         (end start)
         done)
    (while (and (<= line n) (not done))
      (let ((s (mtf--line-string line)))
        (cond
         ((string-blank-p s)
          (setq line (1+ line)))
         ((mtf--tblfm-heading-p s)
          (setq done t))
         ((mtf--comment-opening s)
          (let* ((info (mtf--comment-opening s))
                 (rest (plist-get info :rest))
                 (close-line
                  (if (mtf--comment-closing rest)
                      line
                    (let ((scan (1+ line)) closed)
                      (while (and (<= scan n) (not closed))
                        (if (mtf--comment-closing
                             (mtf--line-string scan))
                            (setq closed scan)
                          (setq scan (1+ scan))))
                      closed))))
            (if close-line
                (setq end close-line
                      line (1+ close-line))
              (setq done t))))
         ((mtf--fence-language s)
          (let ((scan (1+ line)) closed)
            (while (and (<= scan n) (not closed))
              (if (mtf--elisp-fence-close-p (mtf--line-string scan))
                  (setq closed scan)
                (setq scan (1+ scan))))
            (if closed
                (setq end closed
                      line (1+ closed))
              (setq done t))))
         (t
          (setq done t)))))
    (mtf--goto-line end)
    (line-end-position)))

(defun mtf--hs-inside-comment ()
  "Return (BEG END) for the TBLFM HTML comment containing point, or nil."
  (let ((pos (point))
        (case-fold-search t)
        (limit (save-excursion
                 (end-of-line)
                 (min (point-max) (1+ (point)))))
        result done)
    (save-excursion
      (goto-char limit)
      (while (and (not done)
                  (re-search-backward
                   (concat "^[ \t]*\\("
                           mtf--hs-comment-start-regexp
                           "\\)")
                   nil t))
        (let* ((beg (match-beginning 1))
               (close (save-excursion
                        (goto-char beg)
                        (when (search-forward "-->" nil t)
                          (match-end 0)))))
          (cond
           ((and close
                 (<= (save-excursion
                       (goto-char beg)
                       (line-beginning-position))
                     pos)
                 (<= pos close))
            (setq result (list beg close)
                  done t))
           ((and close (< close pos))
            (setq done t))
           ((and (not close) (< beg pos))
            (setq done t))))))
    result))

(defun mtf--hs-comment-beg ()
  "Return the start position of the TBLFM HTML comment at point, or nil."
  (when (bound-and-true-p hs-minor-mode)
    (let ((inside (mtf--hs-inside-comment)))
      (and inside (car inside)))))

(defun mtf--tblfm-heading-line-p ()
  "Return non-nil if the current line is a TBLFM heading."
  (save-excursion
    (beginning-of-line)
    (let ((case-fold-search t))
      (looking-at-p mtf--hs-heading-start-regexp))))

(defun mtf--hs-configure ()
  "Configure hideshow folding variables in the current buffer."
  (setq-local hs-c-start-regexp mtf--hs-comment-start-regexp)
  (setq-local hs-block-start-regexp mtf--hs-heading-start-regexp)
  (setq-local hs-block-end-regexp "\\`hs-no-end\\'")
  (setq-local hs-block-start-mdata-select 0)
  (when (boundp 'hs-inside-comment-predicate)
    (set (make-local-variable 'hs-inside-comment-predicate)
         #'mtf--hs-inside-comment))
  (if (boundp 'hs-forward-sexp-function)
      (set (make-local-variable 'hs-forward-sexp-function)
           #'mtf--hs-forward-group)
    (set (make-local-variable 'hs-forward-sexp-func)
         #'mtf--hs-forward-group)))

(defun mtf--hs-hide-single-line-comments ()
  "Collapse single-line TBLFM comments with hideshow overlays."
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search t))
      (while (not (eobp))
        (let* ((bol (line-beginning-position))
               (eol (line-end-position))
               (line (buffer-substring-no-properties bol eol))
               (info (mtf--comment-opening line)))
          (when (and info
                     (mtf--comment-closing (plist-get info :rest))
                     (not (hs-overlay-at bol))
                     (not (hs-overlay-at (min (point-max) (1+ bol)))))
            (hs-make-overlay bol (min (point-max) (1+ eol)) 'comment)))
        (forward-line 1)))))

(defun mtf--hs-group-bounds-at-heading ()
  "Return (BEG . END) of the formula group under the heading at point."
  (save-excursion
    (beginning-of-line)
    (let ((beg (line-end-position))
          (end (mtf--hs-forward-group nil)))
      (when (< beg end)
        (cons beg end)))))

(defun mtf--hs-overlays-in (beg end)
  "Return hideshow overlays intersecting BEG..END."
  (cl-remove-if-not
   (lambda (ov)
     (and (overlay-get ov 'hs)
          (<= (overlay-start ov) end)
          (>= (overlay-end ov) beg)))
   (overlays-in beg end)))

(defun mtf--toggle-heading-group ()
  "Toggle the hideshow formula group at the heading at point.
Return non-nil if a heading group was toggled."
  (when-let ((bounds (mtf--hs-group-bounds-at-heading)))
    (let* ((beg (car bounds))
           (end (cdr bounds))
           (overlays (mtf--hs-overlays-in beg end)))
      (save-excursion
        (if overlays
            (dolist (ov overlays)
              (delete-overlay ov))
          (goto-char beg)
          (hs-hide-block)
          (unless (mtf--hs-overlays-in beg end)
            ;; Emacs 30 hideshow declines to collapse a one-line region.
            (hs-make-overlay beg end 'code))))
      t)))

(defun mtf--toggle-table-block ()
  "Toggle the formula blocks at point with hideshow.
Return non-nil if a formula block or comment was toggled."
  (let ((comment-beg (mtf--hs-comment-beg)))
    (cond
     (comment-beg
      (if (hs-already-hidden-p)
          (hs-show-block)
        (save-excursion
          (goto-char comment-beg)
          (hs-toggle-hiding)))
      t)
     ((mtf--tblfm-heading-line-p)
      (mtf--toggle-heading-group))
     (t nil))))

(defun mtf--hide-table-blocks ()
  "Fold formula blocks and TBLFM comments using hideshow."
  (when (bound-and-true-p hs-minor-mode)
    (let ((hs-hide-comments-when-hiding-all t)
          (hs-hide-all-non-comment-function nil)
          (inhibit-message t))
      (hs-hide-all))
    (mtf--hs-hide-single-line-comments)))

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
  "Minor mode for evaluating formulas in Markdown pipe tables.
Put an `elisp', `a1-tblfm', or `org-tblfm' fenced code block or a
TBLFM HTML comment after a table, optionally under `#### TBLFM', and
use `C-c C-c' to evaluate it, or run `eval-region' inside the block.
Elisp formula blocks are disabled unless `mtf-elisp-enabled' is
non-nil.  Folding uses hideshow: formula blocks under a `TBLFM'
heading are folded in this mode and `TAB' on the heading toggles
them.  TBLFM HTML comments are folded on mode start even without a
heading; `TAB' anywhere in a comment toggles it.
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
        (when (boundp 'markdown-fontify-code-blocks-natively)
          (when (eq mtf--saved-native-fontify 'unset)
            (setq-local mtf--saved-native-fontify
                        markdown-fontify-code-blocks-natively))
          (setq-local markdown-fontify-code-blocks-natively t))
        (when (boundp 'markdown-code-lang-modes)
          (when (eq mtf--saved-lang-modes 'unset)
            (setq-local mtf--saved-lang-modes
                        markdown-code-lang-modes))
          (setq-local markdown-code-lang-modes
                      (append
                       '(("elisp" . mtf-emacs-lisp-mode)
                         ("org-tblfm" . mtf-org-tblfm-mode)
                         ("a1-tblfm" . mtf-a1-tblfm-mode))
                       (cl-remove-if
                        (lambda (entry)
                          (member (car entry)
                                  '("elisp" "org-tblfm" "a1-tblfm")))
                        markdown-code-lang-modes))))
        (when (boundp 'markdown-ts-fontify-code-blocks-natively)
          (when (eq mtf--saved-ts-native-fontify 'unset)
            (setq-local mtf--saved-ts-native-fontify
                        markdown-ts-fontify-code-blocks-natively))
          (setq-local markdown-ts-fontify-code-blocks-natively t))
        (when (boundp 'markdown-ts-code-block-modes)
          (when (eq mtf--saved-ts-lang-modes 'unset)
            (setq-local mtf--saved-ts-lang-modes
                        markdown-ts-code-block-modes))
          (setq-local markdown-ts-code-block-modes
                      (append
                       '((elisp mtf-emacs-lisp-mode)
                         (org-tblfm mtf-org-tblfm-mode)
                         (a1-tblfm mtf-a1-tblfm-mode))
                       (cl-remove-if
                        (lambda (entry)
                          (memq (car entry)
                                '(elisp org-tblfm a1-tblfm)))
                        markdown-ts-code-block-modes))))
        (unless mtf--comment-font-lock-active
          (font-lock-add-keywords nil mtf-comment-font-lock-keywords)
          (setq-local mtf--comment-font-lock-active t))
        (hs-minor-mode 1)
        (mtf--hs-configure)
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
    (unless (eq mtf--saved-ts-native-fontify 'unset)
      (setq-local markdown-ts-fontify-code-blocks-natively
                  mtf--saved-ts-native-fontify)
      (setq-local mtf--saved-ts-native-fontify 'unset))
    (unless (eq mtf--saved-ts-lang-modes 'unset)
      (setq-local markdown-ts-code-block-modes
                  mtf--saved-ts-lang-modes)
      (setq-local mtf--saved-ts-lang-modes 'unset))
    (when mtf--comment-font-lock-active
      (font-lock-remove-keywords nil mtf-comment-font-lock-keywords)
      (setq-local mtf--comment-font-lock-active nil))
    (when (bound-and-true-p hs-minor-mode)
      (hs-minor-mode -1))
    (mtf--font-lock-refresh)))

(provide 'markdown-table-formulas)
;;; markdown-table-formulas.el ends here
