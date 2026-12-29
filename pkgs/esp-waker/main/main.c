// esp-waker: tailnet node that wakes the pi (GPIO3 pulse) and desktopnew (magic packet).

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "driver/gpio.h"
#include "esp_event.h"
#include "esp_http_server.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/event_groups.h"
#include "freertos/task.h"
#include "lwip/sockets.h"
#include "nvs.h"
#include "nvs_flash.h"
#include "esp_partition.h"

#include "esp_app_desc.h"
#include "microlink.h"
#include "microlink_internal.h"
#include "ota.h"
#include "tang.h"

static const char *TAG = "waker";

#define WAKE_PIN GPIO_NUM_4
#define ALIVE_PIN GPIO_NUM_5
#define SAFE_PIN GPIO_NUM_6
#define PULSE_MS 200
#define AUTO_PULSE_GAP_MS 60000
#define MANUAL_PULSE_GAP_MS 5000
#define ADVERTISE_AFTER_OFFLINE_MS 5000
#define WITHDRAW_AFTER_ONLINE_MS 15000
#define DISCONNECTED_RESTART_MS (10 * 60 * 1000)
#define MAX_DRILL_S 600
#define ALIVE_LOW_OVERRIDES_MS 30000
#define SAFE_PULSES 5
#define SAFE_PULSE_MS 200
#define SAFE_HOLD_MAX_MS (15 * 60 * 1000)
#define LOST_BEFORE_SAFE_MS (10 * 60 * 1000)
#define AUTO_SAFE_GAP_MS (60 * 60 * 1000)
#define FORCE_HOLD_MS 10000
#define FORCE_HOLD_MIN_MS 1000
#define FORCE_HOLD_MAX_MS 30000
#define FORCE_DOWN_WAIT_MS 60000
#define FORCE_BOOT_DELAY_MS 3000
#define FORCE_QUIET_MS (30 * 60 * 1000)

static char wifi_ssid[33];
static char wifi_psk[65];
static char ts_key[128];

static EventGroupHandle_t wifi_events;
#define WIFI_UP BIT0

static microlink_t *ml;
static uint32_t pi_ip;
static uint32_t vip_nbo;
static uint8_t desktop_mac[6];

static atomic_uint vip_packets;
static atomic_bool wake_wanted;
static uint32_t pulses;
static uint32_t drill_pulses;
static uint32_t magic_packets;
static int64_t last_pulse_ms = -AUTO_PULSE_GAP_MS;
static int64_t drill_until_ms;
static bool pi_online;
static bool pi_known;
static int64_t pi_state_since_ms;
static SemaphoreHandle_t pulse_lock;
static uint32_t safe_reboots;
static bool safe_held;
static bool safe_saw_down;
static int64_t safe_since_ms;
static int64_t last_auto_safe_ms = -AUTO_SAFE_GAP_MS;
static int64_t pi_lost_since_ms = -1;
static atomic_bool forcing;
static bool force_safe;
static int force_hold_ms;
static uint32_t forced_offs;
static int64_t force_drop_ms = -1;
static int64_t quiet_until_ms;
static int64_t alive_low_since_ms = -1;

static int64_t now_ms(void) { return esp_timer_get_time() / 1000; }

void wireguardif_rx_dst_hook(uint32_t dst_nbo) {
    if (dst_nbo == vip_nbo) {
        atomic_fetch_add(&vip_packets, 1);
        atomic_store(&wake_wanted, true);
    }
}

static bool drilling(void) { return now_ms() < drill_until_ms; }

static bool pi_alive(void) { return gpio_get_level(ALIVE_PIN) == 1; }
static bool wake_line(void) { return gpio_get_level(WAKE_PIN) == 1; }
static bool safe_asserted(void) { return gpio_get_level(SAFE_PIN) == 1; }

static bool pi_up(void) { return !drilling() && pi_alive(); }

static bool alive_long_low(void) {
    if (pi_alive()) {
        alive_low_since_ms = -1;
        return false;
    }
    if (alive_low_since_ms < 0) alive_low_since_ms = now_ms();
    return now_ms() - alive_low_since_ms >= ALIVE_LOW_OVERRIDES_MS;
}

static void press(int ms) {
    gpio_set_level(WAKE_PIN, 0);
    vTaskDelay(pdMS_TO_TICKS(ms));
    gpio_set_level(WAKE_PIN, 1);
}

