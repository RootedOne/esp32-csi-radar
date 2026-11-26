/**
 * @file wire_protocol.h
 * @brief Wire Protocol Specification & Data Structures for ESP32-C6 CSI Radar
 */

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PROTOCOL_MAGIC_BYTE0       0xC5
#define PROTOCOL_MAGIC_BYTE1       0x11
#define PROTOCOL_MAGIC_U16         0x11C5
#define PROTOCOL_VERSION           0x01
#define PROTOCOL_FRAME_DELIMITER   0x00
#define PROTOCOL_DEFAULT_UDP_PORT  5005

/* Packet Type Identifiers */
typedef enum {
    PKT_TYPE_CSI_DATA    = 0x01,
    PKT_TYPE_COMMAND     = 0x02,
    PKT_TYPE_NODE_STATUS = 0x03,
    PKT_TYPE_COMMAND_ACK = 0x04,
    PKT_TYPE_LOG_MSG     = 0x05
} packet_type_t;

/* Transport Modes */
#ifndef TRANSPORT_MODE_T_DEFINED
#define TRANSPORT_MODE_T_DEFINED
typedef enum {
    TRANSPORT_USB  = 0x01,
    TRANSPORT_UDP  = 0x02,
    TRANSPORT_BOTH = 0x03
} transport_mode_t;
#endif

/* Target Resolution Modes */
#ifndef TARGET_MODE_T_DEFINED
#define TARGET_MODE_T_DEFINED
#ifdef TARGET_MODE_AUTO_GATEWAY
#undef TARGET_MODE_AUTO_GATEWAY
#endif
#ifdef TARGET_MODE_MANUAL
#undef TARGET_MODE_MANUAL
#endif
typedef enum {
    TARGET_MODE_AUTO_GATEWAY = 0x00,
    TARGET_MODE_MANUAL       = 0x01
} target_mode_t;
#endif

/* Command Identifiers */
typedef enum {
    CMD_SET_RATE        = 0x01,
    CMD_SET_TRANSPORT   = 0x02,
    CMD_SET_TARGET_IP   = 0x03,
    CMD_PING_STATUS     = 0x04,
    CMD_REBOOT          = 0x05,
    CMD_SET_WIFI        = 0x06,
    CMD_SET_UDP_PORT    = 0x07,
    CMD_SET_CSI_FILTERS = 0x08,
    CMD_GET_CONFIG      = 0x09,
    CMD_FACTORY_RESET   = 0x0A
} command_id_t;

/* Command Execution Status Codes */
typedef enum {
    STATUS_SUCCESS             = 0x00,
    STATUS_ERR_CRC             = 0x01,
    STATUS_ERR_UNKNOWN_CMD     = 0x02,
    STATUS_ERR_INVALID_PAYLOAD = 0x03,
    STATUS_ERR_NODE_BUSY       = 0x04,
    STATUS_ERR_EXEC_FAILED     = 0x05
} status_code_t;

#define REBOOT_SECURITY_KEY        0xDEADBEEF

#pragma pack(push, 1)

/**
 * @brief Fixed Header for CSI Data Packet (Type 0x01)
 * Followed immediately by: int8_t iq_data[num_subcarriers * 2]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x01 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Monotonic counter */
    uint64_t timestamp_us;      /* Microseconds from esp_timer_get_time() */
    int8_t   rssi;              /* RF RSSI in dBm */
    uint8_t  channel;           /* Wi-Fi Channel */
    uint16_t csi_rate_hz;       /* Current measured rate */
    uint16_t num_subcarriers;   /* Number of subcarriers N */
} csi_packet_header_t;

/**
 * @brief Command Packet Header (Type 0x02)
 * Followed immediately by: uint8_t payload[payload_length]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x02 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Command Transaction ID */
    uint8_t  command_id;        /* Command Identifier */
    uint16_t payload_length;    /* Payload Length L in bytes */
} command_packet_header_t;

/**
 * @brief Command Acknowledgment Packet (Type 0x04)
 * Followed immediately by: uint8_t response_data[response_len]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x04 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Transaction ID matching command */
    uint8_t  command_id;        /* Echoed command ID */
    uint8_t  status_code;       /* Execution Status */
    uint16_t response_len;      /* Response Data Length M */
} ack_packet_header_t;

/**
 * @brief Node Status Telemetry Packet (Type 0x03) - Fixed 43 bytes
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x03 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Telemetry sequence counter */
    uint64_t timestamp_us;      /* Microseconds timestamp */
    uint32_t heap_free;         /* Available heap in bytes */
    uint64_t uptime_ms;         /* Uptime in milliseconds */
    int8_t   wifi_rssi;         /* Connected AP RSSI */
    uint16_t actual_hz;         /* Measured CSI rate */
    uint32_t dropped_frames;    /* Dropped frame count */
    uint8_t  transport_mode;    /* 1=USB, 2=UDP, 3=BOTH */
    uint32_t active_gateway_ip; /* Target IP (Little-Endian) */
    uint8_t  target_mode;       /* 0=Auto Gateway, 1=Manual */
    uint16_t crc16;             /* CRC-16/CCITT-FALSE */
} node_status_packet_t;

/**
 * @brief Binary Framed Log Message Header (Type 0x05)
 * Followed immediately by: char message[msg_len]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x05 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Log message sequence counter */
    uint8_t  level;             /* 0=ERR, 1=WARN, 2=INFO, 3=DEBUG */
    uint32_t uptime_ms;         /* System uptime at log time */
    uint16_t msg_len;           /* Length of text message */
} log_packet_header_t;

#pragma pack(pop)

/* Compile-time packing and size verification */
_Static_assert(sizeof(csi_packet_header_t) == 22, "csi_packet_header_t must be 22 bytes");
_Static_assert(sizeof(command_packet_header_t) == 11, "command_packet_header_t must be 11 bytes");
_Static_assert(sizeof(ack_packet_header_t) == 12, "ack_packet_header_t must be 12 bytes");
_Static_assert(sizeof(node_status_packet_t) == 43, "node_status_packet_t must be 43 bytes");
_Static_assert(sizeof(log_packet_header_t) == 15, "log_packet_header_t must be 15 bytes");

/* Function Prototypes */
uint16_t crc16_ccitt_false(const uint8_t *data, size_t length);
size_t   cobs_encode(const uint8_t *src, size_t src_len, uint8_t *dst);
size_t   cobs_decode(const uint8_t *src, size_t src_len, uint8_t *dst);

#ifdef __cplusplus
}
#endif
