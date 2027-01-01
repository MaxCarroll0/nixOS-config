# Per-host identity that peers need to know about each other.

{
  laptop = {
    tailscale = "100.112.109.20";
    standby = 2;
    agentStore = true;
    systems = [ "x86_64-linux" ];
  };

  desktopnew = {
    mac = "b4:2e:99:92:d6:18";
    interface = "enp5s0";
    tailscale = "100.106.140.88";
    standby = 1;
    hostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUVobFMzS3gzN25PaEU2bkFua1hnb0hVM0p3dEZMbVQxbUxiRkxjbUxYbDggcm9vdEBkZXNrdG9wCg==";
    systems = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };

  esp = {
    tailscale = "100.115.139.72";
    wakes = [
      "desktopnew"
      "pi"
    ];
    forces = [ "pi" ];
  };

  pi = {
    parity = true;
    tailscale = "100.117.13.66";
    serviceAddress = "10.77.0.1";
    lan = [
      "192.168.200.80"
      "192.168.200.81"
    ];
    bootSeconds = 180;
    sleep = "poweroff";
    systems = [ "aarch64-linux" ];
  };

  fairphone = {
    tailscale = "100.96.208.89";
  };

  mc-server = {
    guestOf = "desktopnew";
    tailnetAddress = "100.113.63.17";
    tailnetAddress6 = "fd7a:115c:a1e0::7e2e:3f12";
  };
}