static bool pulse_pi(int64_t min_gap_ms) {
    xSemaphoreTake(pulse_lock, portMAX_DELAY);
    bool pressing_running_pi = !drilling() && (pi_alive() || pi_online);
    bool fire = !pressing_running_pi && now_ms() - last_pulse_ms >= min_gap_ms;
    if (fire) {
        last_pulse_ms = now_ms();
        if (drilling()) {
            drill_pulses++;
            ESP_LOGI(TAG, "drill pulse #%lu", (unsigned long)drill_pulses);
        } else {
            press(PULSE_MS);
            pulses++;
            ESP_LOGI(TAG, "pi wake pulse #%lu", (unsigned long)pulses);
        }
    }
    xSemaphoreGive(pulse_lock);
    return fire;
}

static void signal_safe(void) {
    for (int i = 0; i < SAFE_PULSES; i++) {
        gpio_set_level(SAFE_PIN, 1);
        vTaskDelay(pdMS_TO_TICKS(SAFE_PULSE_MS));
        gpio_set_level(SAFE_PIN, 0);
        vTaskDelay(pdMS_TO_TICKS(SAFE_PULSE_MS));
    }
    gpio_set_level(SAFE_PIN, 1);
}

static void raise_safe(void) {
    safe_saw_down = !pi_alive();
    safe_since_ms = now_ms();
    safe_held = true;
    signal_safe();
    safe_reboots++;
    ESP_LOGW(TAG, "safe reboot #%lu", (unsigned long)safe_reboots);
}

static bool safe_reboot(void) {
    if (safe_held) return false;
    raise_safe();
    if (!pi_alive()) pulse_pi(MANUAL_PULSE_GAP_MS);
    return true;
}

static void tend_safe_line(void) {
    if (!safe_held) return;
    if (!pi_alive()) safe_saw_down = true;
    bool booted = safe_saw_down && pi_alive();
    if (booted || now_ms() - safe_since_ms > SAFE_HOLD_MAX_MS) {
        gpio_set_level(SAFE_PIN, 0);
        safe_held = false;
        ESP_LOGI(TAG, "safe line released (%s)", booted ? "pi booted" : "timeout");
    }
}

static bool wait_alive_low(int64_t max_ms) {
    int64_t start = now_ms();
    while (pi_alive()) {
        if (now_ms() - start >= max_ms) return false;
        vTaskDelay(pdMS_TO_TICKS(100));
    }
    return true;
}

static void force_task(void *arg) {
    xSemaphoreTake(pulse_lock, portMAX_DELAY);
    ESP_LOGW(TAG, "forcing pi off (%d ms hold%s)", force_hold_ms, force_safe ? ", then safe boot" : "");
    force_drop_ms = -1;
    int64_t start = now_ms();
    gpio_set_level(WAKE_PIN, 0);
    while (now_ms() - start < force_hold_ms) {
        if (force_drop_ms < 0 && !pi_alive()) force_drop_ms = now_ms() - start;
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    gpio_set_level(WAKE_PIN, 1);
    forced_offs++;
    quiet_until_ms = now_ms() + FORCE_QUIET_MS;
    if (force_safe && wait_alive_low(FORCE_DOWN_WAIT_MS)) {
        vTaskDelay(pdMS_TO_TICKS(FORCE_BOOT_DELAY_MS));
        if (!pi_alive()) {
            raise_safe();
            press(PULSE_MS);
            pulses++;
            last_pulse_ms = now_ms();
            quiet_until_ms = 0;
            ESP_LOGW(TAG, "safe boot pulse sent");
        }
    }
    xSemaphoreGive(pulse_lock);
    atomic_store(&forcing, false);
    vTaskDelete(NULL);
}

static void watch_pi_lost(void) {
    bool lost = pi_known && pi_alive() && !pi_online && !drilling() && !atomic_load(&forcing);
    if (!lost) {
        pi_lost_since_ms = -1;
        return;
    }
    if (pi_lost_since_ms < 0) pi_lost_since_ms = now_ms();
    if (now_ms() - pi_lost_since_ms >= LOST_BEFORE_SAFE_MS && now_ms() - last_auto_safe_ms >= AUTO_SAFE_GAP_MS &&
        safe_reboot()) {
        last_auto_safe_ms = now_ms();
        pi_lost_since_ms = -1;
    }
}

static bool lan_broadcast(struct in_addr *out, struct in_addr *self) {
    esp_netif_t *sta = esp_netif_get_handle_from_ifkey("WIFI_STA_DEF");
    esp_netif_ip_info_t info;
    if (!sta || esp_netif_get_ip_info(sta, &info) != ESP_OK || info.ip.addr == 0) return false;
    out->s_addr = (info.ip.addr & info.netmask.addr) | ~info.netmask.addr;
    self->s_addr = info.ip.addr;
    return true;
}

static bool send_magic(const uint8_t mac[6]) {
    uint8_t pkt[102];
    memset(pkt, 0xff, 6);
    for (int i = 0; i < 16; i++) memcpy(pkt + 6 + i * 6, mac, 6);

    struct in_addr bcast, self;
    if (!lan_broadcast(&bcast, &self)) return false;

    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return false;
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, sizeof(on));
    struct sockaddr_in src = {.sin_family = AF_INET, .sin_addr = self};
    bind(fd, (struct sockaddr *)&src, sizeof(src));

    bool sent = true;
    const uint16_t ports[] = {9, 7};
    for (int i = 0; i < 2; i++) {
        struct sockaddr_in dst = {.sin_family = AF_INET, .sin_port = htons(ports[i]), .sin_addr = bcast};
        if (sendto(fd, pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst)) != sizeof(pkt)) sent = false;
    }
    close(fd);
    if (sent) magic_packets++;
    return sent;
}

