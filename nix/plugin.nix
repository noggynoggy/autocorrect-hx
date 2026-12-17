# The plugin cog. Linked into Steel's cogs directory as `autocorrect.hx`,
# which is the name the `require` paths are written against:
#   (require "autocorrect.hx/typo-fix.hx")
{ pkgs }:
pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "autocorrect-hx";
  version = "0.6.0";

  # Source attribution only; the install copies the plugin file directly
  # (a `.hx` file would not match a `**/*.scm`-style plugin glob).
  # .git is filtered out so local path builds don't drag it into the store.
  src = pkgs.lib.cleanSourceWith {
    src = ../.;
    filter = path: type: baseNameOf path != ".git";
  };

  dontUnpack = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out
    cp ${../typo-fix.hx} $out/typo-fix.hx

    runHook postInstall
  '';

  passthru.cogName = "autocorrect.hx";

  meta = {
    description = "Offline autocorrect plugin for Helix (steelix): hunspell-gated candidate cycling + opt-in space fix";
    license = pkgs.lib.licenses.mit;
    platforms = pkgs.lib.platforms.all;
  };
})
