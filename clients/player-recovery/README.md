# Player recovery disk
This is NOT Universal 1.0 or A6R6. This is a standalone control disk for diagnosing Apple II display issues.
- R5 NTPDIAG and all other original root entries preserved byte-for-byte.
- A7R1 A2RADIO compiled and tested.
- Independent A2MOD.SYSTEM assembled from a2media.system commit 40e8d03d3dca422b91bc21c61bc4e9c1ec095523 (relocatable M8 mailbox variant). If the root already contains A2MEDIA.SYSTEM, preserve its original bytes; otherwise install the M8 client under that name too.
- No MCU/FPGA, host, or Windows software changes.
- Catalog and SHA256 audit accompany the image.
