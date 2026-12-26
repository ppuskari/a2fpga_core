# AudioFX P4 experimental native worker

Windows x64, VS 2022 C++ tools and CMake. JUCE 8.0.6 fetched at configure time; review JUCE licensing before distribution. Optional VST2 SDK must be supplied legally. No SDK bundled.

Build: cmake -S . -B build -A x64 then cmake --build build --config Release.

Executable: build/audiofx_native_artefacts/Release/audiofx_native.exe

Scan: audiofx_native.exe scan [explicit VST3 bundle path]. Output JSON lines include signed UID and path. Process accepts zero or more path/UID pairs in order. Binary stdin/stdout is 1024 bytes per block, stereo S16LE 44100 Hz. No local audio device. Relay uses existing gateway. Add Windows publisher IP and subscription permissions in Control Center before running. Stop any other publisher on that IP.

Limitations: no GUI/message-loop integration, no live plugin controls, no P2/P3 discovery registration in this worker, no preset state, no latency compensation, no plugin crash sandbox or worker timeout. WaveShell compatibility must be tested. Plugin scan may crash on defective plugins. Build and hardware validation pending.
