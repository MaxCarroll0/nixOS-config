#pragma once

#include "esp_http_server.h"

void ota_guard(void);
void ota_confirm(void);
const char *ota_slot(void);
esp_err_t ota_receive(httpd_req_t *req);