static void refresh_pi_state(void) {
    int n = microlink_get_peer_count(ml);
    for (int i = 0; i < n; i++) {
        microlink_peer_info_t info;
        if (microlink_get_peer_info(ml, i, &info) != ESP_OK || info.vpn_ip != pi_ip) continue;
        bool online = info.online && !drilling() && !alive_long_low();
        if (!pi_known || online != pi_online) {
            ESP_LOGI(TAG, "pi %s", online ? "online" : "offline");
            pi_online = online;
            pi_state_since_ms = now_ms();
        }
        pi_known = true;
        return;
    }
}

static void steer_route(void) {
    if (!pi_known) return;
    int64_t held = now_ms() - pi_state_since_ms;
    bool want = ml->routes_enabled;
    if (!pi_online && held >= ADVERTISE_AFTER_OFFLINE_MS) want = true;
    if (pi_online && held >= WITHDRAW_AFTER_ONLINE_MS) want = false;
    if (want != ml->routes_enabled) {
        ESP_LOGI(TAG, "%s %s", want ? "advertising" : "withdrawing", CONFIG_WAKER_VIP "/32");
        ml->routes_enabled = want;
    }
}

static void control_task(void *arg) {
    int64_t disconnected_since = now_ms();
    for (;;) {
        vTaskDelay(pdMS_TO_TICKS(250));
        if (microlink_is_connected(ml)) {
            disconnected_since = now_ms();
            refresh_pi_state();
            steer_route();
            watch_pi_lost();
        } else if (now_ms() - disconnected_since > DISCONNECTED_RESTART_MS) {
            ESP_LOGE(TAG, "tailnet down for 10 min, restarting");
            esp_restart();
        }
        tend_safe_line();
        bool quiet = atomic_load(&forcing) || now_ms() < quiet_until_ms;
        if (atomic_exchange(&wake_wanted, false) && !pi_up() && !quiet) pulse_pi(AUTO_PULSE_GAP_MS);
    }
}

static bool from_tailnet(httpd_req_t *req) {
    struct sockaddr_storage local;
    socklen_t len = sizeof(local);
    int fd = httpd_req_to_sockfd(req);
    if (getsockname(fd, (struct sockaddr *)&local, &len) != 0) return false;
    uint32_t addr;
    if (local.ss_family == AF_INET) {
        addr = ((struct sockaddr_in *)&local)->sin_addr.s_addr;
    } else if (local.ss_family == AF_INET6) {
        const struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)&local;
        if (!IN6_IS_ADDR_V4MAPPED(&v6->sin6_addr)) return false;
        addr = v6->sin6_addr.un.u32_addr[3];
    } else {
        return false;
    }
    return ntohl(addr) == microlink_get_vpn_ip(ml);
}

static esp_err_t refuse(httpd_req_t *req) {
    httpd_resp_set_status(req, "403 Forbidden");
    return httpd_resp_sendstr(req, "tailnet only\n");
}

static int rssi(void) {
    wifi_ap_record_t ap;
    return esp_wifi_sta_get_ap_info(&ap) == ESP_OK ? ap.rssi : 0;
}

static long long drill_left_s(void) { return drilling() ? (drill_until_ms - now_ms()) / 1000 : 0; }
static long long quiet_left_s(void) { return now_ms() < quiet_until_ms ? (quiet_until_ms - now_ms()) / 1000 : 0; }

