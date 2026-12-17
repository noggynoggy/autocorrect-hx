# autocorrect.hx

Offline autocorrect plugin for [Helix](https://github.com/helix-editor/helix) —
written for [steelix](https://codeberg.org/mattwparas/steelix), the Steel
plugin fork. Spelling goes through hunspell locally (~20 ms/word): no cloud,
no model. The companion [wordlist-lsp](../wordlist-lsp) server suggests words
while you type; this plugin fixes them after.

## Features

- **Candidate cycling** (`C-t` / `C-r`): first press applies hunspell's #1
  suggestion for the word at the cursor; further presses walk #2, #3, … and
  wrap around. Both directions share one cycle state.
- **Space autocorrect** (opt-in): Space in insert mode fixes the word before
  it to #1 — the space is always inserted, and the fix is skipped if the word
  or cursor moved while hunspell ran.
- **Hunspell-gated**: a word valid in any configured language is a no-op.
- **Cursor-preserving**: the caret keeps its relation to the word.

## Setup

Needs the `run-command` cog (provides `run-argv`) and a configured
spellchecker — in your `init.scm`:

```scheme
(require "autocorrect.hx/autocorrect.scm")
(set-spellchecker-config! "/path/to/hunspell" '("/path/to/dict1" "/path/to/dict2"))
```

Bind the keys yourself (e.g. via `add-global-keybinding`): `C-t` / `C-r`
cycle, and insert-mode `Space` → `:space-autocorrect` if you want it.

## Commands

| Command | Description |
| --- | --- |
| `:cycle-autocorrect-word` | next candidate (wraps) |
| `:cycle-autocorrect-word-back` | previous candidate |
| `:autocorrect-enable` / `:autocorrect-disable` / `:autocorrect-toggle` | space autocorrect on/off |

## License

MIT — see [LICENSE](./LICENSE).