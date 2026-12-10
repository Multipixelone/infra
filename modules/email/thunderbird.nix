{
  flake.modules.homeManager.gui = {
    xdg.mimeApps.defaultApplications = {
      "x-scheme-handler/mailto" = [ "thunderbird.desktop" ];
      "message/rfc822" = [ "thunderbird.desktop" ];
    };
    programs.thunderbird = {
      enable = true;
      profiles = {
        finn = {
          isDefault = true;
        };
      };
    };
  };
}
