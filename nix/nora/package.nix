{
  nocargo,
  src,
}:
let
  ws = nocargo.mkRustPackageOrWorkspace { inherit src; };
in
ws.release.nora-registry.bin.overrideAttrs {
  meta.mainProgram = "nora";
}
