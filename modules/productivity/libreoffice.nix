{ lib, ... }:
{
  flake.modules.homeManager.gui =
    { pkgs, ... }:
    let
      assoc = app: types: lib.genAttrs types (_: [ "${app}.desktop" ]);
    in
    {
      home.packages = with pkgs; [
        libreoffice-stable
        jdk # Required for LibreOffice macros and Java-based extensions
        evince
      ];
      xdg.mimeApps.defaultApplications =
        assoc "writer" [
          "application/msword"
          "application/rtf"
          "application/vnd.oasis.opendocument.text"
          "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        ]
        // assoc "calc" [
          "application/vnd.ms-excel"
          "application/vnd.oasis.opendocument.spreadsheet"
          "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        ]
        // assoc "impress" [
          "application/vnd.ms-powerpoint"
          "application/vnd.oasis.opendocument.presentation"
          "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        ];
    };
}
