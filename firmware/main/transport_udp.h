/**
 * @file transport_udp.h
 * @brief High-Throughput lwIP UDP Transport Driver for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 * Implements non-blocking UDP socket communications bound to local port 5005,
 * transmitting raw unframed binary datagrams directly to the host IPv4 address.
 */

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "esp_err.h"
#include "transport_uart.h"

#ifdef __cplusplus
extern "C" {
#endif

#define PROTOCOL_DEFAULT_UDP_PORT 5005

/**
 * @brief Initializes the non-blocking lwIP UDP socket bound to local port 5005.
 *
 * Configures O_NONBLOCK and SO_BROADCAST options.
 *
 * @return ESP_OK on success, or an appropriate error code.
 */
esp_err_t transport_udp_init(void);

/**
 * @brief Transmits raw unframed binary datagram directly to the configured host IPv4 address.
 *
 * Thread-safe transmission of datagrams over UDP to host port 5005.
 *
 * @param data Pointer to raw binary packet (starts with 0xC5, 0x11, ends with CRC16).
 * @param len Length of packet in bytes.
 * @return ESP_OK on success, or error code on failure.
 */
esp_err_t transport_udp_send(const uint8_t *data, size_t len);

/**
 * @brief Sets the destination host IPv4 address and destination UDP port for telemetry and CSI frames.
 *
 * @param host_ip Target host IPv4 address in Little-Endian byte order.
 * @param port Destination port (defaults to 5005 if 0).
 * @return ESP_OK on success.
 */
esp_err_t transport_udp_set_host(uint32_t host_ip, uint16_t port);

#ifdef __cplusplus
}
#endif
