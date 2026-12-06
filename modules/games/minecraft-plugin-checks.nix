{ config, lib, ... }:
let
  host = config.flake.nixosConfigurations.link;
  # Fixture variants re-evaluate Link once each; its Home Manager users are
  # unrelated to game servers and otherwise double every evaluation.
  fixtureHost = host.extendModules {
    modules = [ { home-manager.users = lib.mkForce { }; } ];
  };
  base = host.config.infra.games.servers;
  evaluateHost =
    secrets: guild: channel: enabled: overrides: telemetry:
    (fixtureHost.extendModules {
      modules = [
        {
          infra.games.secretFiles = lib.mkForce secrets;
          infra.games.observability.inventory = lib.mkIf (!telemetry) (lib.mkForce { });
          infra.games.servers = lib.mkForce (
            base
            // {
              survival = base.survival // {
                minecraft = base.survival.minecraft // {
                  # A former manual/staff entry must not become a Discord bypass.
                  whitelist = base.survival.minecraft.whitelist // {
                    FixtureStaff = "11111111-1111-4111-8111-111111111111";
                  };
                  discord =
                    base.survival.minecraft.discord
                    // {
                      enable = enabled;
                      guildId = guild;
                      channelId = channel;
                    }
                    // overrides;
                };
              };
            }
          );
        }
      ];
    });
  discordAssertions =
    evaluated:
    lib.concatMap (definition: definition.value) (
      lib.filter (
        definition: lib.hasInfix "/modules/games/minecraft-discord.nix" definition.file
      ) evaluated.options.assertions.definitionsWithLocations
    );
  evaluate =
    secrets: guild: channel: enabled: overrides: telemetry:
    (evaluateHost secrets guild channel enabled overrides telemetry).config;
  fixtures =
    map
      (
        case:
        let
          evaluated = evaluateHost (lib.optionalAttrs case.token {
            "games/minecraft/discordsrv-token" =
              if case.missingTokenFile or false then ./tests/absent-discord-token.age else ./tests/fixture.age;
          }) case.guild case.channel case.enable (case.overrides or { }) (case.telemetry or true);
          configured =
            if case ? ownerUuid then
              evaluated.extendModules {
                modules = [ { infra.games.minecraftAdminUuid = lib.mkForce case.ownerUuid; } ];
              }
            else
              evaluated;
          cfg = configured.config;
          plugins = cfg.infra.games.minecraftPlugins.backends.survival;
          runtime = cfg.infra.games.runtime.survival;
        in
        {
          expected =
            case.token
            && !(case.missingTokenFile or false)
            && case.guild != ""
            && case.channel != ""
            && case.enable;
          notifierExpected =
            case.token
            && !(case.missingTokenFile or false)
            && case.guild != ""
            && case.channel != ""
            && case.enable
            && (case.telemetry or true);
          ownerExpected = !(case ? ownerUuid);
          ownerUuid = cfg.infra.games.minecraftAdminUuid;
          # Only the Discord module's own assertions: forcing every host
          # assertion re-evaluates most of Link once per fixture.
          ownerAssertion = lib.all (
            a:
            a.assertion
            ||
              a.message
              != "mandatory Discord linking requires exactly one whitelist entry matching Finn's declared Minecraft UUID"
          ) (discordAssertions configured);
          accessEnabled = plugins.discordAccessEnabled;
          configuredWhitelist = cfg.infra.games.servers.survival.minecraft.whitelist;
          whitelist = cfg.services.minecraft-servers.servers.survival.files."whitelist.json";
          properties = runtime.configTemplates."/srv/games/minecraft/survival/server.properties".source;
          preJoinSources = [
            runtime.configTemplates."/srv/games/minecraft/survival/server.properties".source
            cfg.services.minecraft-servers.servers.velocity.files."velocity.toml"
            cfg.infra.games.minecraftPlugins.proxy.templates."/srv/games/minecraft/velocity/plugins/minimotd-velocity/main.conf".source
          ]
          ++
            lib.optional runtime.wakeOnJoin
              runtime.configTemplates."/srv/games/minecraft/survival/lazymc.toml".source;
          homepageTiles = (import ../../lib/games-homepage.nix { inherit lib; }).tiles {
            survival = cfg.infra.games.servers.survival;
          } "https://games.nyc.finnrut.is";
          floodgateConfiguration =
            cfg.infra.games.proxy.configTemplates."/srv/games/minecraft/velocity/plugins/floodgate/config.yml".source;
          hostname = lib.head cfg.infra.games.servers.survival.hostnames;
          installed = plugins.jars ? discordsrv;
          vaultInstalled = plugins.jars ? vault;
          vaultConfiguration =
            plugins.templates."/srv/games/minecraft/survival/plugins/Vault/config.yml".source or null;
          tokenCopy = plugins.templates."/srv/games/minecraft/survival/plugins/DiscordSRV/.token" or null;
          preStart = cfg.systemd.services.minecraft-server-survival.serviceConfig.ExecStartPre;
          declaredSecret = cfg.age.secrets."games/minecraft/discordsrv-token".mode or null;
          baseAvailable = runtime.available;
          statePaths = runtime.worldPaths;
          discord = cfg.infra.games.servers.survival.minecraft.discord;
          linkingDefaults = {
            inherit (base.terraria.minecraft.discord) linkChannelId linkedRoleName;
          };
          notifier =
            if cfg.systemd.services ? minecraft-discord-survival then
              {
                service = cfg.systemd.services.minecraft-discord-survival.serviceConfig;
                timer = cfg.systemd.timers.minecraft-discord-survival.timerConfig;
              }
            else
              null;
          configuration =
            plugins.templates."/srv/games/minecraft/survival/plugins/DiscordSRV/config.yml".source or null;
          messages =
            plugins.templates."/srv/games/minecraft/survival/plugins/DiscordSRV/messages.yml".source or null;
          synchronization =
            plugins.templates."/srv/games/minecraft/survival/plugins/DiscordSRV/synchronization.yml".source
              or null;
          linking =
            plugins.templates."/srv/games/minecraft/survival/plugins/DiscordSRV/linking.yml".source or null;
        }
      )
      [
        {
          token = false;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
        }
        {
          token = true;
          missingTokenFile = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
        }
        {
          token = true;
          guild = "";
          channel = "";
          enable = true;
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "";
          enable = true;
        }
        {
          token = true;
          guild = "";
          channel = "234567890123456789";
          enable = true;
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = false;
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.requireLinkedAccount = false;
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.linkChannelId = "";
          overrides.linkedRoleName = "";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.linkChannelId = "678901234567890123";
          overrides.linkedRoleName = "fixture-linked";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.linkedRoleName = "789012345678901234";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          ownerUuid = null;
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.inviteUrl = "";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.inviteUrl = "https://discord.gg/mandatoryFixture";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.roles = {
            builder = "";
            mod = "";
            admin = "";
          };
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.roles = {
            builder = "567890123456789012";
            mod = "";
            admin = "";
          };
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.roles = {
            builder = "";
            mod = "345678901234567890";
            admin = "";
          };
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.roles = {
            builder = "";
            mod = "";
            admin = "456789012345678901";
          };
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.eventsChannelId = "";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          overrides.consoleChannelId = "";
        }
        {
          token = true;
          guild = "123456789012345678";
          channel = "234567890123456789";
          enable = true;
          telemetry = false;
        }
      ];
  cfg = host.config;
  # Disposable LuckPerms JSON storage avoids a database service. Its extra
  # loader is test-only; production keeps the existing PostgreSQL closure.
  additionsLuckPermsLibraries =
    pkgs:
    let
      base = cfg.infra.games.artifacts.games-luckperms-libraries;
      gson = pkgs.fetchurl {
        name = "configurate-gson-3.7.3.jar";
        url = "https://repo.maven.apache.org/maven2/org/spongepowered/configurate-gson/3.7.3/configurate-gson-3.7.3.jar";
        sha256 = "40cf9b1ab82bcdfc13f67bc8bd31ed4764d4129ba7f91c255c83bf6bd054d0c7";
      };
    in
    pkgs.runCommand "minecraft-additions-luckperms-libraries" { } ''
      mkdir -p "$out"
      cp -rs ${base}/. "$out/"
      ln -s ${gson} "$out/configurate-gson-3.7.3.jar"
      ${pkgs.jdk25_headless}/bin/java -cp ${base}/asm-9.8.jar:${base}/asm-commons-9.8.jar:${base}/jar-relocator-1.7.jar \
        ${./LuckPermsRelocate.java} ${gson} "$out/configurate-gson-3.7.3-remapped.jar" \
        ninja.leaping.configurate me.lucko.luckperms.lib.configurate
    '';
  buildingNames = [
    "FastAsyncWorldEdit"
    "FastAsyncVoxelSniper"
    "WorldEditSelectionVisualizer"
  ];
  buildingFixture = {
    plugins = lib.mapAttrs (_: toString) (
      lib.getAttrs [
        "fawe"
        "voxelsniper"
        "worldedit-visualizer"
      ] cfg.infra.games.minecraftPlugins.backends.survival.jars
    );
    templates = lib.filterAttrs (
      path: _: lib.any (name: lib.hasInfix "/plugins/${name}/" path) buildingNames
    ) cfg.infra.games.minecraftPlugins.backends.survival.templates;
    statePaths = cfg.infra.games.runtime.survival.worldPaths;
    inventory = cfg.infra.games.runtime.survival.pluginInventory;
    symlinks = lib.mapAttrs (_: toString) (
      lib.filterAttrs (
        path: _:
        lib.elem path [
          "plugins/fawe.jar"
          "plugins/voxelsniper.jar"
          "plugins/worldedit-visualizer.jar"
        ]
      ) cfg.services.minecraft-servers.servers.survival.symlinks
    );
    proxyInventory = cfg.infra.games.minecraftPlugins.proxy.inventory;
    withoutBackends =
      (fixtureHost.extendModules {
        modules = [ { infra.games.servers = lib.mkForce { }; } ];
      }).config.infra.games.minecraftPlugins.backends;
  };
  vhost = cfg.services.nginx.virtualHosts.minecraft-map-origin;
  permissions = evaluate {
    "games/minecraft/luckperms-db-password" = ./tests/fixture.age;
  } "" "" true { } true;
  permissionsFixture = {
    proxyInstalled = permissions.infra.games.minecraftPlugins.proxy.jars ? luckperms;
    backendInstalled = permissions.infra.games.minecraftPlugins.backends.survival.jars ? luckperms;
    baseAvailable = permissions.infra.games.runtime.survival.available;
    databases = permissions.services.postgresql.ensureDatabases;
    role = lib.findFirst (
      user: user.name == "luckperms"
    ) null permissions.services.postgresql.ensureUsers;
    authentication = permissions.services.postgresql.authentication;
    secret = lib.getAttrs [
      "owner"
      "group"
      "mode"
    ] permissions.age.secrets."games/minecraft/luckperms-db-password";
    provision =
      lib.getAttrs [
        "User"
        "LoadCredential"
      ] permissions.systemd.services.luckperms-provision.serviceConfig
      // lib.getAttrs [
        "after"
        "requires"
      ] permissions.systemd.services.luckperms-provision;
    backendTemplates = lib.filterAttrs (
      path: _: lib.hasInfix "/plugins/LuckPerms/" path
    ) permissions.infra.games.minecraftPlugins.backends.survival.templates;
    proxyTemplates = permissions.infra.games.minecraftPlugins.proxy.templates;
  };
  polishFixture = c: {
    backends = c.infra.games.minecraftPlugins.backends;
    rankPack = c.infra.games.artifacts.games-rank-icons or null;
    rankPackUrl = c.infra.games.minecraftRankPackUrl;
    ranks = c.infra.games.minecraftRanks;
    proxyJars = lib.attrNames c.infra.games.minecraftPlugins.proxy.jars;
    proxySymlinks = c.services.minecraft-servers.servers.velocity.symlinks or { };
    servers = lib.mapAttrs (id: s: {
      inherit (c.infra.games.runtime.${id}) available worldPaths;
      configTemplates = c.infra.games.runtime.${id}.configTemplates;
      inherit (s.minecraft) maxPlayers;
      inherit (s.minecraft.discord) inviteUrl;
      inherit (c.infra.games.runtime.${id}) mapUrl discordInviteUrl;
      environment = c.systemd.services."minecraft-server-${id}".environment;
      symlinks = c.services.minecraft-servers.servers.${id}.symlinks;
    }) (lib.filterAttrs (_: s: s.game == "minecraft-paper") c.infra.games.servers);
  };
  polishFixtures = {
    missingSecrets = polishFixture (evaluate { } "" "" false { } true);
    withLuckPerms = polishFixture permissions;
    withoutInvite = polishFixture (
      evaluate { "games/minecraft/luckperms-db-password" = ./tests/fixture.age; } "" "" true {
        inviteUrl = "";
      } true
    );
    alternateInvite =
      polishFixture
        (fixtureHost.extendModules {
          modules = [
            {
              infra.games.secretFiles = lib.mkForce {
                "games/minecraft/luckperms-db-password" = ./tests/fixture.age;
              };
              infra.games.servers = lib.mkForce (
                base
                // {
                  survival = base.survival // {
                    minecraft = base.survival.minecraft // {
                      maxPlayers = 42;
                      discord = base.survival.minecraft.discord // {
                        inviteUrl = "https://discord.gg/tabFixture";
                      };
                    };
                  };
                }
              );
            }
          ];
        }).config;
    withoutAdmin =
      polishFixture
        (fixtureHost.extendModules {
          modules = [
            {
              infra.games.secretFiles = lib.mkForce {
                "games/minecraft/luckperms-db-password" = ./tests/fixture.age;
              };
              infra.games.minecraftAdminUuid = lib.mkForce null;
            }
          ];
        }).config;
    withDiscord = polishFixture (
      evaluate {
        "games/minecraft/luckperms-db-password" = ./tests/fixture.age;
        "games/minecraft/discordsrv-token" = ./tests/fixture.age;
      } "123456789012345678" "234567890123456789" true { } true
    );
    additionalBackend =
      polishFixture
        (fixtureHost.extendModules {
          modules = [
            {
              infra.games.secretFiles = lib.mkForce {
                "games/minecraft/luckperms-db-password" = ./tests/fixture.age;
              };
              infra.games.servers = lib.mkForce (
                base
                // {
                  testing = base.survival // {
                    minecraft = base.survival.minecraft // {
                      serverPort = 25575;
                      proxyPort = 25576;
                      rconPort = 25577;
                    };
                  };
                }
              );
            }
          ];
        }).config;
    noPaper =
      polishFixture
        (fixtureHost.extendModules {
          modules = [
            {
              infra.games.servers = lib.mkForce (lib.filterAttrs (_: s: s.game != "minecraft-paper") base);
            }
          ];
        }).config;
  };
