# Synapse version policy

Agreed with the user on September 9, 2026.

- Start WhatsApp integration at **0.4.0**.
- Adding a new messenger increments the middle number and resets the last number:
  for example, the next messenger starts at **0.5.0**.
- Fixes and improvements within the current messenger increment the last number:
  **0.4.1**, **0.4.2**, and so on.
- The first completed production release is **1.0.0**. Local alpha builds remain
  **0.x.y** and are not described as the completed production release.
- Keep the app version, installer name, release directory, source ZIP, checksums,
  and installation guide consistent. Increment the internal build number for
  each packaged build as well.
