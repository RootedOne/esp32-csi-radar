/**
 * @file app_main.c
 * @brief Top-Level Application Orchestrator for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 * Orchestrates clean boot sequence: NVS -> Transports (UART/UDP) -> Command Handler ->
 * Wi-Fi Manager -> Ping Trigger -> CSI Engine -> Telemetry Engine.
 */

#include <stdio.h>
#include <string.h>
#include <stdarg.h>

#include "nvs_flash.h"
#include "esp_log.h"
#include "esp_system.h"
#include "esp_netif.h"
#include "esp_event.h"
#include "esp_timer.h"

#include "nvs_config.h"
#include "transport_uart.h"
#include "transport_udp.h"
#include "cmd_handler.h"
#include "wifi_manager.h"
#include "ping_trigger.h"
#include "csi_engine.h"
#include "telemetry.h"

static const char *TAG = "app_main";

static __thread bool s_in_log_hook = false;
static uint32_t s_log_seq = 0;

/**
 * @brief Custom vprintf hook routing ESP_LOG* messages into 0x05 LOG_MSG COBS frames.
 * Guaranteed recursion-safe and non-blocking so CSI_DATA streaming is never starved.
 */
static int binary_log_vprintf(const char *fmt, va_list args)
{
    if (s_in_log_hook) {
        return 0; /* Guard against recursion */
    }
    s_in_log_hook = true;

    char msg_buf[161];
    int len = vsnprintf(msg_buf, sizeof(msg_buf), fmt, args);
    if (len <= 0) {
        s_in_log_hook = false;
        return 0;
    }

    /* Strip trailing newlines/carriage returns */
    while (len > 0 && (msg_buf[len - 1] == '\n' || msg_buf[len - 1] == '\r')) {
        msg_buf[--len] = '\0';
    }

    if (len == 0) {
        s_in_log_hook = false;
        return 0;
    }

    /* Truncate to max 160 bytes */
    if (len > 160) {
        len = 160;
        msg_buf[len] = '\0';
    }

    /* Detect log level: 0=ERR, 1=WARN, 2=INFO, 3=DEBUG */
    uint8_t level = 2; /* Default INFO */
    const char *p = msg_buf;
    if (p[0] == '\033') {
        while (*p && *p != 'm') p++;
        if (*p == 'm') p++;
    }
    if (p[0] == 'E' && p[1] == ' ') {
        level = 0;
    } else if (p[0] == 'W' && p[1] == ' ') {
        level = 1;
    } else if (p[0] == 'I' && p[1] == ' ') {
        level = 2;
    } else if (p[0] == 'D' && p[1] == ' ') {
        level = 3;
    }

    /* Construct packet: [log_packet_header_t (15B)] + [msg (len)] + [crc16 (2B)] */
    uint8_t packet[sizeof(log_packet_header_t) + 160 + sizeof(uint16_t)];
    log_packet_header_t *hdr = (log_packet_header_t *)packet;
    hdr->magic[0]        = PROTOCOL_MAGIC_BYTE0;
    hdr->magic[1]        = PROTOCOL_MAGIC_BYTE1;
    hdr->packet_type     = PKT_TYPE_LOG_MSG;
    hdr->version         = PROTOCOL_VERSION;
    hdr->sequence_number = ++s_log_seq;
    hdr->level           = level;
    hdr->uptime_ms       = (uint32_t)(esp_timer_get_time() / 1000ULL);
    hdr->msg_len         = (uint16_t)len;

    memcpy(&packet[sizeof(log_packet_header_t)], msg_buf, len);

    size_t crc_scope = sizeof(log_packet_header_t) + len;
    uint16_t crc = crc16_ccitt_false(packet, crc_scope);
    packet[crc_scope]     = (uint8_t)(crc & 0xFF);
    packet[crc_scope + 1] = (uint8_t)((crc >> 8) & 0xFF);

    size_t total_len = crc_scope + 2;

    /* Non-blocking dispatch over active transport */
    transport_dispatch_log(packet, total_len);

    s_in_log_hook = false;
    return len;
}

void app_main(void)
{
    /* 1. Initialize Non-Volatile Storage (NVS) & Load Persistent Config */
    esp_err_t ret = nvs_flash_init();
    if (ret == ESP_ERR_NVS_NO_FREE_PAGES || ret == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_LOGW(TAG, "NVS partition truncated or reformatted. Erasing...");
        ESP_ERROR_CHECK(nvs_flash_erase());
        ret = nvs_flash_init();
    }
    ESP_ERROR_CHECK(ret);

    ESP_ERROR_CHECK(nvs_config_init());
    const csi_nvs_config_t *cfg = nvs_config_get();

    /* Initialize TCP/IP stack and default system event loop */
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());

    /* 2. Initialize Dual-Mode Transports */
    ESP_ERROR_CHECK(transport_uart_init());
    ESP_ERROR_CHECK(transport_udp_init());
    transport_set_mode((transport_mode_t)cfg->transport_mode);

    /* 3. Install binary framed log hook */
    esp_log_set_vprintf(binary_log_vprintf);
    esp_log_level_set("*", ESP_LOG_INFO);

    ESP_LOGI(TAG, "Step 1/7: NVS Flash & persistent config initialized");
    ESP_LOGI(TAG, "Step 2/7: Transports initialized (UART @ %d baud, mode %u)",
             TRANSPORT_UART_BAUD_RATE, cfg->transport_mode);

    /* 4. Initialize Command Ingestion & State Machine */
    ESP_ERROR_CHECK(cmd_handler_init());
    ESP_LOGI(TAG, "Step 3/7: Command ingestion state machine active");

    /* 5. Initialize Wi-Fi Manager with stored SSID/Password */
    ESP_ERROR_CHECK(wifi_manager_init(cfg->wifi_ssid, cfg->wifi_pass));
    ESP_LOGI(TAG, "Step 4/7: Wi-Fi STA manager started (SSID: \"%s\")", cfg->wifi_ssid);

    /* 6. Initialize Active Probing Ping Trigger Engine */
    ESP_ERROR_CHECK(ping_trigger_init());
    ping_trigger_set_rate(cfg->sample_rate_hz);
    if (cfg->probe_ip != 0) {
        ping_trigger_set_target(cfg->probe_ip);
    }
    ESP_LOGI(TAG, "Step 5/7: Ping trigger engine initialized (%u Hz)", cfg->sample_rate_hz);

    /* 7. Initialize Wi-Fi Baseband CSI Capture Engine */
    ESP_ERROR_CHECK(csi_engine_init());
    ESP_LOGI(TAG, "Step 6/7: Wi-Fi CSI capture engine active (152-byte frames)");

    /* 8. Initialize Node Status Telemetry Engine */
    ESP_ERROR_CHECK(telemetry_init());
    ESP_LOGI(TAG, "Step 7/7: Telemetry engine online (43-byte NODE_STATUS @ 1.0 Hz)");

    ESP_LOGI(TAG, "=== ESP32-C6 CSI Node Fully Operational ===");
}
