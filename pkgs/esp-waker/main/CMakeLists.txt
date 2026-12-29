idf_component_register(
    SRCS "main.c" "tang.c"
    INCLUDE_DIRS "."
    REQUIRES microlink nvs_flash esp_wifi esp_netif esp_event esp_http_server esp_timer driver lwip mbedtls
    EMBED_TXTFILES "open.html")
