# home-manager module: installs the autocorrect.hx cog, the optional
# run-command dependency cog, and the helix-wordaid helper the plugin
# shells out to for hunspell suggestions.
#
# steelix loads plugins from init.scm, which home-manager's helix module
# does not manage — see README.md for the require/keybinding lines to add.
{ config, lib, pkgs, ... }:
let
  cfg = config.programs.autocorrect;

  # Hunspell dictionaries for the picked languages (cfg.languages); the
  # helper bakes their full store paths in.
  spell-dicts =
    lib.optionals (lib.elem "en" cfg.languages)
    [ "${pkgs.hunspellDicts.en_US}/share/hunspell/en_US" ]
    ++ lib.optionals (lib.elem "de" cfg.languages)
    [ "${pkgs.hunspellDicts.de_DE}/share/hunspell/de_DE" ];

  # Helper the plugin calls for every spelling request:
  #   helix-wordaid suggest <word on stdin> → "OK" if the word is valid in
  #   any configured language, else one candidate per line.
  helix-wordaid = pkgs.writeShellApplication {
    name = "helix-wordaid";
    runtimeInputs = [ pkgs.hunspell ];
    text = ''
      set -euo pipefail

      mode="''${1:-}"

      # Hunspell dictionaries baked into the store — one per entry of
      # programs.autocorrect.languages. Full paths work with -d.
      dicts=(${lib.concatMapStringsSep " " (d: "'${d}'") spell-dicts})

      # Prints "OK" if the word is valid in any dictionary ('*' correct,
      # '#' valid compound), else every suggestion, one per line
      # (duplicates across dictionaries are deduped by the plugin).
      spell_suggestions() {
        local word="$1" dict out
        for dict in "''${dicts[@]}"; do
          out="$(printf '%s\n' "$word" | hunspell -a -d "$dict" 2>/dev/null || true)"
          if printf '%s\n' "$out" | grep -qE '^(\*|#)'; then
            echo OK
            return 0
          fi
          # "& word count offset: s1, s2, s3" → one candidate per line
          printf '%s\n' "$out" | sed -n 's/^& [^:]*: //p' | tr ',' '\n' | sed 's/^ *//;s/ *$//' | grep -v '^$' || true
        done
      }

      case "$mode" in
        suggest)
          word="$(cat)"
          if [ -z "$word" ]; then
            echo 'autocorrect: empty word' >&2
            exit 2
          fi
          spell_suggestions "$word"
          exit 0
          ;;
        *)
          echo 'usage: helix-wordaid suggest (input on stdin)' >&2
          exit 2
          ;;
      esac
    '';
  };

  # Cog links, built in `let` rather than with optionalAttrs/mkMerge inside
  # `config`: forcing option values while the module's own config output is
  # being constructed is an infinite recursion.
  cogDrvs = lib.filter (d: d != null) [ cfg.package cfg.runCommand ];
  cogLinks = lib.listToAttrs (map (drv: {
    name = "steel/cogs/${drv.passthru.cogName}";
    value = {
      source = drv;
      force = true;
    };
  }) cogDrvs);
in
{
  options.programs.autocorrect = {
    enable = lib.mkEnableOption "autocorrect.hx (offline autocorrect plugin for Helix/steelix)";

    languages = lib.mkOption {
      type = lib.types.listOf (lib.types.enum [ "en" "de" ]);
      default = [ "en" "de" ];
      description = ''
        Languages the hunspell dictionaries behind the autocorrect commands
        should cover. The helix-wordaid helper checks the word against all of
        them; a word valid in any language is a no-op.
      '';
    };

    spaceAutocorrect.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether Space in insert mode should fix the word before it (to
        candidate #1) before inserting the space.

        Note: home-manager's helix module does not manage init.scm, so this
        option does not inject anything by itself — add the documented
        `(set-space-autocorrect! #t)` line from README.md to your init.scm
        to make it take effect. Runtime :autocorrect-toggle works regardless.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./plugin.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./plugin.nix { }";
      description = "The autocorrect.hx cog derivation to install.";
    };

    runCommand = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = pkgs.callPackage ./run-command.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./run-command.nix { }";
      description = ''
        The run-command.scm cog the plugin depends on (provides run-argv).
        Set to null if you already provide a run-command cog elsewhere
        (e.g. helix-plugins-nix) to avoid installing a duplicate.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ helix-wordaid ];

    assertions = [
      {
        assertion = cfg.languages != [ ];
        message = "programs.autocorrect.languages must not be empty — pick at least one of \"en\", \"de\".";
      }
    ];

    # steelix loads cogs from $XDG_DATA_HOME/steel/cogs (by default
    # ~/.local/share/steel/cogs); force = true replaces stale links.
    xdg.dataFile = cogLinks;
  };
}
