# R4 V10 diagnostics
R3 CID fix retained. Trace checkpoints mark entry, not success; last line narrows the failing call. Probe scans the shell then creates one instance on the main thread, verifies identity and destroys it without PCM or preparation. Run via probe.py for 256-thread and 30-second limits. No compatibility behavior changes. Windows build and Waves tests pending.
