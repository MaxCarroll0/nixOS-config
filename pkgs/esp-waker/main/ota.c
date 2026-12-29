// Firmware updates over HTTP: writes the idle slot, checks the signature, rolls back unless confirmed.

#include "ota.h"

#include <stdlib.h>

#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"

static const char *TAG = "ota";

#define CONFIRM_WITHIN_US (5 * 60 * 1000000LL)
#define RESTART_DELAY_US 1000000LL
#define CHUNK 4096
#define MAX_RECV_TIMEOUTS 6

static esp_timer_handle_t confirm_deadline;

static void restart(void *arg) { esp_restart(); }

static esp_timer_handle_t restart_after(const char *name, int64_t us) {
    esp_timer_handle_t timer;
    const esp_timer_create_args_t args = {.callback = restart, .name = name};
    ESP_ERROR_CHECK(esp_timer_create(&args, &timer));
    ESP_ERROR_CHECK(esp_timer_start_once(timer, us));
    return timer;
}

static bool unconfirmed(void) {
    esp_ota_img_states_t state;
    return esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK &&
           state == ESP_OTA_IMG_PENDING_VERIFY;
}

void ota_guard(void) {
    if (unconfirmed()) confirm_deadline = restart_after("ota_confirm", CONFIRM_WITHIN_US);
}

void ota_confirm(void) {
    if (!confirm_deadline) return;
    esp_timer_stop(confirm_deadline);
    ESP_ERROR_CHECK(esp_ota_mark_app_valid_cancel_rollback());
    ESP_LOGI(TAG, "update confirmed");
}

const char *ota_slot(void) { return esp_ota_get_running_partition()->label; }

static esp_err_t fail(httpd_req_t *req, const char *status, esp_err_t err) {
    ESP_LOGE(TAG, "%s: %s", status, esp_err_to_name(err));
    httpd_resp_set_status(req, status);
    httpd_resp_set_hdr(req, "Connection", "close");
    httpd_resp_sendstr(req, esp_err_to_name(err));
    return ESP_FAIL;
}

static esp_err_t copy_body(httpd_req_t *req, esp_ota_handle_t ota) {
    char *chunk = malloc(CHUNK);
    if (!chunk) return ESP_ERR_NO_MEM;
    esp_err_t err = ESP_OK;
    int timeouts = 0;
    for (size_t left = req->content_len; left > 0 && err == ESP_OK;) {
        int n = httpd_req_recv(req, chunk, left < CHUNK ? left : CHUNK);
        if (n == HTTPD_SOCK_ERR_TIMEOUT && ++timeouts < MAX_RECV_TIMEOUTS) continue;
        if (n <= 0) {
            err = ESP_ERR_TIMEOUT;
            break;
        }
        timeouts = 0;
        left -= n;
        err = esp_ota_write(ota, chunk, n);
    }
    free(chunk);
    return err;
}

esp_err_t ota_receive(httpd_req_t *req) {
    const esp_partition_t *slot = esp_ota_get_next_update_partition(NULL);
    if (!slot) return fail(req, "500 Internal Server Error", ESP_ERR_NOT_FOUND);
    if (req->content_len == 0 || req->content_len > slot->size)
        return fail(req, "413 Content Too Large", ESP_ERR_INVALID_SIZE);

    esp_ota_handle_t ota;
    esp_err_t err = esp_ota_begin(slot, OTA_WITH_SEQUENTIAL_WRITES, &ota);
    if (err != ESP_OK) return fail(req, "503 Service Unavailable", err);
    err = copy_body(req, ota);
    if (err != ESP_OK) {
        esp_ota_abort(ota);
        return fail(req, "400 Bad Request", err);
    }
    err = esp_ota_end(ota);
    if (err == ESP_OK) err = esp_ota_set_boot_partition(slot);
    if (err != ESP_OK) return fail(req, "422 Unprocessable Content", err);

    httpd_resp_sendstr(req, "restarting\n");
    restart_after("ota_restart", RESTART_DELAY_US);
    return ESP_OK;
}
