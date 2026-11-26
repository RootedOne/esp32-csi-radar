/**
 * @file test_c_harness.c
 * @brief Host-Side Unit Test Harness compiling directly against firmware/main/ C code.
 */

#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <assert.h>
#include <stdbool.h>

#include "wire_protocol.h"
#include "cmd_handler.h"
#include "transport_uart.h"
#include "driver/uart.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

/* -------------------------------------------------------------------------
 * Mocks & Spies for Firmware Callbacks
 * ------------------------------------------------------------------------- */
static uint8_t  s_last_uart_bytes[512];
static size_t   s_last_uart_len = 0;
static uint8_t  s_last_udp_bytes[512];
static size_t   s_last_udp_len = 0;
static uint8_t  s_last_ack_raw[512];
static size_t   s_last_ack_raw_len = 0;

static uint16_t s_mock_rate = 0;
static uint32_t s_mock_target_ip = 0xFFFFFFFF;
static bool     s_mock_telemetry_emitted = false;
static bool     s_mock_restarted = false;

/* Stubs for callbacks */
esp_err_t ping_trigger_set_rate(uint16_t rate_hz)
{
    s_mock_rate = rate_hz;
    return ESP_OK;
}

esp_err_t ping_trigger_set_target(uint32_t target_ip)
{
    s_mock_target_ip = target_ip;
    return ESP_OK;
}

esp_err_t telemetry_emit_now(void)
{
    s_mock_telemetry_emitted = true;
    return ESP_OK;
}

void esp_restart(void)
{
    s_mock_restarted = true;
}

void vTaskDelay(const TickType_t xTicksToDelay)
{
    (void)xTicksToDelay;
}

BaseType_t xTaskCreatePinnedToCore(TaskFunction_t pvTaskCode, const char * const pcName,
                                   const uint32_t usStackDepth, void * const pvParameters,
                                   uint32_t uxPriority, TaskHandle_t * const pxCreatedTask,
                                   const BaseType_t xCoreID)
{
    (void)pvTaskCode; (void)pcName; (void)usStackDepth; (void)pvParameters;
    (void)uxPriority; (void)pxCreatedTask; (void)xCoreID;
    return pdPASS;
}

int uart_read_bytes(int uart_num, void *buf, uint32_t length, uint32_t ticks_to_wait)
{
    (void)uart_num; (void)buf; (void)length; (void)ticks_to_wait;
    return 0;
}

int uart_write_bytes(int uart_num, const void *src, size_t size)
{
    (void)uart_num;
    if (size <= sizeof(s_last_uart_bytes)) {
        memcpy(s_last_uart_bytes, src, size);
        s_last_uart_len = size;
        /* Also decode COBS into s_last_ack_raw if framed */
        const uint8_t *b = (const uint8_t *)src;
        if (size >= 2 && b[0] == 0x00 && b[size - 1] == 0x00) {
            s_last_ack_raw_len = cobs_decode(&b[1], size - 2, s_last_ack_raw);
        }
    }
    return (int)size;
}

esp_err_t uart_param_config(int uart_num, const uart_config_t *uart_config)
{
    (void)uart_num; (void)uart_config;
    return ESP_OK;
}

esp_err_t uart_set_pin(int uart_num, int tx_io_num, int rx_io_num, int rts_io_num, int cts_io_num)
{
    (void)uart_num; (void)tx_io_num; (void)rx_io_num; (void)rts_io_num; (void)cts_io_num;
    return ESP_OK;
}

esp_err_t uart_driver_install(int uart_num, int rx_buffer_size, int tx_buffer_size, int queue_size, void *uart_queue, int intr_alloc_flags)
{
    (void)uart_num; (void)rx_buffer_size; (void)tx_buffer_size; (void)queue_size; (void)uart_queue; (void)intr_alloc_flags;
    return ESP_OK;
}

esp_err_t transport_udp_send(const uint8_t *data, size_t len)
{
    if (len <= sizeof(s_last_udp_bytes)) {
        memcpy(s_last_udp_bytes, data, len);
        s_last_udp_len = len;
        memcpy(s_last_ack_raw, data, len);
        s_last_ack_raw_len = len;
    }
    return ESP_OK;
}