static esp_err_t health_get(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    struct in_addr bcast, self = {0};
    lan_broadcast(&bcast, &self);
    char body[640];
    snprintf(body, sizeof(body),
             "{\"build\":\"%s\",\"slot\":\"%s\",\"lan_ip\":\"%s\",\"uptime_s\":%lld,\"rssi\":%d,\"pi_online\":%s,\"pi_alive\":%s,\"route\":%s,\"vip_packets\":%u,"
             "\"drill_s\":%lld,\"wake_line\":%s,\"safe_asserted\":%s,\"safe_reboots\":%lu,\"forcing\":%s,"
             "\"forced_offs\":%lu,\"force_drop_ms\":%lld,\"quiet_s\":%lld}\n",
             esp_app_get_elf_sha256_str(), ota_slot(), inet_ntoa(self), now_ms() / 1000, rssi(), pi_online ? "true" : "false", pi_alive() ? "true" : "false",
             ml->routes_enabled ? "true" : "false", atomic_load(&vip_packets), drill_left_s(),
             wake_line() ? "true" : "false", safe_asserted() ? "true" : "false", (unsigned long)safe_reboots,
             atomic_load(&forcing) ? "true" : "false", (unsigned long)forced_offs, force_drop_ms, quiet_left_s());
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_sendstr(req, body);
}

static esp_err_t metrics_get(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    char body[1024];
    snprintf(body, sizeof(body),
             "esp_waker_uptime_seconds %lld\n"
             "esp_waker_wifi_rssi_dbm %d\n"
             "esp_waker_free_heap_bytes %lu\n"
             "esp_waker_pi_online %d\n"
             "esp_waker_pi_alive %d\n"
             "esp_waker_wake_line %d\n"
             "esp_waker_route_advertised %d\n"
             "esp_waker_drill_seconds %lld\n"
             "esp_waker_vip_packets_total %u\n"
             "esp_waker_pi_pulses_total %lu\n"
             "esp_waker_drill_pulses_total %lu\n"
             "esp_waker_magic_packets_total %lu\n"
             "esp_waker_safe_asserted %d\n"
             "esp_waker_safe_reboots_total %lu\n"
             "esp_waker_forcing %d\n"
             "esp_waker_forced_offs_total %lu\n"
             "esp_waker_force_alive_drop_ms %lld\n",
             now_ms() / 1000, rssi(), (unsigned long)esp_get_free_heap_size(), pi_online, pi_alive(), wake_line(),
             ml->routes_enabled, drill_left_s(), atomic_load(&vip_packets), (unsigned long)pulses,
             (unsigned long)drill_pulses, (unsigned long)magic_packets, safe_asserted(),
             (unsigned long)safe_reboots, atomic_load(&forcing), (unsigned long)forced_offs, force_drop_ms);
    httpd_resp_set_type(req, "text/plain; version=0.0.4");
    return httpd_resp_sendstr(req, body);
}

static esp_err_t wake_pi_post(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    if (atomic_load(&forcing)) return httpd_resp_sendstr(req, "busy forcing\n");
    if (pi_up() || (!drilling() && pi_online)) return httpd_resp_sendstr(req, "up\n");
    quiet_until_ms = 0;
    return httpd_resp_sendstr(req, pulse_pi(MANUAL_PULSE_GAP_MS) ? "pulsed\n" : "recently pulsed\n");
}

extern const char open_html[] asm("_binary_open_html_start");

static esp_err_t open_pi_get(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    if (strcmp(req->uri, "/favicon.ico") == 0) return httpd_resp_send_404(req);
    if (!pi_up() && !atomic_load(&forcing)) {
        quiet_until_ms = 0;
        pulse_pi(AUTO_PULSE_GAP_MS);
    }
    httpd_resp_set_type(req, "text/html");
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    return httpd_resp_sendstr(req, open_html);
}

static esp_err_t safe_reboot_post(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    return httpd_resp_sendstr(req, safe_reboot() ? "safe rebooting\n" : "already holding\n");
}

