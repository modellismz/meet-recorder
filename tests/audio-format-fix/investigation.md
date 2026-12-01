# Bluetooth microphone AAC failure — 13 November 2026

Symptom: Record immediately stops with `com.apple.coreaudio.avfaudio` error `560226676` and a partial recording.

## Evidence / experiment ledger

1. Three failed user recordings have a ~12 KB microphone CAF with no packet table; system source contains only a few milliseconds. Originals left untouched.
2. Current default input is MINOR IV, Bluetooth, mono 16,000 Hz. System capture is stereo 48,000 Hz.
3. SDK maps OSStatus `560226676` / `!dat` to `kAudioCodecUnsupportedFormatError`.
4. Standalone harness extracted from the original AudioSink reproduces the exact error with synthetic 16 kHz mono input. Error userInfo identifies `AudioConverterSetProperty(...kAudioConverterEncodeBitRate...)`.
5. LLDB breakpoint at AudioConverterSetProperty confirms stack: AVAudioFileImpl::setBitRate → AVAudioFile initForWriting → AudioSink.write. Thus failure occurs constructing the source encoder, before any microphone frames are stored.
6. Differential: unchanged 64 kbps succeeds at 48 kHz mono; fails at 16 kHz mono. With only bitrate changed, 16 kHz mono succeeds at both 48 and 32 kbps. This rules out permissions, disk space and concurrent microphone access as explanations for this reproduced failure.
7. Capped bitrate `min(existing target, sampleRate × channelCount × 2)` constructs and writes successfully at 8/11.025/12/16/22.05/24/32/44.1/48 kHz mono and stereo (18 formats). 88.2/96 kHz probes fail separately when writing, outside the Bluetooth fix; no claim of arbitrary sample-rate support.

Fix: preserve native source sample rate/channel format and reduce the AAC bitrate target for low-rate sources. Normal 48 kHz mono/stereo targets remain 64/96 kbps. Final mixed M4A remains 48 kHz mono 64 kbps.

Regression: `python3 tests/test_audio_formats.py` extracts current production AudioSink/exportMix, writes multiple buffers, decodes all 18 source formats, and mixes a 16 kHz mono source with 48 kHz stereo including a 250 ms offset. Native capture verification is recorded separately after deployment.
