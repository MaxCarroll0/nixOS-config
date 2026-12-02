// Tang server (draft-mccallum-tang): P-521 ES512 advertisement and ECMR recovery, keys in NVS.

#include "tang.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "esp_log.h"
#include "esp_netif.h"
#include "lwip/sockets.h"
#include "esp_random.h"
#include "mbedtls/ecdsa.h"
#include "mbedtls/ecp.h"
#include "mbedtls/sha1.h"
#include "mbedtls/sha256.h"
#include "mbedtls/sha512.h"
#include "nvs.h"

#define COORD 66
#define POINT (1 + 2 * COORD)
#define B64(n) (((n) * 4 + 2) / 3)

static const char *TAG = "tang";

typedef struct {
    mbedtls_mpi d;
    mbedtls_ecp_point q;
    char x[B64(COORD) + 1];
    char y[B64(COORD) + 1];
    char thp1[B64(20) + 1];
    char thp256[B64(32) + 1];
} tang_key;

static mbedtls_ecp_group grp;
static tang_key sig, exc;
static char *adv;
static size_t adv_len;

static int rng(void *ctx, unsigned char *buf, size_t len) {
    (void)ctx;
    esp_fill_random(buf, len);
    return 0;
}

static size_t b64url(const unsigned char *in, size_t len, char *out) {
    static const char a[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    size_t o = 0;
    for (size_t i = 0; i < len; i += 3) {
        uint32_t v = in[i] << 16 | (i + 1 < len ? in[i + 1] << 8 : 0) | (i + 2 < len ? in[i + 2] : 0);
        out[o++] = a[v >> 18 & 63];
        out[o++] = a[v >> 12 & 63];
        if (i + 1 < len) out[o++] = a[v >> 6 & 63];
        if (i + 2 < len) out[o++] = a[v & 63];
    }
    out[o] = 0;
    return o;
}

static int b64url_val(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '-') return 62;
    if (c == '_') return 63;
    return -1;
}

static int unb64url(const char *in, size_t len, unsigned char *out, size_t cap) {
    size_t o = 0;
    uint32_t acc = 0;
    int bits = 0;
    for (size_t i = 0; i < len; i++) {
        int v = b64url_val(in[i]);
        if (v < 0) return -1;
        acc = acc << 6 | v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            if (o == cap) return -1;
            out[o++] = acc >> bits & 0xff;
        }
    }
    return o;
}

static void point_coords(const mbedtls_ecp_point *p, char *x, char *y) {
    unsigned char raw[POINT];
    size_t n;
    mbedtls_ecp_point_write_binary(&grp, p, MBEDTLS_ECP_PF_UNCOMPRESSED, &n, raw, sizeof raw);
    b64url(raw + 1, COORD, x);
    b64url(raw + 1 + COORD, COORD, y);
}

static void thumbprints(tang_key *k) {
    char canon[64 + 2 * B64(COORD)];
    int n = snprintf(canon, sizeof canon, "{\"crv\":\"P-521\",\"kty\":\"EC\",\"x\":\"%s\",\"y\":\"%s\"}", k->x, k->y);
    unsigned char h1[20], h256[32];
    mbedtls_sha1((const unsigned char *)canon, n, h1);
    mbedtls_sha256((const unsigned char *)canon, n, h256, 0);
    b64url(h1, sizeof h1, k->thp1);
    b64url(h256, sizeof h256, k->thp256);
}

static esp_err_t load_key(nvs_handle_t h, const char *name, tang_key *k) {
    mbedtls_mpi_init(&k->d);
    mbedtls_ecp_point_init(&k->q);
    unsigned char raw[COORD];
    size_t len = sizeof raw;
    if (nvs_get_blob(h, name, raw, &len) == ESP_OK && len == COORD) {
        mbedtls_mpi_read_binary(&k->d, raw, COORD);
        if (mbedtls_ecp_mul(&grp, &k->q, &k->d, &grp.G, rng, NULL) != 0) return ESP_FAIL;
    } else {
        if (mbedtls_ecp_gen_keypair(&grp, &k->d, &k->q, rng, NULL) != 0) return ESP_FAIL;
        mbedtls_mpi_write_binary(&k->d, raw, COORD);
        ESP_ERROR_CHECK(nvs_set_blob(h, name, raw, COORD));
        ESP_ERROR_CHECK(nvs_commit(h));
        ESP_LOGI(TAG, "generated %s key", name);
    }
    point_coords(&k->q, k->x, k->y);
    thumbprints(k);
    return ESP_OK;
}

