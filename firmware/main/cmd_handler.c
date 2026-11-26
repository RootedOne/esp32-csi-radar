/**
 * @file cmd_handler.c
 * @brief Wire Protocol Command Ingestion & State Machine for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 */

#include "cmd_handler.h"
#include "wire_protocol.h"
#include "ping_trigger.h"
#include "telemetry.h"
#include "transport_uart.h"
#include "transport_udp.h"
#include "wifi_manager.h"
#include "csi_engine.h"
#include "nvs_config.h"

#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#include "esp_log.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *TAG = "cmd_handler";

static TaskHandle_t s_cmd_task_handle = NULL;

/* 256-entry CRC-16/CCITT-FALSE lookup table (Polynomial 0x1021) */
static const uint16_t s_crc16_table[256] = {
    0x0000, 0x1021, 0x2042, 0x3063, 0x4084, 0x50A5, 0x60C6, 0x70E7,
    0x8108, 0x9129, 0xA14A, 0xB16B, 0xC18C, 0xD1AD, 0xE1CE, 0xF1EF,
    0x1231, 0x0210, 0x3273, 0x2252, 0x52B5, 0x4294, 0x72F7, 0x62D6,
    0x9339, 0x8318, 0xB37B, 0xA35A, 0xD3BD, 0xC39C, 0xF3FF, 0xE3DE,
    0x2462, 0x3443, 0x0420, 0x1401, 0x64E6, 0x74C7, 0x44A4, 0x5485,
    0xA56A, 0xB54B, 0x8528, 0x9509, 0xE5EE, 0xF5CF, 0xC5AC, 0xD58D,
    0x3653, 0x2672, 0x1611, 0x0630, 0x76D7, 0x66F6, 0x5695, 0x46B4,
    0xB75B, 0xA77A, 0x9719, 0x8738, 0xF7DF, 0xE7FE, 0xD79D, 0xC7BC,
    0x48C4, 0x58E5, 0x6886, 0x78A7, 0x0840, 0x1861, 0x2802, 0x3823,
    0xC9CC, 0xD9ED, 0xE98E, 0xF9AF, 0x8948, 0x9969, 0xA90A, 0xB92B,
    0x5AF5, 0x4AD4, 0x7AB7, 0x6A96, 0x1A71, 0x0A50, 0x3A33, 0x2A12,
    0xDBFD, 0xCBDC, 0xFBBF, 0xEB9E, 0x9B79, 0x8B58, 0xBB3B, 0xAB1A,
    0x6CA6, 0x7C87, 0x4CE4, 0x5CC5, 0x2C22, 0x3C03, 0x0C60, 0x1C41,
    0xEDAE, 0xFD8F, 0xCDEC, 0xDDCD, 0xAD2A, 0xBD0B, 0x8D68, 0x9D49,
    0x7E97, 0x6EB6, 0x5ED5, 0x4EF4, 0x3E13, 0x2E32, 0x1E51, 0x0E70,
    0xFF9F, 0xEFBE, 0xDFDD, 0xCFFC, 0xBF1B, 0xAF3A, 0x9F59, 0x8F78,
    0x9188, 0x81A9, 0xB1CA, 0xA1EB, 0xD10C, 0xC12D, 0xF14E, 0xE16F,
    0x1080, 0x00A1, 0x30C2, 0x20E3, 0x5004, 0x4025, 0x7046, 0x6067,
    0x83B9, 0x9398, 0xA3FB, 0xB3DA, 0xC33D, 0xD31C, 0xE37F, 0xF35E,
    0x02B1, 0x1290, 0x22F3, 0x32D2, 0x4235, 0x5214, 0x6277, 0x7256,
    0xB5EA, 0xA5CB, 0x95A8, 0x8589, 0xF56E, 0xE54F, 0xD52C, 0xC50D,
    0x34E2, 0x24C3, 0x14A0, 0x0481, 0x7466, 0x6447, 0x5424, 0x4405,
    0xA7DB, 0xB7FA, 0x8799, 0x97B8, 0xE75F, 0xF77E, 0xC71D, 0xD73C,
    0x26D3, 0x36F2, 0x0691, 0x16B0, 0x6657, 0x7676, 0x4615, 0x5634,
    0xD94C, 0xC96D, 0xF90E, 0xE92F, 0x99C8, 0x89E9, 0xB98A, 0xA9AB,
    0x5844, 0x4865, 0x7806, 0x6827, 0x18C0, 0x08E1, 0x3882, 0x28A3,
    0xCB7D, 0xDB5C, 0xEB3F, 0xFB1E, 0x8BF9, 0x9BD8, 0xABBB, 0xBB9A,
    0x4A75, 0x5A54, 0x6A37, 0x7A16, 0x0AF1, 0x1AD0, 0x2AB3, 0x3A92,
    0xFD2E, 0xED0F, 0xDD6C, 0xCD4D, 0xBDAA, 0xAD8B, 0x9DE8, 0x8DC9,
    0x7C26, 0x6C07, 0x5C64, 0x4C45, 0x3CA2, 0x2C83, 0x1CE0, 0x0CC1,
    0xEF1F, 0xFF3E, 0xCF5D, 0xDF7C, 0xAF9B, 0xBFBA, 0x8FD9, 0x9FF8,
    0x6E17, 0x7E36, 0x4E55, 0x5E74, 0x2E93, 0x3EB2, 0x0ED1, 0x1EF0
};

