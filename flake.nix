{
  description = "Xcode-free AeroSpace build and tests for macOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "aarch64-darwin";
      pkgs = import nixpkgs { inherit system; };
      sdk = pkgs.apple-sdk_27;
      sdkRoot = "${sdk}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk";
      source = pkgs.lib.cleanSourceWith {
        src = self;
        filter = path: type:
          pkgs.lib.cleanSourceFilter path type
          && !(builtins.elem (builtins.baseNameOf path) [
            ".build" ".debug" ".deps" ".incremental" ".swiftpm" ".pi-subagents"
          ]);
      };
      aerospace = pkgs.stdenv.mkDerivation {
        pname = "aerospace";
        version = "0.0.0-nix";
        src = source;
        strictDeps = true;

        nativeBuildInputs = [ pkgs.swift pkgs.swiftpm ];
        buildInputs = [ sdk pkgs.open-apple-macros ];
        swiftpmDeps = pkgs.fetchSwiftPMDeps {
          src = source;
          hash = "sha256-tpdonLti9fB3J37STn1w6vmVFFBV+ebdhFH+QEb7odE=";
        };
        swiftpmBuildConfig = "release";
        swiftpmFlags = [
          "--sdk" sdkRoot
          # The Swift driver uses --sysroot for linking. Clang needs -isysroot as well
          # to discover this SDK's version instead of stamping the wrapper's default.
          "-Xswiftc" "-Xclang-linker" "-Xswiftc" "-isysroot"
          "-Xswiftc" "-Xclang-linker" "-Xswiftc" sdkRoot
          "--cache-path" ".build/cache"
          "--config-path" ".build/config"
          "--security-path" ".build/security"
        ];
        SWIFTPM_MACOS_MIN_DEPLOYMENT_TARGET = "13";

        preUnpack = ''
          export CLANG_MODULE_CACHE_PATH="$TMPDIR/clang-module-cache"
          export SWIFTPM_MODULECACHE_OVERRIDE="$TMPDIR/swift-module-cache"
          export XDG_CACHE_HOME="$TMPDIR/cache"
          mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE" "$XDG_CACHE_HOME"
        '';
        preConfigure = ''
          # SwiftPM identities are lowercase even when the repository's name is mixed case.
          ${pkgs.jq}/bin/jq '
            (.object.dependencies[].packageRef.identity,
             .object.dependencies[].basedOn.packageRef.identity) |= ascii_downcase
          ' .build/workspace-state.json > .build/workspace-state.json.new
          mv .build/workspace-state.json.new .build/workspace-state.json
          # Test fixtures and unbundled debug resources locate the source root using this marker.
          mkdir -p .git
        '';
        preBuild = ''
          echo "Swift compiler: $(command -v swift)"
          swift --version
          echo "Apple SDK: $SDKROOT"
          swiftc -sdk ${sdkRoot} -print-target-info
        '';

        doCheck = true;
        installPhase = ''
          runHook preInstall
          binPath="$(swiftpmBinPath)"
          app="$out/Applications/AeroSpace.app/Contents"
          mkdir -p "$out/bin" "$app/MacOS" "$app/Resources"
          install -m755 "$binPath/aerospace" "$out/bin/aerospace"
          install -m755 "$binPath/AeroSpaceApp" "$app/MacOS/AeroSpace"
          cp docs/config-examples/default-config.toml "$app/Resources/default-config.toml"
          cp resources/Assets.xcassets/AppIcon.appiconset/icon.png "$app/Resources/icon.png"
          cat > "$app/Info.plist" <<'PLIST'
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0"><dict>
            <key>CFBundleExecutable</key><string>AeroSpace</string>
            <key>CFBundleIdentifier</key><string>bobko.aerospace</string>
            <key>CFBundleName</key><string>AeroSpace</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleShortVersionString</key><string>0.0.0</string>
            <key>CFBundleVersion</key><string>0</string>
            <key>CFBundleIconFile</key><string>icon.png</string>
            <key>LSMinimumSystemVersion</key><string>13.0</string>
            <key>LSUIElement</key><true/>
            <key>NSHighResolutionCapable</key><true/>
          </dict></plist>
          PLIST
          runHook postInstall
        '';
        doInstallCheck = true;
        installCheckPhase = ''
          runHook preInstallCheck
          test -x "$out/Applications/AeroSpace.app/Contents/MacOS/AeroSpace"
          test -s "$out/Applications/AeroSpace.app/Contents/Info.plist"
          ${pkgs.darwin.cctools}/bin/otool -l \
            "$out/Applications/AeroSpace.app/Contents/MacOS/AeroSpace" > "$TMPDIR/aerospace-load-commands"
          grep -E 'sdk +27[.]0' "$TMPDIR/aerospace-load-commands"
          cmp docs/config-examples/default-config.toml \
            "$out/Applications/AeroSpace.app/Contents/Resources/default-config.toml"
          "$out/bin/aerospace" --help > "$TMPDIR/aerospace-help"
          grep '^USAGE:' "$TMPDIR/aerospace-help"
          runHook postInstallCheck
        '';
        # Keep runtime dependencies, but reject accidental references to build-only tools.
        disallowedReferences = [ pkgs.swift sdk pkgs.open-apple-macros ];
        dontStrip = true;
        meta = {
          description = "i3-like tiling window manager for macOS";
          homepage = "https://github.com/nikitabobko/AeroSpace";
          license = pkgs.lib.licenses.mit;
          platforms = [ system ];
          mainProgram = "aerospace";
        };
      };
    in {
      packages.${system} = { inherit aerospace; default = aerospace; };
      checks.${system}.aerospace = aerospace;
    };
}
