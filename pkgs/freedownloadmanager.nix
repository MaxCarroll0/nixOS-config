# Free Download Manager, repackaged from the official .deb.

{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  buildFHSEnv,
  makeDesktopItem,
  copyDesktopItems,
  writeShellScript,
  procps,
  jq,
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
  start = writeShellScript "freedownloadmanager-start" ''
    fdm=${unwrapped}/opt/freedownloadmanager
    if [[ -v FDM_BROWSER_HELPER ]]; then
      LD_LIBRARY_PATH=$fdm/lib:$LD_LIBRARY_PATH QT_PLUGIN_PATH=$fdm/plugins exec "$fdm/wenativehost"
    fi
    exec ${unwrapped}/opt/freedownloadmanager/fdm.sh --qurl file://${./freedownloadmanager-window}/main.qml "$@"
  '';

  addLink = writeShellScript "fdm-add" ''
    link=''${1#fdm-add:}
    export TMPDIR=/tmp
    ${procps}/bin/pgrep -u "$UID" -x fdm >/dev/null || exit 0

    if [[ $link =~ ^https?://[^[:space:]]+$ ]]; then
      exec @out@/bin/freedownloadmanager --silent "$link"
    fi

    messages=$(${jq}/bin/jq -nc --arg link "$link" '
      $link | @urid | fromjson
      | select(.url | test("^https?://[^\\s]+$"))
      | (.name | gsub("[/\\\\:*?\"<>|[:cntrl:]]+"; " ") | gsub(" +"; " ") | gsub("^[ .]+|[ .]+$"; "") | .[0:120]) as $name
      | { id: "1", type: "handshake", handshake: { api_version: "1", browser: "Chrome" } },
        { id: "2", type: "fdm_json_task", json: ({ type: "video", url, stream: (.stream // false),
            name: (if $name == "" then "video" else $name end), page: (.page // .url) } | tojson) },
        { id: "3", type: "create_downloads", create_downloads: {
            downloads: [{ url, originalUrl: "", httpReferer: (.referer // ""), userAgent: (.agent // ""),
                          httpCookies: "", httpPostData: "", documentUrl: (.referer // "") }],
            catchedDownloads: false, waitResponse: false } }') || exit 1

    export LC_ALL=C
    while IFS= read -r message; do
      size=''${#message}
      printf -v header '\\x%02x\\x%02x\\x%02x\\x%02x' \
        $((size & 255)) $((size >> 8 & 255)) $((size >> 16 & 255)) $((size >> 24 & 255))
      printf "$header"
      printf %s "$message"
      sleep 1
    done <<< "$messages" | FDM_BROWSER_HELPER=1 @out@/bin/freedownloadmanager > /dev/null
  '';
in

buildFHSEnv {
  pname = "freedownloadmanager";
  inherit version;

  runScript = start;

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
    substitute ${addLink} $out/bin/fdm-add --subst-var out
    chmod +x $out/bin/fdm-add
  '';

  meta = unwrapped.meta // {
    mainProgram = "freedownloadmanager";
  };
}
