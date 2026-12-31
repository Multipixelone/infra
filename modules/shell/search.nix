{
  flake.modules.homeManager.shell = _: {
    programs = {
      ripgrep.enable = true;
      fd.enable = true;
      jq.enable = true;
      fzf = {
        enable = true;
        defaultCommand = "fd --type file --follow"; # FZF_DEFAULT_COMMAND
        defaultOptions = [
          "--multi"
          "--reverse"
          "--info inline"
          "--bind=ctrl-f:page-down,ctrl-b:page-up,ctrl-y:accept"
          "--height=40%"
        ];
        fileWidget = {
          command = "fd --type file --follow"; # FZF_CTRL_T_COMMAND
          options = [
            "--preview 'bat -n --color=always --style=header,grid --line-range :500 {}'"
          ];
        };
        changeDirWidget.options = [
          "--preview 'eza --tree --color=always {} | head -200'"
        ];
        historyWidget.command = ""; # yield Ctrl-R to atuin

      };
    };
  };
}
