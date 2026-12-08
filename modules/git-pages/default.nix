{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.git-pages;
  format = pkgs.formats.toml {};
  configuration = format.generate "git-pages.toml" cfg.settings;
  gitPagesVersion = "0.9.1";
in {
  options.services.git-pages = {
    enable = lib.mkEnableOption "git-pages static site publishing";
    package = lib.mkOption {
      type = lib.types.package;
      defaultText = lib.literalMD "git-pages ${gitPagesVersion}";
      description = "Git Pages server package.";
      # Keep this pin until the replacement accepts our config and the
      # git-pages test verifies that owner tokens require push permission.
      # Hashes come from nixpkgs 885ba4d038f10c3d17d7a92e8c3cc185b99c9158.
      default = pkgs.git-pages.overrideAttrs {
        version = gitPagesVersion;
        src = pkgs.fetchFromCodeberg {
          owner = "git-pages";
          repo = "git-pages";
          tag = "v${gitPagesVersion}";
          hash = "sha256-4yQ3RRJbOfMaqjJJ6CRRN7TuaYY8ScLXxMZPd4tWPwk=";
        };
        patches = [
          (pkgs.fetchpatch {
            name = "mkdirall-parent-dir-create.patch";
            url = "https://codeberg.org/git-pages/git-pages/commit/507e57edbcfc0ec933a877bf26b1756ca0a61870.patch";
            hash = "sha256-1CjU4yGmDOmYsxo3U44Cg2xLJkrmUOX5ZXTycdLs6OE=";
          })
        ];
        vendorHash = "sha256-NNIkzgRki2rtCVUnnhT44rEBcMZYiJPmsXySpxiHYR0=";
        ldflags = ["-s" "-X main.versionOverride=v${gitPagesVersion}"];
      };
    };
    settings = lib.mkOption {
      inherit (format) type;
      default = {};
      description = "git-pages TOML settings; do not put credentials here.";
    };
  };
  config = lib.mkIf cfg.enable {
    services.git-pages.settings = {
      server = {
        pages = lib.mkDefault "tcp/127.0.0.1:3080";
        caddy = lib.mkDefault "tcp/127.0.0.1:3081";
        metrics = lib.mkDefault "-";
      };
      storage = {
        type = lib.mkDefault "fs";
        fs.root = lib.mkDefault "/var/lib/git-pages";
      };
    };
    users.users.git-pages = {
      isSystemUser = true;
      group = "git-pages";
    };
    users.groups.git-pages = {};
    systemd.services.git-pages = {
      description = "Git Pages static site publishing";
      wantedBy = ["multi-user.target"];
      wants = ["network-online.target"];
      after = ["network-online.target"];
      environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      serviceConfig = {
        ExecStart = "${lib.getExe cfg.package} -config ${configuration}";
        User = "git-pages";
        Group = "git-pages";
        StateDirectory = "git-pages";
        Restart = "on-failure";
        RestartSec = 5;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        RestrictAddressFamilies = ["AF_UNIX" "AF_INET" "AF_INET6"];
      };
    };
  };
}
