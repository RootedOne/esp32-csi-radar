/**
 * @file telemetry.c
 * @brief Node Status Telemetry Engine for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 */

#include "telemetry.h"
#include "wire_protocol.h"
#include "cmd_handler.h"
#include "csi_engine.h"
#include "ping_trigger.h"
#include "transport_uart.h"
#include "wifi_manager.h"

#include <string.h>
#include <stdatomic.h>

#include "esp_log.h"
#include "esp_timer.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"

static const char *TAG = "telemetry";

static TaskHandle_t          s_telemetry_task_handle = NULL;
static SemaphoreHandle_t     s_telemetry_mutex       = NULL;
static atomic_uint_least32_t s_telemetry_seq         = ATOMIC_VAR_INIT(0);

esp_err_t telemetry_emit_now(void)
{
    if (s_telemetry_mutex != NULL) {
        if (xSemaphoreTake(s_telemetry_mutex, pdMS_TO_TICKS(50)) != pdTRUE) {
            return ESP_ERR_TIMEOUT;
        }
    }

    node_status_packet_t packet;
    memset(&packet, 0, sizeof(packet));

    /* Byte 0-1: Magic 0xC5, 0x11 */
    packet.magic[0] = PROTOCOL_MAGIC_BYTE0;
    packet.magic[1] = PROTOCOL_MAGIC_BYTE1;

    /* Byte 2: Packet Type 0x03 (NODE_STATUS) */
    packet.packet_type = PKT_TYPE_NODE_STATUS;

    /* Byte 3: Protocol Version 0x01 */
    packet.version = PROTOCOL_VERSION;

    /* Byte 4-7: Telemetry Sequence Counter (Little-Endian uint32) */
    packet.sequence_number = atomic_fetch_add(&s_telemetry_seq, 1);

    /* Byte 8-15: Monotonic Microsecond Timestamp (Little-Endian uint64) */
    uint64_t ts_us = (uint64_t)esp_timer_get_time();
    packet.timestamp_us = ts_us;

    /* Byte 16-19: Free Internal Heap in bytes (Little-Endian uint32) */
    packet.heap_free = esp_get_free_heap_size();

    /* Byte 20-27: System Uptime in milliseconds (Little-Endian uint64) */
    packet.uptime_ms = ts_us / 1000ULL;

    /* Byte 28: Wi-Fi RSSI (int8) */
    packet.wifi_rssi = (int8_t)wifi_manager_get_rssi();

    /* Byte 29-30: Actual Measured CSI Rate in Hz (Little-Endian uint16) */
    packet.actual_hz = csi_engine_get_measured_rate();

    /* Byte 31-34: Cumulative Dropped CSI Frames (Little-Endian uint32) */
    packet.dropped_frames = csi_engine_get_dropped_frames();

    /* Byte 35: Active Transport Mode (uint8) */
    packet.transport_mode = (uint8_t)transport_get_mode();

    /* Byte 36-39: Active Target IPv4 Gateway Address (Little-Endian uint32) */
    packet.active_gateway_ip = ping_trigger_get_target();

    /* Byte 40: Target Resolution Mode (uint8: 0=Auto GW, 1=Manual) */
    packet.target_mode = ping_trigger_get_target_mode();

    /* Byte 41-42: CRC-16/CCITT-FALSE Checksum across bytes 0 to 40 (Little-Endian uint16) */
    packet.crc16 = crc16_ccitt_false((const uint8_t *)&packet, offsetof(node_status_packet_t, crc16));

    if (s_telemetry_mutex != NULL) {
        xSemaphoreGive(s_telemetry_mutex);
    }

    return transport_dispatch((const uint8_t *)&packet, sizeof(packet));
}

/**
 * @brief Dedicated background task emitting NODE_STATUS frames at a 1.0 Hz cadence.
 */
static void telemetry_task(void *pvParameters)
{
    (void)pvParameters;
    TickType_t xLastWakeTime = xTaskGetTickCount();

    ESP_LOGI(TAG, "Heartbeat telemetry task started (1.0 Hz cadence)");

    while (1) {
        /* Exact 1000 ms periodic pacing without drift */
        vTaskDelayUntil(&xLastWakeTime, pdMS_TO_TICKS(1000));
        telemetry_emit_now();
    }
}

esp_err_t telemetry_init(void)
{
    if (s_telemetry_mutex == NULL) {
        s_telemetry_mutex = xSemaphoreCreateMutex();
        if (s_telemetry_mutex == NULL) {
            ESP_LOGE(TAG, "Failed to create telemetry mutex");
            return ESP_ERR_NO_MEM;
        }
    }

    if (s_telemetry_task_handle == NULL) {
        BaseType_t ret = xTaskCreatePinnedToCore(
            telemetry_task,
            "telemetry",
            3072,
            NULL,
            tskIDLE_PRIORITY + 2,
            &s_telemetry_task_handle,
            0
        );
        if (ret != pdPASS || s_telemetry_task_handle == NULL) {
            ESP_LOGE(TAG, "Failed to create telemetry task");
            return ESP_ERR_NO_MEM;
        }
    }

    ESP_LOGI(TAG, "Telemetry engine initialized (43-byte NODE_STATUS @ 1.0 Hz)");
    return ESP_OK;
}
