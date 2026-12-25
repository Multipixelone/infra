{ config, ... }:
{
  configurations.darwin.hylia.module.home-manager.users.${config.flake.meta.owner.username} = {
    # Connect terminal OpenCode sessions to Xcode's native MCP bridge.
    # Use /usr/bin/xcrun so it follows the active Xcode installation.
    programs.opencode.settings.mcp.servers.xcode = {
      type = "local";
      command = [
        "/usr/bin/xcrun"
        "mcpbridge"
      ];
      # RenderPreview can ignore its own timeout and never reply, e.g. for plain
      # SwiftUI previews in a widget extension. OpenCode's default is 12 hours.
      # This covers every Xcode tool; RunCodeSnippet alone defaults to 10 minutes.
      timeout.execution = 660000;
    };
  };
}