static esp_err_t build_adv(void) {
    char payload[768];
    int pn = snprintf(payload, sizeof payload,
                      "{\"keys\":["
                      "{\"alg\":\"ES512\",\"crv\":\"P-521\",\"key_ops\":[\"sign\",\"verify\"],\"kty\":\"EC\",\"x\":\"%s\",\"y\":\"%s\"},"
                      "{\"alg\":\"ECMR\",\"crv\":\"P-521\",\"key_ops\":[\"deriveKey\"],\"kty\":\"EC\",\"x\":\"%s\",\"y\":\"%s\"}"
                      "]}",
                      sig.x, sig.y, exc.x, exc.y);
    static const char protected_json[] = "{\"alg\":\"ES512\",\"cty\":\"jwk-set+json\"}";

    char *input = malloc(B64(sizeof protected_json) + 1 + B64(pn) + 1);
    size_t in = b64url((const unsigned char *)protected_json, sizeof protected_json - 1, input);
    input[in++] = '.';
    in += b64url((const unsigned char *)payload, pn, input + in);

    unsigned char hash[64];
    mbedtls_sha512((const unsigned char *)input, in, hash, 0);
    mbedtls_mpi r, s;
    mbedtls_mpi_init(&r);
    mbedtls_mpi_init(&s);
    unsigned char rs[2 * COORD];
    int err = mbedtls_ecdsa_sign(&grp, &r, &s, &sig.d, hash, sizeof hash, rng, NULL);
    if (err == 0) {
        mbedtls_mpi_write_binary(&r, rs, COORD);
        mbedtls_mpi_write_binary(&s, rs + COORD, COORD);
    }
    mbedtls_mpi_free(&r);
    mbedtls_mpi_free(&s);
    if (err != 0) {
        free(input);
        return ESP_FAIL;
    }

    char sig64[B64(2 * COORD) + 1];
    b64url(rs, sizeof rs, sig64);
    char *dot = strchr(input, '.');
    *dot = 0;
    size_t cap = in + sizeof sig64 + 64;
    adv = malloc(cap);
    adv_len = snprintf(adv, cap, "{\"payload\":\"%s\",\"protected\":\"%s\",\"signature\":\"%s\"}", dot + 1, input, sig64);
    free(input);
    return ESP_OK;
}

esp_err_t tang_init(void) {
    mbedtls_ecp_group_init(&grp);
    if (mbedtls_ecp_group_load(&grp, MBEDTLS_ECP_DP_SECP521R1) != 0) return ESP_FAIL;
    nvs_handle_t h;
    esp_err_t err = nvs_open("tang", NVS_READWRITE, &h);
    if (err != ESP_OK) return err;
    err = load_key(h, "sig", &sig);
    if (err == ESP_OK) err = load_key(h, "exc", &exc);
    nvs_close(h);
    if (err == ESP_OK) err = build_adv();
    if (err == ESP_OK) ESP_LOGI(TAG, "exchange key %s", exc.thp256);
    return err;
}

static uint32_t v4_of(const struct sockaddr_storage *a) {
    if (a->ss_family == AF_INET) return ((const struct sockaddr_in *)a)->sin_addr.s_addr;
    if (a->ss_family == AF_INET6) {
        const struct sockaddr_in6 *v6 = (const struct sockaddr_in6 *)a;
        const uint32_t *w = (const uint32_t *)&v6->sin6_addr;
        if (w[0] == 0 && w[1] == 0 && w[2] == htonl(0xffff)) return w[3];
    }
    return 0;
}

static bool allowed_client(uint32_t peer) {
    char list[] = CONFIG_WAKER_TANG_CLIENTS;
    for (char *tok = strtok(list, ","); tok; tok = strtok(NULL, ","))
        if (peer && inet_addr(tok) == peer) return true;
    return false;
}

