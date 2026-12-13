#ifndef A2XBUS_CLIENT_H
#define A2XBUS_CLIENT_H
/* M9 A1.2: single caller only, from the existing Telnet task.
 * Never invoke from ISR, audio, disk, SPI or lwIP core context.
 * No connection or task exists until an explicit diagnostic request.
 */
void a2xbus_probe(unsigned count);
#endif
