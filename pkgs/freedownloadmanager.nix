# Free Download Manager, repackaged from the official .deb.

{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  buildFHSEnv,
  makeDesktopItem,
  copyDesktopItems,
}:

let
  version = "6.37.0.7199";

  unwrapped = stdenvNoCC.mkDerivation {
    pname = "freedownloadmanager-unwrapped";
    inherit version;

    # Upstream serves only an unversioned latest .deb, so a new release breaks this hash.
    src = fetchurl {
      url = "https://files2.freedownloadmanager.org/6/latest/freedownloadmanager.deb";
      hash = "sha256-cxPrK6cJbfULF1GQSQJN9wL57vCTOJ22C8Y6Z1O4+mA=";
    };

    nativeBuildInputs = [
      dpkg
      copyDesktopItems
    ];

    dontStrip = true;
    dontPatchELF = true;

    desktopItems = [
      (makeDesktopItem {
        name = "freedownloadmanager";
        desktopName = "Free Download Manager";
        comment = "Download accelerator and organizer";
        exec = "freedownloadmanager %U";
        icon = "freedownloadmanager";
        categories = [
          "Network"
          "FileTransfer"
          "P2P"
        ];
        startupWMClass = "fdm";
      })
    ];

    installPhase = ''
      runHook preInstall

      mkdir -p $out/opt $out/share/icons/hicolor/256x256/apps
      cp -R opt/freedownloadmanager $out/opt/
      ln -s $out/opt/freedownloadmanager/icon.png $out/share/icons/hicolor/256x256/apps/freedownloadmanager.png

      runHook postInstall
    '';

    meta = {
      description = "Download accelerator and organizer";
      homepage = "https://www.freedownloadmanager.org";
      license = lib.licenses.unfree;
      sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
      platforms = [ "x86_64-linux" ];
    };
  };
in

buildFHSEnv {
  pname = "freedownloadmanager";
  inherit version;

  runScript = "${unwrapped}/opt/freedownloadmanager/fdm.sh";

  targetPkgs =
    p: with p; [
      unwrapped
      ffmpeg
      xdg-utils
      bubblewrap
      atk
      brotli
      cairo
      dbus
      fontconfig
      freetype
      gdk-pixbuf
      glib
      gtk3
      harfbuzz
      krb5
      libdrm
      libGL
      libpulseaudio
      libva
      libxkbcommon
      pango
      pipewire
      wayland
      zlib
      zstd
      xorg.libX11
      xorg.libxcb
      xorg.xcbutil
      xorg.xcbutilcursor
      xorg.xcbutilimage
      xorg.xcbutilkeysyms
      xorg.xcbutilrenderutil
      xorg.xcbutilwm
    ];

  extraInstallCommands = ''
    ln -s ${unwrapped}/share $out/
  '';

  meta = unwrapped.meta // {
    mainProgram = "freedownloadmanager";
  };
}