static bool from_lan_client(httpd_req_t *req) {
    int fd = httpd_req_to_sockfd(req);
    struct sockaddr_storage peer, local;
    socklen_t pl = sizeof peer, ll = sizeof local;
    if (getpeername(fd, (struct sockaddr *)&peer, &pl) != 0 || getsockname(fd, (struct sockaddr *)&local, &ll) != 0)
        return false;
    esp_netif_t *sta = esp_netif_get_handle_from_ifkey("WIFI_STA_DEF");
    esp_netif_ip_info_t info;
    if (!sta || esp_netif_get_ip_info(sta, &info) != ESP_OK || info.ip.addr == 0) return false;
    return v4_of(&local) == info.ip.addr && allowed_client(v4_of(&peer));
}

static esp_err_t forbidden(httpd_req_t *req) {
    httpd_resp_set_status(req, "403 Forbidden");
    return httpd_resp_sendstr(req, "lan only\n");
}

static esp_err_t adv_get(httpd_req_t *req) {
    if (!from_lan_client(req)) return forbidden(req);
    if (!adv) return httpd_resp_send_err(req, HTTPD_500_INTERNAL_SERVER_ERROR, "no keys");
    httpd_resp_set_type(req, "application/jose+json");
    return httpd_resp_send(req, adv, adv_len);
}

static const char *json_str(const char *body, const char *key, size_t *len) {
    char pat[16];
    snprintf(pat, sizeof pat, "\"%s\"", key);
    const char *p = strstr(body, pat);
    if (!p) return NULL;
    p += strlen(pat);
    while (*p == ' ' || *p == ':') p++;
    if (*p++ != '"') return NULL;
    const char *end = strchr(p, '"');
    if (!end) return NULL;
    *len = end - p;
    return p;
}

static esp_err_t rec_post(httpd_req_t *req) {
    if (!from_lan_client(req)) return forbidden(req);
    const char *kid = req->uri + strlen("/rec/");
    if (!adv || (strcmp(kid, exc.thp256) != 0 && strcmp(kid, exc.thp1) != 0))
        return httpd_resp_send_err(req, HTTPD_404_NOT_FOUND, "unknown key");

    char body[512];
    if (req->content_len >= sizeof body) return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "too large");
    int got = 0;
    while (got < (int)req->content_len) {
        int n = httpd_req_recv(req, body + got, req->content_len - got);
        if (n <= 0) return ESP_FAIL;
        got += n;
    }
    body[got] = 0;

    size_t xl, yl;
    const char *x = json_str(body, "x", &xl);
    const char *y = json_str(body, "y", &yl);
    unsigned char raw[POINT];
    raw[0] = 0x04;
    if (!x || !y || unb64url(x, xl, raw + 1, COORD) != COORD || unb64url(y, yl, raw + 1 + COORD, COORD) != COORD)
        return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "bad jwk");

    mbedtls_ecp_point in, out;
    mbedtls_ecp_point_init(&in);
    mbedtls_ecp_point_init(&out);
    int err = mbedtls_ecp_point_read_binary(&grp, &in, raw, sizeof raw);
    if (err == 0) err = mbedtls_ecp_check_pubkey(&grp, &in);
    if (err == 0) err = mbedtls_ecp_mul(&grp, &out, &exc.d, &in, rng, NULL);
    char ox[B64(COORD) + 1], oy[B64(COORD) + 1];
    if (err == 0) point_coords(&out, ox, oy);
    mbedtls_ecp_point_free(&in);
    mbedtls_ecp_point_free(&out);
    if (err != 0) return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "bad point");

    char resp[320];
    int n = snprintf(resp, sizeof resp,
                     "{\"alg\":\"ECMR\",\"crv\":\"P-521\",\"key_ops\":[\"deriveKey\"],\"kty\":\"EC\",\"x\":\"%s\",\"y\":\"%s\"}", ox, oy);
    httpd_resp_set_type(req, "application/jwk+json");
    return httpd_resp_send(req, resp, n);
}

void tang_register(httpd_handle_t server) {
    const httpd_uri_t uris[] = {
        {.uri = "/adv", .method = HTTP_GET, .handler = adv_get},
        {.uri = "/adv/", .method = HTTP_GET, .handler = adv_get},
        {.uri = "/rec/*", .method = HTTP_POST, .handler = rec_post},
    };
    for (size_t i = 0; i < sizeof(uris) / sizeof(uris[0]); i++) httpd_register_uri_handler(server, &uris[i]);
}
