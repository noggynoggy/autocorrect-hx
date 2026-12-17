;;; typo-fix.hx - offline autocorrect plugin for Helix (steelix).
;;; Part of the wordaid writing aids; the companion live-completion LSP
;;; lives in the wordlist-lsp repo.
;;;
;;; Spell suggestions are hunspell-gated (en/de): a valid word is a no-op, so
;;; already-correct words can never be "re-fixed". Entry points:
;;;
;;;   cycle-autocorrect-word      (C-t): misspelled → hunspell candidates;
;;;                          first press applies #1, pressing again swaps in
;;;                          #2, #3, …, wrapping around.
;;;   cycle-autocorrect-word-back (C-r): same cycle, backwards.
;;;
;;;   space-autocorrect (Space in insert mode, opt-in): when enabled via
;;;                          autocorrect-enable / autocorrect-toggle — or
;;;                          preset through the programs.autocorrect.spaceAutocorrect.enable
;;;                          nix option — Space corrects the word before it
;;;                          to candidate #1; the space itself is still
;;;                          inserted. Async and cursor-preserving: the fix
;;;                          is skipped if the word or cursor moved while
;;;                          hunspell was running.
;;;
;;; Live next-word suggestions while typing are NOT handled here — they come
;;; from the wordaid LSP completion popup (ranked wordlist); see the
;;; wordlist-lsp repo (server.py).
;;;
;;; Everything goes through the `helix-wordaid` helper script: hunspell runs
;;; locally in ~20ms. Calls run on native threads (run-argv blocks there),
;;; results are applied on the main thread via hx.block-on-task, so the UI
;;; never blocks.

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
                  range-head))

(require (only-in "helix/misc.scm"
                  set-error!
                  set-status!))

(require "helix/ext.scm")

;; rope->string and friends live in the Rust builtin text module
(require-builtin helix/core/text)

;; spawn-native-thread for the async hunspell calls
(require "steel/sync")

(provide cycle-autocorrect-word
         cycle-autocorrect-word-back
         autocorrect-enable
         autocorrect-disable
         autocorrect-toggle
         set-space-autocorrect!
         space-autocorrect)

;; ─── Config ─────────────────────────────────────────────────────────────────

(define *spellcheck-timeout-ms* 10000)

