{ inputs, withSystem, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.today = pkgs.callPackage ../../pkgs/today { };
    };

  flake.modules.homeManager.shell =
    { lib, pkgs, ... }:
    {
      options.programs.today = {
        package = lib.mkOption {
          type = lib.types.package;
          default = withSystem pkgs.stdenv.hostPlatform.system ({ config, ... }: config.packages.today);
          defaultText = lib.literalExpression "self.packages.\${system}.today";
          description = "The Today package to use for the CLI, refresh, and prompt adapters.";
        };
        starship.enable = lib.mkEnableOption "the cache-only Today countdown in the Starship right prompt";
        zellij.enable = lib.mkEnableOption "the cache-only Today countdown in the Zellij status bar";
      };
    };

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.today;
      inherit (pkgs.stdenv) hostPlatform;
      producer = inputs.commutecompass;
      # The deployed input predates the producer entrypoint. Check the selected
      # source so a local producer override works without touching the pin.
      producerHasToday =
        producer ? outPath && builtins.pathExists "${producer.outPath}/src/commutecompass/today/service.py";
      refreshCommand = pkgs.writeShellScript "commutecompass-today-refresh" ''
        export XDG_CACHE_HOME=${lib.escapeShellArg config.xdg.cacheHome}
        exec ${lib.getExe cfg.package} refresh --socket ${lib.escapeShellArg cfg.refresh.socketPath}
      '';
      nativeHost = "is.finnrut.commonplace_today";
      nativeHostDirectory =
        if hostPlatform.isDarwin then
          "Library/Application Support/Mozilla/NativeMessagingHosts"
        else
          ".mozilla/native-messaging-hosts";
      bookmarkIcons = [
        "book"
        "archive"
        "library"
        "train"
        "code"
        "package"
        "record"
        "film"
        "globe"
        "mail"
        "calendar"
        "chat"
        "video"
        "music"
        "map"
        "news"
        "shopping"
        "cloud"
        "tools"
        "star"
      ];
      # Mirror the extension's validator (plugin/firefox/main.js): C0/C1 controls,
      # JavaScript String.prototype.trim() whitespace, and URL backslashes.
      jsonChar = code: builtins.fromJSON ''"\u${lib.fixedWidthString 4 "0" (lib.toHexString code)}"'';
      # Nix strings cannot contain NUL, so U+0000 is excluded by construction.
      controlChars = map jsonChar (lib.range 1 31 ++ lib.range 127 159);
      jsSpaceChars = map jsonChar (
        [
          9
          10
          11
          12
          13
          32
          160
          5760
        ]
        ++ lib.range 8192 8202
        ++ [
          8232
          8233
          8239
          8287
          12288
          65279
        ]
      );
      hasAny = chars: value: lib.any (char: lib.hasInfix char value) chars;
      removeAll = chars: lib.replaceStrings chars (map (_: "") chars);
      bookmarkText = lib.types.addCheck lib.types.str (
        value: !hasAny controlChars value && removeAll jsSpaceChars value != ""
      );
      bookmarkUrl = lib.types.addCheck lib.types.str (
        value:
        # Case-insensitive scheme like the extension; '@' is excluded from the
        # authority so no userinfo (credentials) can be embedded.
        builtins.match "[Hh][Tt][Tt][Pp][Ss]://[^/?#@]+([/?#].*)?" value != null
        && !hasAny (controlChars ++ jsSpaceChars ++ [ "\\" ]) value
      );
      bookmarkType = lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = bookmarkText;
            description = "Visible bookmark label: no control characters and not blank.";
          };
          url = lib.mkOption {
            type = bookmarkUrl;
            description = "Public https:// URL without credentials, whitespace, or backslashes.";
          };
          icon = lib.mkOption {
            type = lib.types.enum bookmarkIcons;
            description = "Icon name from the extension's fixed icon set.";
          };
          handle = lib.mkOption {
            type = lib.types.nullOr bookmarkText;
            default = null;
            description = "Optional short secondary label; omitted from the JSON when null.";
          };
        };
      };
      bookmarks = cfg.firefox.bookmarks;
      # Emit only the four public fields, in a fixed shape.
      bookmarksJSON = builtins.toJSON (
        map (
          bookmark:
          {
            inherit (bookmark) name url icon;
          }
          // lib.optionalAttrs (bookmark.handle != null) { inherit (bookmark) handle; }
        ) bookmarks
      );
      bookmarksFile = pkgs.writeText "today-firefox-bookmarks.json" bookmarksJSON;
      # The fixed store path is appended by this launcher only; Firefox's own
      # arguments follow and can never select the file.
      nativeHostCommand = pkgs.writeShellScript "today-native-messaging" ''
        exec ${cfg.package}/libexec/today-native-messaging ${lib.escapeShellArg config.xdg.cacheHome} ${
          lib.optionalString (bookmarks != null) (lib.escapeShellArg "${bookmarksFile}")
        } "$@"
      '';
      forward = cfg.darwinForward;
      forwardConfigured = lib.all (value: value != null) [
        forward.hostAlias
        forward.hostName
        forward.user
        forward.identityFile
        forward.knownHostsFile
      ];
      sshAlias = lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9._-]*";
      sshFile = lib.types.strMatching "/[A-Za-z0-9._/-]+";
    in
    {
      options.programs.today = {
        enable = lib.mkEnableOption "the Today command for local CommuteCompass snapshots";
        refresh = {
          enable = lib.mkEnableOption "the Linux user timer that refreshes Today from an authorized Unix socket";
          socketPath = lib.mkOption {
            type = lib.types.strMatching "/[^[:cntrl:]]+";
            default = "/run/commutecompass/today.sock";
            description = ''
              Absolute path to a local CommuteCompass Today Unix socket or a separately
              established authorized forward. No listener, forward, or access is set up here.
            '';
          };
        };
        darwinForward = {
          enable = lib.mkEnableOption ''
            the macOS login agent that forwards Link's Today Unix socket and refreshes the local cache.
            Set hostAlias, hostName, user, identityFile, and knownHostsFile explicitly.
            A compatible, enabled producer, preverified host key, and separately authorized
            noninteractive SSH credentials with access to the remote socket are required.
          '';
          hostAlias = lib.mkOption {
            type = lib.types.nullOr sshAlias;
            default = null;
            description = ''
              Explicit SSH alias for Link, also used as the host key lookup name
              (OpenSSH lowercases it). The login agent does not read the user's
              general SSH configuration.
            '';
          };
          hostName = lib.mkOption {
            type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9.:-]*");
            default = null;
            description = "Link address for this alias, reachable over an already authorized SSH route.";
          };
          user = lib.mkOption {
            type = lib.types.nullOr (lib.types.strMatching "[A-Za-z_][A-Za-z0-9_-]*");
            default = null;
            description = "SSH account on Link already authorized to connect to /run/commutecompass/today.sock.";
          };
          port = lib.mkOption {
            type = lib.types.ints.between 1 65535;
            default = 22;
            description = "SSH port on Link; this does not open or create a TCP listener.";
          };
          identityFile = lib.mkOption {
            type = lib.types.nullOr sshFile;
            default = null;
            description = "Absolute runtime path to a pre-authorized SSH identity usable without a prompt; not copied into the store.";
          };
          knownHostsFile = lib.mkOption {
            type = lib.types.nullOr sshFile;
            default = null;
            description = "Absolute runtime path to a known_hosts file with Link's preverified host key under hostAlias.";
          };
        };
        firefoxNativeMessaging.enable = lib.mkEnableOption ''
          the read-only Firefox native host for the Commonplace Today extension.
          This does not install the extension or change browser settings.
        '';
        firefox.bookmarks = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf bookmarkType);
          default =
            let
              file = "${inputs.secrets}/commonplace/firefox-bookmarks.json";
            in
            if cfg.firefoxNativeMessaging.enable && builtins.pathExists file then
              builtins.fromJSON (builtins.readFile file)
            else
              null;
          defaultText = lib.literalExpression "the private bookmark list when available, otherwise null";
          description = ''
            Ordered non-secret bookmarks served to the Commonplace Today extension by the
            native host (only where firefoxNativeMessaging is enabled). null keeps the
            extension's bundled fallback; [] intentionally shows no bookmarks.
            At most 64 entries and 64 KiB of UTF-8 JSON.
          '';
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          home.packages = [ cfg.package ];
        })
        (lib.mkIf cfg.firefoxNativeMessaging.enable {
          assertions = lib.optionals (bookmarks != null) [
            {
              assertion = builtins.length bookmarks <= 64;
              message = "programs.today.firefox.bookmarks allows at most 64 entries.";
            }
            {
              assertion = builtins.stringLength bookmarksJSON <= 65536;
              message = "programs.today.firefox.bookmarks must serialize to at most 64 KiB of JSON.";
            }
          ];
          home.file."${nativeHostDirectory}/${nativeHost}.json".text = builtins.toJSON {
            name = nativeHost;
            description = "Read the private local Today cache";
            path = toString nativeHostCommand;
            type = "stdio";
            allowed_extensions = [ "commonplace-today@finnrut.is" ];
          };
        })
        (lib.mkIf cfg.refresh.enable {
          assertions = [
            {
              assertion = hostPlatform.isLinux;
              message = "programs.today.refresh.enable requires a Linux systemd user manager.";
            }
            {
              assertion = producerHasToday;
              message = ''
                programs.today.refresh.enable requires a CommuteCompass input with the Today v1 Unix-socket producer.
                Keep refresh disabled against the current old pin, or use a validated producer via a local Tack override.
                Enable the producer and authorize this user separately before rollout.
              '';
            }
          ];
        })
        (lib.mkIf (cfg.refresh.enable && hostPlatform.isLinux && producerHasToday) {
          systemd.user.services.commutecompass-today-refresh = {
            Unit.Description = "Refresh the private CommuteCompass Today snapshot";
            Service = {
              Type = "oneshot";
              ExecStart = toString refreshCommand;
              TimeoutStartSec = "5s";
              NoNewPrivileges = true;
              RestrictAddressFamilies = [ "AF_UNIX" ];
              UMask = "0077";
            };
          };
          systemd.user.timers.commutecompass-today-refresh = {
            Unit.Description = "Refresh CommuteCompass Today on login and every minute";
            Timer = {
              OnStartupSec = "1s";
              OnUnitActiveSec = "60s";
              AccuracySec = "1s";
            };
            Install.WantedBy = [ "timers.target" ];
          };
        })
        (lib.mkIf forward.enable {
          assertions = [
            {
              assertion = hostPlatform.isDarwin;
              message = "programs.today.darwinForward.enable requires macOS launchd.";
            }
            {
              assertion = producerHasToday;
              message = ''
                programs.today.darwinForward.enable requires a CommuteCompass input with the Today v1 producer.
                Keep it disabled against the old pin, or use a validated producer via a local Tack override.
              '';
            }
            {
              assertion = forwardConfigured;
              message = "Set programs.today.darwinForward.{hostAlias,hostName,user,identityFile,knownHostsFile} before enabling the forward.";
            }
          ];
        })
        (lib.mkIf (forward.enable && hostPlatform.isDarwin && forwardConfigured && producerHasToday) {
          launchd.agents.commutecompass-today-forward = {
            enable = true;
            config = {
              LimitLoadToSessionType = "Aqua";
              RunAtLoad = true;
              KeepAlive = true;
              ThrottleInterval = 15;
              EnvironmentVariables.XDG_CACHE_HOME = config.xdg.cacheHome;
              ProgramArguments = [
                (lib.getExe pkgs.python3)
                "-ISB"
                "${../../pkgs/today/darwin-forward.py}"
                (lib.getExe' pkgs.openssh "ssh")
                (lib.getExe cfg.package)
                forward.hostAlias
                forward.hostName
                forward.user
                (toString forward.port)
                forward.identityFile
                forward.knownHostsFile
              ];
            };
          };
        })
      ];
    };
}
