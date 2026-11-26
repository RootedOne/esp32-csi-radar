/**
 * @file cmd_handler.h
 * @brief Wire Protocol Command Ingestion & State Machine for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 * Decodes incoming command frames (Type 0x02), validates CRC-16/CCITT-FALSE,
 * dispatches SET_RATE, SET_TRANSPORT, SET_TARGET_IP, PING_STATUS, and REBOOT,
 * and replies with COMMAND_ACK (Type 0x04).
 */

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "esp_err.h"
#include "wire_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Initializes the command handler and launches the UART/UDP RX listener task.
 *
 * @return ESP_OK on success, or an error code on failure.
 */
esp_err_t cmd_handler_init(void);

/**
 * @brief Processes an unencoded raw command frame (Type 0x02).
 *
 * Validates magic, version, payload length, and CRC-16 checksum, executes state
 * update, and dispatches immediate COMMAND_ACK reply via transport_dispatch().
 *
 * @param data Pointer to raw command packet starting with Magic 0xC5, 0x11.
 * @param len Total length of command packet in bytes.
 * @return ESP_OK on valid command execution, ESP_ERR_INVALID_CRC on checksum mismatch,
 *         or an appropriate error code.
 */
esp_err_t cmd_handler_process_packet(const uint8_t *data, size_t len);

/**
 * @brief Processes an unencoded raw command frame (Type 0x02) originating from a specific transport.
 *
 * Guarantees that COMMAND_ACK (Type 0x04) is transmitted back over the same physical channel (src_transport).
 *
 * @param data Pointer to raw command packet starting with Magic 0xC5, 0x11.
 * @param len Total length of command packet in bytes.
 * @param src_transport Transport channel where the command was received (TRANSPORT_USB or TRANSPORT_UDP).
 * @return ESP_OK on valid command execution, or an error code.
 */
esp_err_t cmd_handler_process_packet_from(const uint8_t *data, size_t len, transport_mode_t src_transport);

#ifdef __cplusplus
}
#endif
