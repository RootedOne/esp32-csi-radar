/**
 * @file transport_uart.h
 * @brief High-Speed UART / USB-Serial-JTAG Driver & COBS Framing for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 * Implements UART / USB-Serial-JTAG transmission at 921,600 baud (8N1),
 * Consistent Overhead Byte Stuffing (COBS) framing bracketed by 0x00 delimiters,
 * and unified transport mode dispatching.
 */

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

#define TRANSPORT_UART_BAUD_RATE        921600
#define TRANSPORT_UART_RING_BUF_SIZE    16384
#define PROTOCOL_FRAME_DELIMITER        0x00

#ifndef TRANSPORT_MODE_T_DEFINED
#define TRANSPORT_MODE_T_DEFINED
/**
 * @brief Transport operational mode identifiers conforming to WIRE_PROTOCOL.md Section 8.1.
 */
typedef enum {
    TRANSPORT_USB  = 0x01,  /**< 0x01: Exclusively USB Serial / UART @ 921,600 baud */
    TRANSPORT_UDP  = 0x02,  /**< 0x02: Exclusively Wi-Fi UDP datagrams */
    TRANSPORT_BOTH = 0x03   /**< 0x03: Concurrent dual transmission */
} transport_mode_t;
#endif

/**
 * @brief Initializes the UART driver at 921,600 baud, 8N1 with an 8 KB TX ring buffer.
 *
 * @return ESP_OK on success, or an error code on failure.
 */
esp_err_t transport_uart_init(void);

/**
 * @brief Reads raw bytes from the USB-Serial-JTAG RX ring buffer.
 *
 * @param buf Pointer to destination buffer.
 * @param max_len Maximum number of bytes to read.
 * @param timeout_ms Maximum time to wait in milliseconds.
 * @return Number of bytes read, or negative on error.
 */
int transport_uart_read(uint8_t *buf, size_t max_len, uint32_t timeout_ms);

/**
 * @brief Encodes raw packet data with COBS and transmits it bracketed by 0x00 delimiters.
 *
 * Thread-safe transmission: 0x00 <COBS_DATA> 0x00.
 *
 * @param data Pointer to raw unencoded packet payload.
 * @param len Length of packet payload in bytes.
 * @return ESP_OK on success, or ESP_FAIL / error code.
 */
esp_err_t transport_uart_send(const uint8_t *data, size_t len);

/**
 * @brief Standard COBS byte stuffing encoder.
 *
 * Eliminates all 0x00 bytes from src, returning the encoded payload without delimiters.
 *
 * @param src Pointer to unencoded source buffer.
 * @param src_len Number of bytes in source buffer.
 * @param dst Pointer to destination buffer (must be at least src_len + src_len/254 + 1 bytes).
 * @return Number of encoded bytes written to dst.
 */
size_t cobs_encode(const uint8_t *src, size_t src_len, uint8_t *dst);

/**
 * @brief Encodes a raw packet with COBS and wraps it with 0x00 frame delimiters.
 *
 * Conforms strictly to TASK-01 Step 4 and WIRE_PROTOCOL.md Section 7.1.
 * Frame layout: 0x00 <COBS_ENCODED_DATA> 0x00.
 *
 * @param src Pointer to unencoded source buffer.
 * @param src_len Number of bytes in source buffer.
 * @param dst Destination buffer (must be at least src_len + src_len/254 + 3 bytes).
 * @return Total number of framed bytes written to dst (including leading and trailing 0x00).
 */
size_t transport_uart_encode_cobs(const uint8_t *src, size_t src_len, uint8_t *dst);

/**
 * @brief Sets the active transport transmission mode atomically.
 *
 * @param mode TRANSPORT_USB (1), TRANSPORT_UDP (2), or TRANSPORT_BOTH (3).
 * @return ESP_OK on success, or ESP_ERR_INVALID_ARG if mode is invalid.
 */
esp_err_t transport_set_mode(transport_mode_t mode);

/**
 * @brief Queries the currently active transport mode.
 *
 * @return Active transport mode (TRANSPORT_USB, TRANSPORT_UDP, or TRANSPORT_BOTH).
 */
transport_mode_t transport_get_mode(void);

/**
 * @brief Unified transport dispatcher routing packets to active channels.
 *
 * When mode == TRANSPORT_USB: dispatches to transport_uart_send.
 * When mode == TRANSPORT_UDP: dispatches to transport_udp_send.
 * When mode == TRANSPORT_BOTH: dispatches to both simultaneously.
 *
 * @param data Pointer to raw binary packet data.
 * @param len Length of packet in bytes.
 * @return ESP_OK if dispatched successfully to configured active transports.
 */
esp_err_t transport_dispatch(const uint8_t *data, size_t len);

/**
 * @brief Non-blocking log frame transmission over USB-Serial-JTAG.
 * Drops cleanly if TX mutex is busy or ring buffer cannot immediately accept frame.
 */
esp_err_t transport_uart_send_log(const uint8_t *data, size_t len);

/**
 * @brief Dispatches a log frame non-blockingly over active transports.
 */
esp_err_t transport_dispatch_log(const uint8_t *data, size_t len);

#ifdef __cplusplus
}
#endif