static esp_err_t force_start(httpd_req_t *req, bool safe) {
    if (!from_tailnet(req)) return refuse(req);
    char query[32], value[8];
    int ms = FORCE_HOLD_MS;
    if (httpd_req_get_url_query_str(req, query, sizeof(query)) == ESP_OK &&
        httpd_query_key_value(query, "ms", value, sizeof(value)) == ESP_OK)
        ms = atoi(value);
    if (ms < FORCE_HOLD_MIN_MS) ms = FORCE_HOLD_MIN_MS;
    if (ms > FORCE_HOLD_MAX_MS) ms = FORCE_HOLD_MAX_MS;
    bool idle = false;
    if (!atomic_compare_exchange_strong(&forcing, &idle, true)) return httpd_resp_sendstr(req, "busy\n");
    force_safe = safe;
    force_hold_ms = ms;
    if (xTaskCreate(force_task, "waker_force", 3072, NULL, 5, NULL) != pdPASS) {
        atomic_store(&forcing, false);
        httpd_resp_set_status(req, "503 Service Unavailable");
        return httpd_resp_sendstr(req, "no task\n");
    }
    return httpd_resp_sendstr(req, safe ? "forcing off, then safe boot\n" : "forcing off\n");
}

static esp_err_t force_off_post(httpd_req_t *req) { return force_start(req, false); }
static esp_err_t force_safe_post(httpd_req_t *req) { return force_start(req, true); }

static esp_err_t wake_desktop_post(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    if (send_magic(desktop_mac)) return httpd_resp_sendstr(req, "sent\n");
    httpd_resp_set_status(req, "503 Service Unavailable");
    return httpd_resp_sendstr(req, "no lan\n");
}

static esp_err_t drill_post(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    char query[32], value[8];
    int seconds = 60;
    if (httpd_req_get_url_query_str(req, query, sizeof(query)) == ESP_OK &&
        httpd_query_key_value(query, "seconds", value, sizeof(value)) == ESP_OK)
        seconds = atoi(value);
    if (seconds < 0) seconds = 0;
    if (seconds > MAX_DRILL_S) seconds = MAX_DRILL_S;
    drill_until_ms = now_ms() + seconds * 1000LL;
    ESP_LOGI(TAG, "drill for %d s", seconds);
    return httpd_resp_sendstr(req, "drilling\n");
}

static esp_err_t ota_post(httpd_req_t *req) {
    if (!from_tailnet(req)) return refuse(req);
    if (atomic_load(&forcing) || safe_held) {
        httpd_resp_set_status(req, "409 Conflict");
        return httpd_resp_sendstr(req, "busy with the pi\n");
    }
    return ota_receive(req);
}

static void http_start(void) {
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.lru_purge_enable = true;
    cfg.max_open_sockets = 4;
    cfg.max_uri_handlers = 14;
    cfg.stack_size = 12288;
    cfg.uri_match_fn = httpd_uri_match_wildcard;
    httpd_handle_t server;
    ESP_ERROR_CHECK(httpd_start(&server, &cfg));
    const httpd_uri_t uris[] = {
        {.uri = "/health", .method = HTTP_GET, .handler = health_get},
        {.uri = "/metrics", .method = HTTP_GET, .handler = metrics_get},
        {.uri = "/wake/" CONFIG_WAKER_PI_NAME, .method = HTTP_POST, .handler = wake_pi_post},
        {.uri = "/wake/" CONFIG_WAKER_DESKTOP_NAME, .method = HTTP_POST, .handler = wake_desktop_post},
        {.uri = "/safe-reboot/" CONFIG_WAKER_PI_NAME, .method = HTTP_POST, .handler = safe_reboot_post},
        {.uri = "/force-off/" CONFIG_WAKER_PI_NAME, .method = HTTP_POST, .handler = force_off_post},
        {.uri = "/force-safe/" CONFIG_WAKER_PI_NAME, .method = HTTP_POST, .handler = force_safe_post},
        {.uri = "/drill", .method = HTTP_POST, .handler = drill_post},
        {.uri = "/ota", .method = HTTP_POST, .handler = ota_post},
    };
    for (size_t i = 0; i < sizeof(uris) / sizeof(uris[0]); i++) httpd_register_uri_handler(server, &uris[i]);
    tang_register(server);
    const httpd_uri_t open_pi = {.uri = "/*", .method = HTTP_GET, .handler = open_pi_get};
    httpd_register_uri_handler(server, &open_pi);
}

static void wifi_event(void *arg, esp_event_base_t base, int32_t id, void *data) {
    if (base == WIFI_EVENT && (id == WIFI_EVENT_STA_START || id == WIFI_EVENT_STA_DISCONNECTED)) {
        xEventGroupClearBits(wifi_events, WIFI_UP);
        esp_wifi_connect();
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        xEventGroupSetBits(wifi_events, WIFI_UP);
    }
}

