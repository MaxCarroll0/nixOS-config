idf_component_register(
    SRCS "main.c" "tang.c" "ota.c"
    INCLUDE_DIRS "."
    REQUIRES microlink app_update esp_app_format nvs_flash esp_wifi esp_netif esp_event esp_http_server esp_timer driver lwip mbedtls
    EMBED_TXTFILES "open.html")