esp_err_t transport_udp_set_host(uint32_t host_ip, uint16_t port)
{
    (void)host_ip; (void)port;
    return ESP_OK;
}

bool wifi_manager_is_connected(void)
{
    return true;
}

/* -------------------------------------------------------------------------
 * Hex Parsing Utility
 * ------------------------------------------------------------------------- */
static size_t hex_to_bytes(const char *hex, uint8_t *out, size_t max_len)
{
    size_t len = strlen(hex);
    assert(len % 2 == 0);
    size_t count = len / 2;
    assert(count <= max_len);
    for (size_t i = 0; i < count; i++) {
        unsigned int val;
        sscanf(&hex[i * 2], "%02x", &val);
        out[i] = (uint8_t)val;
    }
    return count;
}

/* -------------------------------------------------------------------------
 * Main Test Logic
 * ------------------------------------------------------------------------- */
int main(void)
{
    int test_count = 0;
    int pass_count = 0;

    #define ASSERT_TEST(cond, msg) do { \
        test_count++; \
        if (!(cond)) { \
            fprintf(stderr, "  [FAIL] %s\n", msg); \
            exit(1); \
        } else { \
            pass_count++; \
            printf("  [PASS] %s\n", msg); \
        } \
    } while(0)

    /* Initialize transport_uart */
    transport_uart_init();

    printf("=== Test Section 1: CRC-16/CCITT-FALSE Standard Check ===\n");
    const uint8_t ascii_123456789[] = "123456789";
    uint16_t crc_standard = crc16_ccitt_false(ascii_123456789, 9);
    ASSERT_TEST(crc_standard == 0x29B1, "CRC-16 on ASCII '123456789' == 0x29B1");

    printf("\n=== Test Section 2: COBS Encoder & Decoder on TV1 and TV2 ===\n");
    /* TV1 */
    const char *tv1_raw_hex = "c5110101e903000080f0fa0200000000c406140004000afb0cfc0bfa09fdf2e0";
    const char *tv1_cobs_hex = "0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000";
    uint8_t tv1_raw[64], tv1_cobs[64], tv1_enc[64], tv1_dec[64];
    size_t tv1_raw_len = hex_to_bytes(tv1_raw_hex, tv1_raw, sizeof(tv1_raw));
    size_t tv1_cobs_len = hex_to_bytes(tv1_cobs_hex, tv1_cobs, sizeof(tv1_cobs));

    ASSERT_TEST(tv1_raw_len == 32, "TV1 raw length is 32 bytes");
    ASSERT_TEST(crc16_ccitt_false(tv1_raw, tv1_raw_len - 2) == 0xE0F2, "TV1 CRC-16 is 0xE0F2");

    size_t tv1_enc_len = transport_uart_encode_cobs(tv1_raw, tv1_raw_len, tv1_enc);
    ASSERT_TEST(tv1_enc_len == tv1_cobs_len, "TV1 encoded COBS length matches TV1 wire sequence (35 bytes)");
    ASSERT_TEST(memcmp(tv1_enc, tv1_cobs, tv1_cobs_len) == 0, "TV1 COBS encoded buffer matches TV1 wire sequence byte-for-byte");

    /* Deframe and decode */
    ASSERT_TEST(tv1_cobs[0] == 0x00 && tv1_cobs[tv1_cobs_len - 1] == 0x00, "TV1 frame is strictly delimited by 0x00");
    size_t tv1_dec_len = cobs_decode(&tv1_cobs[1], tv1_cobs_len - 2, tv1_dec);
    ASSERT_TEST(tv1_dec_len == tv1_raw_len, "TV1 decoded length matches raw length");
    ASSERT_TEST(memcmp(tv1_dec, tv1_raw, tv1_raw_len) == 0, "TV1 COBS decoded payload matches raw TV1");

    /* TV2 */
    const char *tv2_raw_hex =
        "c5110101d007000000e1f50500000000d00114004000c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02000002fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec20115";
    const char *tv2_cobs_hex =
        "0007c5110101d007010104e1f50501010104d00114024041c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02014102fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec2011500";
    uint8_t tv2_raw[256], tv2_cobs[256], tv2_enc[256], tv2_dec[256];
    size_t tv2_raw_len = hex_to_bytes(tv2_raw_hex, tv2_raw, sizeof(tv2_raw));
    size_t tv2_cobs_len = hex_to_bytes(tv2_cobs_hex, tv2_cobs, sizeof(tv2_cobs));

    ASSERT_TEST(tv2_raw_len == 152, "TV2 raw length is 152 bytes (N=64 subcarriers)");
    ASSERT_TEST(crc16_ccitt_false(tv2_raw, tv2_raw_len - 2) == 0x1501, "TV2 CRC-16 is 0x1501");

    size_t tv2_enc_len = transport_uart_encode_cobs(tv2_raw, tv2_raw_len, tv2_enc);
    ASSERT_TEST(tv2_enc_len == tv2_cobs_len, "TV2 encoded COBS length matches TV2 wire sequence (155 bytes)");
    ASSERT_TEST(memcmp(tv2_enc, tv2_cobs, tv2_cobs_len) == 0, "TV2 COBS encoded buffer matches TV2 wire sequence byte-for-byte");

    size_t tv2_dec_len = cobs_decode(&tv2_cobs[1], tv2_cobs_len - 2, tv2_dec);
    ASSERT_TEST(tv2_dec_len == tv2_raw_len, "TV2 decoded length matches raw length");
    ASSERT_TEST(memcmp(tv2_dec, tv2_raw, tv2_raw_len) == 0, "TV2 COBS decoded payload matches raw TV2");

    printf("\n=== Test Section 3: Parsing of Command Test Vectors 3, 4, 5, 6, 7, 8 ===\n");
    /* TV3: SET_RATE (50 Hz) */
    const char *tv3_hex = "c511020165000000010200320046d7";
    uint8_t tv3_raw[32];
    size_t tv3_len = hex_to_bytes(tv3_hex, tv3_raw, sizeof(tv3_raw));
    s_mock_rate = 0;
    s_last_ack_raw_len = 0;
    esp_err_t ret3 = cmd_handler_process_packet(tv3_raw, tv3_len);
    ASSERT_TEST(ret3 == ESP_OK, "cmd_handler_process_packet returns ESP_OK on TV3");
    ASSERT_TEST(s_mock_rate == 50, "TV3 updates rate to 50 Hz");
    ASSERT_TEST(s_last_ack_raw_len == 14, "TV3 ACK dispatched with raw length 14 bytes");

    /* TV4: SET_TRANSPORT (mode 3) */
    const char *tv4_hex = "c511020166000000020100032ca2";
    uint8_t tv4_raw[32];
    size_t tv4_len = hex_to_bytes(tv4_hex, tv4_raw, sizeof(tv4_raw));
    esp_err_t ret4 = cmd_handler_process_packet(tv4_raw, tv4_len);
    ASSERT_TEST(ret4 == ESP_OK, "cmd_handler_process_packet returns ESP_OK on TV4");
    ASSERT_TEST(transport_get_mode() == TRANSPORT_BOTH, "TV4 updates transport to mode 3 (TRANSPORT_BOTH)");

    /* TV5: SET_TARGET_IP (192.168.1.100) */
    const char *tv5_hex = "c511020167000000030400c0a801640890";
    uint8_t tv5_raw[32];
    size_t tv5_len = hex_to_bytes(tv5_hex, tv5_raw, sizeof(tv5_raw));
    s_mock_target_ip = 0;
    esp_err_t ret5 = cmd_handler_process_packet(tv5_raw, tv5_len);
    ASSERT_TEST(ret5 == ESP_OK, "cmd_handler_process_packet returns ESP_OK on TV5");
    /* 192.168.1.100 in Little-Endian: 0x6401A8C0 */
    ASSERT_TEST(s_mock_target_ip == 0x6401A8C0, "TV5 updates target to 192.168.1.100 (0x6401A8C0)");

    /* TV6: SET_TARGET_IP (0.0.0.0 Auto-Revert) */
    const char *tv6_hex = "c51102016800000003040000000000b1a3";
    uint8_t tv6_raw[32];
    size_t tv6_len = hex_to_bytes(tv6_hex, tv6_raw, sizeof(tv6_raw));
    s_mock_target_ip = 0xFFFFFFFF;
    esp_err_t ret6 = cmd_handler_process_packet(tv6_raw, tv6_len);
    ASSERT_TEST(ret6 == ESP_OK, "cmd_handler_process_packet returns ESP_OK on TV6");
    ASSERT_TEST(s_mock_target_ip == 0, "TV6 reverts target to 0.0.0.0 (auto-gateway)");

    /* TV7: PING_STATUS */
    const char *tv7_hex = "c5110201690000000400000fae";
    uint8_t tv7_raw[32];
    size_t tv7_len = hex_to_bytes(tv7_hex, tv7_raw, sizeof(tv7_raw));
    s_mock_telemetry_emitted = false;
    esp_err_t ret7 = cmd_handler_process_packet(tv7_raw, tv7_len);
    ASSERT_TEST(ret7 == ESP_OK, "cmd_handler_process_packet returns ESP_OK on TV7");
    ASSERT_TEST(s_mock_telemetry_emitted == true, "TV7 triggers telemetry_emit_now()");

    /* TV8: REBOOT (0xDEADBEEF) */
    const char *tv8_hex = "c51102016a000000050400efbeadde4c56";
    uint8_t tv8_raw[32];
    size_t tv8_len = hex_to_bytes(tv8_hex, tv8_raw, sizeof(tv8_raw));
    s_mock_restarted = false;
    esp_err_t ret8 = cmd_handler_process_packet(tv8_raw, tv8_len);
    ASSERT_TEST(ret8 == ESP_OK, "cmd_handler_process_packet returns ESP_OK on TV8");
    ASSERT_TEST(s_mock_restarted == true, "TV8 verified key 0xDEADBEEF and called esp_restart()");

    /* Negative Reboot test with invalid key 0x00000000 */
    uint8_t tv8_bad[17];
    memcpy(tv8_bad, tv8_raw, 17);
    tv8_bad[11] = 0; tv8_bad[12] = 0; tv8_bad[13] = 0; tv8_bad[14] = 0; /* key = 0 */
    uint16_t bad_reboot_crc = crc16_ccitt_false(tv8_bad, 15);
    tv8_bad[15] = (uint8_t)(bad_reboot_crc & 0xFF);
    tv8_bad[16] = (uint8_t)((bad_reboot_crc >> 8) & 0xFF);
    s_mock_restarted = false;
    s_last_ack_raw_len = 0;
    esp_err_t ret8_bad = cmd_handler_process_packet(tv8_bad, sizeof(tv8_bad));
    ASSERT_TEST(ret8_bad == ESP_ERR_INVALID_ARG, "REBOOT with invalid key returns ESP_ERR_INVALID_ARG");
    ASSERT_TEST(s_mock_restarted == false, "REBOOT with invalid key does NOT restart node");
    /* Verify ACK status is STATUS_ERR_EXEC_FAILED (0x05) */
    ack_packet_header_t *ack8 = (ack_packet_header_t *)s_last_ack_raw;
    ASSERT_TEST(ack8->status_code == STATUS_ERR_EXEC_FAILED, "REBOOT invalid key returns STATUS_ERR_EXEC_FAILED (0x05)");

    printf("\n=== Test Section 4: ACK Generation Test Vector 9 ===\n");
    /* When TV3 was processed above, send_ack was invoked. Check s_last_ack_raw against TV9 */
    const char *tv9_raw_hex = "c511040165000000010000006985";
    const char *tv9_cobs_hex = "0006c51104016501010201010103698500";
    uint8_t tv9_raw[32], tv9_cobs[32];
    size_t tv9_len = hex_to_bytes(tv9_raw_hex, tv9_raw, sizeof(tv9_raw));
    size_t tv9_cobs_len = hex_to_bytes(tv9_cobs_hex, tv9_cobs, sizeof(tv9_cobs));

    /* Ensure USB transport mode is active so UART framed output is produced */
    transport_set_mode(TRANSPORT_USB);
    s_last_uart_len = 0;
    s_last_ack_raw_len = 0;
    cmd_handler_process_packet(tv3_raw, tv3_len);
    ASSERT_TEST(s_last_uart_len == tv9_cobs_len, "Generated ACK COBS length matches TV9 COBS length (17 bytes)");
    ASSERT_TEST(memcmp(s_last_uart_bytes, tv9_cobs, tv9_cobs_len) == 0, "Generated UART ACK matches Test Vector 9 COBS byte-for-byte");
    ASSERT_TEST(s_last_ack_raw_len == tv9_len, "Generated ACK decoded raw length matches TV9 raw length (14 bytes)");
    ASSERT_TEST(memcmp(s_last_ack_raw, tv9_raw, tv9_len) == 0, "Generated ACK decoded raw payload matches Test Vector 9 byte-for-byte");

    printf("\n=== Test Section 5: Node Status Packet Test Vector 10 ===\n");
    const char *tv10_hex = "c51103012a000000b018dcdf0200000000d002003930000000000000c914000000000003c0a8040100a17e";
    const char *tv10_cobs_hex = "0006c51103012a010106b018dcdf0201010103d002033930010101010103c914010101010603c0a8040103a17e00";
    uint8_t tv10_raw[64], tv10_cobs[64], tv10_enc[64], tv10_dec[64];
    size_t tv10_len = hex_to_bytes(tv10_hex, tv10_raw, sizeof(tv10_raw));
    size_t tv10_cobs_len = hex_to_bytes(tv10_cobs_hex, tv10_cobs, sizeof(tv10_cobs));

    ASSERT_TEST(tv10_len == 43, "TV10 length is exactly 43 bytes");
    ASSERT_TEST(sizeof(node_status_packet_t) == 43, "sizeof(node_status_packet_t) is exactly 43 bytes");

    node_status_packet_t *ns = (node_status_packet_t *)tv10_raw;
    ASSERT_TEST(ns->magic[0] == 0xC5 && ns->magic[1] == 0x11, "TV10 Magic is 0xC511");
    ASSERT_TEST(ns->packet_type == 0x03, "TV10 packet_type is 0x03");
    ASSERT_TEST(ns->version == 0x01, "TV10 version is 0x01");
    ASSERT_TEST(ns->sequence_number == 42, "TV10 sequence_number is 42");
    ASSERT_TEST(ns->timestamp_us == 12345678000ULL, "TV10 timestamp_us is 12,345,678,000 us");
    ASSERT_TEST(ns->heap_free == 184320, "TV10 heap_free is 184,320 bytes");
    ASSERT_TEST(ns->uptime_ms == 12345ULL, "TV10 uptime_ms is 12,345 ms");
    ASSERT_TEST(ns->wifi_rssi == -55, "TV10 wifi_rssi is -55 dBm");
    ASSERT_TEST(ns->actual_hz == 20, "TV10 actual_hz is 20 Hz");
    ASSERT_TEST(ns->dropped_frames == 0, "TV10 dropped_frames is 0");
    ASSERT_TEST(ns->transport_mode == 3, "TV10 transport_mode is 3 (BOTH)");
    ASSERT_TEST(ns->active_gateway_ip == 0x0104A8C0, "TV10 active_gateway_ip is 192.168.4.1 (0x0104A8C0)");
    ASSERT_TEST(ns->target_mode == 0, "TV10 target_mode is 0 (AUTO)");
    ASSERT_TEST(ns->crc16 == 0x7EA1, "TV10 CRC-16 is 0x7EA1");

    /* Also verify that building node_status_packet_t with these values produces identical bytes */
    node_status_packet_t built_ns;
    memset(&built_ns, 0, sizeof(built_ns));
    built_ns.magic[0] = 0xC5;
    built_ns.magic[1] = 0x11;
    built_ns.packet_type = 0x03;
    built_ns.version = 0x01;
    built_ns.sequence_number = 42;
    built_ns.timestamp_us = 12345678000ULL;
    built_ns.heap_free = 184320;
    built_ns.uptime_ms = 12345ULL;
    built_ns.wifi_rssi = -55;
    built_ns.actual_hz = 20;
    built_ns.dropped_frames = 0;
    built_ns.transport_mode = 3;
    built_ns.active_gateway_ip = 0x0104A8C0;
    built_ns.target_mode = 0;
    built_ns.crc16 = crc16_ccitt_false((const uint8_t *)&built_ns, 41);

    ASSERT_TEST(built_ns.crc16 == 0x7EA1, "Computed CRC-16 for built node_status_packet_t == 0x7EA1");
    ASSERT_TEST(memcmp(&built_ns, tv10_raw, 43) == 0, "Built node_status_packet_t matches TV10 byte-for-byte");

    /* COBS encode / decode of TV10 */
    size_t tv10_enc_len = transport_uart_encode_cobs(tv10_raw, tv10_len, tv10_enc);
    ASSERT_TEST(tv10_enc_len == tv10_cobs_len, "TV10 encoded COBS length matches TV10 wire sequence (47 bytes)");
    ASSERT_TEST(memcmp(tv10_enc, tv10_cobs, tv10_cobs_len) == 0, "TV10 COBS encoded buffer matches TV10 wire sequence byte-for-byte");
    size_t tv10_dec_len = cobs_decode(&tv10_cobs[1], tv10_cobs_len - 2, tv10_dec);
    ASSERT_TEST(tv10_dec_len == tv10_len, "TV10 decoded length matches raw length");
    ASSERT_TEST(memcmp(tv10_dec, tv10_raw, tv10_len) == 0, "TV10 COBS decoded payload matches raw TV10");

    printf("\n=== Test Section 6: CMD_PING_STATUS Nonzero Payload Rejection ===\n");
    /* Build PING_STATUS with payload_length = 2 and payload {0xAB, 0xCD} */
    uint8_t bad_ping[15];
    command_packet_header_t *bcmd = (command_packet_header_t *)bad_ping;
    bcmd->magic[0] = 0xC5;
    bcmd->magic[1] = 0x11;
    bcmd->packet_type = 0x02;
    bcmd->version = 0x01;
    bcmd->sequence_number = 105;
    bcmd->command_id = CMD_PING_STATUS;
    bcmd->payload_length = 2;
    bad_ping[sizeof(command_packet_header_t)] = 0xAB;
    bad_ping[sizeof(command_packet_header_t) + 1] = 0xCD;
    uint16_t b_crc = crc16_ccitt_false(bad_ping, sizeof(command_packet_header_t) + 2);
    bad_ping[13] = (uint8_t)(b_crc & 0xFF);
    bad_ping[14] = (uint8_t)((b_crc >> 8) & 0xFF);

    s_last_ack_raw_len = 0;
    esp_err_t ret_bad_ping = cmd_handler_process_packet(bad_ping, sizeof(bad_ping));
    ASSERT_TEST(ret_bad_ping == ESP_ERR_INVALID_ARG, "CMD_PING_STATUS with payload_len=2 returns ESP_ERR_INVALID_ARG");
    ASSERT_TEST(s_last_ack_raw_len == 14, "ACK dispatched for rejected CMD_PING_STATUS");
    ack_packet_header_t *b_ack = (ack_packet_header_t *)s_last_ack_raw;
    ASSERT_TEST(b_ack->command_id == CMD_PING_STATUS, "Rejected ACK echoed CMD_PING_STATUS (0x04)");
    ASSERT_TEST(b_ack->status_code == STATUS_ERR_INVALID_PAYLOAD, "Rejected ACK status is STATUS_ERR_INVALID_PAYLOAD (0x03)");

    printf("\n=======================================================\n");
    printf(" ALL %d/%d C HOST-SIDE UNIT TESTS PASSED SUCCESSFULLY!\n", pass_count, test_count);
    printf("=======================================================\n");

    return 0;
}
