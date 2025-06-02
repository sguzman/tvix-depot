# Yandex work laptop.
#
# Some of the configuration for this machine is not public.
{ depot, lib, pkgs, ... }:

config:
let
  mod = name: depot.path.origSrc + ("/ops/modules/" + name);
  usermod = name: depot.path.origSrc + ("/users/tazjin/nixos/modules/" + name);

  zdevice = device: {
    inherit device;
    fsType = "zfs";
  };

  # Determine whether private Yandex-specific configuration should be loaded,
  # and fail if it is unexpectedly not available.
  yandexConfigIncludes =
    let
      hostname = if builtins.pathExists "/etc/hostname" then builtins.readFile "/etc/hostname" else "";
      isKhamovnik = hostname == "khamovnik\n";
      private = /arc/junk/tazjin;
      hasPrivate = builtins.pathExists private;
    in
    assert isKhamovnik -> hasPrivate;
    if !isKhamovnik then [ ] else [
      (private + "/nixos/yandex.nix")
      (private + "/emacs/module.nix")
    ];

in
{
  imports = [
    (usermod "chromium.nix")
    (usermod "desktop.nix")
    (usermod "fonts.nix")
    (usermod "home-config.nix")
    (usermod "laptop.nix")
    (usermod "physical.nix")
    (usermod "systemd-unfreeze.nix")

    ((pkgs.srcOnly pkgs.home-manager) + "/nixos")
  ] ++ yandexConfigIncludes;

  # from hardware-configuration.nix
  boot = {
    initrd.luks.devices.crypted.device =
      "/dev/disk/by-uuid/838f4e40-94d2-461d-83fc-b4452689064e";

    initrd.availableKernelModules = [
      "xhci_pci"
      "thunderbolt"
      "ahci"
      "nvme"
      "usb_storage"
      "sd_mod"
    ];
    kernelModules = [ "kvm-intel" ];

    tmp.cleanOnBoot = true;
  };

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-uuid/e0a8485a-90d8-495d-81f0-c33b0e3e406a";
      fsType = "xfs";
    };

    "/boot" = {
      device = "/dev/disk/by-uuid/C651-CF48";
      fsType = "vfat";
    };
  };

  swapDevices = [{
    device = "/dev/disk/by-partuuid/c70f4ff2-978a-4b5d-9523-d1dff40c0588";
    randomEncryption.enable = true;
  }];

  tvl.cache.enable = true;

  networking.hostName = "khamovnik";
  networking.networkmanager.enable = true;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  powerManagement.cpuFreqGovernor = lib.mkDefault "powersave";
  hardware.cpu.intel.updateMicrocode = true;
  hardware.enableRedistributableFirmware = true;
  hardware.graphics.extraPackages = with pkgs; [
    intel-compute-runtime
    intel-media-driver
    intel-vaapi-driver
  ];

  hardware.opengl = {
    enable = true;
    driSupport32Bit = true;
  };

  # from generated configuration.nix
  # Bootloader.
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LC_ADDRESS = "ru_RU.UTF-8";
    LC_IDENTIFICATION = "ru_RU.UTF-8";
    LC_MEASUREMENT = "ru_RU.UTF-8";
    LC_MONETARY = "ru_RU.UTF-8";
    LC_NAME = "ru_RU.UTF-8";
    LC_NUMERIC = "ru_RU.UTF-8";
    LC_PAPER = "ru_RU.UTF-8";
    LC_TELEPHONE = "ru_RU.UTF-8";
    LC_TIME = "ru_RU.UTF-8";
  };

  # Enable sound with pipewire.
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  virtualisation.docker.enable = true;

  hardware.bluetooth.enable = true;
  users.users.tazjin.extraGroups = [ "tss" ];

  environment.systemPackages = with pkgs; [
    btop
    hotspot
    linuxPackages.perf
    ollama
    protobuf
    tdesktop
  ];

  programs.adb.enable = true;

  # weird freezing bugs, is it thinkfan?
  services.thinkfan.enable = false;

  system.stateVersion = "23.05"; # Did you read the comment?
}
