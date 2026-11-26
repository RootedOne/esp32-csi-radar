/**
 * @file transport_uart.c
 * @brief High-Speed UART / USB-Serial-JTAG Driver & COBS Framing for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 */

#include "transport_uart.h"
#include "transport_udp.h"

#include <string.h>
#include <stdlib.h>
#include <stdatomic.h>

#include "driver/usb_serial_jtag.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static const char *TAG = "transport_uart";

/* Atomic active transport mode (default: TRANSPORT_USB) */
static atomic_uint_least8_t s_transport_mode = ATOMIC_VAR_INIT(TRANSPORT_USB);

/* Thread safety mutex for UART transmission */
static SemaphoreHandle_t    s_uart_tx_mutex  = NULL;

size_t cobs_encode(const uint8_t *src, size_t src_len, uint8_t *dst)
{
    if (src == NULL || dst == NULL || src_len == 0) {
        return 0;
    }

    size_t read_index = 0;
    size_t write_index = 1;
    size_t code_index = 0;
    uint8_t code = 1;

    while (read_index < src_len) {
        if (src[read_index] == 0) {
            dst[code_index] = code;
            code = 1;
            code_index = write_index++;
            read_index++;
        } else {
            dst[write_index++] = src[read_index++];
            code++;
            if (code == 0xFF) {
                dst[code_index] = code;
                code = 1;
                code_index = write_index++;
            }
        }
    }
    dst[code_index] = code;
    return write_index;
}

size_t transport_uart_encode_cobs(const uint8_t *src, size_t src_len, uint8_t *dst)
{
    if (src == NULL || dst == NULL || src_len == 0) {
        return 0;
    }

    /* Leading 0x00 delimiter */
    dst[0] = PROTOCOL_FRAME_DELIMITER;

    /* COBS-encoded body */
    size_t cobs_len = cobs_encode(src, src_len, &dst[1]);

    /* Trailing 0x00 delimiter */
    dst[1 + cobs_len] = PROTOCOL_FRAME_DELIMITER;

    return cobs_len + 2;
}

