# esp-waker firmware for the ESP32-S3 and its flasher.
{
  lib,
  stdenv,
  esp-idf,
  microlink,
  writeShellApplication,
  sops,
  jq,
  curl,
  ssh-to-age,
  piIp,
  piUrl,
  espIp,
  tangClients,
  desktopMac,
  vip,
  ssid,
}:
let
  firmware = stdenv.mkDerivation {
    pname = "esp-waker-firmware";
    version = "0";
    src = lib.cleanSource ./.;
    nativeBuildInputs = [ esp-idf ];
    dontConfigure = true;

    postPatch = ''
      substituteInPlace main/open.html --replace-fail @piUrl@ ${piUrl}
      mkdir -p components
      cp -r ${microlink}/components/. components/
      chmod -R u+w components

      substituteInPlace components/microlink/include/microlink_internal.h \
        --replace-fail "char advertise_routes[256];" "char advertise_routes[256];
          volatile bool routes_enabled;"
      substituteInPlace components/microlink/src/ml_coord.c \
        --replace-fail "if (ml->advertise_routes[0]) {" "if (ml->routes_enabled && ml->advertise_routes[0]) {"
      substituteInPlace components/microlink/components/wireguard_lwip/src/wireguardif.c \
        --replace-fail '#include "esp_timer.h"' '#include "esp_timer.h"
      __attribute__((weak)) void wireguardif_rx_dst_hook(uint32_t dst_nbo) { (void)dst_nbo; }' \
        --replace-fail 'if (device->netif->input(pbuf, device->netif) == ERR_OK) {' 'if (IPH_V(iphdr) == 4) wireguardif_rx_dst_hook(iphdr->dest.addr);
      if (device->netif->input(pbuf, device->netif) == ERR_OK) {'

      cat >> sdkconfig.defaults <<EOF
      CONFIG_WAKER_PI_IP="${piIp}"
      CONFIG_WAKER_VIP="${vip}"
      CONFIG_WAKER_DESKTOP_MAC="${desktopMac}"
      CONFIG_WAKER_TANG_CLIENTS="${lib.concatStringsSep "," tangClients}"
      EOF
    '';

    buildPhase = ''
      runHook preBuild
      export HOME=$TMPDIR/home
      mkdir -p $HOME
      export IDF_COMPONENT_MANAGER=0
      idf.py --preview set-target esp32s3
      idf.py build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cd build
      cp -r bootloader partition_table esp_waker.bin esp_waker.elf flasher_args.json flash_args $out/
      cp ../partitions.csv $out/
      runHook postInstall
    '';

    dontFixup = true;
  };
in
writeShellApplication {
  name = "esp-waker-flash";
  excludeShellChecks = [ "SC2029" ];
  runtimeInputs = [
    esp-idf
    curl
    jq
    sops
    ssh-to-age
  ];
  text =
    builtins.replaceStrings
      [ "@firmware@" "@idf@" "@secrets@" "@ssid@" "@espIp@" ]
      [ "${firmware}" "${esp-idf}" "${../../secrets/secrets.yaml}" ssid espIp ]
      (builtins.readFile ./flash.sh);
  passthru = { inherit firmware; };
}