uint16_t crc16_ccitt_false(const uint8_t *data, size_t length)
{
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < length; i++) {
        crc = (crc << 8) ^ s_crc16_table[((crc >> 8) ^ data[i]) & 0xFF];
    }
    return crc;
}

size_t cobs_decode(const uint8_t *src, size_t src_len, uint8_t *dst)
{
    if (src == NULL || dst == NULL || src_len == 0) {
        return 0;
    }

    size_t read_index = 0;
    size_t write_index = 0;

    while (read_index < src_len) {
        uint8_t code = src[read_index++];
        if (code == 0) {
            return 0; /* Delimiter 0x00 found inside encoded data */
        }
        for (uint8_t i = 1; i < code; i++) {
            if (read_index >= src_len) {
                return 0; /* Unexpected end of stream */
            }
            dst[write_index++] = src[read_index++];
        }
        if (code < 0xFF && read_index < src_len) {
            dst[write_index++] = 0;
        }
    }

    return write_index;
}

/**
 * @brief Constructs and transmits a Type 0x04 COMMAND_ACK packet with optional response payload.
 * Sends the ACK directly back to the originating transport channel.
 */
static void send_ack_with_payload_to(uint32_t seq, uint8_t cmd_id, uint8_t status_code,
                                     const uint8_t *resp_data, uint16_t resp_len,
                                     transport_mode_t src_transport)
{
    size_t total_ack_size = sizeof(ack_packet_header_t) + resp_len + sizeof(uint16_t);
    uint8_t ack_stack[256];
    uint8_t *ack_buf = ack_stack;
    bool allocated = false;

    if (total_ack_size > sizeof(ack_stack)) {
        ack_buf = (uint8_t *)malloc(total_ack_size);
        if (ack_buf == NULL) {
            return;
        }
        allocated = true;
    }

    ack_packet_header_t *ack = (ack_packet_header_t *)ack_buf;
    ack->magic[0]        = PROTOCOL_MAGIC_BYTE0;
    ack->magic[1]        = PROTOCOL_MAGIC_BYTE1;
    ack->packet_type     = PKT_TYPE_COMMAND_ACK;
    ack->version         = PROTOCOL_VERSION;
    ack->sequence_number = seq;
    ack->command_id      = cmd_id;
    ack->status_code     = status_code;
    ack->response_len    = resp_len;

    if (resp_data != NULL && resp_len > 0) {
        memcpy(&ack_buf[sizeof(ack_packet_header_t)], resp_data, resp_len);
    }

    size_t crc_scope = sizeof(ack_packet_header_t) + resp_len;
    uint16_t crc = crc16_ccitt_false(ack_buf, crc_scope);
    ack_buf[crc_scope]     = (uint8_t)(crc & 0xFF);
    ack_buf[crc_scope + 1] = (uint8_t)((crc >> 8) & 0xFF);

    if (src_transport == TRANSPORT_USB) {
        transport_uart_send(ack_buf, total_ack_size);
    } else if (src_transport == TRANSPORT_UDP) {
        transport_udp_send(ack_buf, total_ack_size);
    } else {
        transport_dispatch(ack_buf, total_ack_size);
    }

    if (allocated) {
        free(ack_buf);
    }
}

static void send_ack_to(uint32_t seq, uint8_t cmd_id, uint8_t status_code, transport_mode_t src_transport)
{
    send_ack_with_payload_to(seq, cmd_id, status_code, NULL, 0, src_transport);
}