;; Space-triggered autocorrect (insert mode). Off by default; flip with
;; autocorrect-enable / autocorrect-disable / autocorrect-toggle.
(define *space-autocorrect-enabled* #f)

;; ─── String helpers ─────────────────────────────────────────────────────────

;; ASCII alphanumerics, underscore, and any non-ASCII printable character
;; (umlauts, CJK, …) count as word characters.
(define (word-char? c)
  (or (and (char>=? c #\a) (char<=? c #\z))
      (and (char>=? c #\A) (char<=? c #\Z))
      (and (char>=? c #\0) (char<=? c #\9))
      (char=? c #\_)
      (and (char>? c #\u007F) (not (char-whitespace? c)))))

;; When text[from-1] is whitespace, returns the index of the last word char
;; before that whitespace run, or #f when no word precedes it.
(define (whitespace-anchor text from)
  (let loop ([j (- from 1)])
    (cond
      [(<= j 0) #f]
      [(word-char? (string-ref text (- j 1))) (- j 1)]
      [(char-whitespace? (string-ref text (- j 1))) (loop (- j 1))]
      [else #f])))

;; Finds word boundaries (start . end) in `text` enclosing or touching
;; [from, to]. Returns (cons start end) if inside a word — or directly after
;; one (cursor at the whitespace following a word anchors to it, including
;; runs of whitespace) — or #f.
(define (find-word-bounds text from to)
  (define len (string-length text))
  (if (or (<= len 0) (< from 0) (> from len))
      #f
      (let ([anchor (cond
                      [(and (< from len) (word-char? (string-ref text from))) from]
                      [(and (> to from) (< (- to 1) len) (word-char? (string-ref text (- to 1)))) (- to 1)]
                      ;; Cursor sits right after a word (e.g. "Farnce| "):
                      ;; anchor to the word before the cursor.
                      [(and (> from 0) (word-char? (string-ref text (- from 1)))) (- from 1)]
                      ;; Cursor sits in the whitespace behind a word
                      ;; (e.g. "Praris |"): skip the whitespace backwards and
                      ;; anchor to the word before it.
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

;; Splits on any whitespace, dropping empty tokens.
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

;; ─── Cursor context ─────────────────────────────────────────────────────────

;; Returns (list word start end before after) for the word at the primary
;; selection, with bounded context before/after, or #f if not on a word.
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

;; ─── Spellcheck (runs on a native thread) ───────────────────────────────────

;; Runs the helper (hunspell) off the main thread, then applies `on-done` on
;; the main thread. The doc-id guard drops results of stale requests.
(define (with-suggest! word doc-id on-done)
  (spawn-native-thread
    (lambda ()
      (define result
        (let ([res (run-argv "helix-wordaid" (list "suggest")
                             (hash 'stdin word
                                   'timeout-ms *spellcheck-timeout-ms*))])
          (if (hash-ref res 'ok)
              (string-trim (hash-ref res 'stdout))
              #f)))
      (hx.block-on-task
        (lambda ()
          (when (equal? doc-id (editor->doc-id (editor-focus)))
            (on-done result)))))))

;; ─── Shared fix helpers ─────────────────────────────────────────────────────

;; Dedupes a whitespace-split list, keeping the first occurrence.
(define (dedupe-words ws)
  (let loop ([ws ws] [acc '()])
    (cond
      [(null? ws) (reverse acc)]
      [(member (car ws) acc) (loop (cdr ws) acc)]
      [else (loop (cdr ws) (cons (car ws) acc))])))

;; steelix's prelude lacks char-upper-case?/char-lower-case?; derive them
;; like the `case` plugin does (digits/punctuation answer #f to both).
(define (upper? c)
  (not (char=? c (char-downcase c))))
(define (lower? c)
  (not (char=? c (char-upcase c))))

;; Matches the capitalization of the original word's first character, so
;; "farnce" → "France" becomes "France" (not "france").
(define (match-case! word replacement)
  (cond
    [(or (string=? word "") (string=? replacement "")) replacement]
    [(and (upper? (string-ref word 0))
          (lower? (string-ref replacement 0)))
     (string-append (list->string (list (char-upcase (string-ref replacement 0))))
                    (substring replacement 1))]
    [else replacement]))

;; Selects the (possibly stale) word range, replaces it, and collapses the
;; selection to a single point. Collapsing matters: leaving the replaced
;; range selected makes steelix insert the next typed character one grapheme
;; left of the word end (insert mode) and leaves a block selection behind
;; (normal mode).
;;
;; Cursor placement keeps the cursor's relation to the word: inside the word
;; it stays on the same character; at or after the word end it keeps the same
;; distance past the new word end — so a cursor on the space behind the word
;; ends up on the space behind the *corrected* word.
(define (apply-fix! fresh replacement)
  (define start (list-ref fresh 1))
  (define end (list-ref fresh 2))
  (define new-end (+ start (string-length replacement)))
  ;; The *head* is the side the user actually moved to — `range->from` is the
  ;; min of anchor/head, which lands on the word start for forward selections.
  (define cursor (range-head (selection->primary-range (current-selection-object))))
  (define target
    (if (< cursor end)
        ;; Inside the word: stay on the same character.
        (max start (min cursor new-end))
        ;; At/after the word end: keep the distance past the word end.
        (+ new-end (- cursor end))))
  (set-current-selection-object!
    (range->selection (range start end)))
  (replace-selection-with replacement)
  (set-current-selection-object!
    (range->selection (range target target)))
  (set-status!
    (string-append "wordaid: " (list-ref fresh 0) " → " replacement)))

;; ─── Cycling autocorrect ────────────────────────────────────────────────────

;; Repeated-press cycler: first press runs hunspell and applies candidate #1;
;; every further press on the *same corrected word* swaps in #2, #3, … and
;; wraps around at the end. No subprocess after the first press — cycling is
;; a pure buffer edit, so it is instant.
;;
;; State: (doc-id original-word applied-word candidates index), or #f. It is
;; discarded whenever the word under the cursor is not the one we last applied
;; (user typed on, moved away, or the buffer changed), so a fresh word always
;; starts a fresh cycle.
(define *cycle* #f)

(define (cycle-state-for? st word doc-id)
  (and st
       (equal? doc-id (list-ref st 0))
       (string-ci=? word (list-ref st 2))))

;; direction: +1 walks the candidates forward (C-t), -1 backwards (C-r).
;; Both directions share one cycle state, so C-r picks up where C-t left off.
(define (cycle-word direction)
  (define info (word-at-cursor))
  (if (not info)
      (set-error! "wordaid: no word at cursor")
      (let* ([word (list-ref info 0)]
             [doc-id (editor->doc-id (editor-focus))]
             [st *cycle*])
        (if (cycle-state-for? st word doc-id)
            ;; Repeat press on the word we just corrected: move the cycle.
            (let* ([cands (list-ref st 3)]
                   [n (length cands)]
                   [i (modulo (+ (list-ref st 4) direction) n)]
                   [original (list-ref st 1)]
                   [rep (match-case! original (list-ref cands i))])
              (set! *cycle* (list doc-id original rep cands i))
              (apply-fix! info rep)
              (set-status!
               (string-append "wordaid: " word " → " rep " ("
                              (number->string (+ i 1)) "/"
                              (number->string n) ")")))
            ;; First press (or a different word): ask hunspell, apply #1.
            (begin
              (set! *cycle* #f)
              (set-status! "wordaid: checking…")
              (with-suggest! word doc-id
                (lambda (result)
                  ;; Re-check: the buffer may have changed meanwhile.
                  (define fresh (word-at-cursor))
                  (cond
                    [(or (not result) (not fresh))
                     (set-error! "wordaid: spell check failed")]
                    [(not (string=? word (list-ref fresh 0)))
                     (set-status! "wordaid: skipped (word changed)")]
                    [(string=? result "OK")
                     (set-status! (string-append "wordaid: ✓ " word " is fine"))]
                    [else
                     (define cands (dedupe-words (split-words result)))
                     (if (null? cands)
                         (set-error! (string-append "wordaid: no correction for " word))
                         (let ([rep (match-case! word (car cands))])
                           (set! *cycle* (list doc-id word rep cands 0))
                           (apply-fix! fresh rep)
                           (set-status!
                            (string-append "wordaid: " word " → " rep " (1/"
                                           (number->string (length cands)) ")"))))]))))))))

(define (cycle-autocorrect-word) (cycle-word 1))
(define (cycle-autocorrect-word-back) (cycle-word -1))

;; ─── Space-triggered autocorrect (opt-in) ───────────────────────────────────

(define (autocorrect-enable)
  (set! *space-autocorrect-enabled* #t)
  (set-status! "wordaid: space autocorrect ON"))

(define (autocorrect-disable)
  (set! *space-autocorrect-enabled* #f)
  (set-status! "wordaid: space autocorrect OFF"))

(define (autocorrect-toggle)
  (if *space-autocorrect-enabled*
      (autocorrect-disable)
      (autocorrect-enable)))

;; Quiet setter for the nix-generated config (programs.autocorrect.spaceAutocorrect.enable):
;; sets the initial state without a status message. The runtime
;; :autocorrect-enable/disable/toggle commands still work on top of it.
(define (set-space-autocorrect! enabled)
  (set! *space-autocorrect-enabled* enabled))

;; Space in insert mode: insert the space, then (when enabled) fix the word
;; before it to candidate #1. Async and cursor-preserving: the fix is applied
;; only if the word and the cursor are still where we left them (i.e. the user
;; did not type on during the ~20ms hunspell call), so the cursor never jumps.
(define (space-autocorrect)
  ;; Capture the word *before* the space goes in — the cursor sits right
  ;; after it, which find-word-bounds anchors to.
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
            [(not result)
             (set-error! "wordaid: spell check failed")]
            [(string=? result "OK")
             ;; Word was fine — the space is all the user gets.
             (begin)]
            [else
             (define cands (dedupe-words (split-words result)))
             (define text (rope->string (editor->text (editor->doc-id (editor-focus)))))
             (define cursor (range-head (selection->primary-range (current-selection-object))))
             (cond
               [(null? cands)
                (set-error! (string-append "wordaid: no correction for " word))]
               ;; Bail out if the buffer or cursor moved while we checked.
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
                  ;; Restore the cursor right after the inserted space.
                  (set-current-selection-object!
                    (range->selection (range (+ end 1 delta) (+ end 1 delta))))
                  (set-status!
                   (string-append "wordaid: " word " → " rep)))]
               )]))))))
