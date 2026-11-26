/**
 * @file csi_engine.c
 * @brief Wi-Fi CSI Capture Engine for ESP32-C6.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 */

#include "csi_engine.h"
#include "wire_protocol.h"
#include "cmd_handler.h"
#include "transport_uart.h"
#include "nvs_config.h"

#include <string.h>
#include <stdatomic.h>

#include "esp_wifi.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"

static const char *TAG = "csi_engine";

#define CSI_QUEUE_DEPTH 64

/**
 * @brief Raw CSI record stored in high-speed FreeRTOS queue.
 */
typedef struct {
    int8_t   rssi;
    uint8_t  channel;
    uint64_t timestamp_us;
    int8_t   iq_data[CSI_NUM_SUBCARRIERS * 2]; /* 128 bytes */
} csi_queue_item_t;

static QueueHandle_t         s_csi_queue       = NULL;
static TaskHandle_t          s_csi_task_handle = NULL;
static atomic_uint_least32_t s_dropped_frames  = ATOMIC_VAR_INIT(0);
static atomic_uint_least16_t s_measured_rate   = ATOMIC_VAR_INIT(0);
static atomic_uint_least32_t s_csi_sequence    = ATOMIC_VAR_INIT(0);

/* Rolling rate tracking variables (accessed exclusively by csi_tx_task) */
static uint32_t s_rate_frame_count = 0;
static uint64_t s_rate_window_start_us = 0;

/**
 * @brief Low-overhead Wi-Fi CSI reception callback.
 *
 * CRITICAL: Must not block, must not allocate memory on the heap.
 * Pushes raw CSI records into the pre-allocated queue. Drops frame and increments
 * s_dropped_frames immediately if queue is full.
 */
static void wifi_csi_rx_cb(void *ctx, wifi_csi_info_t *info)
{
    (void)ctx;

    if (info == NULL || info->buf == NULL || info->len == 0 || s_csi_queue == NULL) {
        return;
    }

    uint64_t now_us = (uint64_t)esp_timer_get_time();

    csi_queue_item_t item;
    item.rssi         = info->rx_ctrl.rssi;
    item.channel      = info->rx_ctrl.channel;
    item.timestamp_us = now_us;

    /* Copy up to 128 bytes (64 complex subcarrier pairs), zero padding if shorter */
    size_t copy_bytes = (info->len > sizeof(item.iq_data)) ? sizeof(item.iq_data) : info->len;
    memcpy(item.iq_data, info->buf, copy_bytes);
    if (copy_bytes < sizeof(item.iq_data)) {
        memset(&item.iq_data[copy_bytes], 0, sizeof(item.iq_data) - copy_bytes);
    }

    if (xPortInIsrContext()) {
        BaseType_t xHigherPriorityTaskWoken = pdFALSE;
        if (xQueueSendFromISR(s_csi_queue, &item, &xHigherPriorityTaskWoken) != pdTRUE) {
            atomic_fetch_add(&s_dropped_frames, 1);
        }
        portYIELD_FROM_ISR(xHigherPriorityTaskWoken);
    } else {
        if (xQueueSend(s_csi_queue, &item, 0) != pdTRUE) {
            atomic_fetch_add(&s_dropped_frames, 1);
        }
    }
}

/**
 * @brief Dedicated high-priority CSI serialization and dispatch worker task.
 */
static void csi_tx_task(void *pvParameters)
{
    (void)pvParameters;
    csi_queue_item_t item;
    uint8_t frame[CSI_FRAME_LEN];

    ESP_LOGI(TAG, "CSI TX task started");

    while (1) {
        if (xQueueReceive(s_csi_queue, &item, portMAX_DELAY) == pdTRUE) {
            /* Populate fixed 152-byte CSI frame using canonical packed csi_packet_header_t */
            csi_packet_header_t *hdr = (csi_packet_header_t *)frame;
            hdr->magic[0] = PROTOCOL_MAGIC_BYTE0;
            hdr->magic[1] = PROTOCOL_MAGIC_BYTE1;
            hdr->packet_type = PKT_TYPE_CSI_DATA;
            hdr->version = PROTOCOL_VERSION;
            hdr->sequence_number = atomic_fetch_add(&s_csi_sequence, 1);
            hdr->timestamp_us = item.timestamp_us;
            hdr->rssi = item.rssi;
            hdr->channel = item.channel;
            hdr->csi_rate_hz = atomic_load(&s_measured_rate);
            hdr->num_subcarriers = CSI_NUM_SUBCARRIERS;

            /* Interleaved I/Q payload (128 bytes) */
            memcpy(&frame[sizeof(csi_packet_header_t)], item.iq_data, sizeof(item.iq_data));

            /* CRC-16/CCITT-FALSE across bytes 0 to 149 */
            uint16_t crc = crc16_ccitt_false(frame, sizeof(csi_packet_header_t) + sizeof(item.iq_data));
            frame[sizeof(frame) - 2] = (uint8_t)(crc & 0xFF);
            frame[sizeof(frame) - 1] = (uint8_t)((crc >> 8) & 0xFF);

            /* Dispatch across active transports */
            transport_dispatch(frame, sizeof(frame));

            /* Update rolling rate calculation over 1.0s window */
            uint64_t now_us = (uint64_t)esp_timer_get_time();
            if (s_rate_window_start_us == 0) {
                s_rate_window_start_us = now_us;
            }
            s_rate_frame_count++;
            uint64_t elapsed_us = now_us - s_rate_window_start_us;
            if (elapsed_us >= 1000000ULL) {
                uint16_t rate_hz = (uint16_t)((s_rate_frame_count * 1000000ULL) / elapsed_us);
                atomic_store(&s_measured_rate, rate_hz);
                s_rate_frame_count = 0;
                s_rate_window_start_us = now_us;
            }
        }
    }
}

