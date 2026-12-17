
;;; autocorrect.scm — offline writing aids for Helix (steelix). Hunspell-gated:
;;; C-t/C-r cycle suggestions for the word at the cursor; opt-in Space fixes
;;; the word before it. Spellchecker wired via set-spellchecker-config!.

(require "run-command/run-command.scm")

(require (only-in "helix/editor.scm"
                  editor-focus
                  editor->doc-id
                  editor->text))

(require (only-in "helix/static.scm"
                  current-selection-object
                  selection->primary-range
                  set-current-selection-object!
                  replace-selection-with
                  insert_string
                  range
                  range->selection
                  range->from
                  range->to
                  range-anchor
                  range-head))

(require (only-in "helix/misc.scm"
                  set-error!
                  set-status!))

(require "helix/ext.scm")

(require-builtin helix/core/text)

(require "steel/sync")

(provide cycle-autocorrect-word
         cycle-autocorrect-word-back
         autocorrect-enable
         autocorrect-disable
         autocorrect-toggle
         set-space-autocorrect!
         set-spellchecker-config!
         space-autocorrect)

(define *spellcheck-timeout-ms* 10000)

;; Defaults until init.scm calls set-spellchecker-config!.
(define *spellchecker-command* "hunspell")
(define *spell-dicts* '())

(define *space-autocorrect-enabled* #f)

(define (set-spellchecker-config! command dicts)
  (set! *spellchecker-command* command)
  (set! *spell-dicts* dicts))

(define (word-char? c)
  (or (and (char>=? c #\a) (char<=? c #\z))
      (and (char>=? c #\A) (char<=? c #\Z))
      (and (char>=? c #\0) (char<=? c #\9))
      (char=? c #\_)
      (and (char>? c #\u007F) (not (char-whitespace? c)))))

(define (whitespace-anchor text from)
  (let loop ([j (- from 1)])
    (cond
      [(<= j 0) #f]
      [(word-char? (string-ref text (- j 1))) (- j 1)]
      [(char-whitespace? (string-ref text (- j 1))) (loop (- j 1))]
      [else #f])))

;; Word bounds around [from, to]; a cursor after/beside a word anchors to it.
(define (find-word-bounds text from to)
  (define len (string-length text))
  (if (or (<= len 0) (< from 0) (> from len))
      #f
      (let ([anchor (cond
                      [(and (< from len) (word-char? (string-ref text from))) from]
                      [(and (> to from) (< (- to 1) len) (word-char? (string-ref text (- to 1)))) (- to 1)]
                      [(and (> from 0) (word-char? (string-ref text (- from 1)))) (- from 1)]
                      [(and (> from 0) (char-whitespace? (string-ref text (- from 1))))
                       (whitespace-anchor text from)]
                      [else #f])])
        (if (not anchor)
            #f
            (let* ([start (let loop ([i anchor])
                            (if (and (> i 0) (word-char? (string-ref text (- i 1))))
                                (loop (- i 1))
                                i))]
                   [end (let loop ([i (+ anchor 1)])
                          (if (and (< i len) (word-char? (string-ref text i)))
                              (loop (+ i 1))
                              i))])
              (cons start end))))))

(define (string-trim s)
  (define len (string-length s))
  (define start
    (let loop ([i 0])
      (if (and (< i len) (char-whitespace? (string-ref s i)))
          (loop (+ i 1))
          i)))
  (define end
    (let loop ([i len])
      (if (and (> i start) (char-whitespace? (string-ref s (- i 1))))
          (loop (- i 1))
          i)))
  (substring s start end))

(define (split-words s)
  (let loop ([chars (string->list s)] [acc '()] [cur '()])
    (cond
      [(null? chars)
       (reverse (if (null? cur) acc (cons (list->string (reverse cur)) acc)))]
      [(char-whitespace? (car chars))
       (loop (cdr chars)
             (if (null? cur) acc (cons (list->string (reverse cur)) acc))
             '())]
      [else (loop (cdr chars) acc (cons (car chars) cur))])))

(define (word-at-cursor)
  (define text (rope->string (editor->text (editor->doc-id (editor-focus)))))
  (define r (selection->primary-range (current-selection-object)))
  (define from (range->from r))
  (define to (range->to r))
  (define wb (find-word-bounds text from to))
  (if (not wb)
      #f
      (let ([start (car wb)]
            [end (cdr wb)]
            [len (string-length text)])
        (list (substring text start end)
              start
              end
              (substring text (max 0 (- start 80)) start)
              (substring text end (min len (+ end 20)))))))

(define (string-index s ch)
  (let loop ([i 0])
    (cond
      [(>= i (string-length s)) #f]
      [(char=? (string-ref s i) ch) i]
      [else (loop (+ i 1))])))

(define (string-lines s)
  (let loop ([chars (string->list s)] [cur '()] [acc '()])
    (cond
      [(null? chars)
       (reverse (if (null? cur) acc (cons (list->string (reverse cur)) acc)))]
      [(char=? (car chars) #\newline)
       (loop (cdr chars) '() (cons (list->string (reverse cur)) acc))]
      [else (loop (cdr chars) (cons (car chars) cur) acc)])))

(define (split-on-comma s)
  (let loop ([chars (string->list s)] [cur '()] [acc '()])
    (cond
      [(null? chars)
       (reverse (if (null? cur) acc (cons (list->string (reverse cur)) acc)))]
      [(char=? (car chars) #\,)
       (loop (cdr chars) '() (cons (list->string (reverse cur)) acc))]
      [else (loop (cdr chars) (cons (car chars) cur) acc)])))

(define (trim-nonempty ss)
  (let loop ([ss ss] [acc '()])
    (cond
      [(null? ss) (reverse acc)]
      [else
       (define t (string-trim (car ss)))
       (loop (cdr ss) (if (string=? t "") acc (cons t acc)))])))

;; hunspell -a marks a correct word with * (or # for valid compounds).
(define (hunspell-valid? out)
  (let loop ([lines (string-lines out)])
    (cond
      [(null? lines) #f]
      [else
       (define line (car lines))
       (if (and (> (string-length line) 0)
                (let ([c (string-ref line 0)])
                  (or (char=? c #\*) (char=? c #\#))))
           #t
           (loop (cdr lines)))])))

;; Candidates from "& word N: c1, c2, ..." lines, in output order.
(define (parse-hunspell-candidates out)
  (let loop ([lines (string-lines out)] [acc '()])
    (cond
      [(null? lines) acc]
      [else
       (define line (car lines))
       (define colon
         (and (> (string-length line) 1)
              (char=? (string-ref line 0) #\&)
              (char=? (string-ref line 1) #\space)
              (string-index line #\:)))
       (loop (cdr lines)
             (if (not colon)
                 acc
                 (let* ([rest (substring line (+ colon 1) (string-length line))]
                        [rest (if (and (> (string-length rest) 0)
                                       (char=? (string-ref rest 0) #\space))
                                  (substring rest 1 (string-length rest))
                                  rest)])
                   (append acc (trim-nonempty (split-on-comma rest))))))])))

(define (join-lines ws)
  (let loop ([ws ws] [s ""])
    (cond
      [(null? ws) s]
      [(null? (cdr ws)) (string-append s (car ws))]
      [else (loop (cdr ws) (string-append s (car ws) "\n"))])))

;; Runs hunspell off the main thread; on-done (main thread) gets 'no-dicts,
;; 'checker-failed, 'ok, or a newline-separated candidate string.
(define (with-suggest! word doc-id on-done)
  (spawn-native-thread
    (lambda ()
      (define result
        (cond
          [(null? *spell-dicts*) 'no-dicts]
          [else
           (let loop ([dicts *spell-dicts*] [cands '()] [ran? #f])
             (cond
               [(null? dicts)
                (if ran? (join-lines cands) 'checker-failed)]
               [else
                (define res
                  (run-argv *spellchecker-command*
                            (list "-a" "-d" (car dicts))
                            (hash 'stdin word
                                  'timeout-ms *spellcheck-timeout-ms*)))
                (if (not (hash-ref res 'ok))
                    (loop (cdr dicts) cands ran?)
                    (let ([out (hash-ref res 'stdout)])
                      (cond
                        [(hunspell-valid? out) 'ok]
                        [else
                         (loop (cdr dicts)
                               (append cands (parse-hunspell-candidates out))
                               #t)])))]))]))
      (hx.block-on-task
        (lambda ()
          (when (equal? doc-id (editor->doc-id (editor-focus)))
            (on-done result)))))))

;; Cursor offset: normal-mode heads are exclusive (one past the char).
(define (range-cursor r)
  (if (> (range-head r) (range-anchor r))
      (- (range-head r) 1)
      (range-head r)))

(define (dedupe-words ws)
  (let loop ([ws ws] [acc '()])
    (cond
      [(null? ws) (reverse acc)]
      [(member (car ws) acc) (loop (cdr ws) acc)]
      [else (loop (cdr ws) (cons (car ws) acc))])))

;; steelix's prelude lacks char-case predicates.
(define (upper? c)
  (not (char=? c (char-downcase c))))
(define (lower? c)
  (not (char=? c (char-upcase c))))

;; Match the original word's first-char capitalization ("farnce" → "France").
(define (match-case! word replacement)
  (cond
    [(or (string=? word "") (string=? replacement "")) replacement]
    [(and (upper? (string-ref word 0))
          (lower? (string-ref replacement 0)))
     (string-append (list->string (list (char-upcase (string-ref replacement 0))))
                    (substring replacement 1))]
    [else replacement]))

;; Replace the word range and collapse the selection (a leftover selection
;; misplaces the next typed char); keep the cursor's distance to the word end.
(define (apply-fix! fresh replacement)
  (define start (list-ref fresh 1))
  (define end (list-ref fresh 2))
  (define new-end (+ start (string-length replacement)))
  (define cursor (range-cursor (selection->primary-range (current-selection-object))))
  (define target
    (if (< cursor end)
        (max start (min cursor new-end))
        (+ new-end (- cursor end))))
  (set-current-selection-object!
    (range->selection (range start end)))
  (replace-selection-with replacement)
  (set-current-selection-object!
    (range->selection (range target target)))
  (set-status!
    (string-append "autocorrect: " (list-ref fresh 0) " → " replacement)))

;; Cycle state: (doc-id original applied candidates index), or #f when stale.
(define *cycle* #f)

(define (cycle-state-for? st word doc-id)
  (and st
       (equal? doc-id (list-ref st 0))
       (string-ci=? word (list-ref st 2))))

(define (cycle-word direction)
  (define info (word-at-cursor))
  (if (not info)
      (set-error! "autocorrect: no word at cursor")
      (let* ([word (list-ref info 0)]
             [doc-id (editor->doc-id (editor-focus))]
             [st *cycle*])
        (if (cycle-state-for? st word doc-id)
            (let* ([cands (list-ref st 3)]
                   [n (length cands)]
                   [i (modulo (+ (list-ref st 4) direction) n)]
                   [original (list-ref st 1)]
                   [rep (match-case! original (list-ref cands i))])
              (set! *cycle* (list doc-id original rep cands i))
              (apply-fix! info rep)
              (set-status!
               (string-append "autocorrect: " word " → " rep " ("
                              (number->string (+ i 1)) "/"
                              (number->string n) ")")))
            (begin
              (set! *cycle* #f)
              (set-status! "autocorrect: checking…")
              (with-suggest! word doc-id
                (lambda (result)
                  (define fresh (word-at-cursor))
                  (cond
                    [(eq? result 'no-dicts)
                     (set-error! "autocorrect: no dictionaries configured — set-spellchecker-config!")]
                    [(eq? result 'checker-failed)
                     (set-error! "autocorrect: spell check failed — is the spellchecker installed?")]
                    [(not fresh)
                     (set-error! "autocorrect: spell check failed")]
                    [(not (string=? word (list-ref fresh 0)))
                     (set-status! "autocorrect: skipped (word changed)")]
                    [(eq? result 'ok)
                     (set-status! (string-append "autocorrect: ✓ " word " is fine"))]
                    [else
                     (define cands (dedupe-words (split-words result)))
                     (if (null? cands)
                         (set-error! (string-append "autocorrect: no correction for " word))
                         (let ([rep (match-case! word (car cands))])
                           (set! *cycle* (list doc-id word rep cands 0))
                           (apply-fix! fresh rep)
                           (set-status!
                            (string-append "autocorrect: " word " → " rep " (1/"
                                           (number->string (length cands)) ")"))))]))))))))

(define (cycle-autocorrect-word) (cycle-word 1))
(define (cycle-autocorrect-word-back) (cycle-word -1))

(define (autocorrect-enable)
  (set! *space-autocorrect-enabled* #t)
  (set-status! "autocorrect: space autocorrect ON"))

(define (autocorrect-disable)
  (set! *space-autocorrect-enabled* #f)
  (set-status! "autocorrect: space autocorrect OFF"))

(define (autocorrect-toggle)
  (if *space-autocorrect-enabled*
      (autocorrect-disable)
      (autocorrect-enable)))

(define (set-space-autocorrect! enabled)
  (set! *space-autocorrect-enabled* enabled))

;; Insert the space, then fix the word before it if still enabled & unchanged.
(define (space-autocorrect)
  ;; Capture the word before the space goes in.
  (define info (word-at-cursor))
  (insert_string " ")
  (when (and *space-autocorrect-enabled* info)
    (let* ([word (list-ref info 0)]
           [start (list-ref info 1)]
           [end (list-ref info 2)]
           [doc-id (editor->doc-id (editor-focus))])
      (with-suggest! word doc-id
        (lambda (result)
          (cond
            [(eq? result 'no-dicts)
             (set-error! "autocorrect: no dictionaries configured — set-spellchecker-config!")]
            [(eq? result 'checker-failed)
             (set-error! "autocorrect: spell check failed — is the spellchecker installed?")]
            [(eq? result 'ok)
             (begin)]
            [else
             (define cands (dedupe-words (split-words result)))
             (define text (rope->string (editor->text (editor->doc-id (editor-focus)))))
             (define cursor (range-cursor (selection->primary-range (current-selection-object))))
             (cond
               [(null? cands)
                (set-error! (string-append "autocorrect: no correction for " word))]
               ;; Bail out if buffer or cursor moved during the check.
               [(or (< (string-length text) end)
                    (not (string=? word (substring text start end)))
                    (not (= cursor (+ end 1))))
                (begin)]
               [else
                (let* ([rep (match-case! word (car cands))]
                       [delta (- (string-length rep) (string-length word))])
                  (set-current-selection-object!
                    (range->selection (range start end)))
                  (replace-selection-with rep)
                  (set-current-selection-object!
                    (range->selection (range (+ end 1 delta) (+ end 1 delta))))
                  (set-status!
                   (string-append "autocorrect: " word " → " rep)))]
               )]))))))
