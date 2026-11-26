/**
 * @file wifi_manager.c
 * @brief Wi-Fi Station Manager with Dynamic Gateway Resolution for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 */

#include "wifi_manager.h"
#include "ping_trigger.h"

#include <string.h>
#include <stdatomic.h>
#include "esp_wifi.h"
#include "esp_event.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/timers.h"

static const char *TAG = "wifi_manager";

#define WIFI_RECONNECT_INITIAL_MS  1000
#define WIFI_RECONNECT_MAX_MS      16000

/* Thread-safe atomic state variables */
static atomic_uint_least32_t s_active_gateway_ip = ATOMIC_VAR_INIT(0);
static atomic_bool           s_is_connected      = ATOMIC_VAR_INIT(false);

/* Network interface and reconnect timer handles */
static esp_netif_t          *s_sta_netif         = NULL;
static TimerHandle_t         s_reconnect_timer   = NULL;
static uint32_t              s_current_backoff_ms = WIFI_RECONNECT_INITIAL_MS;

/**
 * @brief FreeRTOS timer callback executing reconnection attempts with exponential backoff.
 */
static void wifi_reconnect_timer_cb(TimerHandle_t xTimer)
{
    (void)xTimer;
    ESP_LOGI(TAG, "Attempting Wi-Fi reconnection...");
    esp_err_t ret = esp_wifi_connect();
    if (ret != ESP_OK) {
        ESP_LOGW(TAG, "esp_wifi_connect() failed: %s", esp_err_to_name(ret));
    }
}

/**
 * @brief Default system event loop handler hooking ESP_EVENT_ANY_BASE.
 */
static void on_system_event(void *arg, esp_event_base_t event_base,
                            int32_t event_id, void *event_data)
{
    (void)arg;

    if (event_base == WIFI_EVENT) {
        switch (event_id) {
        case WIFI_EVENT_STA_START:
            ESP_LOGI(TAG, "Wi-Fi station started, connecting to AP...");
            esp_wifi_connect();
            break;

        case WIFI_EVENT_STA_CONNECTED:
            ESP_LOGI(TAG, "Associated with AP, awaiting DHCP lease...");
            ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));
            ESP_LOGI(TAG, "Wi-Fi Power Save re-enforced (WIFI_PS_NONE) on STA_CONNECTED");
            break;

        case WIFI_EVENT_STA_DISCONNECTED: {
            wifi_event_sta_disconnected_t *disc = (wifi_event_sta_disconnected_t *)event_data;
            atomic_store(&s_is_connected, false);

            /* Pause ping trigger to prevent unnecessary socket transmission */
            ping_trigger_pause();

            ESP_LOGW(TAG, "Wi-Fi Disconnected (reason %u). Scheduling reconnect in %lu ms...",
                     (unsigned int)(disc ? disc->reason : 0),
                     (unsigned long)s_current_backoff_ms);

            if (s_reconnect_timer != NULL) {
                xTimerStop(s_reconnect_timer, 0);
                xTimerChangePeriod(s_reconnect_timer, pdMS_TO_TICKS(s_current_backoff_ms), 0);
                xTimerStart(s_reconnect_timer, 0);
            }

            /* Exponential backoff: double interval up to 16,000 ms */
            if (s_current_backoff_ms * 2 > WIFI_RECONNECT_MAX_MS) {
                s_current_backoff_ms = WIFI_RECONNECT_MAX_MS;
            } else {
                s_current_backoff_ms *= 2;
            }
            break;
        }

        default:
            break;
        }
    } else if (event_base == IP_EVENT) {
        switch (event_id) {
        case IP_EVENT_STA_GOT_IP: {
            ip_event_got_ip_t *event = (ip_event_got_ip_t *)event_data;
            uint32_t gw_addr = event->ip_info.gw.addr;

            /* Store active gateway in thread-safe atomic variable */
            atomic_store(&s_active_gateway_ip, gw_addr);
            atomic_store(&s_is_connected, true);

            /* Reset reconnect backoff schedule */
            s_current_backoff_ms = WIFI_RECONNECT_INITIAL_MS;
            if (s_reconnect_timer != NULL) {
                xTimerStop(s_reconnect_timer, 0);
            }

            char ip_str[16] = {0};
            char gw_str[16] = {0};
            esp_ip4addr_ntoa(&event->ip_info.ip, ip_str, sizeof(ip_str));
            esp_ip4addr_ntoa(&event->ip_info.gw, gw_str, sizeof(gw_str));

            ESP_LOGI(TAG, "Wi-Fi Connected. IP: %s, GW: %s", ip_str, gw_str);

            /* Re-enforce WIFI_PS_NONE after DHCP completion to guarantee zero modem sleep */
            ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));

            /* If target_mode is auto (0), notify ping trigger to target this gateway */
            if (ping_trigger_get_target_mode() == 0) {
                ping_trigger_set_target(0);
            }

            /* Resume ping trigger engine */
            ping_trigger_resume();
            break;
        }

        case IP_EVENT_STA_LOST_IP:
            ESP_LOGW(TAG, "Wi-Fi lost DHCP IP lease");
            atomic_store(&s_is_connected, false);
            ping_trigger_pause();
            break;

        default:
            break;
        }
    }
}

