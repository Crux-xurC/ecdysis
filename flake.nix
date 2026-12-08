{
  description = "ecdysis — evaluating calc rows again from Xipe Totec's evaluation record, on the premise that a REPL dies";

  inputs = {
    # The same nixpkgs revision as chicomecoatl's, xipe_totec's and tezcatl's
    # flake.nix: one pin keeps the same Elixir/OTP and erlexec as xipe_totec,
    # whose evaluation record ecdysis reads.
    nixpkgs.url = "github:NixOS/nixpkgs/6201e203d09599479a3b3450ed24fa81537ebc4e";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      beamPackages = pkgs.beam.packages.erlang_27;
      erlexec = import ./nix/erlexec.nix { inherit pkgs beamPackages; };
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        buildInputs = [
          beamPackages.elixir
          beamPackages.erlang
          erlexec
        ];

        shellHook = ''
          export ELIXIR_ERL_OPTIONS="+fnu"
          export PATH="$PWD:$PATH"
          echo "ecdysis dev shell" >&2
        '';
      };
    };
}
