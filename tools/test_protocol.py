#!/usr/bin/env python3
"""ICTV 協定封包測試：驗證 header 佈局與兩端原始碼常數一致。

執行：python3 tools/test_protocol.py
不需要任何第三方套件。
"""

import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

MAGIC = 0x49435456
VERSION = 2
HEADER_SIZE = 32
TYPE_CONFIG = 1
TYPE_VIDEO = 2
TYPE_AUDIO_CONFIG = 3
TYPE_AUDIO = 4
BONJOUR_SERVICE_TYPE = "_iphonecast._tcp"
AUDIO_SAMPLE_RATE = 48000
AUDIO_CHANNEL_COUNT = 2
AUDIO_BIT_RATE = 128000
AUDIO_SPECIFIC_CONFIG = bytes([0x11, 0x90])
FLAG_KEYFRAME = 1 << 0
FLAG_HAS_PARAMETER_SETS = 1 << 1
TCP_PORT = 8765


def make_packet(packet_type, flags, timestamp_us, width, height, sequence, payload):
    header = struct.pack(
        ">IBBH IQIII".replace(" ", ""),
        MAGIC,
        VERSION,
        packet_type,
        flags,
        len(payload),
        timestamp_us,
        width,
        height,
        sequence,
    )
    assert len(header) == HEADER_SIZE, len(header)
    return header + payload


def parse_packet(data):
    assert len(data) >= HEADER_SIZE
    magic, version, packet_type, flags, payload_len, timestamp_us, width, height, sequence = (
        struct.unpack(">IBBHIQIII", data[:HEADER_SIZE])
    )
    assert magic == MAGIC, hex(magic)
    assert version == VERSION
    payload = data[HEADER_SIZE:]
    assert len(payload) == payload_len, (len(payload), payload_len)
    return {
        "type": packet_type,
        "flags": flags,
        "timestamp_us": timestamp_us,
        "width": width,
        "height": height,
        "sequence": sequence,
        "payload": payload,
    }


def test_config_packet():
    sps = bytes([0x67, 0x64, 0x00, 0x28])
    pps = bytes([0x68, 0xEE, 0x3C, 0x80])
    payload = struct.pack(">HH", len(sps), len(pps)) + sps + pps
    packet = make_packet(
        TYPE_CONFIG,
        FLAG_KEYFRAME | FLAG_HAS_PARAMETER_SETS,
        1_234_567,
        590,
        1280,
        1,
        payload,
    )
    parsed = parse_packet(packet)
    assert parsed["type"] == TYPE_CONFIG
    assert parsed["flags"] & FLAG_KEYFRAME
    assert parsed["flags"] & FLAG_HAS_PARAMETER_SETS
    assert parsed["width"] == 590 and parsed["height"] == 1280
    sps_len, pps_len = struct.unpack(">HH", parsed["payload"][:4])
    assert parsed["payload"][4:4 + sps_len] == sps
    assert parsed["payload"][4 + sps_len:4 + sps_len + pps_len] == pps


def test_video_packet():
    annex_b = b"\x00\x00\x00\x01\x65\x88\x84" + b"\x00\x00\x00\x01\x41\x9a"
    packet = make_packet(TYPE_VIDEO, FLAG_KEYFRAME, 2_000_000, 1280, 590, 42, annex_b)
    parsed = parse_packet(packet)
    assert parsed["type"] == TYPE_VIDEO
    assert parsed["payload"] == annex_b
    assert parsed["sequence"] == 42


def test_audio_config_packet():
    payload = (
        struct.pack(">IHIH", AUDIO_SAMPLE_RATE, AUDIO_CHANNEL_COUNT,
                    AUDIO_BIT_RATE, len(AUDIO_SPECIFIC_CONFIG))
        + AUDIO_SPECIFIC_CONFIG
    )
    packet = make_packet(
        TYPE_AUDIO_CONFIG, 0, 3_000_000,
        AUDIO_SAMPLE_RATE, AUDIO_CHANNEL_COUNT, 7, payload,
    )
    parsed = parse_packet(packet)
    assert parsed["type"] == TYPE_AUDIO_CONFIG
    assert parsed["width"] == AUDIO_SAMPLE_RATE
    assert parsed["height"] == AUDIO_CHANNEL_COUNT
    sample_rate, channels, bit_rate, config_len = struct.unpack(
        ">IHIH", parsed["payload"][:12]
    )
    assert sample_rate == 48000 and channels == 2 and bit_rate == 128000
    assert parsed["payload"][12:12 + config_len] == AUDIO_SPECIFIC_CONFIG


