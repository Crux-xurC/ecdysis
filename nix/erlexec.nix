# erlexec: starting the REPL in its own process group (killing it with its
# children) and telling a signal's death from an exit code. The same
# version and hash as xipe_totec's nix/relay-packages.nix (fetchHex hashes
# are content-addressed; the same nixpkgs pin and erlang_27).
{ pkgs, beamPackages }:

beamPackages.buildRebar3 rec {
  pname = "erlexec";
  version = "2.3.4";
  name = pname;
  src = pkgs.fetchHex {
    pkg = pname;
    version = version;
    sha256 = "sha256-qwxsNWmp+ZH7/mYklhqIaIYQc4WJ/5260k25uyeuIzs=";
  };
  nativeBuildInputs = [ pkgs.gnumake ];
}
