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
    };
  };
}