esp_err_t wifi_manager_init(const char *ssid, const char *password)
{
    if (ssid == NULL || strlen(ssid) == 0) {
        ESP_LOGE(TAG, "Invalid SSID supplied");
        return ESP_ERR_INVALID_ARG;
    }

    /* Initialize netif and default event loop if not yet initialized */
    esp_err_t ret = esp_netif_init();
    if (ret != ESP_OK && ret != ESP_ERR_INVALID_STATE) {
        ESP_LOGE(TAG, "esp_netif_init failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ret = esp_event_loop_create_default();
    if (ret != ESP_OK && ret != ESP_ERR_INVALID_STATE) {
        ESP_LOGE(TAG, "esp_event_loop_create_default failed: %s", esp_err_to_name(ret));
        return ret;
    }

    if (s_sta_netif == NULL) {
        s_sta_netif = esp_netif_create_default_wifi_sta();
        if (s_sta_netif == NULL) {
            ESP_LOGE(TAG, "Failed to create default Wi-Fi STA netif");
            return ESP_FAIL;
        }
    }

    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    ret = esp_wifi_init(&cfg);
    if (ret != ESP_OK && ret != ESP_ERR_INVALID_STATE) {
        ESP_LOGE(TAG, "esp_wifi_init failed: %s", esp_err_to_name(ret));
        return ret;
    }

    /* Create reconnection timer */
    if (s_reconnect_timer == NULL) {
        s_reconnect_timer = xTimerCreate("wifi_reconn",
                                         pdMS_TO_TICKS(WIFI_RECONNECT_INITIAL_MS),
                                         pdFALSE,
                                         NULL,
                                         wifi_reconnect_timer_cb);
        if (s_reconnect_timer == NULL) {
            ESP_LOGE(TAG, "Failed to create FreeRTOS reconnection timer");
            return ESP_ERR_NO_MEM;
        }
    }

    /* Register event handler for ESP_EVENT_ANY_BASE on default loop */
    ret = esp_event_handler_instance_register(ESP_EVENT_ANY_BASE,
                                              ESP_EVENT_ANY_ID,
                                              &on_system_event,
                                              NULL,
                                              NULL);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "Failed to register event handler: %s", esp_err_to_name(ret));
        return ret;
    }

    wifi_config_t wifi_config;
    memset(&wifi_config, 0, sizeof(wifi_config));
    strncpy((char *)wifi_config.sta.ssid, ssid, sizeof(wifi_config.sta.ssid) - 1);

    if (password != NULL && strlen(password) > 0) {
        strncpy((char *)wifi_config.sta.password, password, sizeof(wifi_config.sta.password) - 1);
        wifi_config.sta.threshold.authmode = WIFI_AUTH_WPA2_PSK;
    } else {
        wifi_config.sta.threshold.authmode = WIFI_AUTH_OPEN;
    }

    /* Support WPA3-Personal with SAE */
    wifi_config.sta.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;

    ret = esp_wifi_set_mode(WIFI_MODE_STA);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_set_mode failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ret = esp_wifi_set_config(WIFI_IF_STA, &wifi_config);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_set_config failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ret = esp_wifi_start();
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_start failed: %s", esp_err_to_name(ret));
        return ret;
    }

    /*
     * CRITICAL: Disable Wi-Fi power save mode.
     * Required for high-rate (20 / 50 / 100 Hz) CSI cadence without RF modem sleep latency.
     */
    ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));
    ESP_LOGI(TAG, "Wi-Fi Power Save disabled (WIFI_PS_NONE) for high-cadence CSI");

    return ESP_OK;
}

uint32_t wifi_manager_get_gateway_ip(void)
{
    return atomic_load(&s_active_gateway_ip);
}

bool wifi_manager_is_connected(void)
{
    return atomic_load(&s_is_connected);
}

int8_t wifi_manager_get_rssi(void)
{
    if (!atomic_load(&s_is_connected)) {
        return -127;
    }

    wifi_ap_record_t ap_info;
    if (esp_wifi_sta_get_ap_info(&ap_info) == ESP_OK) {
        return ap_info.rssi;
    }

    return -127;
}

esp_err_t wifi_manager_reconfigure(const char *ssid, const char *password)
{
    if (ssid == NULL || strlen(ssid) == 0) {
        return ESP_ERR_INVALID_ARG;
    }

    ESP_LOGI(TAG, "Reconfiguring Wi-Fi STA: SSID=\"%s\"", ssid);
    esp_wifi_disconnect();

    wifi_config_t wifi_cfg;
    memset(&wifi_cfg, 0, sizeof(wifi_cfg));
    strncpy((char *)wifi_cfg.sta.ssid, ssid, sizeof(wifi_cfg.sta.ssid) - 1);
    if (password != NULL && strlen(password) > 0) {
        strncpy((char *)wifi_cfg.sta.password, password, sizeof(wifi_cfg.sta.password) - 1);
        wifi_cfg.sta.threshold.authmode = WIFI_AUTH_WPA2_PSK;
    } else {
        wifi_cfg.sta.threshold.authmode = WIFI_AUTH_OPEN;
    }
    wifi_cfg.sta.pmf_cfg.capable  = true;
    wifi_cfg.sta.pmf_cfg.required = false;

    esp_err_t ret = esp_wifi_set_config(WIFI_IF_STA, &wifi_cfg);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_set_config failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));
    s_current_backoff_ms = WIFI_RECONNECT_INITIAL_MS;
    return esp_wifi_connect();
}