esp_err_t transport_uart_init(void)
{
    if (s_uart_tx_mutex == NULL) {
        s_uart_tx_mutex = xSemaphoreCreateMutex();
        if (s_uart_tx_mutex == NULL) {
            ESP_LOGE(TAG, "Failed to create USB-Serial-JTAG TX mutex");
            return ESP_ERR_NO_MEM;
        }
    }

    /* Configure USB-Serial-JTAG driver with 16 KB TX ring buffer for 100 Hz saturation */
    usb_serial_jtag_driver_config_t config = {
        .tx_buffer_size = TRANSPORT_UART_RING_BUF_SIZE,
        .rx_buffer_size = 2048,
    };

    esp_err_t ret = usb_serial_jtag_driver_install(&config);
    if (ret != ESP_OK && ret != ESP_ERR_INVALID_STATE) {
        ESP_LOGE(TAG, "usb_serial_jtag_driver_install failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ESP_LOGI(TAG, "USB-Serial-JTAG transport initialized (TX buffer %d bytes, RX buffer 2048 bytes)",
             TRANSPORT_UART_RING_BUF_SIZE);
    return ESP_OK;
}

int transport_uart_read(uint8_t *buf, size_t max_len, uint32_t timeout_ms)
{
    if (buf == NULL || max_len == 0) {
        return -1;
    }
    return usb_serial_jtag_read_bytes(buf, (uint32_t)max_len, pdMS_TO_TICKS(timeout_ms));
}

esp_err_t transport_uart_send(const uint8_t *data, size_t len)
{
    if (data == NULL || len == 0) {
        return ESP_ERR_INVALID_ARG;
    }

    if (s_uart_tx_mutex == NULL) {
        return ESP_ERR_INVALID_STATE;
    }

    /* Framed buffer size overhead: 1 leading 0x00 + COBS overhead (1 + ceil(len/254)) + 1 trailing 0x00 */
    size_t max_framed_len = len + (len / 254) + 4;
    uint8_t stack_buf[512];
    uint8_t *tx_buf = stack_buf;
    bool allocated = false;

    if (max_framed_len > sizeof(stack_buf)) {
        tx_buf = (uint8_t *)malloc(max_framed_len);
        if (tx_buf == NULL) {
            ESP_LOGE(TAG, "Failed to allocate memory for UART framing (%zu bytes)", max_framed_len);
            return ESP_ERR_NO_MEM;
        }
        allocated = true;
    }

    size_t framed_len = transport_uart_encode_cobs(data, len, tx_buf);

    if (xSemaphoreTake(s_uart_tx_mutex, pdMS_TO_TICKS(100)) != pdTRUE) {
        if (allocated) {
            free(tx_buf);
        }
        return ESP_ERR_TIMEOUT;
    }

    /*
     * Transmit the complete COBS-framed packet (including trailing 0x00 delimiter).
     * If the TX ring buffer does not have space, retry briefly; if it cannot fit,
     * drop the whole frame cleanly before writing. NEVER emit half a COBS frame.
     */
    size_t total_written = 0;
    int retries = 0;
    const int max_retries = 3;

    while (total_written < framed_len && retries < max_retries) {
        int written = usb_serial_jtag_write_bytes(tx_buf + total_written,
                                                  framed_len - total_written,
                                                  pdMS_TO_TICKS(15));
        if (written > 0) {
            total_written += (size_t)written;
        } else {
            retries++;
            if (total_written > 0) {
                /* If partial bytes were committed, yield and retry to complete the frame */
                vTaskDelay(pdMS_TO_TICKS(2));
            }
        }
    }

    if (total_written < framed_len) {
        if (total_written == 0) {
            /* Cleanly dropped whole frame before writing: ring buffer full or host stalled */
        } else {
            /* Partial frame was already committed; append trailing delimiter to close framing cleanly */
            const uint8_t delim = PROTOCOL_FRAME_DELIMITER;
            usb_serial_jtag_write_bytes(&delim, 1, pdMS_TO_TICKS(5));
            ESP_LOGW(TAG, "USB-Serial-JTAG mid-frame stall: wrote %zu of %zu bytes, sent delimiter",
                     total_written, framed_len);
        }
        xSemaphoreGive(s_uart_tx_mutex);
        if (allocated) {
            free(tx_buf);
        }
        return ESP_FAIL;
    }

    xSemaphoreGive(s_uart_tx_mutex);

    if (allocated) {
        free(tx_buf);
    }

    return ESP_OK;
}

esp_err_t transport_set_mode(transport_mode_t mode)
{
    if (mode != TRANSPORT_USB && mode != TRANSPORT_UDP && mode != TRANSPORT_BOTH) {
        ESP_LOGE(TAG, "Invalid transport mode: 0x%02X", (unsigned int)mode);
        return ESP_ERR_INVALID_ARG;
    }

    atomic_store(&s_transport_mode, (uint8_t)mode);
    ESP_LOGI(TAG, "Transport mode updated to 0x%02X (%s)",
             (unsigned int)mode,
             (mode == TRANSPORT_USB)  ? "USB Serial" :
             (mode == TRANSPORT_UDP)  ? "Wi-Fi UDP"  : "BOTH Concurrent");
    return ESP_OK;
}

transport_mode_t transport_get_mode(void)
{
    return (transport_mode_t)atomic_load(&s_transport_mode);
}

esp_err_t transport_dispatch(const uint8_t *data, size_t len)
{
    if (data == NULL || len == 0) {
        return ESP_ERR_INVALID_ARG;
    }

    transport_mode_t mode = transport_get_mode();
    esp_err_t uart_ret = ESP_OK;
    esp_err_t udp_ret  = ESP_OK;

    if (mode & TRANSPORT_USB) {
        uart_ret = transport_uart_send(data, len);
    }

    if (mode & TRANSPORT_UDP) {
        udp_ret = transport_udp_send(data, len);
    }

    if (mode == TRANSPORT_BOTH) {
        /* In BOTH mode, succeed if at least one active link succeeded */
        return (uart_ret == ESP_OK || udp_ret == ESP_OK) ? ESP_OK : ESP_FAIL;
    }

    return (mode == TRANSPORT_USB) ? uart_ret : udp_ret;
}

esp_err_t transport_uart_send_log(const uint8_t *data, size_t len)
{
    if (data == NULL || len == 0 || s_uart_tx_mutex == NULL) {
        return ESP_ERR_INVALID_ARG;
    }

    /* Try taking mutex with 0 timeout: if busy with CSI_DATA, DROP log to preserve CSI cadence */
    if (xSemaphoreTake(s_uart_tx_mutex, 0) != pdTRUE) {
        return ESP_ERR_TIMEOUT;
    }

    uint8_t stack_buf[256];
    size_t framed_len = transport_uart_encode_cobs(data, len, stack_buf);
    if (framed_len == 0 || framed_len > sizeof(stack_buf)) {
        xSemaphoreGive(s_uart_tx_mutex);
        return ESP_ERR_INVALID_SIZE;
    }

    int written = usb_serial_jtag_write_bytes(stack_buf, (uint32_t)framed_len, 0);
    xSemaphoreGive(s_uart_tx_mutex);
    return (written == (int)framed_len) ? ESP_OK : ESP_FAIL;
}

esp_err_t transport_dispatch_log(const uint8_t *data, size_t len)
{
    if (data == NULL || len == 0) {
        return ESP_ERR_INVALID_ARG;
    }

    transport_mode_t mode = transport_get_mode();
    if (mode == TRANSPORT_USB || mode == TRANSPORT_BOTH) {
        transport_uart_send_log(data, len);
    }
    if (mode == TRANSPORT_UDP || mode == TRANSPORT_BOTH) {
        transport_udp_send(data, len);
    }
    return ESP_OK;
}
