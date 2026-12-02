# Authentik’s blueprint directory: its own blueprints, and these files below
# `apollo/`. `files` maps each file’s name there to its source. The files are
# real copies: Authentik rejects blueprints that resolve to a path outside the
# directory, which rules out symlinks into other store paths.
{
  pkgs,
  components,
  files,
}:
pkgs.runCommand "authentik-blueprints" { } ''
  cp -rL --no-preserve=mode ${components.staticWorkdirDeps}/blueprints $out
  ${pkgs.lib.concatStrings (
    pkgs.lib.mapAttrsToList (name: source: ''
      install -D -m 0444 ${source} $out/apollo/${name}
    '') files
  )}
''
