{
  nixpkgs.overlays = [
    # urllib3-future's suite hangs in the sandbox after the socks tests fail,
    # and niquests' proxy-from-environment tests fail the same way. Hydra has
    # no substitute for either, so every closure pulling in niquests (Home
    # Assistant via caldav) builds them. An extension rather than overrideScope
    # so Home Assistant's own interpreter sees it.
    (_final: prev: {
      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (pyFinal: pyPrev: {
          # In Darwin builds the bound, non-listening loopback port times out
          # instead of refusing the connection as this test requires.
          anthropic = pyPrev.anthropic.overridePythonAttrs (
            old:
            prev.lib.optionalAttrs (prev.stdenv.hostPlatform.isDarwin && old.version == "2.10.0") {
              disabledTests = (old.disabledTests or [ ]) ++ [
                "test_aiohttp_refused_connection_is_not_a_timeout"
              ];
            }
          );
          # FastAPI 0.162 traces requests itself. Keep the span-count tests
          # measuring only the external instrumentor, including after uninstrument().
          opentelemetry-instrumentation-fastapi =
            pyPrev.opentelemetry-instrumentation-fastapi.overridePythonAttrs
              (old: {
                postPatch = (old.postPatch or "") + ''
                  # The manual instrumentation class overrides the base app factory.
                  sed -i '/^    def _create_fastapi_app():/,+2 {
                    s/fastapi.FastAPI()/fastapi.FastAPI(telemetry={"tracing": False})/g
                  }' tests/test_fastapi_instrumentation.py
                '';
              });
          # OpenTelemetry 0.64b0 checks SQLAlchemy's version at runtime too.
          # Allow 2.1.x in both places until the upstream bound lands in nixpkgs.
          opentelemetry-instrumentation-sqlalchemy =
            pyPrev.opentelemetry-instrumentation-sqlalchemy.overridePythonAttrs
              (old: {
                postPatch = (old.postPatch or "") + ''
                  substituteInPlace pyproject.toml src/opentelemetry/instrumentation/sqlalchemy/package.py \
                    --replace-fail 'sqlalchemy >= 1.0.0, < 2.1.0' 'sqlalchemy >= 1.0.0, < 2.2.0'
                '';
              });
          # FastMCP 3.x still requires MCP SDK 1.x. nixpkgs now defaults to
          # SDK 2.x and marks fastmcp-slim broken with that dependency. Keep
          # the compatible SDK until FastMCP supports the new API. An extension
          # so every interpreter (python3.pkgs, python314Packages) sees it.
          fastmcp-slim = pyPrev.fastmcp-slim.override {
            mcp = pyFinal.mcp_1;
          };
          # MCP 1.30 adds an optional issuer to OAuthClientInformationFull.
          # Match the upstream storage snapshot without changing the proxy.
          fastmcp = pyPrev.fastmcp.overridePythonAttrs (old: {
            postPatch =
              (old.postPatch or "")
              + prev.lib.optionalString (old.version == "3.4.7") ''
                substituteInPlace tests/server/auth/test_oauth_proxy_storage.py \
                  --replace-fail '"client_id": "structured-client",' '"issuer": None, "client_id": "structured-client",'
                # Python can reuse object IDs between stateless requests.
                substituteInPlace tests/server/providers/proxy/test_stateful_proxy_client.py \
                  --replace-fail 'states: dict[int, int]' 'states: dict[str, int]' \
                  --replace-fail 'id(context.session)' 'context.session_id'
              '';
          });
          # Flask-WTF 1.3.0 works with WTForms 3.2; backport nixpkgs' removal of the broken flag.
          # https://github.com/NixOS/nixpkgs/commit/e97134b5f19afba4780b5c0f6c64e6c69ddf30d8
          flask-wtf =
            if pyPrev.flask-wtf.version == "1.3.0" && (pyPrev.flask-wtf.meta.broken or false) then
              pyPrev.flask-wtf.overridePythonAttrs (old: {
                meta = removeAttrs old.meta [ "broken" ];
              })
            else
              pyPrev.flask-wtf;
          urllib3-future = pyPrev.urllib3-future.overridePythonAttrs { doCheck = false; };
          niquests = pyPrev.niquests.overridePythonAttrs (old: {
            disabledTests = (old.disabledTests or [ ]) ++ [ "test_use_proxy_from_environment" ];
          });
        })
      ];
    })
    # Backport nixpkgs' offline shaderc build for Whisper's Vulkan backend.
    # llama.cpp builds its own shaderc, even when glslc is on PATH.
    (_final: prev: {
      whisper-cpp-vulkan = prev.whisper-cpp-vulkan.override {
        llama-cpp = prev.llama-cpp.overrideAttrs (old: {
          nativeBuildInputs = prev.lib.remove prev.shaderc old.nativeBuildInputs ++ [ prev.python3 ];
          cmakeFlags = old.cmakeFlags ++ [
            (prev.lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR"
              (prev.runCommand "llama-cpp-shaderc-sources" { } ''
                cp -r --no-preserve=mode ${prev.shaderc.src} "$out"
                ln -s ${prev.glslang.src} "$out/third_party/glslang"
                ln -s ${prev.spirv-tools.src} "$out/third_party/spirv-tools"
                ln -s ${prev.spirv-headers.src} "$out/third_party/spirv-headers"
              '').outPath
            )
          ];
        });
      };
    })
    # gifski's bindgen 0.64 emits an opaque AVFormatContext with Clang 23.
    # Keep video support and use the previous Clang for binding generation only.
    (_final: prev: {
      gifski = prev.gifski.override {
        rustPlatform = prev.rustPlatform // {
          bindgenHook = prev.rustPlatform.bindgenHook.override { clang = prev.llvmPackages_21.clang; };
        };
      };
    })
    # LedFx's pytest server imports PortAudio during effects discovery. Give
    # the sandbox a virtual device as in upstream CI, not the host audio stack.
    (_final: prev: {
      ledfx = prev.ledfx.overridePythonAttrs (old: {
        # LedFx 2.2.1 requires aiosendspin >=9.1.1,<9.2.0. Version 14
        # removed SessionUpdateMetadata; keep the older API local to LedFx.
        dependencies =
          let
            inherit (prev.python3.pkgs) aiosendspin orjson;
            sendspin9 = aiosendspin.overridePythonAttrs (args: {
              version = "9.1.1";
              src = prev.fetchFromGitHub {
                owner = "Sendspin";
                repo = "aiosendspin";
                tag = "9.1.1";
                hash = "sha256-ZWYUmiAhxzb/B4lRPuEe35tCeuO5tduZXCg6FpW8PlU=";
              };
              dependencies = args.dependencies ++ [ orjson ];
            });
          in
          map (dep: if dep == aiosendspin then sendspin9 else dep) old.dependencies;
        preCheck = (old.preCheck or "") + ''
          export ALSA_CONFIG_PATH="$TMPDIR/ledfx-asound.conf"
          echo 'pcm.!default { type null hint { show on description "LedFx Test" } }' > "$ALSA_CONFIG_PATH"
          export JACK_NO_START_SERVER=1

          # Report the child stack if startup stalls before the 60s timeout.
          sed -i '/^        self.effects = Effects(self)$/i\        import faulthandler; faulthandler.dump_traceback_later(45)
                  /^        self.effects = Effects(self)$/a\        faulthandler.cancel_dump_traceback_later()' ledfx/core.py
        '';
      });
    })
    # Mimeo's 2023 tarball declares a timestamp-based version in setup.py.
    (_final: prev: {
      mimeo =
        if prev.mimeo.version == "2023" then
          prev.mimeo.overridePythonAttrs { version = "2023.4.10.20.9.37"; }
        else
          prev.mimeo;
    })
    # Backport Calibre-Web 0.6.28's SQLAlchemy bound until nixpkgs updates.
    (_final: prev: {
      calibre-web = prev.calibre-web.overridePythonAttrs (old: {
        postPatch =
          (old.postPatch or "")
          + prev.lib.optionalString (old.version == "0.6.27") ''
            substituteInPlace pyproject.toml \
              --replace-fail 'SQLAlchemy>=1.3.0,<2.1.0' 'SQLAlchemy>=1.3.0,<2.2.0'
          '';
      });
    })
    # john-rolling-2604: upstream GitHub re-generated the archive tarball,
    # so the rev f514ece... now hashes to a different NAR. nixpkgs still
    # pins the old hash, which breaks anything that depends on `john`
    # (e.g. wifite2). Pin the correct content hash until nixpkgs catches up.
    # (_final: prev: {
    #   john = prev.john.overrideAttrs (_old: {
    #     src = prev.fetchFromGitHub {
    #       owner = "openwall";
    #       repo = "john";
    #       rev = "f514ece8ec4ae5e38ad75aaa322eac86d73dcd76";
    #       hash = "sha256-zO1/KUJe3LvYCGlwVpNg5uDwPRD0ql/7anErb7tywC0=";
    #     };
    #   });
    # })
    # Keep xz available to Cargo's system-library hook; nixpkgs now supplies
    # the tomlkit wheel, pkg-config, SQLite, and zstd itself.
    (final: prev: {
      anki = prev.anki.overrideAttrs (old: {
        buildInputs = old.buildInputs ++ [ final.xz ];
      });
    })
    # govee2mqtt links rusqlite against system SQLite (cargo-setup-hook sets
    # LIBSQLITE3_SYS_USE_PKG_CONFIG). Remove once nixpkgs adds sqlite to buildInputs.
    (final: prev: {
      govee2mqtt = prev.govee2mqtt.overrideAttrs (old: {
        buildInputs = (old.buildInputs or [ ]) ++ [ final.sqlite ];
      });
    })
    # RomM 5.4 imports httpx2 (not httpx) and apprise, but nixpkgs' pythonEnv
    # still lists only httpx, so romm-migrate dies with ModuleNotFoundError.
    # Remove once the pinned nixpkgs includes this upstream fix:
    # https://github.com/NixOS/nixpkgs/commit/4ba1433a42f1e91c8750852f10dff29e2f9469d6
    (_final: prev: {
      # RomM 5.4.1's frontend requires Node 24, not nixpkgs' default Node 26.
      romm =
        (prev.romm.override {
          buildNpmPackage = prev.buildNpmPackage.override { nodejs = prev.nodejs_24; };
        }).overrideAttrs
          (old: {
            passthru = old.passthru // {
              pythonEnv = old.passthru.pythonEnv.override (env: {
                extraLibs = env.extraLibs ++ [
                  prev.python3.pkgs.apprise
                  prev.python3.pkgs.httpx2
                ];
              });
            };
          });
    })
    # espanso 2.3.0 fails to link on aarch64-darwin: buildRustPackage's default
    # cargo-auditable pass injects an undefined `_AUDITABLE_VERSION_INFO` symbol
    # plus an espanso_audit_data.o, and the cctools `ld` crashes (Trace/BPT trap,
    # exit 133) while linking them — which also takes down the espanso-*-fish-
    # completions drv. Disable auditable for espanso on darwin so that SBOM object
    # is never emitted. `auditable` is a buildRustPackage arg (not an espanso
    # package.nix arg and not reachable via overrideAttrs, since it's consumed in
    # extendDrvArgs before mkDerivation), so wrap buildRustPackage to force it off.
    # Linux links fine, so leave it untouched there to avoid needless rebuilds.
    (
      _final: prev:
      prev.lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
        espanso = prev.espanso.override {
          rustPlatform = prev.rustPlatform // {
            buildRustPackage =
              args:
              prev.rustPlatform.buildRustPackage (
                if builtins.isFunction args then
                  finalAttrs: (args finalAttrs) // { auditable = false; }
                else
                  args // { auditable = false; }
              );
          };
        };
      }
    )
  ];
}
