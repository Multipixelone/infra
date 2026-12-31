{
  flake.modules.nixos.recoveryBundle = {
    services.getty.helpLine = ''
      Finn's NixOS Recovery — offline source and documentation in /etc/nixos
    '';

    # Autologin can bypass the getty banner. Read live state on the console,
    # without printing anything into SSH sessions or noninteractive commands.
    programs.fish.loginShellInit = ''
      if status is-interactive; and not set -q SSH_CONNECTION; and isatty stdin
        echo "NixOS recovery on $hostname"
        cat /etc/recovery/version
        echo 'Read-only source: /etc/nixos   Docs: glow /etc/nixos/docs/recovery.md'
        echo 'Disks: lsblk -f   Hardware: sudo nixos-facter   Services: systemctl --failed'
        echo 'Network: nmcli device status   Wi-Fi: nmtui   Addresses: ip -br address'
        set -l addresses (ip -o address show scope global | awk '{print $2, $4}')
        if test (count $addresses) -gt 0
          printf '%s\n' $addresses
        else
          echo 'No global address yet. Connect Ethernet or configure Wi-Fi, then recheck.'
        end
        echo "SSH: ssh root@<address> (deploy key required). Verify the host fingerprint:"
        set -l hostkey /etc/ssh/ssh_host_ed25519_key.pub
        if test -r $hostkey
          ssh-keygen -lf $hostkey
        else
          echo 'Host key not ready. Retry: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'
        end
      end
    '';
  };
}
