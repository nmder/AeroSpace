# Xcode-free Nix build

The flake builds AeroSpace from this checkout on Apple Silicon macOS. It pins nixpkgs in `flake.lock` and uses its Swift 6.4.2, SwiftPM, macOS 27 SDK, and `open-apple-macros`. An installed Xcode, Command Line Tools, Homebrew, and swiftly are not build requirements.

## Build and test

```console
nix build .#aerospace -L
nix flake check -L
./result/bin/aerospace --help
```

The package's build runs all Swift tests in the release configuration. The flake check refers to that same tested derivation, so an already successful build can be reused. Installation checks also run CLI help and verify the bundled executable, metadata file, and default configuration.

The output contains:

- `result/bin/aerospace`
- `result/Applications/AeroSpace.app`

Nix flakes in a Git checkout include tracked files. Before building a fresh uncommitted flake, make the new files visible to Nix with `git add --intent-to-add flake.nix flake.lock`. This does not stage their contents or create a commit.

## Application bundle

The flake packages the SwiftPM executable directly with an `Info.plist`, the default configuration, and the icon image. It bypasses `generate.sh`, `script/setup.sh`, and the Xcode release build scripts. The generated Swift sources are already tracked in this repository.

No developer signing identity, certificate, or notarization is used. The Mach-O linker supplies an ad-hoc executable signature. The bundle's metadata and resources are not sealed. Consequently, `codesign --verify --strict` does not validate the complete app bundle; GUI launch and Accessibility authorization still need manual testing.

The output depends on runtime libraries in the Nix store. Copying the app alone to another machine does not produce a standalone distribution.

Launching the window manager is a separate, manual step because it can affect the current desktop and requires Accessibility permission. Avoid running it alongside another AeroSpace instance.

```console
open ./result/Applications/AeroSpace.app
```

A CLI `--version` request also queries the running server. Use `--help` for a smoke test that does not require a server.

## Implementation notes

- `fetchSwiftPMDeps` vendors the exact Git revisions in `Package.resolved`. The regular build and test derivation then uses those local edited dependencies.
- `--disable-automatic-resolution` is intentionally omitted. With SwiftPM 6.4.2 it attempts remote checkouts despite the edited vendored dependencies. The successful build uses the local vendored packages without fetching them again.
- The flake normalizes vendored package identities to lowercase while retaining the repository directory names.
- Dedicated cache paths avoid changing `HOME`.
- An empty `.git` directory is created only in the temporary Nix build source. Existing test fixtures use that marker to locate configuration and AX dump files.
- The SDK is passed explicitly to SwiftPM. Setting `SDKROOT` alone does not ensure SwiftPM selects that SDK. The Clang linker also receives `-isysroot` because the Swift driver's `--sysroot` selects the libraries but otherwise leaves the linked SDK version at the Nix wrapper's 14.4 default. An installation check requires SDK 27.0 in the app's Mach-O load commands.
- Nix fixes compatibility-library rpaths after installation. References to the Swift toolchain, selected SDK, and macro-plugin package are forbidden in the final output.

When `Package.resolved` changes, recalculate the `swiftpmDeps.hash` in `flake.nix`. Temporarily replace it with `pkgs.lib.fakeHash`, build once, then use the actual hash reported by Nix.

## Validation scope

On `aarch64-darwin` with macOS 27.2, `nix build .#aerospace -L` completed and all 485 tests in 56 suites passed in release mode. CLI help and bundle installation checks also passed. Verbose compiler and linker commands selected the Nix SDK paths and contained no installed Xcode paths.

The test machine's Nix daemon has `sandbox = false`. It rejected `--option sandbox true` because the invoking user is not trusted to override that setting. Consequently, sandbox isolation remains unverified. No daemon or system configuration was changed. A trusted administrator can enable sandboxing separately and repeat the build.

GUI launch, Accessibility permission handling, sleep recovery, and operation on older macOS versions require separate runtime testing.