static void wifi_start(void) {
    wifi_events = xEventGroupCreate();
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_create_default_wifi_sta();
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&init));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, wifi_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, wifi_event, NULL));
    wifi_config_t sta = {.sta = {.threshold.authmode = WIFI_AUTH_WPA2_PSK}};
    strncpy((char *)sta.sta.ssid, wifi_ssid, sizeof(sta.sta.ssid) - 1);
    strncpy((char *)sta.sta.password, wifi_psk, sizeof(sta.sta.password) - 1);
    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &sta));
    ESP_ERROR_CHECK(esp_wifi_start());
    ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));
}

static bool load_secrets(void) {
    const esp_partition_t *keys =
        esp_partition_find_first(ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_DATA_NVS_KEYS, NULL);
    nvs_sec_cfg_t sec;
    if (!keys || nvs_flash_read_security_cfg(keys, &sec) != ESP_OK) return false;
    if (nvs_flash_secure_init_partition("waker", &sec) != ESP_OK) return false;
    nvs_handle_t h;
    if (nvs_open_from_partition("waker", "waker", NVS_READONLY, &h) != ESP_OK) return false;
    size_t a = sizeof(wifi_ssid), b = sizeof(wifi_psk), c = sizeof(ts_key);
    bool ok = nvs_get_str(h, "ssid", wifi_ssid, &a) == ESP_OK && nvs_get_str(h, "psk", wifi_psk, &b) == ESP_OK &&
              nvs_get_str(h, "tskey", ts_key, &c) == ESP_OK;
    nvs_close(h);
    return ok;
}

static void pins_init(void) {
    gpio_set_level(WAKE_PIN, 1);
    gpio_config_t wake = {.pin_bit_mask = 1ULL << WAKE_PIN, .mode = GPIO_MODE_INPUT_OUTPUT_OD};
    ESP_ERROR_CHECK(gpio_config(&wake));
    gpio_set_level(WAKE_PIN, 1);
    gpio_config_t alive = {.pin_bit_mask = 1ULL << ALIVE_PIN, .mode = GPIO_MODE_INPUT, .pull_down_en = 1};
    ESP_ERROR_CHECK(gpio_config(&alive));
    gpio_set_level(SAFE_PIN, 0);
    gpio_config_t safe = {.pin_bit_mask = 1ULL << SAFE_PIN, .mode = GPIO_MODE_INPUT_OUTPUT};
    ESP_ERROR_CHECK(gpio_config(&safe));
    gpio_set_level(SAFE_PIN, 0);
}

static void parse_mac(const char *s, uint8_t out[6]) {
    unsigned v[6] = {0};
    sscanf(s, "%x:%x:%x:%x:%x:%x", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]);
    for (int i = 0; i < 6; i++) out[i] = (uint8_t)v[i];
}

void app_main(void) {
    pins_init();
    pulse_lock = xSemaphoreCreateMutex();
    ota_guard();

    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);

    if (!load_secrets()) {
        ESP_LOGE(TAG, "no secrets in the waker partition; flash with esp-waker-flash");
        return;
    }

    pi_ip = microlink_parse_ip(CONFIG_WAKER_PI_IP);
    vip_nbo = htonl(microlink_parse_ip(CONFIG_WAKER_VIP));
    parse_mac(CONFIG_WAKER_DESKTOP_MAC, desktop_mac);

    wifi_start();
    xEventGroupWaitBits(wifi_events, WIFI_UP, pdFALSE, pdTRUE, portMAX_DELAY);

    microlink_config_t cfg = {
        .auth_key = ts_key,
        .device_name = CONFIG_WAKER_HOSTNAME,
        .enable_derp = true,
        .enable_stun = true,
        .enable_disco = true,
        .max_peers = 16,
        .priority_peer_ip = pi_ip,
        .advertise_routes = CONFIG_WAKER_VIP "/32",
    };
    ml = microlink_init(&cfg);
    if (!ml) {
        ESP_LOGE(TAG, "microlink init failed");
        esp_restart();
    }
    ml->routes_enabled = false;
    ESP_ERROR_CHECK(microlink_start(ml));
    if (tang_init() != ESP_OK) ESP_LOGE(TAG, "tang init failed");
    http_start();
    while (!microlink_is_connected(ml)) vTaskDelay(pdMS_TO_TICKS(500));

    char ip[16];
    microlink_ip_to_str(microlink_get_vpn_ip(ml), ip);
    ESP_LOGI(TAG, "tailnet up as %s", ip);
    ota_confirm();

    xTaskCreate(control_task, "waker_ctl", 4096, NULL, 5, NULL);
}
