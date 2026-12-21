{
  lib,
  python3,
  runCommand,
  runtimeShell,
  tzdata,
}:
runCommand "today"
  {
    meta = {
      description = "Read and refresh private CommuteCompass Today snapshots";
      mainProgram = "today";
      platforms = lib.platforms.linux ++ lib.platforms.darwin;
    };
  }
  ''
    mkdir -p "$out/bin" "$out/share/today/today"
    install -m644 ${./today}/*.py ${./today}/today.schema.json "$out/share/today/today/"
    cat > "$out/bin/today" <<EOF
    #!${runtimeShell}
    export PYTHONTZPATH=${tzdata}/share/zoneinfo
    exec ${lib.getExe python3} -I -S -B -X utf8 -c 'import sys; sys.path.insert(0, sys.argv.pop(1)); from today.__main__ import main; sys.exit(main())' "$out/share/today" "\$@"
    EOF
    mkdir -p "$out/libexec"
    cat > "$out/libexec/today-native-messaging" <<EOF
    #!${runtimeShell}
    export PYTHONTZPATH=${tzdata}/share/zoneinfo
    exec ${lib.getExe python3} -I -S -B -X utf8 -c 'import sys; sys.path.insert(0, sys.argv.pop(1)); from today.native_messaging import main; sys.exit(main())' "$out/share/today" "\$@"
    EOF
    chmod +x "$out/bin/today" "$out/libexec/today-native-messaging"
  ''