in
{
  perSystem = { pkgs, ... }: {
    checks.games-minecraft-resource-pack =
      let
        packPath = lib.removePrefix "https://map.finnrut.is" cfg.infra.games.minecraftRankPackUrl;
        location = vhost.locations."= ${packPath}";
      in
      pkgs.runCommand "games-minecraft-resource-pack-check"
        {
          nativeBuildInputs = [
            pkgs.python3
            pkgs.nginx
          ];
        }
        ''
          python3 ${./tests/minecraft_resource_pack_test.py} \
            ${pkgs.writeText "minecraft-rank-fixtures.json" (builtins.toJSON polishFixtures)} \
            ${./minecraft-resource-pack.py} ${cfg.infra.games.artifacts.games-minecraft-client} ${./assets/discord.png} \
            ${pkgs.writeText "minecraft-rank-nginx.conf" ''
              pid @ROOT@/nginx.pid;
              error_log stderr;
              events {}
              http {
                access_log off;
                client_body_temp_path @ROOT@/body;
                server {
                  listen 127.0.0.1:@PORT@;
                  root @ROOT@/empty-map;
                  ${vhost.extraConfig}
                  location = ${packPath} {
                    alias ${location.alias};
                    ${location.extraConfig}
                  }
                  location / { try_files ${vhost.locations."/".tryFiles}; }
                }
              }
            ''}
          touch "$out"
        '';
    checks.games-minecraft-discord =
      pkgs.runCommand "games-minecraft-discord-check"
        {
          nativeBuildInputs = [
            (pkgs.python3.withPackages (ps: [
              ps.pyyaml
              ps.prometheus-client
            ]))
          ];
        }
        ''
          python3 ${./tests/minecraft_discord_test.py} \
            ${pkgs.writeText "minecraft-discord-fixtures.json" (builtins.toJSON fixtures)} \
            ${cfg.infra.games.artifacts.games-discordsrv}
          PYTHONPATH=${pkgs.writeTextDir "minecraft_status.py" (builtins.readFile ./minecraft_status.py)} \
            python3 ${./tests/minecraft_discord_status_test.py} ${./minecraft-discord-status.py} \
            ${./tests/metrics_exposition.py} ${./metrics.py} ${./log-patterns.json}
          python3 ${./tests/minecraft_discord_token_test.py} ${./minecraft-discord-token.py}
          touch "$out"
        '';
    checks.games-minecraft-plugins =
      let
        paper = cfg.infra.games.artifacts.games-paper-survival;
      in
      pkgs.runCommand "games-minecraft-plugins-check"
        {
          nativeBuildInputs = [
            (pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
            pkgs.nginx
            pkgs.gzip
            pkgs.jdk25_headless
          ];
        }
        ''
          python3 ${./tests/minecraft_additions_test.py} \
            ${
              pkgs.writeText "minecraft-additions-fixture.json" (
                builtins.toJSON {
                  fixtures = polishFixtures;
                  bootstrap =
                    permissions.infra.games.minecraftPlugins.backends.survival.templates."/srv/games/minecraft/survival/plugins/LuckPerms/bootstrap.json.gz".source;
                  artifacts = lib.mapAttrs (_: toString) (
                    lib.getAttrs [
                      "games-doubledoors"
                      "games-axiom"
                      "games-crazyenchantments"
                      "games-treefeller"
                      "games-luckperms-paper"
                      "games-luckperms-libraries"
                      "games-fawe"
                      "games-veinminer"
                      "games-veinminer-libraries"
                      "games-vault"
                      "games-velocity"
                    ] cfg.infra.games.artifacts
                    // {
                      games-luckperms-libraries = additionsLuckPermsLibraries pkgs;
                    }
                  );
                  paper = "${paper}/lib/minecraft/server.jar";
                  paperVersion = paper.version;
                  vanilla = pkgs.fetchurl {
                    name = "minecraft-server-26.3.jar";
                    url = "https://piston-data.mojang.com/v1/objects/33680f5f2ac32864d6d7cf5e56a705fdb3e05f4c/server.jar";
                    sha256 = "d052f14d7a173734fba553711e5b570162e2f2a313267ee31a21b975a679be64";
                  };
                }
              )
            } ${./tests/MinecraftAdditionsProbe.java}
          python3 ${./tests/minecraft_discord_token_test.py} ${./minecraft-discord-token.py}
          python3 ${./tests/minecraft_discord_test.py} \
            ${pkgs.writeText "minecraft-discord-fixtures.json" (builtins.toJSON fixtures)} \
            ${cfg.infra.games.artifacts.games-discordsrv}
          python3 ${./tests/minecraft_polish_test.py} \
            ${pkgs.writeText "minecraft-polish-fixtures.json" (builtins.toJSON polishFixtures)} \
            ${
              pkgs.writeText "minecraft-polish-artifacts.json" (
                builtins.toJSON {
                  openinv = cfg.infra.games.artifacts.games-openinv;
                  tab = cfg.infra.games.artifacts.games-tab;
                  placeholderapi = cfg.infra.games.artifacts.games-placeholderapi;
                  openinvCache = cfg.infra.games.artifacts.games-openinv-libraries;
                  carbon = cfg.infra.games.artifacts.games-carbon;
                  carbonCache = cfg.infra.games.artifacts.games-carbon-libraries;
                  miniplaceholders = cfg.infra.games.artifacts.games-miniplaceholders;
                  luckpermsExpansion = cfg.infra.games.artifacts.games-miniplaceholders-luckperms;
                  geyser = cfg.infra.games.artifacts.games-geyser;
                  flectonepulse = cfg.infra.games.artifacts.games-flectonepulse;
                  flectonepulseCache = cfg.infra.games.artifacts.games-flectonepulse-libraries;
                  minecraftClient = cfg.infra.games.artifacts.games-minecraft-client;
                  paper = cfg.infra.games.artifacts.games-paper-survival;
                  luckperms = cfg.infra.games.artifacts.games-luckperms-paper;
                  discordsrv = cfg.infra.games.artifacts.games-discordsrv;
                  # Bukkit Plugin exposes Log4j Logger; Minecraft supplies this
                  # outside Paper's embedded plugin-test library bundle.
                  log4jApi = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/org/apache/logging/log4j/log4j-api/2.26.0/log4j-api-2.26.0.jar";
                    sha256 = "820de7bbaf430eaf2e3e5ccb92f23e2085797c5ac4d4f7fc6c8b660fbefa1dbc";
                  };
                  log4jCore = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/org/apache/logging/log4j/log4j-core/2.26.0/log4j-core-2.26.0.jar";
                    sha256 = "406bb3132c47a5d322e5c571feb0787ca84496469f346eb51f1ef2ee45499902";
                  };
                }
              )
            } ${./tests}
          python3 ${./tests/minecraft_plugins_test.py} \
            ${pkgs.writeText "minecraft-plugin-fixtures.json" (builtins.toJSON fixtures)} \
            ${pkgs.writeText "minecraft-static-nginx.conf" ''
              pid @ROOT@/nginx.pid;
              error_log stderr;
              events {}
              http {
                access_log off;
                client_body_temp_path @ROOT@/body;
                server {
                  listen 127.0.0.1:@PORT@;
                  root @ROOT@/web;
                  ${vhost.extraConfig}
                  location / { try_files ${vhost.locations."/".tryFiles}; }
                  location ~ /\. { deny all; }
                }
              }
            ''} \
            ${cfg.infra.games.artifacts.games-bluemap-offline} \
            ${cfg.infra.games.artifacts.games-luckperms-libraries} \
            ${pkgs.writeText "minecraft-permissions-fixture.json" (builtins.toJSON permissionsFixture)} \
            ${cfg.infra.games.artifacts.games-discordsrv} \
            ${pkgs.writeText "minecraft-building-fixture.json" (builtins.toJSON buildingFixture)} \
            ${
              pkgs.writeText "minecraft-map-fixture.json" (
                builtins.toJSON {
                  fixtures = polishFixtures;
                  floodgate = cfg.infra.games.artifacts.games-bluemap-floodgate;
                  offline = cfg.infra.games.artifacts.games-bluemap-offline-markers;
                  paper = cfg.infra.games.artifacts.games-paper-survival;
                  # Supplied by Minecraft rather than Paper's bootstrap bundle.
                  gson = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/com/google/code/gson/gson/2.14.0/gson-2.14.0.jar";
                    sha256 = "2cbd119bf1961c28788310963dc80ba65f58cdeec1dd139c8bdb1240faa2c36f";
                  };
                  guava = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/com/google/guava/guava/33.6.0-jre/guava-33.6.0-jre.jar";
                    sha256 = "dc573e1fca4fd5454f4a5fd3d7da2df03002876a4175bafc14a95980dd7713b3";
                  };
                  fastutil = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/it/unimi/dsi/fastutil/8.5.18/fastutil-8.5.18.jar";
                    sha256 = "9094ae67d01d0ad246f886f11ad557fc2e79c72cbf3feed83e1512a8ae90a74a";
                  };
                  examinationApi = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/net/kyori/examination-api/1.3.0/examination-api-1.3.0.jar";
                    sha256 = "c9237ffecb05428f6eff86216246ac70ce0b47b04c08ea7ca35020fde57f8492";
                  };
                  examinationString = pkgs.fetchurl {
                    url = "https://repo.maven.apache.org/maven2/net/kyori/examination-string/1.3.0/examination-string-1.3.0.jar";
                    sha256 = "7d01fc25a4bb3af0e1662685455f4541fbf4626216ea5846e455c1491e156b8c";
                  };
                }
              )
            } ${./tests}
          touch "$out"
        '';
  };
}