esp_err_t csi_engine_init(void)
{
    /* Pre-allocate high-speed FreeRTOS queue */
    if (s_csi_queue == NULL) {
        s_csi_queue = xQueueCreate(CSI_QUEUE_DEPTH, sizeof(csi_queue_item_t));
        if (s_csi_queue == NULL) {
            ESP_LOGE(TAG, "Failed to allocate CSI FreeRTOS queue");
            return ESP_ERR_NO_MEM;
        }
    }

    /* Create dedicated serialization task pinned to core */
    if (s_csi_task_handle == NULL) {
        BaseType_t ret = xTaskCreatePinnedToCore(
            csi_tx_task,
            "csi_tx",
            4096,
            NULL,
            configMAX_PRIORITIES - 3,
            &s_csi_task_handle,
            0
        );
        if (ret != pdPASS || s_csi_task_handle == NULL) {
            ESP_LOGE(TAG, "Failed to create CSI TX task");
            return ESP_ERR_NO_MEM;
        }
    }

    /* Configure 802.11 CSI extraction filters from NVS config */
    const csi_nvs_config_t *cfg = nvs_config_get();
    uint8_t bitmask = (cfg->csi_lltf_en ? (1 << 0) : 0) |
                      (cfg->csi_htltf_en ? (1 << 1) : 0) |
                      (cfg->csi_stbc_htltf2_en ? (1 << 2) : 0) |
                      (cfg->csi_ltf_merge_en ? (1 << 3) : 0);
    esp_err_t ret = csi_engine_reconfigure_filters(bitmask);
    if (ret != ESP_OK) {
        return ret;
    }

    ret = esp_wifi_set_csi_rx_cb(wifi_csi_rx_cb, NULL);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_set_csi_rx_cb failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ret = esp_wifi_set_csi(true);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_set_csi(true) failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ESP_LOGI(TAG, "CSI capture engine initialized (N=%d subcarriers)", CSI_NUM_SUBCARRIERS);
    return ESP_OK;
}

esp_err_t csi_engine_reconfigure_filters(uint8_t bitmask)
{
    bool lltf      = (bitmask & (1 << 0)) != 0;
    bool htltf     = (bitmask & (1 << 1)) != 0;
    bool stbc      = (bitmask & (1 << 2)) != 0;
    bool ltf_merge = (bitmask & (1 << 3)) != 0;

#if CONFIG_SOC_WIFI_HE_SUPPORT
    wifi_csi_config_t csi_config = {
        .enable                  = true,
        .acquire_csi_legacy      = lltf ? 1 : 0,
        .acquire_csi_ht20        = htltf ? 1 : 0,
        .acquire_csi_ht40        = htltf ? 1 : 0,
        .acquire_csi_su          = stbc ? 1 : 0,
        .acquire_csi_mu          = false,
        .acquire_csi_dcm         = false,
        .acquire_csi_beamformed  = false,
        .acquire_csi_he_stbc     = stbc ? 1 : 0,
        .val_scale_cfg           = 0,
        .dump_ack_en             = true,
        .acquire_csi_force_lltf  = ltf_merge ? 1 : (lltf ? 1 : 0),
    };
#else
    wifi_csi_config_t csi_config = {
        .lltf_en           = lltf,
        .htltf_en          = htltf,
        .stbc_htltf2_en    = stbc,
        .ltf_merge_en      = ltf_merge,
        .channel_filter_en = true,
        .manu_scale        = false,
        .shift             = 0,
        .dump_ack_en       = true,
    };
#endif

    esp_err_t ret = esp_wifi_set_csi_config(&csi_config);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_wifi_set_csi_config failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ESP_LOGI(TAG, "CSI filters configured: bitmask=0x%02X (lltf=%d, htltf=%d, stbc=%d, merge=%d)",
             bitmask, lltf, htltf, stbc, ltf_merge);
    return ESP_OK;
}

uint32_t csi_engine_get_dropped_frames(void)
{
    return atomic_load(&s_dropped_frames);
}

uint16_t csi_engine_get_measured_rate(void)
{
    uint64_t now_us = (uint64_t)esp_timer_get_time();
    if (s_rate_window_start_us > 0 && (now_us - s_rate_window_start_us) > 2000000ULL) {
        atomic_store(&s_measured_rate, 0);
    }
    return atomic_load(&s_measured_rate);
}
