// Tang server interface for the waker's HTTP API.

#pragma once

#include "esp_err.h"
#include "esp_http_server.h"

esp_err_t tang_init(void);
void tang_register(httpd_handle_t server);