def test_audio_packet():
    # raw AAC-LC frame（不含 ADTS），內容僅作封包格式驗證。
    aac_frame = bytes([0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C])
    packet = make_packet(
        TYPE_AUDIO, 0, 3_021_333,
        AUDIO_SAMPLE_RATE, AUDIO_CHANNEL_COUNT, 8, aac_frame,
    )
    parsed = parse_packet(packet)
    assert parsed["type"] == TYPE_AUDIO
    assert parsed["payload"] == aac_frame
    assert parsed["timestamp_us"] == 3_021_333


def test_stream_splitting():
    """模擬 TCP 分段：把兩個封包切成小塊再重組解析。"""
    first = make_packet(TYPE_VIDEO, 0, 100, 590, 1280, 1, b"\x00\x00\x00\x01\x41\x01")
    second = make_packet(TYPE_VIDEO, FLAG_KEYFRAME, 200, 590, 1280, 2, b"\x00\x00\x00\x01\x65\x02")
    stream = first + second
    buffer = b""
    packets = []
    for i in range(0, len(stream), 7):  # 每次只讀 7 bytes
        buffer += stream[i:i + 7]
        while len(buffer) >= HEADER_SIZE:
            payload_len = struct.unpack(">I", buffer[8:12])[0]
            if len(buffer) < HEADER_SIZE + payload_len:
                break
            packets.append(parse_packet(buffer[:HEADER_SIZE + payload_len]))
            buffer = buffer[HEADER_SIZE + payload_len:]
    assert [p["sequence"] for p in packets] == [1, 2]


def read(relative):
    return (ROOT / relative).read_text(encoding="utf-8")


def test_constants_match_across_platforms():
    swift = read("ios/Shared/CastConfig.swift")
    kotlin = read("android/app/src/main/java/com/example/iphonecasttv/Protocol.kt")

    assert "0x4943_5456" in swift
    assert "0x49435456" in kotlin
    assert re.search(r"tcpPort:\s*UInt16\s*=\s*8765", swift)
    assert re.search(r"TCP_PORT:\s*Int\s*=\s*8765", kotlin)
    assert re.search(r"headerSize\s*=\s*32", swift)
    assert re.search(r"HEADER_SIZE:\s*Int\s*=\s*32", kotlin)
    assert re.search(r"version:\s*UInt8\s*=\s*2", swift)
    assert re.search(r"VERSION:\s*Int\s*=\s*2", kotlin)
    assert "MIN_SUPPORTED_VERSION: Int = 1" in kotlin
    assert "case config = 1" in swift and "TYPE_CONFIG: Int = 1" in kotlin
    assert "case video = 2" in swift and "TYPE_VIDEO: Int = 2" in kotlin
    assert "case audioConfig = 3" in swift and "TYPE_AUDIO_CONFIG: Int = 3" in kotlin
    assert "case audio = 4" in swift and "TYPE_AUDIO: Int = 4" in kotlin
    assert BONJOUR_SERVICE_TYPE in swift and BONJOUR_SERVICE_TYPE in kotlin
    assert "audioSampleRate = 48_000" in swift
    assert "AUDIO_SAMPLE_RATE: Int = 48000" in kotlin
    assert "audioChannelCount = 2" in swift
    assert "AUDIO_CHANNEL_COUNT: Int = 2" in kotlin
    assert "audioBitRate = 128_000" in swift
    assert "AUDIO_BIT_RATE: Int = 128000" in kotlin
    encoder = (ROOT / "ios/BroadcastExtension/H264Encoder.swift").read_text(encoding="utf-8")
    assert "private let maxLongEdge = 1920" in encoder
    assert "private let frameRate = 60" in encoder
    assert "NSNumber(value: 12_000_000)" in encoder
    assert "0x11, 0x90" in swift


