idf_component_register(SRCS "main.c" "ds4_bt.c" "avsec.c"
                       INCLUDE_DIRS "."
                       REQUIRES bt nvs_flash esp_wifi esp_netif esp_event esp_driver_gpio
                                esp_partition spi_flash esp_timer lwip)
