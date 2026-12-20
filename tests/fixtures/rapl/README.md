# Simulated RAPL counter traces

Hand-built traces (not captured from hardware) replayed by
`tests/python/test_rapl_logger.py`. Columns: monotonic seconds, wall-clock
seconds (UTC epoch), and the raw `energy_uj` value; `missing` means the read
failed (sensor disappeared). The header comment gives `max_energy_range_uj`.

| File | Scenario |
|---|---|
| `intel-steady-15w.csv` | 15 W for 3 minutes, 5 s sampling |
| `amd-wrap.csv` | AMD-sized counter (65.5 kJ range) wrapping once at 100 W |
| `counter-reset.csv` | counter drops to near zero (driver reload): must be rejected |
| `sensor-disappears.csv` | reads fail for 20 s, then the domain returns |
| `sampling-gap.csv` | a 2-minute stall between samples (suspend): not attributed |