def test_required_files_exist():
    required = [
        "README.md",
        "docs/PROTOCOL.md",
        "ios/project.yml",
        "ios/Shared/CastConfig.swift",
        "ios/iPhoneCast/iPhoneCastApp.swift",
        "ios/iPhoneCast/ContentView.swift",
        "ios/iPhoneCast/BroadcastPickerView.swift",
        "ios/BroadcastExtension/SampleHandler.swift",
        "ios/BroadcastExtension/H264Encoder.swift",
        "ios/BroadcastExtension/AACEncoder.swift",
        "ios/BroadcastExtension/TCPSender.swift",
        "ios/BroadcastExtension/TVDiscovery.swift",
        "ios/BroadcastSetupExtension/BroadcastSetupViewController.swift",
        "ios/BroadcastSetupExtension/Info.plist",
        ".github/workflows/build.yml",
        "android/settings.gradle.kts",
        "android/build.gradle.kts",
        "android/app/build.gradle.kts",
        "android/app/src/main/AndroidManifest.xml",
        "android/app/src/main/java/com/example/iphonecasttv/MainActivity.kt",
        "android/app/src/main/java/com/example/iphonecasttv/StreamReceiver.kt",
        "android/app/src/main/java/com/example/iphonecasttv/H264Decoder.kt",
        "android/app/src/main/java/com/example/iphonecasttv/AacDecoder.kt",
        "android/app/src/main/java/com/example/iphonecasttv/ServiceAdvertiser.kt",
        "android/app/src/main/java/com/example/iphonecasttv/PlaybackClock.kt",
        "android/app/src/main/java/com/example/iphonecasttv/Protocol.kt",
    ]
    missing = [path for path in required if not (ROOT / path).is_file()]
    assert not missing, f"缺少檔案：{missing}"


def test_no_app_group_dependency():
    offenders = []
    for path in ROOT.rglob("*"):
        if not path.is_file():
            continue
        if path.suffix not in {".swift", ".kt", ".kts", ".xml", ".yml", ".plist", ".entitlements"}:
            continue
        text = path.read_text(encoding="utf-8", errors="ignore")
        for marker in (
            "com.apple.security.application-groups",
            "UserDefaults(suiteName:",
            "appGroupID",
            "group.com.example.iphonecast",
        ):
            if marker in text:
                offenders.append(f"{path.relative_to(ROOT)}: {marker}")
    assert not offenders, offenders
    assert not list(ROOT.rglob("*.entitlements")), "不應再有 entitlements 檔案"


def test_bonjour_plists():
    for relative in (
        "ios/iPhoneCast/Info.plist",
        "ios/BroadcastExtension/Info.plist",
        "ios/BroadcastSetupExtension/Info.plist",
    ):
        text = read(relative)
        assert "NSBonjourServices" in text, relative
        assert BONJOUR_SERVICE_TYPE in text, relative
        assert "NSLocalNetworkUsageDescription" in text, relative
    setup_plist = read("ios/BroadcastSetupExtension/Info.plist")
    assert "com.apple.broadcast-services-setup" in setup_plist


def test_workflow_steps():
    workflow = read(".github/workflows/build.yml")
    for required in (
        "workflow_dispatch:",
        "runs-on: macos-15",
        "brew install xcodegen",
        "xcodegen generate",
        "CODE_SIGNING_ALLOWED=NO",
        "Payload",
        "iPhoneCast-unsigned.ipa",
        "BroadcastExtension.appex",
        "BroadcastSetupExtension.appex",
        "runs-on: ubuntu-latest",
        "actions/setup-java@v4",
        "gradle :app:assembleDebug",
        "app-debug.apk",
        "actions/upload-artifact@v4",
    ):
        assert required in workflow, required
    # workflow 不應要求 Apple ID 密碼或任何簽名憑證。
    lowered = workflow.lower()
    for forbidden in ("apple_id", "appleid", "app-specific-password", "certificate_password"):
        assert forbidden not in lowered, forbidden


def test_no_placeholders():
    offenders = []
    for path in ROOT.rglob("*"):
        if path.is_file() and path.suffix in {".swift", ".kt", ".kts", ".xml", ".yml", ".plist"}:
            text = path.read_text(encoding="utf-8", errors="ignore")
            for marker in ("TODO", "FIXME", "lorem ipsum", "your-placeholder"):
                if marker.lower() in text.lower():
                    offenders.append(f"{path.relative_to(ROOT)}: {marker}")
    assert not offenders, offenders


def main():
    tests = [
        test_config_packet,
        test_video_packet,
        test_audio_config_packet,
        test_audio_packet,
        test_stream_splitting,
        test_constants_match_across_platforms,
        test_required_files_exist,
        test_no_app_group_dependency,
        test_bonjour_plists,
        test_workflow_steps,
        test_no_placeholders,
    ]
    for test in tests:
        test()
        print(f"PASS {test.__name__}")
    print(f"\n全部 {len(tests)} 項測試通過。")


if __name__ == "__main__":
    sys.exit(main())
