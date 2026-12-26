; v1 internal resident interface (modules are BIN overlays, not SYS).
U_RETURN = $0800
U_MEDIA = $0803
U_DOC = $0804
U_COPY = $0805
U_CACHE = $0806  ; 0 disk, 1 demand, 2 prefetch; NTP still asks for AUX consent
U_STALE = $0807
U_DISPLAY = $0808 ; 0 native80, 1 Videx, 2 40
