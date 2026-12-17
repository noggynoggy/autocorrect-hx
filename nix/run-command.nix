# Dependency cog for typo-fix.hx: the plugin calls `run-argv` from
# waddie/run-command.scm (MIT). Pinned fetch; consumers that already
# manage a run-command cog elsewhere (e.g. helix-plugins-nix) can set
# programs.autocorrect.runCommand = null to avoid a duplicate install.
{ pkgs }:
let
  version = "0.3.0";
  src = pkgs.fetchFromGitHub {
    owner = "waddie";
    repo = "run-command.scm";
    tag = "v${version}";
    hash = "sha256-S6K9/3RB2SJu7eH3UlgPQ37YAF+WQLbvMYVuG7E4q+I=";
  };
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "run-command-scm";
  inherit version src;

  dontUnpack = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out
    # run-command.scm is the library; cog.scm is forge package metadata.
    # test/ is skipped — runtime doesn't need it.
    cp ${src}/run-command.scm $out/run-command.scm
    cp ${src}/cog.scm $out/cog.scm

    runHook postInstall
  '';

  passthru.cogName = "run-command";

  meta = {
    description = "Run a shell command in Steel Scheme, capturing stdout/stderr, with timeout";
    homepage = "https://github.com/waddie/run-command.scm";
    license = pkgs.lib.licenses.mit;
    platforms = pkgs.lib.platforms.all;
  };
}
