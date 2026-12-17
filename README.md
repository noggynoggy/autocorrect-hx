# autocorrect.hx

Offline autocorrect plugin for [Helix](https://github.com/helix-editor/helix)
— written for [steelix](https://codeberg.org/mattwparas/steelix), the Steel
plugin-system fork. No cloud, no model: spelling goes through hunspell
locally (~20 ms per word).

Companion repo: [wordlist-lsp](../wordlist-lsp) provides live next-word
completion while typing (ranked wordlist LSP). This repo is the
misspelled-word fixing side.

## Features

- **Candidate cycling** (`C-t` / `C-r`): put the cursor on a misspelled word
  and press `C-t` to swap in hunspell's first suggestion; press again to walk
  to #2, #3, … wrapping around. `C-r` cycles backwards. Cycle state is
  shared, so `C-t` → `C-t` → `C-r` walks back through what you just saw.
- **Space autocorrect** (opt-in): with insert-mode `Space` bound to
  `:space-autocorrect`, pressing Space fixes the word before the cursor to
  candidate #1 — the space itself is always inserted, and the cursor stays
  behind the last letter. Skipped automatically if the word or cursor moved
  while hunspell was running.
- **Hunspell-gated**: a word that is valid in any configured language is a
  no-op — already-correct words can never be "re-fixed".
- **Cursor-preserving**: after a fix the caret stays where it was relative
  to the word (end of word in insert mode, word end in normal mode), so you
  can keep typing or keep cycling.

## Requirements

- steelix (a Helix build with the Steel plugin system)
- [`run-command.scm`](https://github.com/waddie/run-command.scm) cog (the
  `run-argv` call) — installed automatically by the home-manager module, or
  by hand see below
- the `helix-wordaid` helper script on `PATH` (spawns hunspell) — same deal
- hunspell dictionaries for the languages you pick (`en`, `de`)

## Installation

### home-manager

```nix
# flake.nix
inputs.autocorrect.url = "git+https://github.com/<owner>/autocorrect.hx";

# home configuration
modules = [ inputs.autocorrect.homeManagerModules.default ];

programs.autocorrect = {
  enable = true;
  languages = [ "en" "de" ];        # hunspell dictionaries to check against
  spaceAutocorrect.enable = false;  # initial state of Space-fix (see below)
};
```

The module installs the `autocorrect.hx` cog and the `run-command` cog into
`~/.local/share/steel/cogs/` and puts `helix-wordaid` on your `PATH`. If you
already provide a `run-command` cog (e.g. via
[helix-plugins-nix](https://codeberg.org/maxschipper/helix-plugins-nix)),
set `programs.autocorrect.runCommand = null;` to avoid a duplicate.

**Loading the plugin:** steelix reads `~/.config/helix/init.scm`, which
home-manager's helix module does not manage, so add the require line
yourself (next section).

### helix-plugins-nix

Not packaged there yet: `buildHelixPlugin` installs only `**/*.scm` files and
this plugin ships `typo-fix.hx`. Once this repo is public, a paste-ready
entry template is at the bottom of this README.

### Manual

```sh
mkdir -p ~/.local/share/steel/cogs/autocorrect.hx
cp typo-fix.hx ~/.local/share/steel/cogs/autocorrect.hx/

# run-command cog (provides run-argv):
mkdir -p ~/.local/share/steel/cogs/run-command
cp run-command.scm cog.scm ~/.local/share/steel/cogs/run-command/

# and a helix-wordaid helper on PATH (see nix/home-manager.nix for the
# reference implementation — it is a small hunspell wrapper).
```

## Configuration

Add to `~/.config/helix/init.scm`:

```scheme
(require "autocorrect.hx/typo-fix.hx")
(require (only-in "helix/keymaps.scm" add-global-keybinding))

;; Optional: preset space autocorrect (programs.autocorrect.spaceAutocorrect.enable)
;(set-space-autocorrect! #t)

;; C-t / C-r: walk hunspell's candidates for the word at the cursor
;; forward/backward (first press applies #1, then wrap around). Space in
;; insert mode: opt-in autocorrect of the word before the space.
(add-global-keybinding (hash
  "normal" (hash "C-t" ":cycle-autocorrect-word"
                 "C-r" ":cycle-autocorrect-word-back")
  "insert" (hash "C-t" ":cycle-autocorrect-word"
                 "C-r" ":cycle-autocorrect-word-back"
                 "space" ":space-autocorrect")
  "select" (hash "C-t" ":cycle-autocorrect-word"
                 "C-r" ":cycle-autocorrect-word-back")))
```

## Commands

| Command | Description |
| --- | --- |
| `:cycle-autocorrect-word` | Apply the next candidate for the word at the cursor (wraps) |
| `:cycle-autocorrect-word-back` | Same, backwards |
| `:autocorrect-enable` | Turn space autocorrect on (runtime) |
| `:autocorrect-disable` | Turn space autocorrect off (runtime) |
| `:autocorrect-toggle` | Flip space autocorrect |

## Naming note

The repo is `autocorrect.hx` and the plugin file is `typo-fix.hx` — the cog
directory name (`autocorrect.hx`) is what `require` paths are written
against, the file name is free. Status messages still say `wordaid:` (the
name of the writing-aid family this plugin belongs to).

## Paste-ready helix-plugins-nix entry

Once pushed, add the following as `pkgs/helixPlugins/autocorrect-hx.nix`
in helix-plugins-nix (a plain derivation instead of `buildHelixPlugin`,
because its install step globs `**/*.scm` only and this plugin ships
`typo-fix.hx`; the scope resolves sibling plugins like `run-command-scm`
by name):

```nix
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  run-command-scm,
}:
stdenvNoCC.mkDerivation (_finalAttrs: {
  pname = "autocorrect-hx";
  version = "0.6.0";

  src = fetchFromGitHub {
    owner = "<owner>";
    repo = "autocorrect.hx";
    rev = "<rev>";
    hash = "<hash>";
  };

  dontUnpack = true;
  installPhase = ''
    mkdir -p $out
    cp $src/typo-fix.hx $out/
  '';

  passthru = {
    cogName = "autocorrect.hx";
    # installed alongside automatically (module dep graph)
    pluginDependencies = [ run-command-scm ];
  };

  meta = {
    description = "Offline autocorrect plugin for Helix (steelix)";
    license = lib.licenses.mit;
  };
})
```

Users then add `"autocorrect.hx" = pkgs.helixPlugins.autocorrect-hx;` (or
the `fetchFromGitHub` form from that repo's README) to their
`programs.helix.plugins`, plus the init.scm lines above.

## License

MIT — see [LICENSE](./LICENSE).
