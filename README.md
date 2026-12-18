This repository was vibecoded by Qwen4-35B-A3B UD-Q4_K_XL and overseen by Lennart J. Kurzweg.

# autocorrect.hx

Offline autocorrect plugin for [Helix](https://github.com/helix-editor/helix) — written for [steelix](https://codeberg.org/mattwparas/steelix), the Steel plugin fork. Spelling goes through hunspell locally (~20 ms/word): no cloud, no model. The companion [wordlist-lsp](../wordlist-lsp) server suggests words while you type; this plugin fixes them after.

## Features

- **Candidate cycling**: Instant autocorrect. After first hotkey press hunspell's first suggestion for the misspelled word is applied; repeated presses walk second, third, … and wrap around candidates. Backwards cycling also exposed.
- **Space autocorrect**: Toggleable automatic correction of typed words in insert-mode, like on a phone.

## Setup

- Needs [Hunspell](https://hunspell.github.io/) as engine.
- Needs the `run-command` cog (provides `run-argv` for hunspell; packaged in [helix-plugins-nix](https://codeberg.org/maxschipper/helix-plugins-nix)).

### init.scm

```scheme
(require "autocorrect.hx/autocorrect.scm")
(require (only-in "helix/keymaps.scm" add-global-keybinding))

;; Point the plugin at your hunspell binary and dictionaries. Dictionary
;; entries are paths to the .dic files without the extension (the way
;; `hunspell -d` takes them) — e.g. /usr/share/hunspell/en_US on most
;; systems; adjust to your package manager's layout:
(set-spellchecker-config! "/usr/bin/hunspell"
  '("/usr/share/hunspell/en_US" "/usr/share/hunspell/de_DE"))

;; Space autocorrect starts OFF. Uncomment to enable it at startup, or use
;; :autocorrect-enable / :autocorrect-toggle at runtime:
;(set-space-autocorrect! #t)

(add-global-keybinding (hash
  "normal" (hash "C-t" ":cycle-autocorrect-word"
                 "C-r" ":cycle-autocorrect-word-back")
  "insert" (hash "C-t" ":cycle-autocorrect-word"
                 "C-r" ":cycle-autocorrect-word-back"
                 "space" ":space-autocorrect") ; still has to be turned on
  "select" (hash "C-t" ":cycle-autocorrect-word"
                 "C-r" ":cycle-autocorrect-word-back")))
```

## Commands

| Command | Description |
| --- | --- |
| `:cycle-autocorrect-word` | next candidate (wraps) |
| `:cycle-autocorrect-word-back` | previous candidate |
| `:autocorrect-enable` / `:autocorrect-disable` / `:autocorrect-toggle` | space autocorrect on/off |

## License

MIT — see [LICENSE](./LICENSE).