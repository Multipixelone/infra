{
  inputs,
  lib,
  withSystem,
  ...
}:
let
  supportsXtractor = system: system == "x86_64-linux";
  beetsPackage =
    system:
    let
      package = inputs.beets-plugins.packages.${system}.default;
    in
    if supportsXtractor system then
      package
    else
      package.override (args: {
        pluginOverrides = args.pluginOverrides // {
          xtractor.enable = false;
        };
      });
in
{
  perSystem =
    { system, pkgs, ... }:
    lib.optionalAttrs (lib.hasSuffix "-linux" system) {
      packages.beets-plugins = beetsPackage system;
      checks.beets-xtractor-backfill =
        pkgs.runCommand "beets-xtractor-backfill-check"
          {
            nativeBuildInputs = [
              pkgs.python3
              pkgs.bash
              pkgs.coreutils
              pkgs.findutils
              pkgs.jq
              pkgs.util-linux
            ];
          }
          ''
            export PYTHONDONTWRITEBYTECODE=1
            export TZDIR=${pkgs.tzdata}/share/zoneinfo
              python3 ${./tests/beets_xtractor_backfill_test.py} ${./beets.nix}
              touch "$out"
          '';
    };
  tack.inputs = {
    beets-plugins = {
      url = "github:Multipixelone/beets-plugins";
      group = "music-workflow";
      # inputs.beets-src.follows = "beets-src";
    };
    playlist-download = {
      url = "github:Multipixelone/playlist-downloader";
      group = "music-workflow";
    };

    rb-scrobbler = {
      url = "github:Multipixelone/rb-scrobbler/nix-build";
      group = "music-workflow";
      follows.nixpkgs = "nixpkgs";
    };
    euphony = {
      url = "github:Multipixelone/euphony/nix-build";
      group = "music-workflow";
      follows.nixpkgs = "nixpkgs";
    };
    # beets-src = {
    #   url = "github:beetbox/beets";
    #   flake = false;
    # };
  };
  # Library-backed Beets is Link-only: the library database and its consumers
  # (Listen, OpenClaw, nightly backfills, iPod transcodes) must have exactly
  # one copy. modules/link/imports.nix imports this into Link's owner HM user.
  flake.modules.homeManager.beets =
    hmArgs@{
      pkgs,
      hosts,
      osConfig ? { },
      ...
    }:
    let
      media-drive = "/volume1/Media";
      download-dir = "${media-drive}/ImportMusic/slskd";
      # Staging dir where Explo drops discovery tracks; imported as singletons.
      explo-import-dir = "${media-drive}/ImportMusic/Explo";
      music-dir = "${media-drive}/Music";
      transcoded-music = "${media-drive}/TranscodedMusic";
      beets-dir = "${hmArgs.config.xdg.configHome}/beets";
      beets-library = "${beets-dir}/library.db";
      beets-config = "${beets-dir}/config.yaml";
      beets-lock = "${beets-dir}/.import.lock";
      xtractor-enabled = supportsXtractor pkgs.stdenv.hostPlatform.system;
      backfill-workers = osConfig.services.beets.xtractorBackfill.workers or 8;
      cpuThreads = osConfig.link.cpu.threads or null;
      mediaWorkers = if cpuThreads == null then 6 else lib.max 1 (builtins.div cpuThreads 4);
      transcodeThreads = if cpuThreads == null then 3 else lib.max 1 (builtins.div cpuThreads 8);
      importWorkers = if cpuThreads == null then 2 else lib.max 1 (builtins.div cpuThreads 8 + 1);
      xtractor-output = "${beets-dir}/xtractor";
      xtractor-state = pkgs.writeShellApplication {
        name = "beets-xtractor-state";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          install -d -m 0700 -- ${lib.escapeShellArg xtractor-output}
        '';
      };
      detect-file = "${download-dir}/download-finished";
      ffmpeg = lib.getExe pkgs.ffmpeg-full;
      convert-mpc = withSystem pkgs.stdenv.hostPlatform.system (
        psArgs: psArgs.config.packages.convert-mpc
      );
      # use my custom build of beets with included plugins
      beets-plugins = beetsPackage pkgs.stdenv.hostPlatform.system;
      beets-interactive = pkgs.writeShellApplication {
        name = "beet";
        runtimeInputs = [ pkgs.util-linux ];
        text = ''
          harmony_env=${lib.escapeShellArg hmArgs.config.age.secrets."beets-harmony".path}
          if [ -r "$harmony_env" ]; then
            set -a
            # shellcheck disable=SC1090
            . "$harmony_env"
            set +a
          fi
          # Serialize manual imports/backfills with the automated importers.
          exec {lock_fd}>${lib.escapeShellArg beets-lock}
          flock --exclusive "$lock_fd"
          exec ${lib.getExe beets-plugins} "$@"
        '';
      };
      beets-lastimport = pkgs.writeShellApplication {
        name = "beets-lastimport";
        runtimeInputs = [ pkgs.util-linux ];
        text = ''
          exec {lock_fd}>${lib.escapeShellArg beets-lock}
          flock --exclusive --timeout 300 --conflict-exit-code 75 "$lock_fd"
          # Pinned lastimport only calls Item.store(), never Item.write(). Load
          # it alone so database_change hooks cannot write tags or call Plex.
          exec ${lib.getExe beets-plugins} -c ${lib.escapeShellArg beets-config} -p lastimport lastimport
        '';
      };
      # The CLI overlay is applied after config.yaml and its includes. Loading
      # only xtractor also excludes database_change hooks that could write tags.
      backfill-count-config = pkgs.writeText "beets-xtractor-backfill-count.json" (
        builtins.toJSON {
          xtractor = {
            write = false;
            force = false;
          };
        }
      );
      backfill-run = pkgs.writeShellApplication {
        name = "beets-xtractor-backfill-run";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.jq
          pkgs.util-linux
        ];
        text = ''
          export BEETSDIR=${lib.escapeShellArg beets-dir}
          beet=${lib.escapeShellArg (lib.getExe beets-plugins)}
          output_root=${lib.escapeShellArg xtractor-output}

          # Pinned xtractor reports its count through the logger (stderr).
          if count_output=$("$beet" -c ${backfill-count-config} -p xtractor xt --count-only 2>&1); then
            count=""
            while IFS= read -r line; do
              if [[ "$line" =~ ^(xtractor:\ )?Number\ of\ items\ to\ be\ processed:\ ([0-9]+)$ ]]; then
                if [[ -n "$count" ]]; then
                  echo "Ambiguous xtractor count" >&2
                  exit 1
                fi
                count="''${BASH_REMATCH[2]}"
              fi
            done <<< "$count_output"
            if [[ -z "$count" ]]; then
              printf 'Unrecognized xtractor count: %s\n' "$count_output" >&2
              exit 1
            fi
          else
            status=$?
            printf '%s\n' "$count_output" >&2
            exit "$status"
          fi
          if [[ "$count" == 0 ]]; then
            echo "Xtractor backfill complete; nothing to do"
            exit 0
          fi

          exec {lock_fd}>"$BEETSDIR/.import.lock"
          if flock --exclusive --timeout 300 --conflict-exit-code 75 "$lock_fd"; then
            :
          else
            status=$?
            if [[ "$status" == 75 ]]; then
              echo "Beets import lock busy; skipping this backfill"
              exit 0
            fi
            exit "$status"
          fi

          # Never reuse cached JSON: stock xtractor trusts an existing file,
          # even if termination left it incomplete. Only reclaim our own dirs.
          install -d -m 0700 -- "$output_root"
          find "$output_root" -mindepth 1 -maxdepth 1 -type d -name 'backfill-*' \
            -exec rm -rf -- {} +
          run_dir=$(mktemp -d "$output_root/backfill-XXXXXXXX")
          trap 'rm -rf -- "$run_dir"' EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          jq -n --arg output "$run_dir" \
            '{xtractor: {write: false, force: false, output_path: $output}}' > "$run_dir/config.json"
          # The shell retains the lock until beet exits and cleanup finishes.
          # -t bounds Essentia subprocess concurrency, not just Python threads.
          export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1
          export NUMEXPR_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1
          "$beet" -c "$run_dir/config.json" -p xtractor xt -t ${toString backfill-workers}
        '';
      };
      beets-xtractor-backfill = pkgs.writeShellApplication {
        name = "beets-xtractor-backfill";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          mode="''${1:-nightly}"
          # Reserve the last minute of the eight-hour budget for escalation.
          remaining=$((8 * 3600 - 60))
          case "$mode" in
            nightly)
              now=$(date +%s)
              start=$(date --date='today 01:00:00' +%s)
              stop=$(date --date='today 08:59:00' +%s)
              if (( now < start || now >= stop )); then
                echo "Outside the nightly xtractor backfill window; skipping"
                exit 0
              fi
              wall_remaining=$((stop - now))
              if (( wall_remaining < remaining )); then
                remaining=$wall_remaining
              fi
              ;;
            now) ;;
            *) echo "Unknown backfill mode: $mode" >&2; exit 2 ;;
          esac
          # Bound everything, including count-only and lock acquisition.
          exec timeout --signal=TERM --kill-after=60s "''${remaining}s" ${lib.getExe backfill-run}
        '';
      };
      beets-import = pkgs.writeShellApplication {
        name = "beets-import";
        runtimeInputs = [
          beets-plugins
          pkgs.coreutils
          pkgs.findutils
          pkgs.util-linux
        ];
        text = ''
          exec {lock_fd}>${beets-lock}
          flock --exclusive "$lock_fd"
          imports_file=$(mktemp)
          trap 'rm -f "$imports_file"' EXIT
          if ! find ${download-dir} -mindepth 1 -maxdepth 1 ! -name openclaw ! -name download-finished -print0 > "$imports_file"; then
            exit 1
          fi
          mapfile -d "" -t imports < "$imports_file"
          if (( ''${#imports[@]} )); then
            beet -c ${beets-config} import -q "''${imports[@]}"
          fi
          rm -f ${detect-file}
        '';
      };
      # Explo downloads loose recommendation tracks (not albums), so import them
      # as singletons (-s). beets autotags via the MBIDs Explo embeds and moves
      # them into the library (move = true), where Plex indexes them. Guarded so
      # beets isn't invoked on an empty staging dir.
      explo-beets-import = pkgs.writeShellApplication {
        name = "explo-beets-import";
        runtimeInputs = [
          beets-plugins
          pkgs.findutils
          pkgs.util-linux
        ];
        text = ''
          exec {lock_fd}>${beets-lock}
          flock --exclusive "$lock_fd"
          if [ -n "$(find ${explo-import-dir} -type f -print -quit 2>/dev/null)" ]; then
            beet -c ${beets-config} import -q -s --set import_source=Explo ${explo-import-dir}
          fi
        '';
      };
      hr = "${lib.getExe pkgs.hr} ━";
      # MD5 adder taken from https://github.com/search?q=repo%3Anathom%2Fstreamrip%20MD5&type=issues. To hopefully be removed when streamrip sets MD5's from Qobuz automatically
      md5_fixer =
        pkgs.writers.writePython3Bin "md5-fixer"
          {
            flakeIgnore = [ "E501" ];
            libraries = [
              pkgs.python3Packages.mutagen
            ];
          }
          ''
            import sys
            import os
            import logging
            import subprocess as sp
            import argparse
            from multiprocessing import pool
            from hashlib import md5
            from mutagen import flac

            FLAC_PROG = "${lib.getExe pkgs.flac}"

            logger = logging.getLogger(__name__)
            CHUNK_SIZE = 512 * 1024


            def scantree(path: str, recursive=False):
                for entry in os.scandir(path):
                    if entry.is_dir():
                        if recursive:
                            yield from scantree(entry.path, recursive)
                    else:
                        yield entry


            def get_flac(path: str):
                try:
                    return flac.FLAC(path)
                except flac.FLACNoHeaderError:  # file is not flac
                    return
                except flac.error as e:  # file < 4 bytes
                    if str(e).startswith('file said 4 bytes'):
                        return
                    else:
                        raise e


            def get_flacs_no_md5(path: str, recursive=False):
                for entry in scantree(path, recursive):
                    flac_thing = get_flac(entry.path)
                    if flac_thing is not None and flac_thing.info.md5_signature == 0:
                        yield flac_thing


            def get_md5(flac_path: str) -> str:
                md_five = md5()
                with sp.Popen(
                        [FLAC_PROG, '-ds', '--stdout', '--force-raw-format', '--endian=little', '--sign=signed', flac_path],
                        stdout=sp.PIPE,
                        stderr=sp.DEVNULL) as decoding:
                    for chunk in iter(lambda: decoding.stdout.read(CHUNK_SIZE), b""):
                        md_five.update(chunk)

                return md_five.hexdigest()


            def set_md5(flac_thing: flac.FLAC):
                md5_hex = get_md5(flac_thing.filename)
                if flac_thing.tags is None:
                    flac_thing.add_tags()
                flac_thing.info.md5_signature = int(md5_hex, 16)
                flac_thing.tags.vendor = 'MD5 added'
                flac_thing.save()
                return flac_thing


            def main(path: str, recursive=False, check_only=False):
                found = False
                if check_only:
                    for flac_thing in get_flacs_no_md5(path, recursive=recursive):
                        logger.info(flac_thing.filename)
                        found = True
                else:
                    with pool.ThreadPool() as tpool:
                        for flac_thing in tpool.imap(set_md5, get_flacs_no_md5(path, recursive=recursive)):
                            logger.info(f'MD5 added: {flac_thing.filename}')
                            found = True
                if not found:
                    logger.info('No flacs without MD5 found')


            def parse_args():
                parser = argparse.ArgumentParser(prog='Add MD5')
                parser.add_argument('dirpath')
                parser.add_argument('-r', '--recursive', help='Include subdirs', action='store_true')
                parser.add_argument('-c', '--check_only', help='don\'t add MD5s, just print the flacs that don\'t have them.',
                                    action='store_true')
                args = parser.parse_args()

                return args.dirpath, args.recursive, args.check_only


            if __name__ == '__main__':
                logger.setLevel(10)
                logger.addHandler(logging.StreamHandler(stream=sys.stdout))
                main(*parse_args())
          '';
      # This needs to be composed separately & included so the order can be maintained
      paths =
        let
          # this lovely snippet pulls the first artist from the albumartists_sort field :-)
          # first_artist = "%the{%tcp{%ifdef{albumartists_sort,%first{$albumartists_sort,1,0,\␀},$first_artist}}}";
          first_artist = "%the{%titlecase{%ifdef{albumartists_sort,$first_artist,$albumartist}}}";
          # if no month and day just display year, otherwise display all three
          date = "%if{$original_year,($original_year%if{$original_month,.$original_month.$original_day}) ,) }";
          # ex. 01-01. Tyler, the Creator ft. Frank Ocean - Slater.wav
          track_path = "$disc_and_track$artist - $title";
          # show my custom field if there is a re-release or tagged disambiguation
          disambig_rerelease = "%if{$disambig,($disambig) }";
          # singletons have no album-level fields (albumartist/original_year/etc),
          # so build the path from item fields only. Drops them straight into the
          # artist folder (same top-level as albums) rather than beets' default
          # "Non-Album/$artist/$title".
          singleton_path = "%the{%titlecase{$artist}}/$artist - $title%if{$year, ($year)}";
        in
        [
          {
            category = "singleton";
            path = singleton_path;
          }
          {
            category = "genres:mt, genres:broadway, genres:Musical";
            path = "0. Musicals/%the{$album} ${disambig_rerelease}${date}[$media_type$source]/$disc_and_track$title";
          }
          {
            category = "albumtype:soundtrack, genres:Soundtrack";
            path = "OST/$album ${disambig_rerelease}${date}[$media_type$source]/${track_path}";
          }
          {
            category = "default";
            path = "${first_artist}/$albumartist ${date}%if{$albumtype,($albumtype) }$album ${disambig_rerelease}[$media_type$source]/${track_path}";
          }
          {
            category = "comp";
            path = "Various Artists/$album ${disambig_rerelease}${date}[$media_type$source]/${track_path}";
          }
        ];
      formatPath = path: "  ${path.category}: ${builtins.toJSON path.path}";
      pathsConfig = pkgs.writeTextFile {
        name = "beets-path.yaml";
        text = pkgs.lib.strings.concatStringsSep "\n" (
          [
            "paths:"
          ]
          ++ (map formatPath paths)
        );
      };
      # TODO separate this out into a different file (need to globalize scripts somehow)
      configFile = pkgs.writeText "euphony.toml" ''
        [paths]
        base_library_path = "${music-dir}"
        base_tools_path = "/home/tunnel/.bin"
        [logging]
        default_log_output_path = "{LIBRARY_BASE}/euphony.log"

        [ui]
        [ui.transcoding]
        show_logs_tab_on_exit = false

        [validation]
        extensions_considered_audio_files = [
            "mp3", "opus", "flac", "wav", "pcm", "m4a",
            "ogg", "aac", "aiff", "wma", "alac", "wv", "aif"
        ]

        [tools]
        [tools.ffmpeg]
        binary = "${lib.getExe convert-mpc}"
        audio_transcoding_args = ["{INPUT_FILE}", "{OUTPUT_FILE}"]
        audio_transcoding_output_extension = "mpc"

        [libraries]
        [libraries.lossless]
        name = "Lossless"
        path = "{LIBRARY_BASE}"
        ignored_directories_in_base_directory = []

        [libraries.lossless.validation]
        allowed_audio_file_extensions = [
            "mp3", "opus", "flac", "wav", "pcm", "m4a",
            "ogg", "aac", "aiff", "wma", "alac", "wv", "aif"
        ]
        allowed_other_file_extensions = ["png", "jpg", "jpeg", "txt", "md", "log", "cue", "m3u8", "bmp", "m3u", "toc", "lrc"]
        allowed_other_files_by_name = ["desktop.ini"]
        [libraries.lossless.transcoding]
        # audio_file_extensions = ["flac"]
        audio_file_extensions = [
            "mp3", "opus", "flac", "wav", "pcm", "m4a",
            "ogg", "aac", "aiff", "wma", "alac", "wv", "aif"
        ]
        # other_file_extensions = ["png", "jpg", "jpeg", "txt", "md", "log", "cue", "m3u8"]
        other_file_extensions = []

        [aggregated_library]
        path = "${transcoded-music}"
        transcode_threads = ${toString transcodeThreads}
        failure_max_retries = 2
        failure_delay_seconds = 2
      '';
      euphony-wrapped = pkgs.writeShellApplication {
        name = "euphony";
        text = ''
          ${
            lib.getExe' inputs.euphony.packages.${pkgs.stdenv.hostPlatform.system}.default "euphony"
          } -c ${configFile} "$@"
        '';
      };
    in
    {
      imports = [
        ({ lib, ... }: {
          options.programs.beets.xtractorBackfillPackage = lib.mkOption {
            type = lib.types.package;
            internal = true;
            readOnly = true;
            description = "DB-only xtractor launcher with nightly and manual modes, consumed by link's system services.";
          };
        })
      ];
      home.activation.beetsXtractorState = lib.mkIf xtractor-enabled (
        hmArgs.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe xtractor-state}
        ''
      );
      # Plex API token for playlist-downloader
      age.secrets."plexapi".file = "${inputs.secrets}/media/plexapi.age";
      home.sessionVariables.PLEXAPI_CONFIG_PATH = hmArgs.config.age.secrets."plexapi".path;
      systemd.user = {
        paths.beets = {
          Unit.Description = "Watch download directory for new music";
          Path.PathChanged = detect-file;
          Install.WantedBy = [ "default.target" ];
        };
        paths.explo-beets-import = {
          Unit.Description = "Watch Explo staging directory for new tracks";
          # Don't import the moment a file appears: arm a 20-minute timer instead
          # (Path.Unit overrides the default of starting the like-named service).
          # This lets a download batch settle before beets moves it into the
          # library / Plex. Re-triggers while the timer is already armed are
          # no-ops, so the window counts from the first new file in a batch.
          #
          # Must watch each subdirectory explicitly — PathChanged on a directory
          # only fires for direct children, not for changes inside subdirectories
          # like Weekly-Exploration/ or Weekly-Jams/.
          Path = {
            PathChanged = [
              explo-import-dir
              "${explo-import-dir}/Weekly-Exploration"
              "${explo-import-dir}/Weekly-Jams"
            ];
          };
          Install.WantedBy = [ "default.target" ];
        };
        services.beets = {
          Unit.Description = "Automatically import and organize downloads using beets";
          Service = {
            Type = "oneshot";
            ReadOnlyPaths = [ beets-config ];
            ReadWritePaths = [
              download-dir
              music-dir
              beets-dir
            ];
            ExecStart = lib.getExe beets-import;
          };
        };
        timers = {
          beets-lastimport = lib.mkIf ((osConfig.networking.hostName or "") == hosts.link.hostName) {
            Unit.Description = "Refresh last.fm play counts quarterly after the backfill";
            Install.WantedBy = [ "timers.target" ];
            Timer = {
              # Run quarterly to avoid hammering last.fm's full-history API.
              # Backfill releases the lock by 09:00; 09:45 leaves a queued openclaw
              # import its 30-minute timeout plus 15 minutes of margin.
              OnCalendar = "*-01,04,07,10-01 09:45:00";
              Persistent = true;
              RandomizedDelaySec = "20m";
            };
          };
          transcode-music = {
            Install.WantedBy = [ "timers.target" ];
            Timer = {
              # midnight every night
              OnCalendar = "*-*-* 00:00:00";
              Persistent = true;
              RandomizedDelaySec = "20m";
            };
          };
          playlist-downloader = {
            Install.WantedBy = [ "timers.target" ];
            Timer = {
              # every three hrs
              OnCalendar = "00/3:00";
              Persistent = true;
              RandomizedDelaySec = "20m";
            };
          };
        };
        services = {
          beets-lastimport = lib.mkIf ((osConfig.networking.hostName or "") == hosts.link.hostName) {
            Unit.Description = "Import last.fm play counts into the beets database";
            Service = {
              Type = "oneshot";
              TimeoutStartSec = "30m";
              ExecStart = lib.getExe beets-lastimport;
            };
          };
          transcode-music = {
            Unit.Description = "Automatically transcode music for my iPod";
            Service = {
              Type = "oneshot";
              ReadWritePaths = [
                music-dir
                transcoded-music
              ];
              ExecStart = "${lib.getExe' euphony-wrapped "euphony"} transcode --bare-terminal";
            }
            // lib.optionalAttrs ((osConfig.networking.hostName or "") == hosts.link.hostName) {
              # convert-mpc uses mktemp for a 48 kHz stereo s16 WAV. Four
              # concurrent 30-minute tracks need 1.29 GiB. The user's existing
              # /run/user/<uid> tmpfs defaults to 10% of RAM (~6 GiB on link),
              # shared with the session. Avoid a mount/user namespace here so
              # music and NAS access keep the user's normal credentials.
              RuntimeDirectory = "transcode-music";
              RuntimeDirectoryMode = "0700";
              Environment = [ "TMPDIR=%t/transcode-music" ];
              MemoryAccounting = true;
            };
          };
          playlist-downloader = {
            Unit.Description = "Download playlists from Plex";
            Service = {
              Type = "oneshot";
              Environment = [
                "PLEXAPI_CONFIG_PATH=${hmArgs.config.age.secrets."plexapi".path}"
              ];
              ExecStart = lib.getExe (
                withSystem pkgs.stdenv.hostPlatform.system (psArgs: psArgs.config.packages.playlist-download)
              );
            };
          };
          explo-beets-import = {
            Unit.Description = "Import Explo discovery downloads as singletons via beets";
            Service = {
              Type = "oneshot";
              ReadOnlyPaths = [ beets-config ];
              ReadWritePaths = [
                explo-import-dir
                music-dir
                beets-dir
              ];
              ExecStart = lib.getExe explo-beets-import;
            };
          };
        };
      };
      # thanks 5225225 (https://github.com/5225225/dotfiles/blob/bf95910ad4b7929ddce1865162f3c16064e74d8e/user/beets/beets.nix#L138)
      xdg.configFile = {
        "fish/completions/beet.fish".source =
          pkgs.runCommand "beets-completion"
            {
              config = (pkgs.formats.yaml { }).generate "beets-config" hmArgs.config.programs.beets.settings;
            }
            ''
              export BEETSDIR="/tmp"

              ${lib.getExe beets-plugins} -l /tmp/db -c "$config" fish --output "$out"
            '';
        "whipper/whipper.conf".text = ''
          [drive:HL-DT-ST%3ADVDRAM%20GP65NB60%20%3ARF01]
          vendor = HL-DT-ST
          model = DVDRAM GP65NB60
          release = RF01
          read_offset = 6
          defeats_cache = True
        '';
      };
      age.secrets."beets-plex".file = "${inputs.secrets}/media/plexbeets.age";
      age.secrets."beets-harmony".file = "${inputs.secrets}/media/beets-harmony.age";
      home.sessionVariables = {
        TRANSCODED_MUSIC = "/volume1/Media/TranscodedMusic";
      };
      home.packages = [
        md5_fixer
        # convert-mpc
        # convert-lossyflac
        # beets-lossyflac
        # rb-albumart
        euphony-wrapped
      ];
      programs = {
        fish.functions.bi = ''
          #!/bin/fish
          set -l path (path resolve "$argv")
          ${lib.getExe md5_fixer} -r "$path"
          ${lib.getExe beets-interactive} import "$path"
        '';
        beets = {
          xtractorBackfillPackage = beets-xtractor-backfill;
          enable = true;
          package = beets-interactive;
          mpdIntegration.enableUpdate = true;
          settings = {
            directory = music-dir;
            library = beets-library;
            include = [
              hmArgs.config.age.secrets.beets-plex.path
              pathsConfig
            ];
            plugins = [
              # "albumtypes"
              "alternatives"
              "badfiles"
              "chroma"
              "convert"
              "duplicates"
              "edit"
              "embedart"
              "fetchart"
              # TODO re-enable when plugin builds again
              # "filetote"
              "fish"
              "fromfilename"
              "harmony"
              "hook"
              "info"
              "inline"
              "lastgenre"
              "lastimport"
              "lyrics"
              "mbsubmit"
              "mbsync"
              "missing"
              "musicbrainz"
              "play"
              "plexsync"
              "replaygain"
              "replace"
              "rewrite"
              "scrub"
              "smartplaylist"
              "stylize"
              "savedformats"
              "titlecase"
              "the"
              "types"
              "importsource"
            ]
            ++ lib.optionals xtractor-enabled [
              "xtractor"
              "mix"
            ];
            clutter = [
              "Thumbs.DB"
              ".DS_Store"
              "*.m3u"
              "*.lrc"
              "*.sfv"
              "*.txt"
              "*.nfo"
              "*.xml"
              "*.docx"
              "*.euphony"
            ];
            # use fraction slash instead of underscore for path separators in metadata
            path_sep_replace = "⁄"; # U+2044 FRACTION SLASH
            # replace reserved characters with unicode lookalikes
            replace = {
              # backslash (path sep on Windows, handled separately from path_sep_replace)
              "\\\\" = "＼"; # U+FF3C FULLWIDTH REVERSE SOLIDUS
              "^\\." = "";
              "[\\x00-\\x1f]" = "";
              "<" = "＜"; # U+FF1C FULLWIDTH LESS-THAN SIGN
              ">" = "＞"; # U+FF1E FULLWIDTH GREATER-THAN SIGN
              ":" = "꞉"; # U+A789 MODIFIER LETTER COLON
              "\"" = "″"; # U+2033 DOUBLE PRIME
              "\\?" = "？"; # U+FF1F FULLWIDTH QUESTION MARK
              "\\*" = "＊"; # U+FF0A FULLWIDTH ASTERISK
              "\\|" = "│"; # U+2502 BOX DRAWINGS LIGHT VERTICAL
              "\\.$" = "";
              "\\s+$" = "";
              "^\\s+" = "";
              "^-" = "";
            };
            per_disc_numbering = true;
            # External readers can block commit(); Transaction.__exit__ then leaves
            # _db_lock held on timeout, deadlocking workers (2026-10-05 backfill).
            # Allow ordinary concurrent reads time to finish.
            timeout = 60;
            lastfm.user = "Tunnelmaker";
            lastimport.user = "Tunnelmaker";
            mbsubmit.picard_path = lib.getExe pkgs.picard;
            ui.color = true;
            scrub.auto = true;
            embedart.auto = true;
            chroma.auto = true;
            import = {
              move = true;
              write = true;
              resume = false;
              log = "${beets-dir}/logs/import.log";
            };
            harmony = {
              spotify_market = "US";
              poll_timeout = 120;
              osc52 = true;
              qr = true;
            };
            xtractor = lib.mkIf xtractor-enabled {
              auto = true;
              write = hmArgs.config.programs.beets.settings.import.write;
              threads = importWorkers;
              quiet = true;
              output_path = xtractor-output;
              essentia_extractor =
                lib.getExe' inputs.beets-plugins.packages.${pkgs.stdenv.hostPlatform.system}.xtractor.extractor
                  "essentia_streaming_extractor_music";
              # Merge with the packaged profile: retain low-level extraction and
              # all twelve Gaia/beta5 SVM histories used by Listen's album fields.
              extractor_profile.highlevel.compute = 1;
              # Include Listen's optional targets in the completeness check;
              # zero scores count as present and must not trigger reanalysis.
              high_level_targets =
                lib.genAttrs ([ "is_instrumental" ] ++ map (i: "mood_mirex_cluster_${toString i}") (lib.range 1 5))
                  (_: {
                    required = true;
                  });
            };
            match = {
              strong_rec_thresh = 0.075;
              medium_rec_thresh = 0.125;
              max_rec = {
                missing_tracks = "medium";
                unmatched_tracks = "strong";
              };
              preferred = {
                countries = [
                  "XW"
                  "US"
                ];
                media = [
                  "Digital Media|File"
                  "CD"
                ];
                # we match based on the best fit and then include the $original_year in the file path
                original_year = false;
              };
              # don't show me anything with missing tracks
              # this makes beets not show what tracks an album is missing. ever. LOL
              # ignored = "missing_tracks unmatched_tracks";
            };
            musicbrainz = {
              # truthfully i'm not sure at all why i'd ever want to penalize tracks in this manner.
              data_source_mismatch_penalty = 0;
              genres = true;
              extra_tags = [
                "year"
                "catalognum"
                "country"
                "media"
                "label"
                "barcode"
              ];
              # fetch and embed external_ids from musicbrainz
              external_ids = {
                discogs = true;
                spotify = true;
                bandcamp = true;
                deezer = true;
                tidal = true;
              };
            };
            lastgenre = {
              force = false;
              keep_existing = true;
              count = 3;
              cleanup_existing = true;
            };
            lyrics = {
              auto = false;
              synced = true;
            };
            duplicates = {
              # checksum = "${lib.getExe' pkgs.chromaprint "fpcalc"} -plain {file}";
              checksum = "${ffmpeg} -i {file} -f crc -";
              tiebreak = {
                items = [ "bitrate" ];
              };
            };
            # switched to euphony for speed. alternatives ain't doing something right.
            # alternatives.ipod = {
            #   directory = transcoded-music;
            #   query = "";
            #   formats = "musepack";
            #   removable = false;
            # };
            alternatives.rekordbox = {
              directory = "${media-drive}/DJ";
              query = "dj:1";
              # mp3/aac are copied as-is; everything else (flac, alac, opus) becomes aiff
              formats = "aiff mp3 aac";
              removable = false;
              album_art_embed = true;
              album_art_maxwidth = 500;
              album_art_deinterlace = true;
              # Omit [$media_type$source] to avoid path churn breaking rekordbox's absolute paths.
              paths = {
                default = "%the{$albumartist}/$album%aunique{}/$disc_and_track$title";
                comp = "Various Artists/$album%aunique{}/$disc_and_track$artist - $title";
                singleton = "%the{$artist}/Singles/$artist - $title";
              };
            };
            convert = {
              auto = true;
              never_convert_lossy_files = true;
              threads = mediaWorkers;
              format = "flac";
              embed = true;
              delete_originals = true;
              copy_album_art = true;
              max_bitrate = 4000;
              formats = {
                aiff.command = "${ffmpeg} -i $source -map 0:a:0 -af aresample=resampler=soxr:osr=44100:osf=s16:dither_method=triangular -c:a pcm_s16be -y $dest";
                # bring anything higher then 96000Hz down to that.
                flac.command = "${ffmpeg} -i $source -af aformat=sample_rates=8000|11025|16000|22050|32000|44100|48000|88200|96000 -compression_level 5 -y -acodec flac $dest";
                mp3.command = "${ffmpeg} -i $source -ab 320k -ac 2 -ar 44100 -joint_stereo 0 $dest";
                lossyflac = {
                  command = "convert-lossyflac $source $dest";
                  extension = "lossy.flac";
                };
                wav.command = "${ffmpeg} -i $source -sample_fmt s16 -ar 44100 $dest";
                opus.command = "${ffmpeg} -i $source -c:a libopus -b:a 128K $dest";
                musepack = {
                  command = "${lib.getExe convert-mpc} $source $dest";
                  extension = "mpc";
                };
              };
            };
            # albumtypes.types = [
            #   "ep: 'EP'"
            # ];
            hook.hooks =
              let
                log-timestamp = pkgs.writeShellApplication {
                  name = "log-timestamp";
                  runtimeInputs = [ ];
                  text = ''
                    export LOGDIR="${beets-dir}/logs"
                    export LOG="''${LOGDIR}/import_times.log"
                    DATE=$(date "+%Y/%m/%d at %H:%M:%S")
                    SECONDS=$(date +%s)

                    if tail -1 ''${LOG} | grep 'Import end' > /dev/null
                    then
                      # shellcheck disable=SC2059
                      printf "''${SECONDS} on ''${DATE} $*\n" >> ''${LOG}
                    else
                      if tail -1 ''${LOG} | grep '^# Import' > /dev/null
                      then
                        # shellcheck disable=SC2059
                        printf "''${SECONDS} on ''${DATE} $*\n" >> ''${LOG}
                      else
                        PREVSECS=$(tail -1 ''${LOG} | awk ' { print $1 } ')
                        if [ "''${PREVSECS}" ]
                        then
                          ELAPSECS=$(( SECONDS - PREVSECS ))
                          # shellcheck disable=SC2016
                          ELAPSED=$(eval "echo elapsed time: $(date -ud "@$ELAPSECS" +'$((%s/3600/24)) days %H hr %M min %S sec')")
                          # shellcheck disable=SC2059
                          printf "''${SECONDS} on ''${DATE} $* , ''${ELAPSED}\n" >> ''${LOG}
                        else
                          # shellcheck disable=SC2059
                          printf "''${SECONDS} on ''${DATE} $*\n" >> ''${LOG}
                        fi
                      fi
                    fi
                  '';
                };
              in
              [
                {
                  event = "album_imported";
                  command = ''${lib.getExe' pkgs.coreutils "printf"} "\033[38;5;76m √\033[m \033[1m\033[m \033[38;5;30m{album.path}\033[m\n"'';
                }
                {
                  event = "album_imported";
                  command = "rb-albumart {album.path}";
                }
                {
                  event = "before_choose_candidate";
                  command = hr;
                }
                {
                  event = "import_begin";
                  command = "${lib.getExe log-timestamp} Import begin";
                }
                # {
                #   event = "import_begin";
                #   command = "${lib.getExe md5_fixer} -r /home/tunnel/StreamripDownloads";
                # }
                {
                  event = "import";
                  command = "${lib.getExe log-timestamp} Import end";
                }
              ];
            filetote = {
              # keep relevant files with album
              extensions = [
                ".cue"
                ".log"
                ".accurip"
              ];
              # move lyric files with music
              pairing = {
                enabled = true;
                pairing_only = true;
                extensions = [ ".lrc" ];
              };
              paths = {
                "ext:.log" = "$albumpath/$artist - $album";
              };
            };
            replaygain = {
              auto = true;
              overwrite = true;
              albumgain = true;
              per_disc = true;
              backend = "ffmpeg";
              command = ffmpeg;
              threads = mediaWorkers;
            };
            plexsync = {
              manual_search = true;
              use_llm_search = true;
              playlists = {
                defaults.maxtracks = 20;
                items = [
                  {
                    id = "daily_discovery";
                    name = "80 daily discovery";
                  }
                  {
                    id = "forgotten_gems";
                    name = "90 forgotten gems";
                  }
                ];
              };
            };
            missing = {
              format = "$albumartist - $album - $track $title";
              count = true;
            };
            badfiles = {
              check_on_import = true;
              commands =
                let
                  opus-test = pkgs.writeShellApplication {
                    name = "opus-test";
                    runtimeInputs = [
                      pkgs.mediainfo
                      pkgs.jq
                    ];
                    text = ''
                      REQUIRED_BITRATE_KBPS=200
                      BITRATE_BPS=$((REQUIRED_BITRATE_KBPS * 1000))
                      overall_bitrate=$(mediainfo --Output=JSON "''${1}" \
                      | jq -er '.media.track[] | select(.["@type"] == "General") | .OverallBitRate')

                      current_bitrate_bps_int=$((overall_bitrate))
                      current_bitrate_kbps=$((current_bitrate_bps_int / 1000))

                      if [ "$current_bitrate_bps_int" -lt "$BITRATE_BPS" ]; then
                        echo "Error: bitrate ''${current_bitrate_kbps} is less then required"
                        exit 4
                      else
                        echo "Bitrate exceeds the requirement"
                        exit 0
                      fi
                    '';
                  };
                in
                {
                  flac = "${lib.getExe pkgs.flac} --test --warnings-as-errors --silent";
                  opus = lib.getExe opus-test;
                };
            };
            titlecase = {
              auto = false;
              preserve = [
                "EP"
                "LP"
                "feat. "
                "PhD"
                "DJ"
                "SOS"
                "DMC"
                "A$AP"
                "MF"
                "OST"
                "PAL"
                "NTSC"
                "T.I"
                "II"
                "III"
                "IV"
                "VI"
                "VII"
                "VIII"
                "IX"
                "XI"
                "XII"
                "XIII"
                "XIV"
                "XV"
                "XVI"
                "XVII"
                "XVIII"
                "XIX"
                "XX"
              ];
            };
            smartplaylist = {
              relative_to = hmArgs.config.programs.beets.settings.directory;
              playlist_dir = hmArgs.config.infra.media.paths.playlistDir;

              playlists = [
                {
                  name = "monthly_beets";
                  query = "plex_lastratedat:-2w.. plex_userrating:10";
                }
              ];
            };
            # these album and item fields lovingly borrowed from http://github.com/trapd00r/configs
            types.listened_at = "date";
            album_fields = {
              disambig = ''
                o = []
                if albumdisambig:
                  o.append(albumdisambig)
                if year > original_year and str(year) not in (albumdisambig or ""):
                  o.append(f"RE-{year}")

                return " ".join(o)
              '';
              # use custom_artist field if defined, otherwise fall back to first artist in albumartists_sort
              first_artist = ''
                try:
                  custom_artist
                except NameError:
                  return albumartists_sort[0] if albumartists_sort else albumartist
                else:
                  return custom_artist
              '';
              source = ''
                all_formats   = [i.format     for i in items]
                all_rates     = [i.samplerate for i in items]
                all_depths    = [i.bitdepth   for i in items]
                tbr = sum([i.bitrate for i in items])
                abr = int(tbr / len(items) / 1000)

                # Dominant values across tracks (same pattern as media_type)
                fmt   = max(set(all_formats), key=all_formats.count) if all_formats else None
                rate  = max(set(all_rates),   key=all_rates.count)   if all_rates   else None
                depth = max(set(all_depths),  key=all_depths.count)  if all_depths  else None

                lossless = {'FLAC', 'ALAC', 'APE', 'WAV', 'AIFF', 'WavPack'}
                o = [fmt] if fmt else []

                if fmt in lossless:
                    # Lossless: sample rate + bit depth is the full quality story
                    if rate and depth:
                        o.append(f"{rate / 1000:g}\u2044{depth}")
                else:
                    # Lossy: bitrate category
                    if abr >= 320:
                        o.append('320')
                    elif abr >= 220:
                        o.append('V0')
                    elif abr == 192:
                        o.append('192')
                    elif abr >= 170:
                        o.append('V2')
                    elif abr > 0:
                        o.append(str(abr))

                return ", ".join(o)
              '';
              media_type = ''
                media_list = {
                 '12" Vinyl':     'Vinyl',
                 '10" Vinyl':     'Vinyl',
                 '7" Vinyl':      'Vinyl',
                 'Vinyl':         'Vinyl',
                 'CDr':           'CDR',
                 'CD-R':          'CDR',
                 'Cassette':      'Cassette',
                 'Digital Media': 'Web',
                 'CD':            'CD',
                 'File':          'Web',
                 'DVD':           'DVDA',
                }
                media_types_to_omit = ['Blu-spec CD']
                all_media = [i.media for i in items]
                media = max(set(all_media), key=all_media.count)
                if media in media_list:
                  return str(media_list[media]) + ', '
                elif media in media_types_to_omit:
                  return None
                elif media == "":
                  return None
                else:
                  return str(media) + ', '
              '';
            }
            // builtins.fromJSON (builtins.readFile ../../pkgs/listen/listen_queue/album_fields.json);
            item_fields.disc_and_track = ''
              if not track or (tracktotal and tracktotal == 1):
                return ""
              elif disctotal > 1:
                return f"{disc:02}-{track:02}. "
              else:
                return f"{track:02}. "
            '';
            rewrite = {
              # "artist Ye" = "Kanye West";
            };
            aunique = {
              keys = "albumartist albumtype year album";
              disambiguators = "format mastering media label albumdisambig releasegroupdisambig";
            };
            ui.colors = {
              # Field colors for use in the item and album formats.
              album = [
                "blue"
                "bold"
              ];
              albumartist = [
                "yellow"
                "bold"
              ];
              albumtypes = [ "cyan" ];
              artist = [
                "yellow"
                "bold"
              ];
              id = [ "faint" ];
              title = [ "normal" ];
              track = [ "green" ];
              year = [
                "magenta"
                "bold"
              ];
              # main UI colors
              text_success = "green";
              text_warning = "blue";
              text_error = "red";
              text_highlight = "purple";
              text_highlight_minor = "lightgray";
              action_default = "darkblue";
              action = "blue";
            };

            item_formats = {
              format_item = "%ifdef{id,$format_id }%if{$singleton,,$format_album_title %nocolor{| }}$format_year %nocolor{- }$format_track";

              format_id = "%stylize{id,$id,[$id]}";
              format_album_title = "%stylize{album,$album%aunique{}}%if{$albumtypes,%stylize{albumtypes,%ifdef{atypes,%if{$atypes, $atypes}}}}";
              format_year = "%stylize{year,$year}";

              format_track = "%if{$singleton,,%if{$disc_and_track,$format_disc_and_track %nocolor{- }}}$format_artist$format_title";
              format_disc_and_track = "%stylize{track,$disc_and_track}";
              format_artist = "%stylize{artist,$artist} %nocolor{- }";
              format_title = "%stylize{title,$title}";
            };
            album_formats = {
              format_album = "%ifdef{id,$format_album_id }%if{$albumartist,$format_albumartist %nocolor{- }}$format_album_title %nocolor{| }$format_year";

              format_album_id = "%stylize{id,$id,[$id]}";
              format_albumartist = "%stylize{albumartist,$albumartist}";
              format_album_title = "%stylize{album,$album%aunique{}}%if{$albumtypes,%stylize{albumtypes,%ifdef{atypes,%if{$atypes, $atypes}}}}";
              format_year = "%stylize{year,$year}";

              # Allow for aliases with `-f '$format_item'` to be used when `-a` is passed;
              format_item = "$format_album";
            };
            format_album = "$format_album";
            format_item = "$format_item";

            fetchart = {
              auto = true;
              cautious = false;
              cover_names = "cover front art album folder";
              maxwidth = 1200;
              high_resolution = true;
              store_source = true;
              sources = [
                "filesystem"
                "coverart"
                "albumart"
                "itunes"
                "amazon"
              ];
            };
            importsource.suggest_removal = false;
          };
        };
      };
    };
}