esp_err_t cmd_handler_process_packet_from(const uint8_t *data, size_t len, transport_mode_t src_transport)
{
    if (data == NULL || len < sizeof(command_packet_header_t) + sizeof(uint16_t)) {
        return ESP_ERR_INVALID_ARG;
    }

    const command_packet_header_t *cmd_hdr = (const command_packet_header_t *)data;

    /* Validate Magic Delimiter */
    if (cmd_hdr->magic[0] != PROTOCOL_MAGIC_BYTE0 || cmd_hdr->magic[1] != PROTOCOL_MAGIC_BYTE1) {
        return ESP_ERR_INVALID_ARG;
    }

    /* Validate Packet Type and Protocol Version */
    if (cmd_hdr->packet_type != PKT_TYPE_COMMAND || cmd_hdr->version != PROTOCOL_VERSION) {
        return ESP_ERR_INVALID_ARG;
    }

    uint32_t seq         = cmd_hdr->sequence_number;
    uint8_t  cmd_id      = cmd_hdr->command_id;
    uint16_t payload_len = cmd_hdr->payload_length;

    size_t expected_total_len = sizeof(command_packet_header_t) + payload_len + sizeof(uint16_t);
    if (len < expected_total_len) {
        ESP_LOGW(TAG, "Truncated command packet: got %zu bytes, expected %zu",
                 len, expected_total_len);
        return ESP_ERR_INVALID_SIZE;
    }

    /* CRC validation over bytes 0 to (sizeof(command_packet_header_t) + payload_len - 1) */
    size_t crc_scope_len = sizeof(command_packet_header_t) + payload_len;
    uint16_t expected_crc = crc16_ccitt_false(data, crc_scope_len);
    uint16_t received_crc = (uint16_t)data[crc_scope_len] |
                            ((uint16_t)data[crc_scope_len + 1] << 8);

    if (expected_crc != received_crc) {
        ESP_LOGW(TAG, "CRC mismatch for cmd 0x%02X: exp=0x%04X, rx=0x%04X",
                 cmd_id, expected_crc, received_crc);
        send_ack_to(seq, cmd_id, STATUS_ERR_CRC, src_transport);
        return ESP_ERR_INVALID_CRC;
    }

    const uint8_t *payload = &data[sizeof(command_packet_header_t)];

    switch (cmd_id) {
    case CMD_SET_RATE: {
        if (payload_len != 2) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint16_t rate_hz = (uint16_t)payload[0] | ((uint16_t)payload[1] << 8);
        if (rate_hz < 1 || rate_hz > 100) {
            ESP_LOGW(TAG, "CMD_SET_RATE out of bounds: %u Hz", rate_hz);
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        esp_err_t ret = ping_trigger_set_rate(rate_hz);
        if (ret == ESP_OK) {
            nvs_config_set_rate(rate_hz);
            send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        } else {
            send_ack_to(seq, cmd_id, STATUS_ERR_EXEC_FAILED, src_transport);
        }
        return ret;
    }

    case CMD_SET_TRANSPORT: {
        if (payload_len != 1) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint8_t mode = payload[0];
        if (mode != 1 && mode != 2 && mode != 3) {
            ESP_LOGW(TAG, "CMD_SET_TRANSPORT invalid mode: 0x%02X", mode);
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        nvs_config_set_transport(mode);
        /* Always send COMMAND_ACK back over the SAME incoming transport BEFORE applying the switch */
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        vTaskDelay(pdMS_TO_TICKS(10));
        esp_err_t ret = transport_set_mode((transport_mode_t)mode);
        return ret;
    }

    case CMD_SET_TARGET_IP: {
        if (payload_len != 4) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint32_t target_ip = (uint32_t)payload[0] |
                             ((uint32_t)payload[1] << 8) |
                             ((uint32_t)payload[2] << 16) |
                             ((uint32_t)payload[3] << 24);
        esp_err_t ret = ping_trigger_set_target(target_ip);
        if (ret == ESP_OK) {
            nvs_config_set_probe_ip(target_ip);
            send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        } else {
            send_ack_to(seq, cmd_id, STATUS_ERR_EXEC_FAILED, src_transport);
        }
        return ret;
    }

    case CMD_PING_STATUS: {
        if (payload_len != 0) {
            ESP_LOGW(TAG, "CMD_PING_STATUS rejected: payload_len=%u (expected 0)", payload_len);
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        esp_err_t ret = telemetry_emit_now();
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        return ret;
    }

    case CMD_REBOOT: {
        if (payload_len != 4) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint32_t key = (uint32_t)payload[0] |
                       ((uint32_t)payload[1] << 8) |
                       ((uint32_t)payload[2] << 16) |
                       ((uint32_t)payload[3] << 24);
        if (key != REBOOT_SECURITY_KEY) {
            ESP_LOGW(TAG, "CMD_REBOOT rejected: key mismatch 0x%08lX", (unsigned long)key);
            send_ack_to(seq, cmd_id, STATUS_ERR_EXEC_FAILED, src_transport);
            return ESP_ERR_INVALID_ARG;
        }

        ESP_LOGI(TAG, "CMD_REBOOT verified (0xDEADBEEF). Sending ACK and restarting...");
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);

        /* 100 ms flush delay prior to restart */
        vTaskDelay(pdMS_TO_TICKS(100));
        esp_restart();
        return ESP_OK;
    }

    case CMD_SET_WIFI: {
        if (payload_len < 2) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint8_t ssid_len = payload[0];
        if (ssid_len > 32 || (size_t)(1 + ssid_len) >= payload_len) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint8_t pass_len = payload[1 + ssid_len];
        if (pass_len > 64 || (size_t)(1 + ssid_len + 1 + pass_len) != payload_len) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        char ssid_str[33];
        char pass_str[65];
        memcpy(ssid_str, &payload[1], ssid_len);
        ssid_str[ssid_len] = '\0';
        memcpy(pass_str, &payload[1 + ssid_len + 1], pass_len);
        pass_str[pass_len] = '\0';

        nvs_config_set_wifi(ssid_str, pass_str);
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        vTaskDelay(pdMS_TO_TICKS(10));
        wifi_manager_reconfigure(ssid_str, pass_str);
        return ESP_OK;
    }

    case CMD_SET_UDP_PORT: {
        if (payload_len != 2) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint16_t port = (uint16_t)payload[0] | ((uint16_t)payload[1] << 8);
        if (port == 0) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        nvs_config_set_udp_port(port);
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        return ESP_OK;
    }

    case CMD_SET_CSI_FILTERS: {
        if (payload_len != 1) {
            send_ack_to(seq, cmd_id, STATUS_ERR_INVALID_PAYLOAD, src_transport);
            return ESP_ERR_INVALID_ARG;
        }
        uint8_t bitmask = payload[0];
        nvs_config_set_csi_filters(bitmask);
        csi_engine_reconfigure_filters(bitmask);
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        return ESP_OK;
    }

    case CMD_GET_CONFIG: {
        const csi_nvs_config_t *cfg = nvs_config_get();
        send_ack_with_payload_to(seq, cmd_id, STATUS_SUCCESS,
                                 (const uint8_t *)cfg, sizeof(csi_nvs_config_t),
                                 src_transport);
        return ESP_OK;
    }

    case CMD_FACTORY_RESET: {
        nvs_config_factory_reset();
        send_ack_to(seq, cmd_id, STATUS_SUCCESS, src_transport);
        vTaskDelay(pdMS_TO_TICKS(100));
        esp_restart();
        return ESP_OK;
    }

    default:
        ESP_LOGW(TAG, "Unknown Command ID: 0x%02X", cmd_id);
        send_ack_to(seq, cmd_id, STATUS_ERR_UNKNOWN_CMD, src_transport);
        return ESP_ERR_NOT_SUPPORTED;
    }
}

esp_err_t cmd_handler_process_packet(const uint8_t *data, size_t len)
{
    return cmd_handler_process_packet_from(data, len, TRANSPORT_BOTH);
}

/**
 * @brief Dedicated background task listening for incoming commands over UART and UDP.
 */
static void cmd_rx_task(void *pvParameters)
{
    (void)pvParameters;
    uint8_t  uart_rx_chunk[128];
    uint8_t  stream_buf[512];
    size_t   stream_len = 0;
    uint8_t  udp_buf[256];
    int      udp_sock = -1;

    ESP_LOGI(TAG, "Command ingestion task started");

    while (1) {
        /* 1. Manage UDP command listener socket */
        if (udp_sock < 0 && wifi_manager_is_connected()) {
            udp_sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
            if (udp_sock >= 0) {
                int reuse = 1;
                setsockopt(udp_sock, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));

                int flags = fcntl(udp_sock, F_GETFL, 0);
                if (flags >= 0) {
                    fcntl(udp_sock, F_SETFL, flags | O_NONBLOCK);
                }

                struct sockaddr_in bind_addr;
                memset(&bind_addr, 0, sizeof(bind_addr));
                bind_addr.sin_family      = AF_INET;
                bind_addr.sin_port        = htons(PROTOCOL_DEFAULT_UDP_PORT);
                bind_addr.sin_addr.s_addr = htonl(INADDR_ANY);

                if (bind(udp_sock, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) < 0) {
                    close(udp_sock);
                    udp_sock = -1;
                } else {
                    ESP_LOGD(TAG, "Command UDP socket listening on port %u", PROTOCOL_DEFAULT_UDP_PORT);
                }
            }
        } else if (udp_sock >= 0 && !wifi_manager_is_connected()) {
            close(udp_sock);
            udp_sock = -1;
        }

        /* 2. Ingest UDP datagrams if available */
        if (udp_sock >= 0) {
            struct sockaddr_in client_addr;
            socklen_t client_len = sizeof(client_addr);
            ssize_t n = recvfrom(udp_sock, udp_buf, sizeof(udp_buf), 0,
                                 (struct sockaddr *)&client_addr, &client_len);
            if (n > 0) {
                if (n >= (ssize_t)(sizeof(command_packet_header_t) + sizeof(uint16_t)) &&
                    udp_buf[0] == PROTOCOL_MAGIC_BYTE0 && udp_buf[1] == PROTOCOL_MAGIC_BYTE1) {
                    /* Auto-register client IP for UDP telemetry/CSI response */
                    transport_udp_set_host(client_addr.sin_addr.s_addr, ntohs(client_addr.sin_port));
                    cmd_handler_process_packet_from(udp_buf, (size_t)n, TRANSPORT_UDP);
                }
            }
        }

        /* 3. Ingest USB-Serial-JTAG stream (up to 20 ms wait) */
        int len = transport_uart_read(uart_rx_chunk, sizeof(uart_rx_chunk), 20);
        if (len > 0) {
            for (int i = 0; i < len; i++) {
                uint8_t b = uart_rx_chunk[i];
                if (b == 0x00) {
                    /* Delimiter byte: process accumulated COBS frame */
                    if (stream_len > 0) {
                        uint8_t decoded[512];
                        size_t dec_len = cobs_decode(stream_buf, stream_len, decoded);
                        if (dec_len >= sizeof(command_packet_header_t) + sizeof(uint16_t) &&
                            decoded[0] == PROTOCOL_MAGIC_BYTE0 && decoded[1] == PROTOCOL_MAGIC_BYTE1) {
                            cmd_handler_process_packet_from(decoded, dec_len, TRANSPORT_USB);
                        } else if (stream_len >= sizeof(command_packet_header_t) + sizeof(uint16_t) &&
                                   stream_buf[0] == PROTOCOL_MAGIC_BYTE0 && stream_buf[1] == PROTOCOL_MAGIC_BYTE1) {
                            /* Raw packet bracketed by delimiters */
                            cmd_handler_process_packet_from(stream_buf, stream_len, TRANSPORT_USB);
                        }
                        stream_len = 0;
                    }
                } else {
                    if (stream_len < sizeof(stream_buf)) {
                        stream_buf[stream_len++] = b;
                    } else {
                        /* Buffer overflow: reset sync */
                        stream_len = 0;
                    }
                }
            }

            /* Also check for direct raw packet arriving without 0x00 delimiters */
            if (stream_len >= sizeof(command_packet_header_t) + sizeof(uint16_t) &&
                stream_buf[0] == PROTOCOL_MAGIC_BYTE0 && stream_buf[1] == PROTOCOL_MAGIC_BYTE1) {
                const command_packet_header_t *hdr = (const command_packet_header_t *)stream_buf;
                uint16_t plen = hdr->payload_length;
                size_t total_expected = sizeof(command_packet_header_t) + plen + sizeof(uint16_t);
                if (stream_len >= total_expected) {
                    cmd_handler_process_packet_from(stream_buf, total_expected, TRANSPORT_USB);
                    size_t rem = stream_len - total_expected;
                    if (rem > 0) {
                        memmove(stream_buf, &stream_buf[total_expected], rem);
                    }
                    stream_len = rem;
                }
            }
        }
    }
}

esp_err_t cmd_handler_init(void)
{
    if (s_cmd_task_handle == NULL) {
        BaseType_t ret = xTaskCreatePinnedToCore(
            cmd_rx_task,
            "cmd_rx",
            4096,
            NULL,
            configMAX_PRIORITIES - 4,
            &s_cmd_task_handle,
            0
        );
        if (ret != pdPASS || s_cmd_task_handle == NULL) {
            ESP_LOGE(TAG, "Failed to create cmd_rx task");
            return ESP_ERR_NO_MEM;
        }
    }

    ESP_LOGI(TAG, "Command handler initialized");
    return ESP_OK;
}
