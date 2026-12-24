{
  config,
  pkgs,
  ...
}: {
  # Each Foot window starts its own session. Leave other shells alone.
  programs.foot.settings.main.shell = "${config.programs.zellij.package}/bin/zellij";
  programs.zellij.settings.nested_session_handling = "fullscreen";

  programs.firefox = {
    # Force the wrapper to select XDG even if a legacy profile remains.
    configPath = "${config.xdg.configHome}/mozilla/firefox";
    policies = {
      # Let systemd-resolved handle Tailscale split DNS.
      DNSOverHTTPS = {
        Enabled = false;
        Locked = false;
      };
      OverrideFirstRunPage = "";
      OverridePostUpdatePage = "";
      DisableFirefoxStudies = true;
      ExtensionSettings."uBlock0@raymondhill.net" = {
        installation_mode = "normal_installed";
        install_url = "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi";
      };
    };
    profiles.default = {
      id = 0;
      isDefault = true;
      settings = {
        "browser.shell.checkDefaultBrowser" = false;
        "browser.startup.page" = 3;
        "browser.newtabpage.activity-stream.showSponsored" = false;
        "browser.newtabpage.activity-stream.showSponsoredTopSites" = false;
      };
    };
  };

  xsession.preferStatusNotifierItems = true;
  services.network-manager-applet.enable = true;
  services.blueman-applet.enable = true;
  services.mako.enable = true;
  services.batsignal.enable = true;

  services.swayidle.timeouts = [
    {
      timeout = 600;
      command = "${pkgs.swaylock}/bin/swaylock -f";
    }
    {
      timeout = 900;
      command = "${pkgs.sway}/bin/swaymsg 'output * power off'";
      resumeCommand = "${pkgs.sway}/bin/swaymsg 'output * power on'";
    }
  ];

  wayland.windowManager.sway.config.keybindings.Print = let
    screenshot = pkgs.writeShellApplication {
      name = "screenshot-region";
      runtimeInputs = [pkgs.grim pkgs.slurp pkgs.wl-clipboard];
      text = ''
        region=$(slurp)
        grim -g "$region" - | wl-copy --type image/png
      '';
    };
  in "exec ${screenshot}/bin/screenshot-region";
}
